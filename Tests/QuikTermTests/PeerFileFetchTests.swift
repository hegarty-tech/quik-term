import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// The receiving half: chunks in, a read-only temp copy out — and, on every
/// other ending, nothing on disk at all.
final class PeerFileFetchTests: XCTestCase {
    private var directory: URL!
    private var results: [PeerFetchResult] = []
    private var reports: [PeerFetchProgress] = []

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-fetch-\(UUID().uuidString)", isDirectory: true)
        results = []
        reports = []
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func makeFetch(path: String = "/peer/src/notes.md") -> PeerFileFetch {
        PeerFileFetch(transfer: 42, path: path, directory: directory,
                      progress: { [weak self] in self?.reports.append($0) },
                      completion: { [weak self] in self?.results.append($0) })
    }

    private var producedURL: URL? {
        for result in results { if case .file(let url) = result { return url } }
        return nil
    }

    func testAFetchWritesTheBytesAndReportsProgress() throws {
        let fetch = makeFetch()
        fetch.begin(size: 6)
        fetch.write(Data("abc".utf8))
        fetch.write(Data("def".utf8))
        fetch.finish()

        let url = try XCTUnwrap(producedURL)
        XCTAssertEqual(try Data(contentsOf: url), Data("abcdef".utf8))
        XCTAssertEqual(url.lastPathComponent, "notes.md",
                       "the extension survives, which is what [open_with] keys on")
        XCTAssertEqual(reports.map(\.received), [0, 3, 6])
        XCTAssertEqual(reports.last?.fraction, 1)
    }

    /// **The interim safety rule, now retired.** Until `fs-write` existed the
    /// copy was chmod 0444 so an editor would refuse a save that could not go
    /// anywhere. The edit now goes back to the peer, so read-only would be the
    /// trap instead — the editor refusing a save this build can deliver.
    func testTheFinishedCopyIsWritableSoTheUserCanEditIt() throws {
        let fetch = makeFetch()
        fetch.begin(size: 2)
        fetch.write(Data("hi".utf8))
        fetch.finish()

        let url = try XCTUnwrap(producedURL)
        XCTAssertTrue(FileManager.default.isWritableFile(atPath: url.path))
        try Data("ho".utf8).write(to: url)
        XCTAssertEqual(try Data(contentsOf: url), Data("ho".utf8))
    }

    /// The identity of what arrived, which is the whole of the conflict rule's
    /// input: a later `fs-write` claims to be replacing exactly this.
    func testAFinishedFetchKnowsTheDigestOfWhatArrived() throws {
        let fetch = makeFetch()
        fetch.begin(size: 6)
        fetch.write(Data("abc".utf8))
        fetch.write(Data("def".utf8))
        fetch.finish()

        XCTAssertEqual(fetch.identity,
                       PeerFileIdentity(size: 6,
                                        digest: RemoteFileTransfer.digest(of: Data("abcdef".utf8))))
    }

    /// The peer said what it sent; if that is not what landed, keep nothing.
    /// The count matching says only that the right *number* of bytes arrived,
    /// and this copy is about to be edited and pushed back over a real file.
    func testBytesThatDisagreeWithTheAnnouncedDigestAreNotKept() {
        let fetch = makeFetch()
        fetch.begin(size: 3)
        fetch.write(Data("abc".utf8))

        fetch.finish(announced: PeerFileIdentity(
            size: 3, digest: RemoteFileTransfer.digest(of: Data("xyz".utf8))))

        guard case .failed(let reason) = results.first else {
            return XCTFail("a mismatched digest must not complete: \(results)")
        }
        XCTAssertTrue(reason.contains("arrived differently"), reason)
        XCTAssertNil(producedURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path),
                       "and nothing is left on disk")
    }

    /// Nothing partial is ever presented as complete: the bytes live in a
    /// `.part` file until the count matches.
    func testAnIncompleteTransferProducesNoFileAtAll() {
        let fetch = makeFetch()
        fetch.begin(size: 100)
        fetch.write(Data("abc".utf8))

        XCTAssertTrue(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("notes.md.part").path),
                      "the bytes so far are in a part file…")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("notes.md").path),
                       "…and never under the name the user would open")

        fetch.fail("studio dropped the connection")

        XCTAssertEqual(results, [.failed("studio dropped the connection")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path),
                       "and a failed transfer leaves nothing behind")
    }

    func testAShortTransferFailsRatherThanCompleting() {
        let fetch = makeFetch()
        fetch.begin(size: 100)
        fetch.write(Data("abc".utf8))
        fetch.finish()

        guard case .failed(let reason) = results.first else {
            return XCTFail("a short file must not complete: \(results)")
        }
        XCTAssertTrue(reason.contains("of"), reason)
        XCTAssertNil(producedURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testMoreBytesThanAnnouncedFailsRatherThanGrowingTheFile() {
        let fetch = makeFetch()
        fetch.begin(size: 4)

        XCTAssertEqual(fetch.write(Data("abcdefgh".utf8)), 0,
                       "nothing is taken, so nothing is acknowledged")

        guard case .failed(let reason) = results.first else {
            return XCTFail("an over-long transfer must fail: \(results)")
        }
        XCTAssertTrue(reason.contains("more than"), reason)
    }

    func testCancellingLeavesNothingOnDisk() {
        let fetch = makeFetch()
        fetch.begin(size: 100)
        fetch.write(Data("abc".utf8))

        fetch.cancel()

        XCTAssertEqual(results, [.cancelled])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testAnEndingHappensOnceHoweverManyTimesItIsAskedFor() {
        let fetch = makeFetch()
        fetch.begin(size: 2)
        fetch.write(Data("hi".utf8))
        fetch.finish()
        fetch.finish()
        fetch.cancel()
        fetch.fail("late")

        XCTAssertEqual(results.count, 1)
    }

    func testAZeroByteFileIsAFileAndCompletes() throws {
        let fetch = makeFetch(path: "/peer/empty.txt")
        fetch.begin(size: 0)
        fetch.finish()

        let url = try XCTUnwrap(producedURL)
        XCTAssertEqual(try Data(contentsOf: url), Data())
        XCTAssertNil(reports.first?.fraction, "no percentage means anything for nothing")
    }

    /// A peer's path is a string from another machine. It names the local
    /// copy, so it must not be able to place that copy anywhere.
    func testAPeerPathCanNeverEscapeTheTransferDirectory() {
        XCTAssertEqual(PeerFileFetch.localName(for: "/peer/src/notes.md"), "notes.md")
        XCTAssertEqual(PeerFileFetch.localName(for: "/peer/src/"), "src")
        XCTAssertEqual(PeerFileFetch.localName(for: ".."), "file")
        XCTAssertEqual(PeerFileFetch.localName(for: "/"), "file")
        XCTAssertEqual(PeerFileFetch.localName(for: ""), "file")
    }

    /// The peer's name is user-typed and lands in a path.
    func testAPeerNameCanNeverEscapeTheTempRoot() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-peer-files").path
        for name in ["../../etc", "a/b", "", "..", "."] {
            let dir = PeerFileFetch.temporaryDirectory(peerName: name, transfer: 1)
            XCTAssertTrue(dir.standardized.path.hasPrefix(root),
                          "\(name) escaped to \(dir.path)")
        }
    }

    /// And the ordinary case still reads well, because the point of putting
    /// the peer in the path is that a person sees it.
    func testThePeerIsNamedInThePathTheEditorWillShow() {
        let dir = PeerFileFetch.temporaryDirectory(peerName: "studio", transfer: 7)
        XCTAssertTrue(dir.path.contains("/studio/"), dir.path)
    }
}

// MARK: - The mirror's half of a fetch

/// `RemoteTabHost` fetching a peer's file: what goes on the wire, what comes
/// back, and every way it can fail without leaving a spinner up.
final class MirroredFileFetchTests: XCTestCase {
    private var delegate: AppDelegate!
    private var client: RecordingPeerClient!
    private var host: RemoteTabHost!
    private var base: URL!
    private var results: [PeerFetchResult] = []
    private var reports: [PeerFetchProgress] = []

    override func setUp() {
        super.setUp()
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in
            PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
        })
        delegate.contentView = PanelContentView(tabBar: TabBarView())
        delegate.panelController = PanelController(config: .default, thickness: (450, 650))
        delegate.sessionStore = SessionStore(url: base.appendingPathComponent("session.json"))
        delegate.savedTabStore = SavedTabStore(
            url: base.appendingPathComponent("saved-tabs.json"))
        BrowserTabWiringTests.redirectStores(delegate, base: base)
        _ = delegate.tabManager.newTab(cwd: "/tmp")

        client = RecordingPeerClient()
        host = RemoteTabHost.open(
            in: delegate.tabManager, client: client, peerName: "studio",
            peerTabID: "@1", peerTabTitle: "build",
            makePane: { _ in
                PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
            })
        // No real kqueue in a unit suite — see `PeerFileWriteBackTests`, which
        // is where the watch itself is the subject.
        host.makeFileWatcher = FakeFileWatcher.factory()
        host.writeBackSettleDelay = 0.01
        // The greeting a live peer sends, which is what makes `fs-read`
        // sendable at all.
        host.deliver(peerMessage: .hello(version: 2, leaderKey: "ctrl+b",
                                         features: [RemoteFeature.fsRead]))
        results = []
        reports = []
    }

    override func tearDown() {
        host?.close()
        host = nil
        client = nil
        delegate = nil
        if let base { try? FileManager.default.removeItem(at: base) }
        base = nil
        super.tearDown()
    }

    private func fetch(_ path: String = "/peer/src/notes.md") {
        host.fetchPeerFile(path: path,
                           progress: { [weak self] in self?.reports.append($0) },
                           completion: { [weak self] in self?.results.append($0) })
    }

    private var reads: [(transfer: UInt32, path: String)] {
        client.sent.compactMap {
            if case .fsRead(let transfer, let path) = $0 { return (transfer, path) }
            return nil
        }
    }
    private var acks: [(transfer: UInt32, bytes: Int)] {
        client.sent.compactMap {
            if case .fsAck(let transfer, let bytes) = $0 { return (transfer, bytes) }
            return nil
        }
    }
    private var cancels: [UInt32] {
        client.sent.compactMap {
            if case .fsCancel(let transfer) = $0 { return transfer }
            return nil
        }
    }
    private var producedURL: URL? {
        for result in results { if case .file(let url) = result { return url } }
        return nil
    }

    // MARK: - The wire

    func testAFetchGoesOutAsFsReadAndComesBackAsAFile() throws {
        fetch()
        let transfer = try XCTUnwrap(reads.first?.transfer)
        XCTAssertEqual(reads.map(\.path), ["/peer/src/notes.md"])

        host.deliver(peerMessage: .fsBegin(transfer: transfer,
                                           path: "/peer/src/notes.md", size: 5))
        host.deliver(fileChunk: transfer, Data("hello".utf8))
        host.deliver(peerMessage: .fsEnd(transfer: transfer, identity: nil, path: nil))

        let url = try XCTUnwrap(producedURL)
        XCTAssertEqual(try Data(contentsOf: url), Data("hello".utf8))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    }

    /// The ack is what releases the peer's window — without it a transfer
    /// bigger than one window stops for good.
    func testEveryChunkTakenIsAcknowledged() throws {
        fetch()
        let transfer = try XCTUnwrap(reads.first?.transfer)
        host.deliver(peerMessage: .fsBegin(transfer: transfer, path: "/p", size: 9))

        host.deliver(fileChunk: transfer, Data("abcd".utf8))
        host.deliver(fileChunk: transfer, Data("efghi".utf8))

        XCTAssertEqual(acks.map(\.bytes), [4, 5])
        XCTAssertEqual(acks.map(\.transfer), [transfer, transfer])
    }

    /// A chunk that was refused must NOT be acknowledged, or the window opens
    /// for a transfer that has already failed.
    func testARefusedChunkIsNotAcknowledged() throws {
        fetch()
        let transfer = try XCTUnwrap(reads.first?.transfer)
        host.deliver(peerMessage: .fsBegin(transfer: transfer, path: "/p", size: 2))

        host.deliver(fileChunk: transfer, Data("far too much".utf8))

        XCTAssertTrue(acks.isEmpty)
        XCTAssertEqual(results.count, 1, "and the fetch has failed")
    }

    /// Several mirrors share one socket, so every chunk reaches every host.
    /// Only the one that asked may take it.
    func testAChunkForAnotherMirrorsTransferIsIgnored() throws {
        fetch()
        let transfer = try XCTUnwrap(reads.first?.transfer)
        host.deliver(peerMessage: .fsBegin(transfer: transfer, path: "/p", size: 4))

        host.deliver(fileChunk: transfer &+ 1, Data("nope".utf8))
        host.deliver(peerMessage: .fsEnd(transfer: transfer &+ 1, identity: nil, path: nil))

        XCTAssertTrue(acks.isEmpty)
        XCTAssertTrue(results.isEmpty, "someone else's transfer is not this one's answer")
    }

    /// `fs-error` carries an id precisely so a failed fetch is not mistaken
    /// for a failed listing — and the other way round.
    func testAFailedListingIsNotMistakenForAFailedFetch() throws {
        var listings: [PeerListingResult] = []
        host.listPeerDirectory(path: "/peer") { listings.append($0) }
        fetch()

        host.deliver(peerMessage: .error(code: "fs", message: "no such directory /peer"))

        XCTAssertEqual(listings, [.failed("no such directory /peer")])
        XCTAssertTrue(results.isEmpty, "the fetch is untouched by the listing's failure")
    }

    func testAFetchErrorIsReportedWithThePeersReason() throws {
        fetch()
        let transfer = try XCTUnwrap(reads.first?.transfer)

        host.deliver(peerMessage: .fsError(transfer: transfer,
                                           message: "permission denied: /peer/src/notes.md"))

        XCTAssertEqual(results, [.failed("permission denied: /peer/src/notes.md")])
    }

    // MARK: - Refusals before anything goes on the wire

    /// The additive contract, from the client's side: an older peer never
    /// advertised `fs-read`, and sending it anyway would close the socket.
    func testAPeerThatNeverAdvertisedFsReadIsRefusedWithoutSendingAnything() {
        host.peerFeatures = []

        fetch()

        XCTAssertTrue(reads.isEmpty, "nothing an older peer cannot decode goes on the wire")
        guard case .failed(let reason) = results.first else {
            return XCTFail("expected a refusal, got \(results)")
        }
        XCTAssertTrue(reason.contains("older QuikTerm"), reason)
        XCTAssertTrue(reason.contains("studio"), reason)
    }

    func testADownConnectionIsRefusedAtOnceAndNothingGoesOnTheWire() {
        host.showConnectionState(.retrying(after: 4))

        fetch()

        XCTAssertEqual(results, [.failed("reconnecting to studio… (retrying in 4s)")])
        XCTAssertTrue(reads.isEmpty)
    }

    // MARK: - Endings

    func testCancellingTellsThePeerAndAnswersTheCaller() throws {
        fetch()
        let transfer = try XCTUnwrap(reads.first?.transfer)
        host.deliver(peerMessage: .fsBegin(transfer: transfer, path: "/p", size: 100))
        host.deliver(fileChunk: transfer, Data("abc".utf8))

        host.cancelPeerFileFetch()

        XCTAssertEqual(cancels, [transfer])
        XCTAssertEqual(results, [.cancelled])
        // And a chunk that was already in flight lands on nothing.
        host.deliver(fileChunk: transfer, Data("def".utf8))
        XCTAssertEqual(results.count, 1)
    }

    /// The socket going down mid-transfer is reported the moment it happens,
    /// rather than at the end of the stall deadline.
    func testTheConnectionDroppingMidTransferFailsTheFetchAtOnce() throws {
        fetch()
        let transfer = try XCTUnwrap(reads.first?.transfer)
        host.deliver(peerMessage: .fsBegin(transfer: transfer, path: "/p", size: 100))
        host.deliver(fileChunk: transfer, Data("abc".utf8))

        host.showConnectionState(.retrying(after: 8))

        XCTAssertEqual(results, [.failed("reconnecting to studio… (retrying in 8s)")])
    }

    /// A peer that holds the socket open and simply stops. Deadline-bounded
    /// on both sides: the production wait is 20s, this drives it in
    /// milliseconds and the test itself cannot hang.
    func testAPeerThatStopsSendingIsGivenUpOn() throws {
        host.peerFetchStallTimeout = 0.05
        let answered = expectation(description: "the browser is told")
        host.fetchPeerFile(path: "/peer/big",
                           progress: { _ in },
                           completion: { [weak self] in
                               self?.results.append($0)
                               answered.fulfill()
                           })
        let transfer = try XCTUnwrap(reads.first?.transfer)
        host.deliver(peerMessage: .fsBegin(transfer: transfer, path: "/p", size: 1 << 20))
        host.deliver(fileChunk: transfer, Data("abc".utf8))

        wait(for: [answered], timeout: 3)

        guard case .failed(let reason) = results.first else {
            return XCTFail("expected a failure, got \(results)")
        }
        XCTAssertTrue(reason.contains("stopped sending"), reason)
        XCTAssertTrue(reason.contains("studio"), reason)
        XCTAssertEqual(cancels, [transfer], "and the peer is told to stop reading")
    }

    /// A transfer that keeps arriving is never called stalled, however long it
    /// takes overall — the deadline is on *silence*, not on duration.
    ///
    /// Deliberately several chunks per deadline (0.05s apart against a 0.2s
    /// window, over twice as long as the window): the property under test is
    /// "progress since the last look", and a margin that thin enough to hinge
    /// on one late timer would be a flake rather than a test.
    func testASlowButMovingTransferIsNotGivenUpOn() throws {
        host.peerFetchStallTimeout = 0.2
        fetch("/peer/big")
        let transfer = try XCTUnwrap(reads.first?.transfer)
        host.deliver(peerMessage: .fsBegin(transfer: transfer, path: "/p", size: 1 << 20))

        for _ in 0..<8 {
            host.deliver(fileChunk: transfer, Data(repeating: 7, count: 1000))
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }

        XCTAssertTrue(results.isEmpty, "still moving, so still alive: \(results)")
        XCTAssertTrue(cancels.isEmpty)
    }

    /// Closing the tab mid-transfer answers the browser and leaves nothing on
    /// disk.
    func testClosingTheMirrorEndsAFetchItIsStillHolding() throws {
        fetch()
        let transfer = try XCTUnwrap(reads.first?.transfer)
        host.deliver(peerMessage: .fsBegin(transfer: transfer, path: "/p", size: 100))
        host.deliver(fileChunk: transfer, Data("abc".utf8))
        let directory = PeerFileFetch.temporaryDirectory(peerName: "studio", transfer: transfer)

        host.close()

        XCTAssertEqual(results, [.failed("this mirror is closed")])
        XCTAssertEqual(cancels, [transfer])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    /// A second fetch replaces the first rather than racing it — two
    /// transfers writing through one `pendingFetch` would drop one of them
    /// silently.
    func testASecondFetchCancelsTheFirst() throws {
        fetch("/peer/a")
        let first = try XCTUnwrap(reads.first?.transfer)

        fetch("/peer/b")

        XCTAssertEqual(cancels, [first])
        XCTAssertEqual(results, [.cancelled])
        XCTAssertEqual(reads.count, 2)
        XCTAssertNotEqual(reads[0].transfer, reads[1].transfer)
    }
}
