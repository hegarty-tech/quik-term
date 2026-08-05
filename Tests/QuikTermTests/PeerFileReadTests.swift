import XCTest
import QuikTermControl
@testable import QuikTermCore

/// A file the sender reads in pieces, which can also run out early or fail
/// half-way.
///
/// **It behaves like the real one on purpose.** Three times on this feature a
/// harness that could only succeed hid a real bug, so this answers in chunks
/// (never the whole file at once), can be shorter than it said it was, can
/// throw mid-transfer, and records that it was closed — because a fetch that
/// leaks a file handle per cancelled transfer is exactly the kind of thing a
/// forgiving fake never catches.
private final class ScriptedFile: PeerFileReading {
    let byteCount: Int
    private var remaining: Data
    /// Throw once this many bytes have been handed out.
    var throwAfter: Int?
    /// Stop early: pretend the file was truncated under us.
    var truncateAfter: Int?
    private(set) var closed = false
    private var handedOut = 0

    init(bytes: Data, announcing: Int? = nil) {
        self.byteCount = announcing ?? bytes.count
        self.remaining = bytes
    }

    struct Broke: Error {}

    func read(_ max: Int) throws -> Data {
        if let throwAfter, handedOut >= throwAfter { throw Broke() }
        if let truncateAfter, handedOut >= truncateAfter { return Data() }
        let take = min(max, remaining.count)
        guard take > 0 else { return Data() }
        let out = Data(remaining.prefix(take))
        remaining = Data(remaining.dropFirst(take))
        handedOut += take
        return out
    }

    func close() { closed = true }
}

/// An `AppFacade` that answers nothing but a pane, for the broker tests whose
/// subject is the filesystem verbs. Shared with `PeerFileWriteTests`, which
/// needs the same nothing.
final class FileTransferFakeFacade: AppFacade {
    let session: PtySession?
    init(session: PtySession? = nil) { self.session = session }

    func appVersion() -> String { "test" }
    func listTabs() -> [TabInfo] { [] }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) { ("@1", "%1") }
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .badRequest, message: "unused"))
    }
    func setSplitRatio(pane: String, ratio: Double) -> ControlFailure? { nil }
    func focus(target: String) -> ControlFailure? { nil }
    func close(target: String) -> ControlFailure? { nil }
    func namePane(_ pane: String?, name: String) -> ControlFailure? { nil }
    func titleTab(_ tab: String, title: String) -> ControlFailure? { nil }
    func colorPane(_ pane: String?, color: String?) -> ControlFailure? { nil }
    func colorTab(_ tab: String, color: String?) -> ControlFailure? { nil }
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> { .success(false) }
    func run(pane: String?, command: String) -> ControlFailure? { nil }
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> { .success("") }
    func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
        guard let session else { return .failure(.init(code: .notFound, message: "no pane")) }
        return .success(session)
    }
    func paletteEntries() -> PalettePayload { PalettePayload(commands: [], savedTabs: [], actions: []) }
    func runPaletteCommand(id: String, pane: String?) -> ControlFailure? { nil }
    func openSavedTab(id: String) -> ControlFailure? { nil }
    func saveCurrentTab(name: String) -> ControlFailure? { nil }
    func runPaletteAction(id: String) -> ControlFailure? { nil }
    func openBrowser(url: String) -> ControlFailure? { .init(code: .badRequest, message: "unused") }
    func browserURL(target: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }
    func listDirectory(path: String?) -> Result<FsListing, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }
    func changeDirectory(pane: String?, path: String) -> ControlFailure? { nil }
    func openPath(_ path: String) -> ControlFailure? { nil }
    var panelVisibleValue = false
    func panelVisible() -> Bool { panelVisibleValue }
    func setPanelVisible(_ visible: Bool) { panelVisibleValue = visible }
}

/// `fs-read` on the peer: what goes on the wire, in what order, and — the
/// point of the whole design — how little of it goes at once.
final class PeerFileReadBrokerTests: XCTestCase {
    private var tokenURL: URL!
    private var auth: RemoteAuth!
    private var session: PtySession!
    private var broker: RemoteBroker!
    private var conn: RemoteBroker.Connection!
    private var closeRequests = 0

    /// Everything the connection sent, in order, so an *interleaving* can be
    /// asserted rather than merely a set of sends.
    ///
    /// Lock-guarded because it is written from two threads for real: the
    /// transfer sends from the main hop, and a pane's output arrives on the
    /// `PtySession`'s own queue — which is precisely the collision this
    /// suite's interleaving test is about.
    private enum Sent: Equatable {
        case text(String)
        case binary(UInt8, Data)
    }
    private let sentLock = NSLock()
    private var sentStorage: [Sent] = []
    private var sent: [Sent] {
        get { sentLock.lock(); defer { sentLock.unlock() }; return sentStorage }
        set { sentLock.lock(); sentStorage = newValue; sentLock.unlock() }
    }
    private func record(_ frame: Sent) {
        sentLock.lock(); sentStorage.append(frame); sentLock.unlock()
    }

    /// Polls `condition` up to a deadline. No test here may hang.
    private func waitUntil(_ what: String, _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if condition() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
    }

    /// What `openFile` will answer next, and what it was asked.
    private var opened: [String] = []
    private var openResult: Result<PeerFileReading, ControlFailure> =
        .failure(.init(code: .notFound, message: "nothing scripted"))

    private func setUpBroker() throws {
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)
        session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        broker = RemoteBroker(
            facade: FileTransferFakeFacade(session: session), auth: auth, main: { $0() },
            openFile: { [weak self] path in
                self?.opened.append(path)
                return self?.openResult ?? .failure(.init(code: .notFound, message: "gone"))
            })
        sent = []
        closeRequests = 0
        conn = broker.open(
            host: "test",
            sendText: { [weak self] in self?.record(.text($0)) },
            sendBinary: { [weak self] channel, data in
                self?.record(.binary(channel, data))
            },
            close: { [weak self] in self?.closeRequests += 1 })
        conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        sent = []
    }

    override func setUpWithError() throws { try setUpBroker() }

    override func tearDown() {
        session.terminate()
        try? FileManager.default.removeItem(at: tokenURL)
    }

    // MARK: - Helpers

    private var texts: [String] { sent.compactMap { if case .text(let t) = $0 { return t } else { return nil } } }
    private var chunks: [Data] {
        sent.compactMap {
            guard case .binary(let channel, let data) = $0,
                  channel == RemoteBinaryChannel.file,
                  let decoded = RemoteFileTransfer.decodeChunk(data) else { return nil }
            return decoded.bytes
        }
    }
    private var fileBytes: Data { chunks.reduce(into: Data()) { $0.append($1) } }

    private func read(_ transfer: UInt32, _ path: String) {
        conn.handleText(RemoteClientMessage.fsRead(transfer: transfer, path: path).encoded())
    }
    private func ack(_ transfer: UInt32, _ bytes: Int) {
        conn.handleText(RemoteClientMessage.fsAck(transfer: transfer, bytes: bytes).encoded())
    }

    private static func payload(_ count: Int) -> Data {
        Data((0..<count).map { UInt8($0 % 251) })
    }

    /// What `fs-end` looks like for a file of exactly these bytes — the
    /// completion now carries the identity of what was sent, because that is
    /// what a later `fs-write` has to claim to be replacing.
    private static func end(_ transfer: UInt32, _ bytes: Data) -> String {
        RemoteServerMessage.fsEnd(
            transfer: transfer,
            identity: PeerFileIdentity(size: bytes.count,
                                       digest: RemoteFileTransfer.digest(of: bytes)),
            path: nil).encoded()
    }

    /// Whether a transfer was ever completed, whatever identity it carried.
    private func ended(_ transfer: UInt32) -> Bool {
        texts.contains {
            guard case .fsEnd(let id, _, _) = RemoteServerMessage.decode($0) else { return false }
            return id == transfer
        }
    }

    // MARK: - The happy path

    func testAFileArrivesAsBeginChunksThenEnd() {
        let bytes = Self.payload(RemoteFileTransfer.chunkBytes + 100)
        openResult = .success(ScriptedFile(bytes: bytes))

        read(7, "/peer/notes.md")
        // The window holds the whole of this file, so nothing is waiting.

        XCTAssertEqual(opened, ["/peer/notes.md"])
        XCTAssertEqual(texts.first,
                       RemoteServerMessage.fsBegin(transfer: 7, path: "/peer/notes.md",
                                                   size: bytes.count).encoded())
        XCTAssertEqual(fileBytes, bytes, "every byte, in order")
        XCTAssertEqual(texts.last, Self.end(7, bytes),
                       "and the end carries the digest of what was sent")
        XCTAssertEqual(closeRequests, 0)
    }

    /// No chunk may be big enough to be the frame that trips the decoder's
    /// own limit.
    func testChunksStayWellUnderTheFrameLimit() {
        openResult = .success(ScriptedFile(bytes: Self.payload(3 * RemoteFileTransfer.chunkBytes)))
        read(1, "/peer/big")

        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.count, RemoteFileTransfer.chunkBytes)
        }
        XCTAssertLessThan(RemoteFileTransfer.chunkBytes,
                          WebSocketFrameDecoder.maxFrameSize / 100)
    }

    /// A zero-byte file is a real file, and it completes without a chunk.
    func testAnEmptyFileCompletesWithNoChunks() {
        openResult = .success(ScriptedFile(bytes: Data()))
        read(3, "/peer/empty")

        XCTAssertTrue(chunks.isEmpty)
        XCTAssertEqual(texts, [
            RemoteServerMessage.fsBegin(transfer: 3, path: "/peer/empty", size: 0).encoded(),
            Self.end(3, Data()),
        ])
    }

    // MARK: - Not starving the terminal

    /// **The requirement, asserted.** A file far larger than the window does
    /// not go on the wire at once: at most `windowBytes` is sent before the
    /// receiver acknowledges anything.
    func testALargeFileStopsAtTheWindowUntilItIsAcknowledged() {
        let total = 40 * RemoteFileTransfer.chunkBytes
        openResult = .success(ScriptedFile(bytes: Self.payload(total)))

        read(9, "/peer/huge")

        XCTAssertEqual(fileBytes.count, RemoteFileTransfer.windowBytes,
                       "the first burst is exactly one window")
        XCTAssertFalse(ended(9))

        ack(9, RemoteFileTransfer.chunkBytes)
        XCTAssertEqual(fileBytes.count,
                       RemoteFileTransfer.windowBytes + RemoteFileTransfer.chunkBytes,
                       "one chunk acknowledged releases exactly one more")
    }

    /// And the consequence that matters, through the **real** pty: output
    /// produced by a pane while a large transfer is running goes out between
    /// chunks, not behind the file.
    ///
    /// The pane is a genuine `PtySession` running `/bin/cat`, so the bytes
    /// come back on that session's own queue exactly as they do in
    /// production — the transfer is not being politely taken turns with, it
    /// is competing.
    func testTerminalOutputInterleavesWithAFileRatherThanQueueingBehindIt() {
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#)
        openResult = .success(ScriptedFile(bytes: Self.payload(40 * RemoteFileTransfer.chunkBytes)))

        read(2, "/peer/huge")
        let parked = chunks.count
        XCTAssertEqual(fileBytes.count, RemoteFileTransfer.windowBytes)

        // A pane's output while the transfer is parked on its window.
        conn.handleBinary(streamId: 0, Data("terminal-marker\n".utf8))
        waitUntil("the pane's own output to reach the socket") {
            self.terminalIndex != nil
        }
        let terminalAt = terminalIndex
        XCTAssertEqual(chunks.count, parked,
                       "no more of the file went out while it waited")

        ack(2, RemoteFileTransfer.windowBytes)

        XCTAssertGreaterThan(chunks.count, parked, "and the transfer resumed afterwards")
        let lastChunkAt = sent.lastIndex {
            if case .binary(let channel, _) = $0 {
                return channel == RemoteBinaryChannel.file
            }
            return false
        }
        XCTAssertLessThan(terminalAt ?? .max, lastChunkAt ?? 0,
                          "terminal bytes are not queued behind the rest of the file")
    }

    /// Where the pane's own output first appears in the send log, or nil.
    private var terminalIndex: Int? {
        sent.firstIndex {
            guard case .binary(let channel, let data) = $0, channel == 0 else { return false }
            return String(decoding: data, as: UTF8.self).contains("terminal-marker")
        }
    }

    /// The ack is what releases the window, so an ack for a transfer that has
    /// gone must not be mistaken for one that is running.
    func testAnAckForAnUnknownTransferIsDroppedRatherThanFatal() {
        ack(4242, 100)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(closeRequests, 0)
    }

    // MARK: - Refusals and failures

    func testAnUnreadablePathAnswersFsErrorAndLeavesTheSocketUsable() {
        openResult = .failure(.init(code: .notFound, message: "no such file: /peer/nope"))

        read(5, "/peer/nope")

        XCTAssertEqual(texts, [RemoteServerMessage
            .fsError(transfer: 5, message: "no such file: /peer/nope").encoded()])
        XCTAssertEqual(closeRequests, 0, "a bad path is recoverable, never a protocol close")

        // And the very next request still works.
        sent = []
        conn.handleText(#"{"type":"list"}"#)
        XCTAssertTrue(texts.last?.contains(#""type":"sessions""#) == true)
        XCTAssertEqual(closeRequests, 0)
    }

    /// The size cap, at the one place it is decided.
    func testTheRealOpenerRefusesAFileOverTheCapWithAReason() throws {
        let big = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-big-\(UUID().uuidString)")
        // Sparse: the cap is read from the file's size, so this costs no disk.
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(RemoteFileTransfer.maxFileBytes + 1))
        try handle.close()
        defer { try? FileManager.default.removeItem(at: big) }

        switch PeerDiskFile.open(path: big.path) {
        case .success:
            XCTFail("a file over the cap must be refused, not streamed forever")
        case .failure(let failure):
            XCTAssertTrue(failure.message.contains("the limit is"), failure.message)
            XCTAssertTrue(failure.message.contains("32.0 MB"), failure.message)
        }
    }

    func testTheRealOpenerRefusesADirectoryAndAMissingPath() {
        switch PeerDiskFile.open(path: FileManager.default.temporaryDirectory.path) {
        case .success: XCTFail("a directory has no bytes to send")
        case .failure(let failure): XCTAssertTrue(failure.message.contains("is a directory"))
        }
        switch PeerDiskFile.open(path: "/definitely/not/here-\(UUID().uuidString)") {
        case .success: XCTFail("a missing file must be refused")
        case .failure(let failure): XCTAssertTrue(failure.message.contains("no such file"))
        }
    }

    func testTheRealOpenerReadsAFileTheUserCanRead() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-read-\(UUID().uuidString).md")
        try Data("hello peer".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let reader = try PeerDiskFile.open(path: url.path).get()
        XCTAssertEqual(reader.byteCount, 10)
        XCTAssertEqual(try reader.read(4), Data("hell".utf8))
        reader.close()
    }

    /// A file that shrinks under the transfer must fail rather than complete
    /// short — the receiver would otherwise be handed a truncated copy that
    /// looked finished.
    func testAFileThatEndsEarlyFailsRatherThanCompleting() {
        let file = ScriptedFile(bytes: Self.payload(RemoteFileTransfer.chunkBytes),
                                announcing: RemoteFileTransfer.chunkBytes * 2)
        file.truncateAfter = RemoteFileTransfer.chunkBytes
        openResult = .success(file)

        read(6, "/peer/shrinking")

        XCTAssertTrue(texts.last?.contains(#""type":"fs-error""#) == true, texts.last ?? "")
        XCTAssertTrue(texts.last?.contains("changed while it was being read") == true)
        XCTAssertFalse(ended(6))
        XCTAssertTrue(file.closed, "and the handle is released")
        XCTAssertEqual(closeRequests, 0)
    }

    func testAReadThatThrowsMidTransferIsReportedAndClosesTheHandle() {
        let file = ScriptedFile(bytes: Self.payload(10 * RemoteFileTransfer.chunkBytes))
        file.throwAfter = RemoteFileTransfer.chunkBytes
        openResult = .success(file)

        read(8, "/peer/flaky")

        XCTAssertTrue(texts.last?.contains(#""type":"fs-error""#) == true, texts.last ?? "")
        XCTAssertTrue(file.closed)
        XCTAssertEqual(closeRequests, 0)
    }

    /// Two transfers on one id would interleave two files' bytes into
    /// whichever temp file won the race.
    func testADuplicateTransferIdIsRefusedRatherThanMerged() {
        openResult = .success(ScriptedFile(bytes: Self.payload(40 * RemoteFileTransfer.chunkBytes)))
        read(11, "/peer/a")
        sent = []

        read(11, "/peer/b")

        XCTAssertEqual(texts, [RemoteServerMessage
            .fsError(transfer: 11, message: "transfer 11 is already in flight").encoded()])
        XCTAssertEqual(opened, ["/peer/a"], "and the second file is never even opened")
        XCTAssertEqual(closeRequests, 0)
    }

    // MARK: - Cancellation and teardown

    func testCancelStopsTheTransferAndReleasesTheFile() {
        let file = ScriptedFile(bytes: Self.payload(40 * RemoteFileTransfer.chunkBytes))
        openResult = .success(file)
        read(12, "/peer/huge")
        let sentBefore = chunks.count
        sent = []

        conn.handleText(RemoteClientMessage.fsCancel(transfer: 12).encoded())

        XCTAssertTrue(file.closed)
        XCTAssertTrue(texts.isEmpty,
                      "the side that cancelled already knows; no fs-end and no fs-error")
        ack(12, RemoteFileTransfer.windowBytes)
        XCTAssertTrue(chunks.isEmpty, "and an ack afterwards restarts nothing")
        XCTAssertGreaterThan(sentBefore, 0)
    }

    func testCancellingAnUnknownTransferIsHarmless() {
        conn.handleText(RemoteClientMessage.fsCancel(transfer: 999).encoded())
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(closeRequests, 0)
    }

    /// A client that vanishes mid-fetch must not leave a descriptor open for
    /// the life of the app.
    func testAClosedConnectionReleasesEveryTransfersFile() {
        let file = ScriptedFile(bytes: Self.payload(40 * RemoteFileTransfer.chunkBytes))
        openResult = .success(file)
        read(13, "/peer/huge")

        conn.closed()
        // `closed()` hops through `broker.main`, which this suite runs inline.

        XCTAssertTrue(file.closed)
    }
}
