import XCTest
import QuikTermControl
@testable import QuikTermCore

/// AppFacade stub: one real PtySession behind target "%1".
private final class RemoteFakeFacade: AppFacade {
    let session: PtySession
    var closedTargets: [String] = []
    var createdTabs = 0
    init(session: PtySession) { self.session = session }

    func appVersion() -> String { "test" }
    func listTabs() -> [TabInfo] {
        [TabInfo(id: "@1", position: 1, title: "t", active: true,
                 panes: [PaneInfo(id: "%1", name: nil, pwd: nil, busy: false,
                                  focused: true, width: 100, height: 100)])]
    }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) {
        createdTabs += 1
        return ("@2", "%2")
    }
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .badRequest, message: "unused"))
    }
    func focus(target: String) -> ControlFailure? { nil }
    func close(target: String) -> ControlFailure? {
        closedTargets.append(target)
        return nil
    }
    func namePane(_ pane: String?, name: String) -> ControlFailure? { nil }
    func titleTab(_ tab: String, title: String) -> ControlFailure? { nil }
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> { .success(false) }
    func run(pane: String?, command: String) -> ControlFailure? { nil }
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> {
        .success("")
    }
    func after(_ seconds: Double, _ work: @escaping () -> Void) { work() }
    func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
        (target == nil || target == "%1")
            ? .success(session)
            : .failure(.init(code: .notFound, message: "no pane"))
    }
}

final class RemoteBrokerTests: XCTestCase {
    private var tokenURL: URL!
    private var auth: RemoteAuth!
    private var session: PtySession!
    private var broker: RemoteBroker!
    private var texts: [String] = []
    private var binaries: [Data] = []
    private var conn: RemoteBroker.Connection!

    override func setUpWithError() throws {
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)
        session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        broker = RemoteBroker(facade: RemoteFakeFacade(session: session),
                              auth: auth, main: { $0() })
        texts = []; binaries = []
        conn = broker.open(host: "test",
                           sendText: { self.texts.append($0) },
                           sendBinary: { self.binaries.append($0) })
    }

    override func tearDown() {
        session.terminate()
        try? FileManager.default.removeItem(at: tokenURL)
    }

    private func authGood() throws {
        conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
    }

    func testHelloThenAuthGate() throws {
        XCTAssertEqual(texts.first, #"{"type":"hello","version":1}"#)
        conn.handleText(#"{"type":"list"}"#)
        XCTAssertTrue(texts.last!.contains(#""code":"unauthorized""#))
        try authGood()
        XCTAssertTrue(texts.contains(#"{"type":"authed"}"#))
        // authed connections get an immediate sessions push
        XCTAssertTrue(texts.last!.contains(#""type":"sessions""#))
    }

    func testWrongTokenErrors() {
        conn.handleText(#"{"type":"auth","token":"bad"}"#)
        XCTAssertTrue(texts.last!.contains(#""code":"auth""#))
    }

    func testAttachReplayInputOutput() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","cols":90,"rows":30}"#)
        XCTAssertTrue(texts.last!.contains(#""type":"attached""#))
        XCTAssertEqual(session.gridForTesting().cols, 90)
        conn.handleBinary(Data("marco\n".utf8))
        let deadline = Date().addingTimeInterval(5)
        while !binaries.contains(where: {
            String(decoding: $0, as: UTF8.self).contains("marco")
        }), Date() < deadline { usleep(50_000); RunLoop.current.run(until: Date()) }
        XCTAssertTrue(binaries.contains {
            String(decoding: $0, as: UTF8.self).contains("marco")
        })
    }

    func testDetachRestoresLocalGrid() throws {
        session.setLocalGrid(cols: 200, rows: 50)
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","cols":90,"rows":30}"#)
        XCTAssertEqual(session.gridForTesting().cols, 90)
        conn.closed()
        XCTAssertEqual(session.gridForTesting().cols, 200)
    }

    func testCreateAndCloseTab() throws {
        try authGood()
        conn.handleText(#"{"type":"create-tab"}"#)
        conn.handleText(#"{"type":"close-tab","target":"@1"}"#)
        // both answered with a sessions push (no error frames)
        XCTAssertFalse(texts.contains { $0.contains(#""type":"error""#) })
    }

    /// Two clients attached to the same pane must not fight over the grid:
    /// only the most recent attacher's detach should revert it.
    func testLastWriterWinsOnDetach() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","cols":90,"rows":30}"#)
        XCTAssertEqual(session.gridForTesting().cols, 90)

        var texts2: [String] = []
        let conn2 = broker.open(host: "test2",
                                sendText: { texts2.append($0) },
                                sendBinary: { _ in })
        conn2.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        conn2.handleText(#"{"type":"attach","target":"%1","cols":100,"rows":40}"#)
        XCTAssertEqual(session.gridForTesting().cols, 100)

        // conn (the earlier attacher) detaches: must NOT clobber conn2's grid.
        conn.closed()
        XCTAssertEqual(session.gridForTesting().cols, 100)

        // conn2 (the current writer) detaches: now the grid reverts.
        conn2.closed()
        XCTAssertNotEqual(session.gridForTesting().cols, 100)
    }

    /// When the *current writer* detaches while another connection remains
    /// attached, grid ownership must hand off to that remaining connection's
    /// own grid — not fall back to the local grid, which would corrupt the
    /// still-attached connection's rendering.
    func testCurrentWriterDetachHandsOffToRemainingAttacher() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","cols":90,"rows":30}"#)
        XCTAssertEqual(session.gridForTesting().cols, 90)

        var texts2: [String] = []
        let conn2 = broker.open(host: "test2",
                                sendText: { texts2.append($0) },
                                sendBinary: { _ in })
        conn2.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        conn2.handleText(#"{"type":"attach","target":"%1","cols":100,"rows":40}"#)
        XCTAssertEqual(session.gridForTesting().cols, 100)

        // conn2 (the current writer) detaches: ownership hands off to conn,
        // the remaining attacher — the grid must be conn's 90x30, not the
        // (unset) local default.
        conn2.closed()
        XCTAssertEqual(session.gridForTesting().cols, 90)
        XCTAssertEqual(session.gridForTesting().rows, 30)

        // conn detaches too: now no one is attached, so the grid reverts.
        conn.closed()
        XCTAssertNotEqual(session.gridForTesting().cols, 90)
    }

    /// The design's rule is "the most recent attach/resize sets the grid".
    /// Before the fix, `.resize` applied its grid to the pty but left the
    /// attach order alone, so the resizer never became the recorded writer:
    /// A attaches, B attaches (B recorded writer), A resizes (pty now at A's
    /// grid), A detaches — A isn't the writer, nothing is re-applied, and B
    /// is left rendering into a pty sized for A.
    func testResizeTakesWriterOwnershipSoDetachRestoresTheRemainingClient() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","cols":90,"rows":30}"#)

        var texts2: [String] = []
        let conn2 = broker.open(host: "test2",
                                sendText: { texts2.append($0) },
                                sendBinary: { _ in })
        conn2.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        conn2.handleText(#"{"type":"attach","target":"%1","cols":100,"rows":40}"#)
        XCTAssertEqual(session.gridForTesting().cols, 100)

        // conn (the earlier attacher) resizes: the pty follows it, so conn
        // is now the writer.
        conn.handleText(#"{"type":"resize","cols":70,"rows":20}"#)
        XCTAssertEqual(session.gridForTesting().cols, 70)

        // conn detaches. conn2 is the only client left, so the pty must be
        // handed back to conn2's grid — not stranded at conn's 70x20.
        conn.closed()
        XCTAssertEqual(session.gridForTesting().cols, 100)
        XCTAssertEqual(session.gridForTesting().rows, 40)

        conn2.closed()
        XCTAssertNotEqual(session.gridForTesting().cols, 100)
    }

    /// A resize from a connection that is not attached must not make it the
    /// writer for someone else's session.
    func testResizeFromUnattachedConnectionIsIgnored() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","cols":90,"rows":30}"#)

        var texts2: [String] = []
        let conn2 = broker.open(host: "test2",
                                sendText: { texts2.append($0) },
                                sendBinary: { _ in })
        conn2.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        conn2.handleText(#"{"type":"resize","cols":10,"rows":10}"#) // never attached
        XCTAssertEqual(session.gridForTesting().cols, 90)

        conn.closed()
        XCTAssertNotEqual(session.gridForTesting().cols, 10)
    }

    /// Out-of-range grids from an authenticated but remote peer are clamped
    /// before they ever reach `TIOCSWINSZ`.
    func testGridDimensionsAreClamped() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","cols":0,"rows":0}"#)
        XCTAssertEqual(session.gridForTesting().cols, 1)
        XCTAssertEqual(session.gridForTesting().rows, 1)

        conn.handleText(#"{"type":"resize","cols":65535,"rows":65535}"#)
        XCTAssertEqual(session.gridForTesting().cols, 1000)
        XCTAssertEqual(session.gridForTesting().rows, 1000)
    }

    // MARK: - attach ack / replay ordering

    /// The `attached` ack MUST be sent before any replay bytes.
    ///
    /// The web client resets its terminal on attach and drops binary frames
    /// until the ack arrives, because frames still in flight from the pane
    /// it just left would otherwise land on the new pane's screen. The ack
    /// is its only marker for "everything after this is the new session", so
    /// if the replay blob goes out first the client throws away the entire
    /// scrollback and renders a blank terminal — a shell sitting at a prompt
    /// emits nothing further, so the pane just looks dead. Pinned here so a
    /// reorder fails in `swift test` rather than only in the E2E script.
    func testAttachedAckIsSentBeforeReplayBytes() throws {
        // Put something in the session's ring so there is a replay to order
        // against.
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","cols":80,"rows":24}"#)
        conn.handleBinary(Data("scrollback-marker\n".utf8))
        let deadline = Date().addingTimeInterval(5)
        while !binaries.contains(where: {
            String(decoding: $0, as: UTF8.self).contains("scrollback-marker")
        }), Date() < deadline { usleep(50_000); RunLoop.current.run(until: Date()) }
        XCTAssertTrue(binaries.contains {
            String(decoding: $0, as: UTF8.self).contains("scrollback-marker")
        }, "precondition: the ring never received any output to replay")
        conn.closed()

        // Attach a second connection, recording text and binary frames in a
        // SINGLE ordered log — separate arrays can't express interleaving,
        // which is the whole property under test.
        enum Frame {
            case text(String)
            case binary(Data)
        }
        let lock = NSLock()
        var log: [Frame] = []
        let observer = broker.open(
            host: "observer",
            sendText: { lock.lock(); log.append(.text($0)); lock.unlock() },
            sendBinary: { lock.lock(); log.append(.binary($0)); lock.unlock() })
        observer.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        observer.handleText(#"{"type":"attach","target":"%1","cols":80,"rows":24}"#)

        lock.lock()
        let frames = log
        lock.unlock()

        let ackIndex = frames.firstIndex {
            if case .text(let text) = $0 { return text.contains(#""type":"attached""#) }
            return false
        }
        let firstBinaryIndex = frames.firstIndex {
            if case .binary = $0 { return true }
            return false
        }
        XCTAssertNotNil(ackIndex, "no attached ack was sent")
        XCTAssertNotNil(firstBinaryIndex, "no replay bytes were sent")
        guard let ackIndex, let firstBinaryIndex else { return }
        XCTAssertLessThan(ackIndex, firstBinaryIndex,
                          "replay bytes preceded the attached ack — the client's "
                            + "attach gate will discard the scrollback")

        // And the replay itself must actually carry the ring contents.
        let replayed = frames.contains {
            if case .binary(let data) = $0 {
                return String(decoding: data, as: UTF8.self).contains("scrollback-marker")
            }
            return false
        }
        XCTAssertTrue(replayed, "attach did not replay the ring")
    }

    // MARK: - ReplayGate ordering

    /// The gate exists so live sink output produced between `addSink`
    /// returning its ring snapshot and the connection actually sending that
    /// snapshot can't reach the client first. Asserted directly: the window
    /// is a few instructions wide and can't be driven reliably through a
    /// real session.
    func testReplayGateBuffersUntilReplaySentThenFlushesInOrder() {
        let gate = RemoteBroker.ReplayGate()
        var sent = Data()
        let record: (Data) -> Void = { sent.append($0) }

        // The caller writes the ring snapshot itself, then opens the gate.
        record(Data("RING".utf8))
        gate.handle(Data("A".utf8), send: record)
        gate.handle(Data("B".utf8), send: record)
        XCTAssertEqual(String(decoding: sent, as: UTF8.self), "RING",
                       "live output escaped ahead of the replay blob")

        gate.markReplaySent(send: record)
        XCTAssertEqual(String(decoding: sent, as: UTF8.self), "RINGAB")

        // Past the gate, output goes straight through.
        gate.handle(Data("C".utf8), send: record)
        XCTAssertEqual(String(decoding: sent, as: UTF8.self), "RINGABC")
    }

    /// Same guarantee with a real concurrent producer: sink callbacks arrive
    /// on the session's private queue while `markReplaySent` runs on main,
    /// so the byte stream the client sees must still be exactly
    /// `ring ++ live`, in order, every time.
    func testReplayGateOrdersRingThenLiveUnderConcurrentOutput() {
        let liveByteCount = 256
        for iteration in 0..<50 {
            let gate = RemoteBroker.ReplayGate()
            let lock = NSLock()
            var sent = Data()
            let record: (Data) -> Void = { data in
                lock.lock(); sent.append(data); lock.unlock()
            }

            let open = DispatchSemaphore(value: 0)
            let produced = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                open.wait()
                for i in 0..<liveByteCount {
                    gate.handle(Data([UInt8(i % 251)]), send: record)
                }
                produced.signal()
            }

            record(Data("RING".utf8))
            open.signal()
            // Races the producer, which is the whole point.
            gate.markReplaySent(send: record)
            produced.wait()

            lock.lock()
            let bytes = [UInt8](sent)
            lock.unlock()
            XCTAssertEqual(Array(bytes.prefix(4)), Array("RING".utf8),
                           "iteration \(iteration): live output preceded the replay blob")
            XCTAssertEqual(Array(bytes.dropFirst(4)),
                           (0..<liveByteCount).map { UInt8($0 % 251) },
                           "iteration \(iteration): live output was reordered")
        }
    }

    /// Session exit while multiple connections are attached must notify
    /// every attached connection, not just whichever one's `onExit` closure
    /// happened to be assigned last.
    func testExitedNotifiesAllAttachedConnections() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","cols":90,"rows":30}"#)

        var texts2: [String] = []
        let conn2 = broker.open(host: "test2",
                                sendText: { texts2.append($0) },
                                sendBinary: { _ in })
        conn2.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        conn2.handleText(#"{"type":"attach","target":"%1","cols":100,"rows":40}"#)

        session.terminate()
        let deadline = Date().addingTimeInterval(5)
        func bothExited() -> Bool {
            texts.contains { $0.contains(#""type":"exited""#) } &&
            texts2.contains { $0.contains(#""type":"exited""#) }
        }
        while !bothExited(), Date() < deadline {
            usleep(50_000); RunLoop.current.run(until: Date())
        }
        XCTAssertTrue(texts.contains { $0.contains(#""type":"exited""#) })
        XCTAssertTrue(texts2.contains { $0.contains(#""type":"exited""#) })
    }
}
