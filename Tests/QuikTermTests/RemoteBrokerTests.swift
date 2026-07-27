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
