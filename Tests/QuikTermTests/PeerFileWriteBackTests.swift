import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// A mirrored tab that fetches one of the peer's files, watches the copy, and
/// pushes what the user saves back — end to end, through the real sender, the
/// real receiver and the real conflict rule.
///
/// The filesystem is driven by hand (`FakeFileWatcher`) rather than by a real
/// kqueue: the events that matter — a save, a bare touch, the file being
/// deleted — are then produced deterministically, and no test here waits on
/// anything but its own debounce.
final class PeerFileWriteBackTests: XCTestCase {
    private var tabManager: TabManager!
    private var client: FakePeerConnection!
    private var host: RemoteTabHost!
    private var rescueRoot: URL!
    private var reports: [PeerWriteBackReport] = []
    private let peerPath = "/peer/src/notes.md"
    private let original = Data("the peer's original notes\n".utf8)

    override func setUp() {
        super.setUp()
        rescueRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-rescue-\(UUID().uuidString)", isDirectory: true)
        reports = []
        tabManager = TabManager(viewFactory: { _ in
            PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
        })
        client = FakePeerConnection()
        // Non-nil, so the modelled socket comes up and greets: an ungreeted
        // peer refuses every gated verb, which is a different test.
        client.peerTabs = []
        client.fsFiles[peerPath] = original
        host = RemoteTabHost.openTab(
            in: tabManager, client: client, peerID: "peer-1", peerName: "studio",
            peerTabID: "@1", peerTabTitle: nil,
            makePane: { _ in
                PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
            }).host
        host.makeFileWatcher = FakeFileWatcher.factory()
        host.writeBackSettleDelay = 0.01
        host.writeBackRescueRoot = rescueRoot
        host.onWriteBackReport = { [weak self] in self?.reports.append($0) }
        // The routing `PeerConnections` does in production, minus its main hop.
        client.onMessage = { [weak host] in host?.deliver(peerMessage: $0) }
        client.onBinary = { [weak host] channel, data in
            guard channel == RemoteBinaryChannel.file,
                  let chunk = RemoteFileTransfer.decodeChunk(data) else { return }
            host?.deliver(fileChunk: chunk.transfer, chunk.bytes)
        }
        client.onStateChange = { [weak host] in host?.showConnectionState($0) }
        client.start()
    }

    override func tearDown() {
        host?.close()
        host = nil
        client = nil
        tabManager = nil
        if let rescueRoot { try? FileManager.default.removeItem(at: rescueRoot) }
        rescueRoot = nil
        super.tearDown()
    }

    // MARK: - Helpers

    /// Fetches the peer's file and answers the local copy. Every hop the fake
    /// peer makes is synchronous, so this returns with the file on disk.
    @discardableResult
    private func fetchTheFile(file: StaticString = #filePath, line: UInt = #line) throws -> URL {
        var results: [PeerFetchResult] = []
        host.fetchPeerFile(path: peerPath, progress: { _ in }, completion: { results.append($0) })
        guard case .file(let url) = results.first else {
            XCTFail("expected a local copy, got \(results)", file: file, line: line)
            throw Skip()
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        return url
    }

    private struct Skip: Error {}

    /// The user saved. Writes the bytes and rings the watcher, then waits out
    /// the debounce — deadline-bounded, like everything else here.
    private func save(_ bytes: Data, to url: URL) throws {
        try bytes.write(to: url)
        FakeFileWatcher.made.last?.fire()
        settle()
    }

    private func settle() {
        let done = expectation(description: "the save settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { done.fulfill() }
        wait(for: [done], timeout: 2)
    }

    private var writes: [(transfer: UInt32, path: String, size: Int, expect: PeerFileIdentity?)] {
        client.sent.compactMap {
            if case .fsWrite(let transfer, let path, let size, let expect) = $0 {
                return (transfer, path, size, expect)
            }
            return nil
        }
    }
    private var refusals: [PeerWriteBackReport] {
        reports.filter { if case .refused = $0 { return true } else { return false } }
    }
    private var saves: [PeerWriteBackReport] {
        reports.filter { if case .saved = $0 { return true } else { return false } }
    }

    // MARK: - The point of the whole feature

    func testSavingTheLocalCopyPushesItBackToThePeer() throws {
        let url = try fetchTheFile()
        let edited = Data("the peer's notes, now edited here\n".utf8)

        try save(edited, to: url)

        XCTAssertEqual(client.fsFiles[peerPath], edited, "the peer's file is the user's edit")
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.path, peerPath, "written to the PEER's spelling of it")
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(refusals, [])
    }

    /// The expectation the write carries is the file as it was fetched — that
    /// is the whole of the conflict rule's input.
    func testTheWriteClaimsExactlyWhatWasFetched() throws {
        let url = try fetchTheFile()

        try save(Data("edited\n".utf8), to: url)

        XCTAssertEqual(writes.first?.expect,
                       PeerFileIdentity(size: original.count,
                                        digest: RemoteFileTransfer.digest(of: original)))
    }

    /// A second save must not conflict with the *first save's own result*, and
    /// it would if the expectation were not refreshed from the peer's answer.
    func testASecondSaveSucceedsBecauseTheExpectationIsRefreshed() throws {
        let url = try fetchTheFile()
        try save(Data("first edit\n".utf8), to: url)

        try save(Data("second edit\n".utf8), to: url)

        XCTAssertEqual(client.fsFiles[peerPath], Data("second edit\n".utf8))
        XCTAssertEqual(saves.count, 2)
        XCTAssertEqual(refusals, [], "the second save must not conflict with the first")
    }

    /// A `touch`, an attribute change, or the arrival of our own write-back:
    /// nothing that matters changed, so nothing goes on the wire.
    func testAnEventThatChangedNothingIsNotPushed() throws {
        _ = try fetchTheFile()

        FakeFileWatcher.made.last?.fire()
        settle()

        XCTAssertTrue(writes.isEmpty, "a round trip per touch is not a feature")
        XCTAssertEqual(reports, [])
    }

    /// A file bigger than one window: the peer's acks are what release the
    /// rest, and without them the write stops dead at 128 KB with no error
    /// anywhere.
    func testAWriteBiggerThanOneWindowCompletes() throws {
        let url = try fetchTheFile()
        let big = Data((0..<(6 * RemoteFileTransfer.chunkBytes)).map { UInt8($0 % 251) })

        try save(big, to: url)

        XCTAssertEqual(client.fsFiles[peerPath], big)
        XCTAssertEqual(saves.count, 1)
    }

    // MARK: - The conflict

    /// Somebody edited the file at the peer's own desk while the user was
    /// editing the copy. Neither edit may be destroyed.
    func testAFileChangedOnThePeerIsNotClobberedAndBothCopiesSurvive() throws {
        let url = try fetchTheFile()
        let theirEdit = Data("edited at the peer's own desk\n".utf8)
        client.fsFiles[peerPath] = theirEdit
        let mine = Data("edited over here\n".utf8)

        try save(mine, to: url)

        XCTAssertEqual(client.fsFiles[peerPath], theirEdit, "the peer's file is NOT overwritten")
        XCTAssertEqual(try Data(contentsOf: url), mine, "and the user's edit is still here")
        guard case .refused(_, _, let reason, let localPath) = refusals.first else {
            return XCTFail("a conflict must be reported, got \(reports)")
        }
        XCTAssertTrue(reason.contains("has changed"), reason)
        XCTAssertEqual(localPath, url.path, "and the report names where the user's bytes are")
    }

    /// The peer said no for a reason of its own (read-only volume, full disk).
    /// The bytes stay, the watch stays, and the next save tries again.
    func testAPeerThatRefusesTheWriteIsReportedAndTheNextSaveRetries() throws {
        let url = try fetchTheFile()
        client.fsWriteRefusal = "read-only file system"

        try save(Data("edit one\n".utf8), to: url)

        XCTAssertEqual(refusals.count, 1)
        XCTAssertEqual(client.fsFiles[peerPath], original)

        client.fsWriteRefusal = nil
        try save(Data("edit two\n".utf8), to: url)

        XCTAssertEqual(client.fsFiles[peerPath], Data("edit two\n".utf8),
                       "the watch survived the refusal")
    }

    // MARK: - Refusals before anything goes on the wire

    func testAPeerThatNeverAdvertisedFsWriteIsRefusedWithoutSendingAnything() throws {
        let url = try fetchTheFile()
        host.peerFeatures = [RemoteFeature.fsRead]

        try save(Data("edited\n".utf8), to: url)

        XCTAssertTrue(writes.isEmpty, "nothing an older peer cannot decode goes on the wire")
        guard case .refused(_, _, let reason, _) = refusals.first else {
            return XCTFail("expected a refusal, got \(reports)")
        }
        XCTAssertTrue(reason.contains("older QuikTerm"), reason)
        XCTAssertTrue(reason.contains("edited file"), reason)
    }

    func testADownConnectionIsRefusedAtOnceAndTheEditIsKept() throws {
        let url = try fetchTheFile()
        host.showConnectionState(.retrying(after: 4))

        try save(Data("edited while the link was down\n".utf8), to: url)

        XCTAssertTrue(writes.isEmpty)
        guard case .refused(_, _, let reason, let localPath) = refusals.first else {
            return XCTFail("expected a refusal, got \(reports)")
        }
        XCTAssertTrue(reason.contains("reconnecting to studio"), reason)
        XCTAssertEqual(localPath, url.path)
        XCTAssertEqual(try Data(contentsOf: url), Data("edited while the link was down\n".utf8))
    }

    /// And when the link comes back the edit goes, without the user having to
    /// save again — they already did, and asking them to notice a missed
    /// notification is not a recovery story.
    func testTheConnectionReturningPushesTheEditThatCouldNotGo() throws {
        let url = try fetchTheFile()
        host.showConnectionState(.retrying(after: 4))
        try save(Data("saved while offline\n".utf8), to: url)
        XCTAssertTrue(writes.isEmpty)

        host.showConnectionState(.live)
        settle()

        XCTAssertEqual(client.fsFiles[peerPath], Data("saved while offline\n".utf8))
        XCTAssertEqual(saves.count, 1)
    }

    // MARK: - Lifecycle

    /// The user deleted the copy. There are no bytes to push and none to lose,
    /// so the watch ends and its directory goes with it.
    func testDeletingTheLocalCopyEndsTheWatchAndSweepsUp() throws {
        let url = try fetchTheFile()
        let directory = url.deletingLastPathComponent()
        try FileManager.default.removeItem(at: url)

        FakeFileWatcher.made.last?.fire()
        settle()

        XCTAssertEqual(host.watchedFileCount, 0)
        XCTAssertTrue(FakeFileWatcher.made.allSatisfy(\.stopped), "no leaked watch")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(writes.isEmpty)
        XCTAssertEqual(reports, [], "the user did it on purpose; there is nothing to say")
    }

    /// **The tab closing with an edit that never landed.** This tab was the
    /// only thing that could ever have delivered it, and the temp directory it
    /// lives in is swept by the system — so the bytes are copied somewhere the
    /// user owns and the message names it.
    func testClosingTheMirrorRescuesAnUnpushedEditAndStopsEveryWatcher() throws {
        let url = try fetchTheFile()
        client.fsWriteRefusal = "read-only file system"
        let mine = Data("work that never reached the peer\n".utf8)
        try save(mine, to: url)
        reports = []

        host.close()

        XCTAssertTrue(FakeFileWatcher.made.allSatisfy(\.stopped), "no leaked dispatch source")
        XCTAssertEqual(host.watchedFileCount, 0)
        guard case .refused(_, _, let reason, let localPath) = refusals.first else {
            return XCTFail("closing with an unpushed edit must be reported, got \(reports)")
        }
        XCTAssertTrue(reason.contains("closed before this edit reached studio"), reason)
        XCTAssertTrue(localPath.hasPrefix(rescueRoot.path),
                      "the bytes are somewhere the user owns: \(localPath)")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: localPath)), mine)
        XCTAssertEqual(try Data(contentsOf: url), mine,
                       "and the copy the editor still has open is left where it is")
    }

    /// The ordinary case: the user looked at the file and closed the tab.
    /// Nothing to rescue, and nothing to leave lying around either.
    func testClosingTheMirrorSweepsUpACopyTheUserNeverEdited() throws {
        let url = try fetchTheFile()
        let directory = url.deletingLastPathComponent()

        host.close()

        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(reports, [], "nothing was lost, so nothing is said")
        XCTAssertTrue(FakeFileWatcher.made.allSatisfy(\.stopped))
    }

    /// A copy whose edit DID land is not work — it is a duplicate of what the
    /// peer already has.
    func testClosingTheMirrorSweepsUpACopyWhoseEditLanded() throws {
        let url = try fetchTheFile()
        try save(Data("edited and delivered\n".utf8), to: url)
        let directory = url.deletingLastPathComponent()
        reports = []

        host.close()

        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(reports, [])
    }

    /// The same file fetched twice really is two copies in two editor windows.
    /// Both are watched — dropping the older watch would mean a save in the
    /// window the user still has open going nowhere — and the conflict rule is
    /// what keeps the second save from destroying the first one's result.
    func testTheSameFileFetchedTwiceIsWatchedTwiceAndTheSecondSaveConflicts() throws {
        let first = try fetchTheFile()
        let second = try fetchTheFile()
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(host.watchedFileCount, 2)

        try second.write(Data("from the second window\n".utf8))
        FakeFileWatcher.made.last?.fire()
        settle()
        XCTAssertEqual(client.fsFiles[peerPath], Data("from the second window\n".utf8))

        try first.write(Data("from the first window\n".utf8))
        FakeFileWatcher.made.first?.fire()
        settle()

        XCTAssertEqual(client.fsFiles[peerPath], Data("from the second window\n".utf8),
                       "the older window's stale expectation does not clobber the newer edit")
        XCTAssertEqual(refusals.count, 1)
        XCTAssertEqual(try Data(contentsOf: first), Data("from the first window\n".utf8),
                       "and the first window's work is still on disk")
    }

    /// **The app quitting with an edit that never landed.** Quitting ends the
    /// only thing that could deliver it, so the user is warned before it
    /// happens — the warning outranks `confirm_quit`, which is about "do not
    /// ask me every time" and not about losing work.
    func testTheQuitWarningNamesUnpushedEditsWhateverConfirmQuitSays() throws {
        let url = try fetchTheFile()
        client.fsWriteRefusal = "read-only file system"
        try save(Data("work that never reached the peer\n".utf8), to: url)

        XCTAssertEqual(host.unpushedEditCount, 1)
        for confirmQuit in [true, false] {
            let warning = AppDelegate.quitWarning(unpushedPeerEdits: 1, confirmQuit: confirmQuit)
            XCTAssertTrue(warning?.contains("1 edit has not reached") == true, "\(warning ?? "")")
            XCTAssertTrue(warning?.contains("unsaved-peer-edits") == true, "\(warning ?? "")")
        }
        XCTAssertNil(AppDelegate.quitWarning(unpushedPeerEdits: 0, confirmQuit: false),
                     "and nothing to lose is not worth a prompt")
        XCTAssertEqual(AppDelegate.quitWarning(unpushedPeerEdits: 0, confirmQuit: true),
                       "All terminal sessions will be closed.",
                       "the existing confirmation is untouched")
        XCTAssertTrue(AppDelegate.quitWarning(unpushedPeerEdits: 2, confirmQuit: true)?
            .contains("2 edits have") == true)
    }

    /// And a delivered edit is not a reason to stop the user quitting.
    func testADeliveredEditIsNotCountedAsUnpushed() throws {
        let url = try fetchTheFile()
        try save(Data("edited and delivered\n".utf8), to: url)

        XCTAssertEqual(host.unpushedEditCount, 0)
    }

    // MARK: - What the user reads

    func testTheSentenceAlwaysNamesWhereTheBytesAre() {
        XCTAssertEqual(
            RemoteTabHost.writeBackSentence(.saved(name: "notes.md", peer: "studio")),
            "Saved notes.md to studio.")
        let refused = RemoteTabHost.writeBackSentence(
            .refused(name: "notes.md", peer: "studio", reason: "it changed",
                     localPath: "/tmp/x/notes.md"))
        XCTAssertTrue(refused.contains("NOT saved to studio"), refused)
        XCTAssertTrue(refused.contains("it changed"), refused)
        XCTAssertTrue(refused.contains("/tmp/x/notes.md"),
                      "a failure the user cannot act on is a failure that lost their work")
    }
}

private extension URL {
    func write(_ bytes: Data) throws { try bytes.write(to: self) }
}

// MARK: - The write-back on its own

/// `PeerFileWriteBack` driven directly, for the states an end-to-end fake peer
/// answers too quickly to produce: a peer that never replies, a socket that
/// dies mid-write, and a second save landing on top of a running one.
final class PeerFileWriteBackUnitTests: XCTestCase {
    private var directory: URL!
    private var localURL: URL!
    private var sent: [RemoteClientMessage] = []
    private var chunks: [Data] = []
    private var reports: [PeerWriteBackReport] = []
    private var watcher: FakeFileWatcher!
    private var watch: PeerFileWriteBack!
    private let seeded = Data("as fetched\n".utf8)

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-wb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        localURL = directory.appendingPathComponent("notes.md")
        try seeded.write(to: localURL)
        sent = []
        chunks = []
        reports = []
        let made = FakeFileWatcher.factory()
        watch = PeerFileWriteBack(
            localURL: localURL, peerPath: "/peer/notes.md", directory: directory,
            peerName: "studio",
            peerIdentity: PeerFileIdentity(size: seeded.count,
                                           digest: RemoteFileTransfer.digest(of: seeded)),
            send: { [weak self] in self?.sent.append($0) },
            sendChunk: { [weak self] in self?.chunks.append($0) },
            refusal: { nil },
            report: { [weak self] in self?.reports.append($0) },
            onEnded: { _ in },
            makeWatcher: made)
        watch.settleDelay = 0.01
        watch.start()
        watcher = FakeFileWatcher.made.last
    }

    override func tearDown() {
        watch?.stop()
        watch = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    private func settle() {
        let done = expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { done.fulfill() }
        wait(for: [done], timeout: 2)
    }

    private func save(_ bytes: Data) throws {
        try bytes.write(to: localURL)
        watcher.fire()
        settle()
    }

    private var writeTransfer: UInt32? {
        for message in sent {
            if case .fsWrite(let transfer, _, _, _) = message { return transfer }
        }
        return nil
    }
    private var cancels: [UInt32] {
        sent.compactMap { if case .fsCancel(let id) = $0 { return id } else { return nil } }
    }

    /// **A save racing a write already on the wire.** Two `fs-write`s for one
    /// path is exactly the shape that ends with the older one winning, so the
    /// second is remembered and run afterwards instead.
    func testASaveDuringAWriteIsCoalescedAndPushedWhenTheFirstLands() throws {
        try save(Data("first\n".utf8))
        let first = try XCTUnwrap(writeTransfer)

        // The peer has not answered yet, and the user saves again.
        try save(Data("second\n".utf8))
        XCTAssertEqual(sent.filter { if case .fsWrite = $0 { return true } else { return false } }
            .count, 1, "no second write while one is in flight")

        // The first one lands.
        let landed = PeerFileIdentity(size: 6, digest: RemoteFileTransfer.digest(of: Data("first\n".utf8)))
        watch.completed(transfer: first, identity: landed)
        settle()

        let writes = sent.compactMap { message -> UInt32? in
            if case .fsWrite(let id, _, let size, let expect) = message {
                XCTAssertEqual(expect?.digest,
                               id == first ? RemoteFileTransfer.digest(of: seeded) : landed.digest,
                               "each write claims what it believes is there")
                XCTAssertGreaterThan(size, 0)
                return id
            }
            return nil
        }
        XCTAssertEqual(writes.count, 2, "the second save runs once the first is done")
    }

    /// A failed write does NOT chase itself: retrying immediately against a
    /// peer that has just said no is a loop, not a recovery.
    func testAFailedWriteDoesNotImmediatelyRetry() throws {
        try save(Data("first\n".utf8))
        let first = try XCTUnwrap(writeTransfer)
        try save(Data("second\n".utf8))

        watch.failed(transfer: first, message: "read-only file system")
        settle()

        XCTAssertEqual(sent.filter { if case .fsWrite = $0 { return true } else { return false } }
            .count, 1)
        XCTAssertEqual(reports.count, 1)
    }

    /// The socket dying under a write is reported at once, not at the end of
    /// the stall deadline — and it names where the bytes are.
    func testTheConnectionDroppingMidWriteIsReportedAtOnce() throws {
        try save(Data("edited\n".utf8))
        XCTAssertNotNil(writeTransfer)

        watch.connectionUnreachable("reconnecting to studio… (retrying in 8s)")

        guard case .refused(_, _, let reason, let localPath) = reports.first else {
            return XCTFail("expected a refusal, got \(reports)")
        }
        XCTAssertTrue(reason.contains("reconnecting to studio"), reason)
        XCTAssertEqual(localPath, localURL.path)
        XCTAssertEqual(try Data(contentsOf: localURL), Data("edited\n".utf8))
    }

    /// A peer that takes the write and simply stops. Deadline-bounded on both
    /// sides: production waits 20s, this drives it in milliseconds, and the
    /// test itself cannot hang.
    func testAPeerThatNeverAnswersIsGivenUpOnAndTheEditIsKept() throws {
        watch.stallTimeout = 0.05
        try save(Data("edited\n".utf8))
        let transfer = try XCTUnwrap(writeTransfer)

        let told = expectation(description: "the user is told")
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if !reports.isEmpty { told.fulfill(); break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        wait(for: [told], timeout: 1)

        guard case .refused(_, _, let reason, let localPath) = reports.first else {
            return XCTFail("expected a refusal, got \(reports)")
        }
        XCTAssertTrue(reason.contains("stopped answering"), reason)
        XCTAssertEqual(localPath, localURL.path)
        XCTAssertEqual(cancels, [transfer], "and the peer is told to unlink its staging file")
    }

    /// Stopping is what `close()` calls, and it must take the in-flight write —
    /// and its staging file at the other end — with it.
    func testStoppingCancelsAnInFlightWriteAndTheWatcher() throws {
        try save(Data("edited\n".utf8))
        let transfer = try XCTUnwrap(writeTransfer)

        watch.stop()

        XCTAssertEqual(cancels, [transfer])
        XCTAssertTrue(watcher.stopped)
        // And nothing fires afterwards.
        watcher.fire()
        settle()
        XCTAssertEqual(cancels, [transfer])
    }

    /// The question `close()` asks, and the one that decides whether the bytes
    /// are rescued or swept up.
    func testUnpushedEditIsExactlyDifferentFromWhatThePeerHas() throws {
        XCTAssertFalse(watch.hasUnpushedEdit)
        try Data("edited\n".utf8).write(to: localURL)
        XCTAssertTrue(watch.hasUnpushedEdit)
        try FileManager.default.removeItem(at: localURL)
        XCTAssertFalse(watch.hasUnpushedEdit, "no file, no bytes to lose")
    }

    /// A directory that cannot be watched is reported, not swallowed: the user
    /// is about to edit a file believing it goes back.
    func testAWatchThatCouldNotBeMadeIsReported() {
        let failing = PeerFileWriteBack(
            localURL: localURL, peerPath: "/peer/notes.md", directory: directory,
            peerName: "studio",
            peerIdentity: PeerFileIdentity(size: 0, digest: ""),
            send: { _ in }, sendChunk: { _ in }, refusal: { nil },
            report: { [weak self] in self?.reports.append($0) },
            onEnded: { _ in },
            makeWatcher: { _, _ in nil })

        failing.start()

        guard case .refused(_, _, let reason, _) = reports.first else {
            return XCTFail("a watch that was never made must say so, got \(reports)")
        }
        XCTAssertTrue(reason.contains("will not be sent back automatically"), reason)
    }

    /// The real watcher, once, so the production path is not a thing only the
    /// fakes have ever exercised.
    func testTheRealDirectoryWatcherSeesASave() throws {
        let fired = expectation(description: "the filesystem reported a change")
        fired.assertForOverFulfill = false
        let real = try XCTUnwrap(DirectoryChangeWatcher(directory: directory) { fired.fulfill() })
        defer { real.stop() }

        try Data("touched\n".utf8).write(to: directory.appendingPathComponent("other"))

        wait(for: [fired], timeout: 5)
        XCTAssertNil(DirectoryChangeWatcher(directory: directory
            .appendingPathComponent("not-here"), onChange: {}),
                     "a directory that cannot be opened answers nil rather than pretending")
    }
}

/// Housekeeping for the rescued-edit directory.
///
/// **What every test here is really about**: this sweep must never be a way to
/// lose work. Nothing recent goes, and a peer's newest rescue never goes at all.
final class PeerEditRescuePruneTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-prune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @discardableResult
    private func rescued(_ peer: String, _ name: String, daysOld: Double) throws -> URL {
        let directory = root.appendingPathComponent(peer, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data("an edit that never landed\n".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-daysOld * 24 * 60 * 60)],
            ofItemAtPath: url.path)
        return url
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// The point: a directory nothing ever prunes is a directory nobody ever
    /// looks in.
    func testAnOldRescueIsSweptUp() throws {
        let old = try rescued("studio", "old-notes.md", daysOld: 90)
        let recent = try rescued("studio", "todays-notes.md", daysOld: 0)

        let swept = PeerEditRescue.prune(at: root, now: now)

        // By name: the temp directory reaches this code through /private and
        // comes back through /var, and the two spell one file.
        XCTAssertEqual(swept.map(\.lastPathComponent), [old.lastPathComponent])
        XCTAssertFalse(exists(old))
        XCTAssertTrue(exists(recent))
    }

    /// **Rule 1.** Nothing inside the window is touched, however much of it
    /// there is. A count cap would be a guess about how much work somebody has
    /// in flight, and being wrong about it deletes the thing they came for.
    func testNothingYoungerThanTheWindowIsEverTouched() throws {
        var kept: [URL] = []
        for i in 0..<40 { kept.append(try rescued("studio", "note-\(i).md", daysOld: 29)) }

        XCTAssertEqual(PeerEditRescue.prune(at: root, now: now), [])

        XCTAssertTrue(kept.allSatisfy(exists))
    }

    /// **Rule 2.** Two months away from the machine must not come back to an
    /// empty directory: the newest rescue for a peer survives at any age.
    func testThePeersNewestRescueSurvivesHoweverOldItIs() throws {
        let older = try rescued("studio", "older.md", daysOld: 400)
        let newest = try rescued("studio", "newest.md", daysOld: 200)

        let swept = PeerEditRescue.prune(at: root, now: now)

        XCTAssertEqual(swept.map(\.lastPathComponent), [older.lastPathComponent])
        XCTAssertTrue(exists(newest), "the one they are most likely to come looking for")
    }

    /// Per peer, not globally: one machine's newest must not be sacrificed to
    /// another's.
    func testEveryPeerKeepsItsOwnNewest() throws {
        let studio = try rescued("studio", "s.md", daysOld: 300)
        let laptop = try rescued("laptop", "l.md", daysOld: 500)

        XCTAssertEqual(PeerEditRescue.prune(at: root, now: now), [])

        XCTAssertTrue(exists(studio))
        XCTAssertTrue(exists(laptop))
    }

    /// A rescue directory that is not there at all is not an error — the
    /// overwhelmingly common case, on a Mac that has never mirrored anything.
    func testAnAbsentDirectoryIsNotAnError() {
        XCTAssertEqual(
            PeerEditRescue.prune(at: root.appendingPathComponent("nope"), now: now), [])
    }
}

/// The temp trees a transfer leaves behind — where a *dropped* file lands on
/// this Mac, and where a *fetched* file lands for editing.
///
/// **What was actually wrong.** The drop tree had no sweep at all, by a written
/// decision ("nothing prunes these"), so a successful paste left a directory
/// behind for good; the fetch tree is swept when a mirrored tab closes, so only
/// a crash leaves one. Between them a machine that is never restarted grows one
/// directory per transfer, forever.
///
/// The trees are **different depths** — `dropped/<transfer>/` and
/// `peer-files/<peer>/<transfer>/` — which is the shape this feature has got
/// wrong eight times: one handled, the sibling missed. Both are asserted here.
final class PeerTransferTempPruneTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-tmp-prune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A transfer directory holding one file, aged by that file.
    @discardableResult
    private func transfer(_ components: [String], daysOld: Double) throws -> URL {
        var directory = root!
        for component in components {
            directory = directory.appendingPathComponent(component, isDirectory: true)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("report.pdf")
        try Data("pasted\n".utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-daysOld * 24 * 60 * 60)],
            ofItemAtPath: file.path)
        return directory
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// The drop tree: one level deep.
    func testAnOldDroppedTransferIsSweptAndARecentOneIsNot() throws {
        let old = try transfer(["dropped", "111"], daysOld: 90)
        let recent = try transfer(["dropped", "222"], daysOld: 1)

        let swept = PeerTransferTemp.prune(
            at: [root.appendingPathComponent("dropped")], now: now)

        XCTAssertEqual(swept.map(\.lastPathComponent), ["111"])
        XCTAssertFalse(exists(old))
        XCTAssertTrue(exists(recent))
    }

    /// The fetch tree: **two** levels deep, under the peer's name. A rule that
    /// hard-coded the drop tree's depth would silently do nothing here, which
    /// is exactly the miss this suite exists to catch.
    func testAnOldFetchedTransferIsSweptThroughItsPeerDirectory() throws {
        let old = try transfer(["peer-files", "studio", "111"], daysOld: 90)
        let recent = try transfer(["peer-files", "studio", "222"], daysOld: 1)

        let swept = PeerTransferTemp.prune(
            at: [root.appendingPathComponent("peer-files")], now: now)

        XCTAssertEqual(swept.map(\.lastPathComponent), ["111"])
        XCTAssertFalse(exists(old))
        XCTAssertTrue(exists(recent))
        XCTAssertTrue(exists(recent.deletingLastPathComponent()),
                      "the peer's directory still has a transfer in it")
    }

    /// A peer directory this sweep emptied goes too — otherwise the fetch tree
    /// trades one leak (transfer directories) for a smaller one (peer
    /// directories) and calls it fixed.
    func testAPeerDirectoryEmptiedByTheSweepIsRemovedWithIt() throws {
        let old = try transfer(["peer-files", "studio", "111"], daysOld: 90)

        PeerTransferTemp.prune(at: [root.appendingPathComponent("peer-files")], now: now)

        XCTAssertFalse(exists(old))
        XCTAssertFalse(exists(old.deletingLastPathComponent()))
        XCTAssertTrue(exists(root.appendingPathComponent("peer-files")),
                      "the root itself is not this sweep's to remove")
    }

    /// Nothing inside the window is touched, however much of it there is —
    /// `PeerEditRescue.prune`'s rule, and for its reason.
    func testNothingYoungerThanTheWindowIsEverTouched() throws {
        var kept: [URL] = []
        for i in 0..<20 { kept.append(try transfer(["dropped", "\(i)"], daysOld: 6)) }

        XCTAssertEqual(
            PeerTransferTemp.prune(at: [root.appendingPathComponent("dropped")], now: now), [])

        XCTAssertTrue(kept.allSatisfy(exists))
    }

    /// A loose file directly under a root is not this rule's to judge. Anything
    /// a future version puts there must survive a sweep that predates it.
    func testALooseFileUnderARootIsLeftAlone() throws {
        let dropped = root.appendingPathComponent("dropped", isDirectory: true)
        try FileManager.default.createDirectory(at: dropped, withIntermediateDirectories: true)
        let stray = dropped.appendingPathComponent("README")
        try Data("not ours\n".utf8).write(to: stray)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-900 * 24 * 60 * 60)],
            ofItemAtPath: stray.path)

        XCTAssertEqual(PeerTransferTemp.prune(at: [dropped], now: now), [])

        XCTAssertTrue(exists(stray))
    }

    /// The overwhelmingly common case, on a Mac that has never mirrored
    /// anything: neither tree exists.
    func testAbsentTreesAreNotAnError() {
        XCTAssertEqual(
            PeerTransferTemp.prune(at: [root.appendingPathComponent("nope")], now: now), [])
    }

    /// And the real roots are the ones the transfer code actually writes to —
    /// a pruner pointed at a directory nothing uses would pass every test above
    /// and sweep nothing in production.
    func testTheRootsAreTheOnesTheTransfersActuallyUse() {
        let roots = PeerTransferTemp.defaultRoots().map(\.path)
        XCTAssertTrue(roots.contains(PeerDiskFile.dropDirectory(transfer: 7)
            .deletingLastPathComponent().path))
        XCTAssertTrue(roots.contains(
            PeerFileFetch.temporaryDirectory(peerName: "studio", transfer: 7)
                .deletingLastPathComponent().deletingLastPathComponent().path))
    }
}
