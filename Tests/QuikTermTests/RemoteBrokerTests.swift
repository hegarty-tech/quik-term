import XCTest
import QuikTermControl
@testable import QuikTermCore

/// AppFacade stub: three real PtySessions behind "%1", "%2" and "%3".
/// Multi-stream routing is only observable against distinct sessions —
/// several streams onto one session would echo the same bytes on every id.
private final class RemoteFakeFacade: AppFacade {
    let session: PtySession
    let session2: PtySession
    let session3: PtySession
    var closedTargets: [String] = []
    var createdTabs = 0
    /// Calls the broker made through `split(pane:sideBySide:name:)`, so a
    /// test can assert the resolved pane and orientation reached the facade
    /// without going through a real `TabManager`.
    var splitCalls: [(pane: String?, sideBySide: Bool)] = []
    var splitResult: Result<String, ControlFailure> = .success("%9")
    init(session: PtySession, session2: PtySession, session3: PtySession) {
        self.session = session
        self.session2 = session2
        self.session3 = session3
    }

    /// Mutable so a broadcast test can make consecutive tab trees differ —
    /// with a fixed title every push is byte-identical and the broker's
    /// unchanged-payload suppression would hide the very sends under test.
    var tabTitle = "t"

    func appVersion() -> String { "test" }
    func listTabs() -> [TabInfo] {
        [TabInfo(id: "@1", position: 1, title: tabTitle, active: true,
                 panes: [PaneInfo(id: "%1", name: nil, pwd: nil, busy: false,
                                  focused: true, width: 100, height: 100),
                         PaneInfo(id: "%2", name: nil, pwd: nil, busy: false,
                                  focused: false, width: 100, height: 100),
                         PaneInfo(id: "%3", name: nil, pwd: nil, busy: false,
                                  focused: false, width: 100, height: 100)])]
    }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) {
        createdTabs += 1
        return ("@2", "%2")
    }
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        splitCalls.append((pane: pane, sideBySide: sideBySide))
        return splitResult
    }
    func setSplitRatio(pane: String, ratio: Double) -> ControlFailure? { nil }
    func focus(target: String) -> ControlFailure? { nil }
    func close(target: String) -> ControlFailure? {
        closedTargets.append(target)
        return nil
    }
    func namePane(_ pane: String?, name: String) -> ControlFailure? { nil }
    func titleTab(_ tab: String, title: String) -> ControlFailure? { nil }
    func colorPane(_ pane: String?, color: String?) -> ControlFailure? { nil }
    func colorTab(_ tab: String, color: String?) -> ControlFailure? { nil }
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> { .success(false) }
    func run(pane: String?, command: String) -> ControlFailure? { nil }
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> {
        .success("")
    }
    func after(_ seconds: Double, _ work: @escaping () -> Void) { work() }
    func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
        switch target {
        case nil, "%1": return .success(session)
        case "%2": return .success(session2)
        case "%3": return .success(session3)
        default: return .failure(.init(code: .notFound, message: "no pane"))
        }
    }
    func paletteEntries() -> PalettePayload {
        PalettePayload(commands: [], savedTabs: [], actions: [])
    }
    func runPaletteCommand(id: String, pane: String?) -> ControlFailure? {
        .init(code: .notFound, message: "unused")
    }
    func openSavedTab(id: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
    func saveCurrentTab(name: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
    func runPaletteAction(id: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
    func listDirectory(path: String?) -> Result<FsListing, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }
    func changeDirectory(pane: String?, path: String) -> ControlFailure? {
        .init(code: .notFound, message: "unused")
    }
    func openPath(_ path: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
    // Browser verbs are the local CLI's concern; the router's own tests
    // cover them.
    func openBrowser(url: String) -> ControlFailure? {
        .init(code: .badRequest, message: "unused")
    }
    func browserURL(target: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }
    // Panel visibility is not this suite's concern; the router's own
    // tests cover the `panel` command.
    var panelVisibleValue = false
    /// Every `setPanelVisible` call, so a test can tell "already hidden, so
    /// nothing was asked of the panel" from "asked it to hide again".
    var panelVisibleCalls: [Bool] = []
    func panelVisible() -> Bool { panelVisibleValue }
    func setPanelVisible(_ visible: Bool) {
        panelVisibleCalls.append(visible)
        panelVisibleValue = visible
    }

}

final class RemoteBrokerTests: XCTestCase {
    private var tokenURL: URL!
    private var auth: RemoteAuth!
    private var session: PtySession!
    private var session2: PtySession!
    private var session3: PtySession!
    private var facade: RemoteFakeFacade!
    private var broker: RemoteBroker!
    private var closeRequests = 0
    private var conn: RemoteBroker.Connection!

    /// Sent frames are recorded under a lock and read as snapshots: sink
    /// callbacks fire on each `PtySession`'s own private queue, so with
    /// several sessions attached at once these arrays are genuinely written
    /// from several threads while the test thread reads them.
    private let logLock = NSLock()
    private var textLog: [String] = []
    /// Binary output as the wire carries it: (stream id, terminal bytes).
    private var binaryLog: [(stream: UInt8, data: Data)] = []

    private var texts: [String] {
        logLock.lock()
        defer { logLock.unlock() }
        return textLog
    }

    override func setUpWithError() throws {
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)
        session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        session2 = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        session3 = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        facade = RemoteFakeFacade(session: session, session2: session2, session3: session3)
        broker = RemoteBroker(facade: facade, auth: auth, main: { $0() })
        textLog = []; binaryLog = []; closeRequests = 0
        conn = broker.open(
            host: "test",
            sendText: { [logLock] text in
                logLock.lock(); self.textLog.append(text); logLock.unlock()
            },
            sendBinary: { [logLock] stream, data in
                logLock.lock()
                self.binaryLog.append((stream: stream, data: data))
                logLock.unlock()
            },
            close: { self.closeRequests += 1 })
    }

    override func tearDown() {
        session.terminate()
        session2.terminate()
        session3.terminate()
        try? FileManager.default.removeItem(at: tokenURL)
    }

    private func authGood() throws {
        conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
    }

    /// Bytes seen on `stream`, concatenated in arrival order.
    private func output(on stream: UInt8) -> String {
        logLock.lock()
        let frames = binaryLog
        logLock.unlock()
        var out = Data()
        for frame in frames where frame.stream == stream { out.append(frame.data) }
        return String(decoding: out, as: UTF8.self)
    }

    /// Pumps the run loop until `condition` holds or the deadline passes.
    /// Pty output arrives on the session's private queue, so a bare loop
    /// would spin without ever letting it land.
    @discardableResult
    private func waitUntil(_ what: String, timeout: TimeInterval = 5,
                           file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            usleep(20_000)
            RunLoop.current.run(until: Date())
        }
        let met = condition()
        XCTAssertTrue(met, "timed out waiting for \(what)", file: file, line: line)
        return met
    }

    /// Pumps the run loop for a fixed spell — for asserting something does
    /// NOT arrive, where there is no condition `waitUntil` could wait on.
    private func pump(for seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            usleep(20_000)
            RunLoop.current.run(until: Date())
        }
    }

    private func sessionsCount(in log: [String]) -> Int {
        log.filter { $0.contains(#""type":"sessions""#) }.count
    }

    // MARK: - Broadcast coalescing

    /// `tabsChanged` fires per pwd/title event in any local shell; a tree
    /// that did not change must not be re-encoded and re-pushed to every
    /// client each time.
    func testAByteIdenticalSessionsBroadcastIsNotResent() throws {
        try authGood()
        let before = sessionsCount(in: texts)

        broker.broadcastSessions()
        XCTAssertEqual(sessionsCount(in: texts), before + 1,
                       "the first broadcast lands")

        broker.broadcastSessions() // nothing changed since
        // Past the coalescing window, so a deferred resend would have fired.
        pump(for: 0.3)
        XCTAssertEqual(sessionsCount(in: texts), before + 1,
                       "a byte-identical tree was re-pushed")
    }

    /// A burst — one `set-ratio` per divider during an equalize, a run of
    /// pwd events — costs at most two pushes: one at once (so an isolated
    /// change is as prompt as ever), one when the window closes carrying
    /// whatever the burst settled on.
    func testABurstOfBroadcastsCollapsesToLeadingAndTrailingPushes() throws {
        var windows: [() -> Void] = []
        let broker2 = RemoteBroker(facade: facade, auth: auth, main: { $0() },
                                   broadcastSchedule: { _, work in windows.append(work) })
        var sent: [String] = []
        let conn2 = broker2.open(host: "test", sendText: { sent.append($0) },
                                 sendBinary: { _, _ in })
        conn2.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        let before = sessionsCount(in: sent)

        facade.tabTitle = "a"; broker2.broadcastSessions()
        facade.tabTitle = "b"; broker2.broadcastSessions()
        facade.tabTitle = "c"; broker2.broadcastSessions()

        XCTAssertEqual(sessionsCount(in: sent), before + 1,
                       "a burst pushes once at its leading edge")
        XCTAssertTrue(sent.last!.contains(#""title":"a""#),
                      "the leading push carries the tree as it was then")

        windows.removeFirst()() // the window closes

        XCTAssertEqual(sessionsCount(in: sent), before + 2,
                       "the close of the window pushes what the burst settled on")
        XCTAssertTrue(sent.last!.contains(#""title":"c""#),
                      "the trailing push carries the latest tree, not a stale one")
    }

    func testHelloThenAuthGate() throws {
        XCTAssertEqual(
            texts.first,
            #"{"features":["fs-read","fs-write","fs-put","split","rename","set-color","set-ratio"],"leaderKey":"ctrl+b","type":"hello","version":2}"#)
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
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        XCTAssertTrue(texts.last!.contains(#""type":"attached""#))
        XCTAssertEqual(session.gridForTesting().cols, 90)
        conn.handleBinary(streamId: 0, Data("marco\n".utf8))
        waitUntil("echo on stream 0") { self.output(on: 0).contains("marco") }
    }

    func testDetachRestoresLocalGrid() throws {
        session.setLocalGrid(cols: 200, rows: 50)
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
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

    // MARK: - split

    /// `split` resolves the stream's `attach` target and hands it, together
    /// with the requested orientation, straight to `facade.split` — the same
    /// call the CLI's `quikterm split` makes — then broadcasts the updated
    /// tab tree so every connection (including this one) sees the new pane.
    func testSplitReachesFacadeWithPaneAndOrientationThenBroadcastsSessions() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%2","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"split","streamId":0,"sideBySide":true}"#)

        XCTAssertEqual(facade.splitCalls.count, 1)
        XCTAssertEqual(facade.splitCalls.first?.pane, "%2")
        XCTAssertEqual(facade.splitCalls.first?.sideBySide, true)
        XCTAssertFalse(texts.contains { $0.contains(#""type":"error""#) })
        // The tab tree push that follows a successful split.
        XCTAssertTrue(texts.last!.contains(#""type":"sessions""#))
    }

    /// A stream attached with no target (legal: it means "whatever's
    /// focused right now") has `stream.target == nil`, so
    /// `RemoteBroker`'s own guard — which can only resolve a *string* — is
    /// a no-op here by design. The broker must still forward the request:
    /// it cannot see what "focused right now" will resolve to, so refusing
    /// a browser tab through this path is `AppControlFacade.split`'s job,
    /// not the broker's (see `RemoteSessionsPayloadTests`, which proves the
    /// facade actually refuses). This test only pins the wiring: a nil
    /// target is not swallowed or misrouted by the broker itself.
    func testNilTargetSplitReachesFacadeUnblockedByTheBroker() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"split","streamId":0,"sideBySide":true}"#)

        XCTAssertEqual(facade.splitCalls.count, 1)
        XCTAssertNil(facade.splitCalls.first?.pane)
        XCTAssertFalse(texts.contains { $0.contains(#""type":"error""#) })
    }

    /// The stacked orientation (cmd+shift+d on the desktop) must reach the
    /// facade as `sideBySide: false`, not just the default.
    func testSplitStackedOrientationReachesFacade() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"split","streamId":0,"sideBySide":false}"#)

        XCTAssertEqual(facade.splitCalls.first?.sideBySide, false)
    }

    /// `split` names a stream too, sourced from whatever pane the client
    /// thinks is focused — which may be one whose attach failed. Recoverable
    /// like `fs-cd`: `not_found`, no close, and the facade is never called.
    func testSplitOnAnUnknownStreamIsNotFoundAndKeepsTheConnection() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"split","streamId":3,"sideBySide":true}"#)

        XCTAssertTrue(texts.last!.contains(#""code":"not_found""#))
        XCTAssertFalse(texts.contains { $0.contains(#""code":"protocol""#) })
        XCTAssertEqual(closeRequests, 0)
        XCTAssertTrue(facade.splitCalls.isEmpty)

        conn.handleBinary(streamId: 0, Data("survivor\n".utf8))
        waitUntil("stream 0 still echoes") { self.output(on: 0).contains("survivor") }
    }

    /// A facade failure (the pane vanished between the last `sessions` push
    /// and this request) is reported as an error, not a protocol violation —
    /// the connection, and every other stream on it, must stay usable.
    func testSplitFacadeFailureReportsErrorAndKeepsTheConnection() throws {
        facade.splitResult = .failure(.init(code: .notFound, message: "pane vanished"))
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"split","streamId":0,"sideBySide":true}"#)

        XCTAssertTrue(texts.last!.contains(#""code":"not_found""#))
        XCTAssertFalse(texts.contains { $0.contains(#""code":"protocol""#) })
        XCTAssertEqual(closeRequests, 0)

        conn.handleBinary(streamId: 0, Data("survivor\n".utf8))
        waitUntil("stream 0 still echoes") { self.output(on: 0).contains("survivor") }
    }

    // MARK: - Multi-stream attach

    /// Up to 16 panes ride one connection, each addressed by its own stream
    /// id. Input must reach the pane it names and output must come back on
    /// that pane's id only — otherwise a split showing a build log beside a
    /// shell would interleave the two on screen.
    func testThreeStreamsEachCarryOnlyTheirOwnSessionsOutput() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"attach","target":"%2","streamId":1,"cols":80,"rows":24}"#)
        conn.handleText(#"{"type":"attach","target":"%3","streamId":2,"cols":70,"rows":20}"#)
        XCTAssertEqual(session.gridForTesting().cols, 90)
        XCTAssertEqual(session2.gridForTesting().cols, 80)
        XCTAssertEqual(session3.gridForTesting().cols, 70)

        conn.handleBinary(streamId: 0, Data("one-marco\n".utf8))
        conn.handleBinary(streamId: 1, Data("two-marco\n".utf8))
        conn.handleBinary(streamId: 2, Data("three-marco\n".utf8))

        waitUntil("all three echoes") {
            self.output(on: 0).contains("one-marco")
                && self.output(on: 1).contains("two-marco")
                && self.output(on: 2).contains("three-marco")
        }
        XCTAssertFalse(output(on: 0).contains("two-marco"))
        XCTAssertFalse(output(on: 0).contains("three-marco"))
        XCTAssertFalse(output(on: 1).contains("one-marco"))
        XCTAssertFalse(output(on: 2).contains("one-marco"))
        XCTAssertFalse(texts.contains { $0.contains(#""type":"error""#) })
    }

    /// Re-using a live stream id is a protocol violation, not an implicit
    /// re-attach: the client must `detach` first. Silently swapping the
    /// session underneath a live id would leave the browser rendering one
    /// pane's replay into another pane's terminal.
    func testDuplicateStreamIdIsAProtocolErrorAndCloses() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"attach","target":"%2","streamId":0,"cols":133,"rows":37}"#)
        XCTAssertTrue(texts.last!.contains(#""code":"protocol""#))
        XCTAssertEqual(closeRequests, 1)
        // The second pane was never attached — 133x37 is deliberately
        // nothing like a pty's default grid.
        XCTAssertNotEqual(session2.gridForTesting().cols, 133)
        // ...and the stream the client already had is untouched.
        XCTAssertEqual(session.gridForTesting().cols, 90)
    }

    /// Stream ids are `0...15`. 16 is out of range at the decode boundary,
    /// and the broker turns that into a protocol error + close rather than
    /// leaving a client to guess why its pane never appeared.
    func testOutOfRangeStreamIdIsAProtocolErrorAndCloses() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":16,"cols":90,"rows":30}"#)
        XCTAssertTrue(texts.last!.contains(#""code":"protocol""#))
        XCTAssertEqual(closeRequests, 1)
    }

    /// All 16 stream ids are usable at once, and — since the id range and
    /// the live-stream cap are both 16 — a 17th attach can only ever be a
    /// duplicate or an out-of-range id, both covered by the tests either
    /// side of this one. (The broker still guards the count directly; that
    /// guard is unreachable through the wire protocol by construction.)
    func testAllSixteenStreamIdsCanBeLiveAtOnce() throws {
        try authGood()
        for streamId in 0..<RemoteBroker.maxStreams {
            conn.handleText(
                #"{"type":"attach","target":"%1","streamId":\#(streamId),"cols":80,"rows":24}"#)
        }
        XCTAssertFalse(texts.contains { $0.contains(#""type":"error""#) },
                       "16 streams must all be accepted")
        XCTAssertEqual(closeRequests, 0)
        XCTAssertEqual(texts.filter { $0.contains(#""type":"attached""#) }.count,
                       RemoteBroker.maxStreams)
    }

    /// `detach` is per stream: the others keep streaming.
    func testDetachOfOneStreamLeavesTheOthersLive() throws {
        session.setLocalGrid(cols: 200, rows: 50)
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"attach","target":"%2","streamId":1,"cols":80,"rows":24}"#)

        conn.handleText(#"{"type":"detach","streamId":0}"#)
        XCTAssertEqual(session.gridForTesting().cols, 200,
                       "the detached stream's pane should be back on its local grid")
        XCTAssertEqual(session2.gridForTesting().cols, 80,
                       "the surviving stream's pane must keep the remote grid")

        conn.handleBinary(streamId: 1, Data("still-here\n".utf8))
        waitUntil("stream 1 still echoes") { self.output(on: 1).contains("still-here") }
        XCTAssertEqual(closeRequests, 0)
    }

    // MARK: - Unknown stream ids are survivable
    //
    // A failed `attach` answers `error{code:"not_found"}` with NO `streamId`
    // (there is no stream to name), so a client with several attaches in
    // flight cannot tell which one failed and keeps believing it owns that
    // id. Everything it then sends on that id — input, `resize` on a window
    // resize, `detach` on a tab switch — names a stream the server has never
    // heard of. Closing the connection for that would take every *other*
    // pane on the socket down with it, so each of these must be non-fatal.
    // Duplicate and out-of-range ids stay fatal (the two tests above): those
    // are genuine disagreements about what is attached where.

    /// Input for a stream that was never attached (or has been detached)
    /// names no pane, so there is nothing safe to do with it — but the
    /// connection, and every other pane on it, must survive.
    func testInputOnAnUnknownStreamIsDroppedAndKeepsTheConnection() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleBinary(streamId: 5, Data("nowhere\n".utf8))
        XCTAssertFalse(texts.contains { $0.contains(#""code":"protocol""#) })
        XCTAssertEqual(closeRequests, 0)

        // The live pane on the same socket still streams both ways.
        conn.handleBinary(streamId: 0, Data("survivor\n".utf8))
        waitUntil("stream 0 still echoes") { self.output(on: 0).contains("survivor") }
    }

    func testDetachOfAnUnknownStreamIsDroppedAndKeepsTheConnection() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"detach","streamId":3}"#)
        XCTAssertFalse(texts.contains { $0.contains(#""code":"protocol""#) })
        XCTAssertEqual(closeRequests, 0)
        XCTAssertEqual(session.gridForTesting().cols, 90,
                       "an unknown detach must not disturb a live stream")

        conn.handleBinary(streamId: 0, Data("survivor\n".utf8))
        waitUntil("stream 0 still echoes") { self.output(on: 0).contains("survivor") }
    }

    func testResizeOfAnUnknownStreamIsDroppedAndKeepsTheConnection() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"resize","streamId":3,"cols":10,"rows":10}"#)
        XCTAssertFalse(texts.contains { $0.contains(#""code":"protocol""#) })
        XCTAssertEqual(closeRequests, 0)
        XCTAssertEqual(session.gridForTesting().cols, 90,
                       "a resize naming no stream must not touch another pane's grid")

        conn.handleBinary(streamId: 0, Data("survivor\n".utf8))
        waitUntil("stream 0 still echoes") { self.output(on: 0).contains("survivor") }
    }

    /// `fs-cd` names a stream too, and the client sources that id from the
    /// pane it thinks is focused — which may be one whose attach failed.
    /// Recoverable, like a stale palette entry: `not_found`, no close.
    func testFsCdOnAnUnknownStreamIsNotFoundAndKeepsTheConnection() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"fs-cd","streamId":3,"path":"/tmp"}"#)
        XCTAssertTrue(texts.last!.contains(#""code":"not_found""#))
        XCTAssertFalse(texts.contains { $0.contains(#""code":"protocol""#) })
        XCTAssertEqual(closeRequests, 0)

        conn.handleBinary(streamId: 0, Data("survivor\n".utf8))
        waitUntil("stream 0 still echoes") { self.output(on: 0).contains("survivor") }
    }

    /// The whole point of the three tests above: a client that loses one
    /// attach to the vanished-pane race drives the full failure sequence —
    /// input, resize, detach on the phantom id — and the *other* pane on the
    /// same socket is still live at the end of it.
    func testAFailedAttachDoesNotCostTheConnectionItsOtherPanes() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        // %missing resolves to nothing: `error{code:"not_found"}`, no stream.
        conn.handleText(#"{"type":"attach","target":"%missing","streamId":1,"cols":80,"rows":24}"#)
        XCTAssertTrue(texts.last!.contains(#""code":"not_found""#))
        XCTAssertFalse(texts.contains { $0.contains(#""type":"attached""#) && $0.contains(#""streamId":1"#) })

        // The client has no way to know stream 1 never existed, so it keeps
        // using it exactly as if it had.
        conn.handleBinary(streamId: 1, Data("into the void\n".utf8))
        conn.handleText(#"{"type":"resize","streamId":1,"cols":100,"rows":40}"#)
        conn.handleText(#"{"type":"detach","streamId":1}"#)

        XCTAssertEqual(closeRequests, 0, "one failed attach must not drop the socket")
        XCTAssertFalse(texts.contains { $0.contains(#""code":"protocol""#) })
        XCTAssertEqual(session.gridForTesting().cols, 90)
        conn.handleBinary(streamId: 0, Data("survivor\n".utf8))
        waitUntil("the other pane still echoes") { self.output(on: 0).contains("survivor") }
    }

    /// A socket dropping (phone locks, tab closes) must hand every pane it
    /// held back to the local app — not just whichever stream happened to be
    /// attached last.
    func testClosedRestoresEveryStreamsLocalGrid() throws {
        session.setLocalGrid(cols: 200, rows: 50)
        session2.setLocalGrid(cols: 201, rows: 51)
        session3.setLocalGrid(cols: 202, rows: 52)
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"attach","target":"%2","streamId":1,"cols":80,"rows":24}"#)
        conn.handleText(#"{"type":"attach","target":"%3","streamId":2,"cols":70,"rows":20}"#)
        XCTAssertEqual(session.gridForTesting().cols, 90)
        XCTAssertEqual(session2.gridForTesting().cols, 80)
        XCTAssertEqual(session3.gridForTesting().cols, 70)

        conn.closed()
        XCTAssertEqual(session.gridForTesting().cols, 200)
        XCTAssertEqual(session2.gridForTesting().cols, 201)
        XCTAssertEqual(session3.gridForTesting().cols, 202)
    }

    /// A shell exiting closes exactly one pane, so exactly one stream is
    /// told — the others are still live and must not be torn down in the
    /// browser.
    func testSessionExitNotifiesOnlyTheStreamsBoundToIt() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"attach","target":"%2","streamId":1,"cols":80,"rows":24}"#)

        session2.terminate()
        waitUntil("exited for stream 1") {
            self.texts.contains { $0.contains(#""streamId":1"#) && $0.contains(#""type":"exited""#) }
        }
        XCTAssertFalse(texts.contains {
            $0.contains(#""streamId":0"#) && $0.contains(#""type":"exited""#)
        }, "a live pane's stream was told its shell exited")

        // The surviving stream keeps working.
        conn.handleBinary(streamId: 0, Data("survivor\n".utf8))
        waitUntil("stream 0 still echoes") { self.output(on: 0).contains("survivor") }
    }

    /// The same pane may be shown twice in one browser (e.g. two views of a
    /// build log) as long as each view uses its own stream id.
    func testSameSessionOnTwoStreamsOfOneConnection() throws {
        session.setLocalGrid(cols: 200, rows: 50)
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"attach","target":"%1","streamId":1,"cols":80,"rows":24}"#)
        XCTAssertFalse(texts.contains { $0.contains(#""type":"error""#) })
        // Most recent attach wins the grid, as with two connections.
        XCTAssertEqual(session.gridForTesting().cols, 80)

        // Detaching one view must NOT hand the pane back to the local app —
        // the other view is still attached to it.
        conn.handleText(#"{"type":"detach","streamId":1}"#)
        XCTAssertNotEqual(session.gridForTesting().cols, 200,
                          "the pane reverted to its local grid while a stream was still attached")
        conn.handleBinary(streamId: 0, Data("two-views\n".utf8))
        waitUntil("the surviving view still streams") {
            self.output(on: 0).contains("two-views")
        }

        conn.handleText(#"{"type":"detach","streamId":0}"#)
        XCTAssertEqual(session.gridForTesting().cols, 200)
    }

    /// Two clients attached to the same pane must not fight over the grid:
    /// only the most recent attacher's detach should revert it.
    func testLastWriterWinsOnDetach() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        XCTAssertEqual(session.gridForTesting().cols, 90)

        var texts2: [String] = []
        let conn2 = broker.open(host: "test2",
                                sendText: { texts2.append($0) },
                                sendBinary: { _, _ in })
        conn2.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        conn2.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":100,"rows":40}"#)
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
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        XCTAssertEqual(session.gridForTesting().cols, 90)

        var texts2: [String] = []
        let conn2 = broker.open(host: "test2",
                                sendText: { texts2.append($0) },
                                sendBinary: { _, _ in })
        conn2.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        conn2.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":100,"rows":40}"#)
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
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)

        var texts2: [String] = []
        let conn2 = broker.open(host: "test2",
                                sendText: { texts2.append($0) },
                                sendBinary: { _, _ in })
        conn2.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        conn2.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":100,"rows":40}"#)
        XCTAssertEqual(session.gridForTesting().cols, 100)

        // conn (the earlier attacher) resizes: the pty follows it, so conn
        // is now the writer.
        conn.handleText(#"{"type":"resize","streamId":0,"cols":70,"rows":20}"#)
        XCTAssertEqual(session.gridForTesting().cols, 70)

        // conn detaches. conn2 is the only client left, so the pty must be
        // handed back to conn2's grid — not stranded at conn's 70x20.
        conn.closed()
        XCTAssertEqual(session.gridForTesting().cols, 100)
        XCTAssertEqual(session.gridForTesting().rows, 40)

        conn2.closed()
        XCTAssertNotEqual(session.gridForTesting().cols, 100)
    }

    /// Out-of-range grids from an authenticated but remote peer are clamped
    /// before they ever reach `TIOCSWINSZ`.
    func testGridDimensionsAreClamped() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":0,"rows":0}"#)
        XCTAssertEqual(session.gridForTesting().cols, 1)
        XCTAssertEqual(session.gridForTesting().rows, 1)

        conn.handleText(#"{"type":"resize","streamId":0,"cols":65535,"rows":65535}"#)
        XCTAssertEqual(session.gridForTesting().cols, 1000)
        XCTAssertEqual(session.gridForTesting().rows, 1000)
    }

    // MARK: - attach ack / replay ordering

    /// One ordered log of everything sent to a client — separate text and
    /// binary arrays can't express interleaving, which is the whole property
    /// under test.
    private enum Frame {
        case text(String)
        case binary(stream: UInt8, data: Data)
    }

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
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#)
        conn.handleBinary(streamId: 0, Data("scrollback-marker\n".utf8))
        waitUntil("the ring to receive output") {
            self.output(on: 0).contains("scrollback-marker")
        }
        conn.closed()

        let lock = NSLock()
        var log: [Frame] = []
        let observer = broker.open(
            host: "observer",
            sendText: { lock.lock(); log.append(.text($0)); lock.unlock() },
            sendBinary: { lock.lock(); log.append(.binary(stream: $0, data: $1)); lock.unlock() })
        observer.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        observer.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#)

        lock.lock()
        let frames = log
        lock.unlock()
        assertAckPrecedesReplay(frames, stream: 0, marker: "scrollback-marker")
    }

    /// The same ordering guarantee, per stream, on a connection that already
    /// has a live stream: attaching a second pane must not let its replay
    /// escape ahead of its own ack just because the connection was already
    /// streaming. Each attach gets its own `ReplayGate`.
    func testEachStreamsAckPrecedesItsOwnReplay() throws {
        // Seed %2's ring through a throwaway connection.
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%2","streamId":0,"cols":80,"rows":24}"#)
        conn.handleBinary(streamId: 0, Data("second-pane-marker\n".utf8))
        waitUntil("%2's ring to receive output") {
            self.output(on: 0).contains("second-pane-marker")
        }
        conn.closed()

        let lock = NSLock()
        var log: [Frame] = []
        let observer = broker.open(
            host: "observer",
            sendText: { lock.lock(); log.append(.text($0)); lock.unlock() },
            sendBinary: { lock.lock(); log.append(.binary(stream: $0, data: $1)); lock.unlock() })
        observer.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        // Stream 0 first, so the connection is already live when stream 1
        // attaches.
        observer.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#)
        observer.handleText(#"{"type":"attach","target":"%2","streamId":1,"cols":80,"rows":24}"#)

        lock.lock()
        let frames = log
        lock.unlock()
        assertAckPrecedesReplay(frames, stream: 1, marker: "second-pane-marker")
    }

    private func assertAckPrecedesReplay(_ frames: [Frame], stream: UInt8, marker: String,
                                         file: StaticString = #filePath, line: UInt = #line) {
        let ackIndex = frames.firstIndex {
            if case .text(let text) = $0 {
                return text.contains(#""type":"attached""#)
                    && text.contains(#""streamId":\#(stream)"#)
            }
            return false
        }
        let firstBinaryIndex = frames.firstIndex {
            if case .binary(let frameStream, _) = $0 { return frameStream == stream }
            return false
        }
        XCTAssertNotNil(ackIndex, "no attached ack was sent for stream \(stream)",
                        file: file, line: line)
        XCTAssertNotNil(firstBinaryIndex, "no replay bytes were sent on stream \(stream)",
                        file: file, line: line)
        guard let ackIndex, let firstBinaryIndex else { return }
        XCTAssertLessThan(ackIndex, firstBinaryIndex,
                          "replay bytes preceded the attached ack — the client's "
                            + "attach gate will discard the scrollback",
                          file: file, line: line)

        // And the replay itself must actually carry the ring contents.
        let replayed = frames.contains {
            if case .binary(let frameStream, let data) = $0 {
                return frameStream == stream
                    && String(decoding: data, as: UTF8.self).contains(marker)
            }
            return false
        }
        XCTAssertTrue(replayed, "attach did not replay stream \(stream)'s ring",
                      file: file, line: line)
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
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)

        var texts2: [String] = []
        let conn2 = broker.open(host: "test2",
                                sendText: { texts2.append($0) },
                                sendBinary: { _, _ in })
        conn2.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        // A different stream id on the other connection: stream ids are
        // per-connection, so the exit fan-out must address each one's own.
        conn2.handleText(#"{"type":"attach","target":"%1","streamId":4,"cols":100,"rows":40}"#)

        session.terminate()
        waitUntil("both connections told their pane exited") {
            self.texts.contains { $0.contains(#""streamId":0"#) && $0.contains(#""type":"exited""#) }
                && texts2.contains {
                    $0.contains(#""streamId":4"#) && $0.contains(#""type":"exited""#)
                }
        }
    }

    // MARK: - Client facts (leader key, edge)

    /// A broker configured like a differently-configured app would be, so
    /// the facts it ships can be told apart from the defaults. Nothing
    /// attaches to these, so their frames all arrive on the test thread
    /// (`main: { $0() }`) and need no lock.
    private func brokerWithFacts(leaderKey: String, edge: String) -> RemoteBroker {
        RemoteBroker(
            facade: RemoteFakeFacade(session: session, session2: session2, session3: session3),
            auth: auth, main: { $0() }, leaderKey: leaderKey, edge: edge)
    }

    func testHelloCarriesTheConfiguredLeaderKey() {
        var log: [String] = []
        let configured = brokerWithFacts(leaderKey: "ctrl+a", edge: "top")
        _ = configured.open(host: "facts", sendText: { log.append($0) },
                            sendBinary: { _, _ in })
        // The greeting also carries this build's optional verbs — see
        // `RemoteBroker.features`.
        XCTAssertEqual(
            log.first,
            #"{"features":["fs-read","fs-write","fs-put","split","rename","set-color","set-ratio"],"leaderKey":"ctrl+a","type":"hello","version":2}"#)
    }

    func testSessionsCarriesTheConfiguredEdge() throws {
        var log: [String] = []
        let configured = brokerWithFacts(leaderKey: "ctrl+b", edge: "bottom")
        let conn2 = configured.open(host: "facts", sendText: { log.append($0) },
                                    sendBinary: { _, _ in })
        conn2.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        guard let sessions = log.last(where: { $0.contains(#""type":"sessions""#) }) else {
            return XCTFail("no sessions push, got \(log)")
        }
        XCTAssertTrue(sessions.contains(#""edge":"bottom""#), sessions)
    }

    func testSessionsCarriesTheDefaultEdge() throws {
        try authGood()
        guard let sessions = texts.last(where: { $0.contains(#""type":"sessions""#) }) else {
            return XCTFail("no sessions push")
        }
        XCTAssertTrue(sessions.contains(#""edge":"top""#), sessions)
    }

    // MARK: - Grid suppression (resize policy)

    /// Showing the panel must hand every attached pane back to the desk at
    /// once — a per-session hop, but one call from the app.
    func testSuppressionFansOutToEveryAttachedSession() throws {
        session.setLocalGrid(cols: 200, rows: 50)
        session2.setLocalGrid(cols: 201, rows: 51)
        session3.setLocalGrid(cols: 202, rows: 52)
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        conn.handleText(#"{"type":"attach","target":"%2","streamId":1,"cols":80,"rows":24}"#)
        conn.handleText(#"{"type":"attach","target":"%3","streamId":2,"cols":70,"rows":20}"#)

        broker.setRemoteGridSuppressed(true)
        XCTAssertEqual(session.gridForTesting().cols, 200)
        XCTAssertEqual(session2.gridForTesting().cols, 201)
        XCTAssertEqual(session3.gridForTesting().cols, 202)

        broker.setRemoteGridSuppressed(false)
        XCTAssertEqual(session.gridForTesting().cols, 90)
        XCTAssertEqual(session2.gridForTesting().cols, 80)
        XCTAssertEqual(session3.gridForTesting().cols, 70)
    }

    /// The iPad attaching while the user is at the desk is the whole bug:
    /// the attach must not reflow a pane he is looking at.
    func testAttachWhileSuppressedDoesNotReflowThePane() throws {
        session.setLocalGrid(cols: 200, rows: 50)
        broker.setRemoteGridSuppressed(true)
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        XCTAssertEqual(session.gridForTesting().cols, 200)
        // …and the grid it asked for is honoured once the panel hides.
        broker.setRemoteGridSuppressed(false)
        XCTAssertEqual(session.gridForTesting().cols, 90)
    }

    /// A `resize` arriving while the panel is up is recorded, not applied.
    func testResizeWhileSuppressedIsHeldUntilThePanelHides() throws {
        session.setLocalGrid(cols: 200, rows: 50)
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        broker.setRemoteGridSuppressed(true)
        conn.handleText(#"{"type":"resize","streamId":0,"cols":60,"rows":20}"#)
        XCTAssertEqual(session.gridForTesting().cols, 200)
        broker.setRemoteGridSuppressed(false)
        XCTAssertEqual(session.gridForTesting().cols, 60)
    }
}

// MARK: - hide-on-attach

extension RemoteBrokerTests {
    /// A panel left showing on an unattended desk pins every pane to the
    /// desktop's grid under the default resize policy, so an arriving client
    /// asks for it to be hidden — this is what makes a browser refresh come
    /// back to a layout sized for the browser.
    func testAttachHidesAPanelThatIsShowing() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        let session2 = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        let session3 = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate(); session2.terminate(); session3.terminate() }
        let facade = RemoteFakeFacade(session: session, session2: session2, session3: session3)
        facade.panelVisibleValue = true
        let broker = RemoteBroker(facade: facade, auth: auth, main: { $0() })
        let conn = broker.open(host: "test", sendText: { _ in }, sendBinary: { _, _ in })
        conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#)
        XCTAssertEqual(facade.panelVisibleCalls, [false])
        XCTAssertFalse(facade.panelVisibleValue)
    }

    /// The common case — the panel is already away — must cost nothing, so
    /// it doesn't churn visibility state or the policy that keys off it.
    func testAttachLeavesAnAlreadyHiddenPanelAlone() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        let session2 = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        let session3 = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate(); session2.terminate(); session3.terminate() }
        let facade = RemoteFakeFacade(session: session, session2: session2, session3: session3)
        facade.panelVisibleValue = false
        let broker = RemoteBroker(facade: facade, auth: auth, main: { $0() })
        let conn = broker.open(host: "test", sendText: { _ in }, sendBinary: { _, _ in })
        conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#)
        XCTAssertEqual(facade.panelVisibleCalls, [])
    }

    /// Turned off, a client never touches the desktop panel however it
    /// attaches — the escape hatch for someone who wants the panel to stay
    /// exactly where they left it.
    func testHideOnAttachCanBeTurnedOff() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        let session2 = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        let session3 = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate(); session2.terminate(); session3.terminate() }
        let facade = RemoteFakeFacade(session: session, session2: session2, session3: session3)
        facade.panelVisibleValue = true
        let broker = RemoteBroker(facade: facade, auth: auth, main: { $0() })
        broker.setHidePanelOnAttach(false)
        let conn = broker.open(host: "test", sendText: { _ in }, sendBinary: { _, _ in })
        conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        conn.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#)
        XCTAssertEqual(facade.panelVisibleCalls, [])
        XCTAssertTrue(facade.panelVisibleValue)
    }
}
