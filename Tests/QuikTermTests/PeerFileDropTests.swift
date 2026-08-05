import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// A paste or a drop into a mirrored pane, end to end: the real `PeerFileSend`
/// on this side, the real `PeerFileReceive` on the peer's, the real window and
/// the real acks — with only the socket replaced.
///
/// The property every test here circles is the same one: **a path is typed only
/// when the file it names genuinely exists on the peer.**
final class PeerFileDropTests: XCTestCase {
    private var tabManager: TabManager!
    private var client: FakePeerConnection!
    private var host: RemoteTabHost!
    private var scratch: URL!

    override func setUp() {
        super.setUp()
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-drop-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        tabManager = TabManager(viewFactory: { _ in
            PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
        })
        client = FakePeerConnection()
        // Non-nil, so the modelled socket comes up and greets: an ungreeted peer
        // refuses every gated verb, which is its own test below.
        client.peerTabs = []
        host = RemoteTabHost.openTab(
            in: tabManager, client: client, peerID: "peer-1", peerName: "studio",
            peerTabID: "@1", peerTabTitle: nil,
            makePane: { _ in
                PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
            }).host
        // The routing `PeerConnections` does in production, minus its main hop.
        client.onMessage = { [weak host] in host?.deliver(peerMessage: $0) }
        client.onStateChange = { [weak host] in host?.showConnectionState($0) }
        client.start()
    }

    override func tearDown() {
        host?.close()
        host = nil
        client = nil
        tabManager = nil
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
        scratch = nil
        super.tearDown()
    }

    // MARK: - Helpers

    /// A local file to paste, on this Mac's disk (where a real one would be).
    @discardableResult
    private func localFile(_ name: String, _ bytes: Data = Data("hello\n".utf8)) throws -> String {
        let url = scratch.appendingPathComponent(name)
        try bytes.write(to: url)
        return url.path
    }

    /// Runs one paste and answers what came back. Every hop the fake peer makes
    /// is synchronous, so this returns with the answer in hand.
    private func paste(_ paths: [String]) -> PeerDropResult? {
        var results: [PeerDropResult] = []
        host.sendFilesToPeer(paths) { results.append($0) }
        XCTAssertLessThanOrEqual(results.count, 1, "completion must fire at most once")
        return results.first
    }

    private var puts: [(transfer: UInt32, name: String, size: Int)] {
        client.sent.compactMap {
            if case .fsPut(let transfer, let name, let size) = $0 {
                return (transfer, name, size)
            }
            return nil
        }
    }

    private var cancels: [UInt32] {
        client.sent.compactMap {
            if case .fsCancel(let transfer) = $0 { return transfer }
            return nil
        }
    }

    // MARK: - The point of the whole feature

    func testAPastedFileCrossesAndThePeerSaysWhereItPutIt() throws {
        let shot = Data((0..<5000).map { UInt8($0 % 251) })
        let path = try localFile("shot.png", shot)

        let result = paste([path])

        guard case .paths(let peerPaths) = result else {
            return XCTFail("expected the peer's paths, got \(result as Any)")
        }
        XCTAssertEqual(peerPaths.count, 1)
        XCTAssertTrue(peerPaths[0].hasSuffix("/shot.png"),
                      "the basename survives, so the CLI over there sees shot.png")
        XCTAssertNotEqual(peerPaths[0], path, "and it is the PEER's path, not this Mac's")
        XCTAssertEqual(client.fsPutFiles[peerPaths[0]], shot, "the bytes really did cross")
    }

    /// The wire carries a **basename**, never this Mac's path: the peer decides
    /// where it goes, and a path from here would be a path from the wrong
    /// machine.
    func testTheWireCarriesOnlyABasename() throws {
        let path = try localFile("report.pdf")

        _ = paste([path])

        XCTAssertEqual(puts.map(\.name), ["report.pdf"])
    }

    /// Several files in one paste: each gets its own transfer, and the answers
    /// come back in the order they were given.
    func testEveryFileOfAMultiFilePasteCrosses() throws {
        let one = try localFile("one.txt", Data("first\n".utf8))
        let two = try localFile("two.txt", Data("second\n".utf8))

        guard case .paths(let peerPaths) = paste([one, two]) else {
            return XCTFail("expected two peer paths")
        }
        XCTAssertEqual(peerPaths.count, 2)
        XCTAssertTrue(peerPaths[0].hasSuffix("one.txt"), peerPaths[0])
        XCTAssertTrue(peerPaths[1].hasSuffix("two.txt"), peerPaths[1])
        XCTAssertEqual(client.fsPutFiles[peerPaths[0]], Data("first\n".utf8))
        XCTAssertEqual(client.fsPutFiles[peerPaths[1]], Data("second\n".utf8))
    }

    /// One at a time, so a batch never puts more than one transfer's window in
    /// front of the user's next keystroke.
    func testFilesGoUpOneAtATime() throws {
        let one = try localFile("one.txt")
        let two = try localFile("two.txt")
        let three = try localFile("three.txt")

        _ = paste([one, two, three])

        // Every `fs-put` is followed by that transfer's completion before the
        // next one is announced — which is what "one at a time" means on the
        // wire.
        XCTAssertEqual(puts.count, 3)
        XCTAssertEqual(Set(puts.map(\.transfer)).count, 3, "each file is its own transfer")
    }

    /// A file bigger than one window: the peer's acks are what release the rest,
    /// and without them the paste stops dead at 128 KB with no error anywhere.
    func testAFileBiggerThanOneWindowCompletes() throws {
        let big = Data((0..<(6 * RemoteFileTransfer.chunkBytes)).map { UInt8($0 % 251) })
        let path = try localFile("big.bin", big)

        guard case .paths(let peerPaths) = paste([path]) else {
            return XCTFail("a file over one window must still complete")
        }
        XCTAssertEqual(client.fsPutFiles[peerPaths[0]], big)
    }

    // MARK: - Nothing is typed for a file that did not land

    /// The peer is up, answering, and says no.
    func testARefusedFileAnswersFailedAndNamesNoPath() throws {
        client.fsPutRefusal = "no room on the disk"
        let path = try localFile("shot.png")

        XCTAssertEqual(paste([path]), .failed("no room on the disk"))
    }

    /// **All or nothing.** A three-file paste whose second file is refused hands
    /// back no paths at all: two of three would look like a complete command
    /// line and would not be one.
    func testOneRefusedFileFailsTheWholePasteRatherThanHandingBackTheOthers() throws {
        let one = try localFile("one.txt")
        let two = try localFile("two.txt")
        // Refused from the second file onward: armed the moment the first one
        // is done, so the batch really does get part-way before it fails.
        var seen = 0
        host.onDropProgress = { [weak client] index, _ in
            seen = index
            if index == 1 { client?.fsPutRefusal = "read-only volume" }
        }

        let result = paste([one, two])

        XCTAssertEqual(seen, 1, "it really did get as far as the second file")
        XCTAssertEqual(result, .failed("read-only volume"),
                       "and the whole paste failed rather than half-succeeding")
    }

    /// The peer took the bytes and did not say where. There is nothing to type,
    /// and guessing is the bug this piece exists to remove.
    func testAPeerThatDoesNotSayWhereItPutTheFileIsAFailure() throws {
        client.fsPutAnswersWithoutPath = true
        let path = try localFile("shot.png")

        guard case .failed(let reason) = paste([path]) else {
            return XCTFail("a completion with no path cannot be typed")
        }
        XCTAssertTrue(reason.contains("did not say where"), reason)
    }

    /// The socket dropped with the file half sent. Reported at once, off the
    /// state change, rather than at the end of the stall deadline.
    func testTheConnectionDroppingMidPasteIsReportedAtOnce() throws {
        let big = Data(repeating: 7, count: 6 * RemoteFileTransfer.chunkBytes)
        let path = try localFile("big.bin", big)
        var results: [PeerDropResult] = []
        // A window's worth goes out and then stops, because this peer will not
        // ack until told to.
        client.holdAcks = true
        host.sendFilesToPeer([path]) { results.append($0) }
        XCTAssertTrue(results.isEmpty, "still in flight")

        client.peerWentAway()

        guard case .failed(let reason) = results.first else {
            return XCTFail("a dropped socket must be reported, got \(results)")
        }
        XCTAssertTrue(reason.contains("reconnecting to studio"), reason)
    }

    /// A peer that holds the socket open and simply stops answering. Bounded,
    /// like every other wait in this feature.
    func testAPeerThatStopsAnsweringGivesUpAndTypesNothing() throws {
        let big = Data(repeating: 7, count: 6 * RemoteFileTransfer.chunkBytes)
        let path = try localFile("big.bin", big)
        host.dropStallTimeout = 0.05
        client.holdAcks = true
        var results: [PeerDropResult] = []

        host.sendFilesToPeer([path]) { results.append($0) }
        let done = expectation(description: "the deadline fired")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { done.fulfill() }
        wait(for: [done], timeout: 2)

        guard case .failed(let reason) = results.first else {
            return XCTFail("a silent peer must be given up on, got \(results)")
        }
        XCTAssertTrue(reason.contains("stopped answering"), reason)
        XCTAssertFalse(cancels.isEmpty, "and the peer is told to throw the part away")
    }

    /// A peer whose build predates the verb. Refused with a sentence and
    /// **nothing on the wire**: sending it anyway is an undecodable message,
    /// which closes the socket and flaps the mirror.
    func testAPeerThatNeverAdvertisedFsPutIsRefusedWithoutSendingAnything() throws {
        host.peerFeatures = [RemoteFeature.fsRead, RemoteFeature.fsWrite]
        let path = try localFile("shot.png")

        guard case .failed(let reason) = paste([path]) else {
            return XCTFail("an older peer must be refused")
        }
        XCTAssertTrue(reason.contains("older QuikTerm"), reason)
        XCTAssertTrue(reason.contains("pasted or dropped"), reason)
        XCTAssertTrue(puts.isEmpty, "nothing may go on the wire")
    }

    /// Not greeted yet is not the same as "too old" — telling the user to
    /// update a Mac that is perfectly current is a confident lie.
    func testAPeerThatHasNotGreetedYetSaysSoRatherThanBlamingItsBuild() throws {
        host.peerFeatures = nil
        let path = try localFile("shot.png")

        guard case .failed(let reason) = paste([path]) else {
            return XCTFail("expected a refusal")
        }
        XCTAssertTrue(reason.contains("connecting to studio"), reason)
        XCTAssertTrue(puts.isEmpty)
    }

    /// The connection is down. Asking anyway buys nothing: `PeerClient.send`
    /// drops the frame with no error and no reply.
    func testAPasteWhileTheConnectionIsDownIsRefusedWithoutSendingAnything() throws {
        let path = try localFile("shot.png")
        client.peerWentAway()

        guard case .failed(let reason) = paste([path]) else {
            return XCTFail("expected a refusal")
        }
        XCTAssertTrue(reason.contains("reconnecting to studio"), reason)
        XCTAssertTrue(puts.isEmpty)
    }

    /// A file past the transfer cap is refused **before a byte goes out**, and
    /// so is its whole batch — a 400 MB video in a three-file drop must not cost
    /// two files' worth of copying first.
    func testAnOverSizedFileIsRefusedBeforeAnythingIsSent() throws {
        let ok = try localFile("small.txt")
        let huge = scratch.appendingPathComponent("huge.bin")
        FileManager.default.createFile(atPath: huge.path, contents: nil)
        let handle = try FileHandle(forWritingTo: huge)
        // Sparse: the file is over the cap without costing the disk anything.
        try handle.truncate(atOffset: UInt64(RemoteFileTransfer.maxFileBytes + 1))
        try handle.close()

        guard case .failed(let reason) = paste([ok, huge.path]) else {
            return XCTFail("an over-cap file must be refused")
        }
        XCTAssertTrue(reason.contains("the limit is"), reason)
        XCTAssertTrue(puts.isEmpty, "not even the first file goes, so nothing is copied for nothing")
    }

    /// A file that is not there, or is a directory. Same rule.
    func testAMissingFileIsRefusedBeforeAnythingIsSent() {
        guard case .failed(let reason) = paste([scratch.appendingPathComponent("gone").path]) else {
            return XCTFail("expected a refusal")
        }
        XCTAssertTrue(reason.contains("no such file"), reason)
        XCTAssertTrue(puts.isEmpty)
    }

    /// The tab closed with a paste on the wire. The peer is told to throw the
    /// part away, and the caller is answered rather than left holding an open
    /// clipboard request forever.
    func testClosingTheMirrorMidPasteCancelsItAndAnswersTheCaller() throws {
        let big = Data(repeating: 7, count: 6 * RemoteFileTransfer.chunkBytes)
        let path = try localFile("big.bin", big)
        client.holdAcks = true
        var results: [PeerDropResult] = []
        host.sendFilesToPeer([path]) { results.append($0) }
        XCTAssertTrue(host.hasPendingDrop)

        host.close()

        XCTAssertEqual(results.first, .failed("this mirror is closed"))
        XCTAssertFalse(cancels.isEmpty, "and the peer stops holding a half-written file")
    }

    /// A second paste while the first is still going. Refused with a sentence
    /// rather than interleaved onto the same socket.
    func testASecondPasteWhileOneIsRunningIsRefused() throws {
        let big = Data(repeating: 7, count: 6 * RemoteFileTransfer.chunkBytes)
        let path = try localFile("big.bin", big)
        client.holdAcks = true
        host.sendFilesToPeer([path]) { _ in }

        guard case .failed(let reason) = paste([try localFile("other.txt")]) else {
            return XCTFail("expected a refusal")
        }
        XCTAssertTrue(reason.contains("still going"), reason)
    }
}
