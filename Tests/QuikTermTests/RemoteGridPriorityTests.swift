import XCTest
import QuikTermControl
@testable import QuikTermCore

/// AppFacade stub with a single real pty behind "%1", which is all the
/// grid-priority rules need: they are about who owns one pane's winsize.
private final class GridPriorityFakeFacade: AppFacade {
    let session: PtySession
    init(session: PtySession) { self.session = session }

    func appVersion() -> String { "test" }
    func listTabs() -> [TabInfo] {
        [TabInfo(id: "@1", position: 1, title: "t", active: true,
                 panes: [PaneInfo(id: "%1", name: nil, pwd: nil, busy: false,
                                  focused: true, width: 100, height: 100)])]
    }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) { ("@2", "%2") }
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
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
    func after(_ seconds: Double, _ work: @escaping () -> Void) { work() }
    func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
        switch target {
        case nil, "%1": return .success(session)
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
    func openBrowser(url: String) -> ControlFailure? { .init(code: .badRequest, message: "unused") }
    func browserURL(target: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }
    var panelVisibleValue = false
    func panelVisible() -> Bool { panelVisibleValue }
    func setPanelVisible(_ visible: Bool) { panelVisibleValue = visible }
}

/// `gridPriority` on `attach`: a client that says its pane is a full-size
/// desktop pane, not a phone, and therefore wants to own the pty's grid.
///
/// The policy interaction is the whole point of the feature, so every
/// `[remote] resize_policy` value gets its own case here:
///   - `remote_wins`  — priority is irrelevant; the remote already wins.
///   - `hidden_only`  — a priority client bypasses suppression.
///   - `local_wins`   — priority is ignored; the desktop always wins.
///
/// The local grid is set to a known 100x30 in the harness so "suppressed"
/// can be asserted as "the pty is at the *local* grid" rather than merely
/// "not at the remote one" — 80x24 (a fresh pty) would satisfy the weaker
/// form by accident.
final class RemoteGridPriorityTests: XCTestCase {
    private var auth: RemoteAuth!

    /// Frames the broker sent, and close requests it made. Locked because
    /// `PtySession` sinks fire on the session's own private queue while the
    /// test thread reads these.
    private let logLock = NSLock()
    private var textLog: [String] = []
    private var closeRequests = 0

    private var texts: [String] {
        logLock.lock(); defer { logLock.unlock() }
        return textLog
    }
    private var closes: Int {
        logLock.lock(); defer { logLock.unlock() }
        return closeRequests
    }

    override func setUpWithError() throws {
        let tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-gridprio-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)
        textLog = []
        closeRequests = 0
        addTeardownBlock { try? FileManager.default.removeItem(at: tokenURL) }
    }

    /// A broker under `policy` with one authed connection and a real pty
    /// (`/bin/cat`, as `PtySessionRelayTests` does) sitting at a local
    /// 100x30 grid.
    private func brokerWithSession(
        policy: RemoteConfig.ResizePolicy
    ) throws -> (broker: RemoteBroker, session: PtySession, client: RemoteBroker.Connection) {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        addTeardownBlock { session.terminate() }
        session.setLocalGrid(cols: 100, rows: 30)
        let facade = GridPriorityFakeFacade(session: session)
        let broker = RemoteBroker(facade: facade, auth: auth, main: { $0() },
                                  resizePolicy: policy)
        let client = broker.open(
            host: "test",
            sendText: { [logLock] text in
                logLock.lock(); self.textLog.append(text); logLock.unlock()
            },
            sendBinary: { _, _ in },
            close: { [logLock] in
                logLock.lock(); self.closeRequests += 1; logLock.unlock()
            })
        client.handleText(RemoteClientMessage.auth(token: try auth.token()).encoded())
        return (broker, session, client)
    }

    private func attach(_ client: RemoteBroker.Connection, streamId: UInt8 = 0,
                        cols: UInt16 = 200, rows: UInt16 = 60, priority: Bool) {
        client.handleText(RemoteClientMessage.attach(target: "%1", streamId: streamId,
                                                     cols: cols, rows: rows,
                                                     gridPriority: priority).encoded())
    }

    private func assertGrid(_ session: PtySession, cols: UInt16, rows: UInt16,
                            _ message: String = "",
                            file: StaticString = #filePath, line: UInt = #line) {
        let grid = session.gridForTesting()
        XCTAssertEqual(grid.cols, cols, message, file: file, line: line)
        XCTAssertEqual(grid.rows, rows, message, file: file, line: line)
    }

    // MARK: - hidden_only (the default)

    /// The default `hidden_only` policy suppresses a plain client while the
    /// panel is visible — the behaviour that protects whoever is at the
    /// peer's desk. Unchanged by this feature.
    func testPlainClientIsStillSuppressedWhenThePanelIsVisible() throws {
        let (broker, session, client) = try brokerWithSession(policy: .hiddenOnly)
        broker.setRemoteGridSuppressed(true)   // panel on screen
        attach(client, priority: false)
        assertGrid(session, cols: 100, rows: 30, "a plain client must not reflow a visible panel")
    }

    func testPriorityClientBypassesHiddenOnlySuppression() throws {
        let (broker, session, client) = try brokerWithSession(policy: .hiddenOnly)
        broker.setRemoteGridSuppressed(true)
        attach(client, priority: true)
        assertGrid(session, cols: 200, rows: 60)
    }

    /// Suppression that arrives *after* the attach takes the fan-out path
    /// (`RemoteBroker.setRemoteGridSuppressed`), which is a different code
    /// path from the one the attach itself runs — both must honour priority.
    func testPriorityClientSurvivesSuppressionArrivingLater() throws {
        let (broker, session, client) = try brokerWithSession(policy: .hiddenOnly)
        attach(client, priority: true)
        assertGrid(session, cols: 200, rows: 60)
        broker.setRemoteGridSuppressed(true)   // panel shown while attached
        assertGrid(session, cols: 200, rows: 60, "the panel appearing must not evict a priority client")
    }

    /// A priority client keeps its grid across a `resize`, which reaches the
    /// pty through `setRemoteGrid` and would be thrown away by a stale
    /// suppression flag.
    func testPriorityClientCanStillResizeWhileThePanelIsVisible() throws {
        let (broker, session, client) = try brokerWithSession(policy: .hiddenOnly)
        broker.setRemoteGridSuppressed(true)
        attach(client, priority: true)
        client.handleText(RemoteClientMessage.resize(streamId: 0, cols: 150, rows: 45).encoded())
        assertGrid(session, cols: 150, rows: 45)
    }

    /// Detaching the last priority client hands suppression back.
    func testSuppressionReturnsWhenThePriorityClientDetaches() throws {
        let (broker, session, client) = try brokerWithSession(policy: .hiddenOnly)
        broker.setRemoteGridSuppressed(true)
        attach(client, priority: true)
        assertGrid(session, cols: 200, rows: 60)
        client.handleText(RemoteClientMessage.detach(streamId: 0).encoded())
        assertGrid(session, cols: 100, rows: 30)
    }

    /// Two clients on one pane: the priority one exempts the pane while it is
    /// attached, and the plain one that outlives it does NOT inherit the
    /// exemption — otherwise a phone would keep reflowing the desk forever
    /// because a desktop peer once attached.
    func testAPlainClientDoesNotInheritAPriorityClientsExemption() throws {
        let (broker, session, priorityClient) = try brokerWithSession(policy: .hiddenOnly)
        let plain = broker.open(host: "plain", sendText: { _ in }, sendBinary: { _, _ in })
        plain.handleText(RemoteClientMessage.auth(token: try auth.token()).encoded())
        broker.setRemoteGridSuppressed(true)

        attach(plain, cols: 90, rows: 25, priority: false)
        assertGrid(session, cols: 100, rows: 30, "the plain client alone is suppressed")

        attach(priorityClient, priority: true)
        assertGrid(session, cols: 200, rows: 60, "the priority client exempts the pane")

        priorityClient.handleText(RemoteClientMessage.detach(streamId: 0).encoded())
        assertGrid(session, cols: 100, rows: 30,
                   "with only the plain client left, suppression must return")
    }

    /// One connection showing the same pane on two streams — one claiming
    /// the grid, one not. The broker's per-session bookkeeping is keyed by
    /// *connection*, so the two have to collapse to a single answer:
    /// "any stream claims it" while both are open, and re-stated from what
    /// is left when the claiming one closes. Closing a stream that leaves
    /// another behind takes the early-return path in `Connection.detach`,
    /// which never reaches `detachTracking` at all.
    func testTwoStreamsOnOnePaneCollapseToAnyClaim() throws {
        let (broker, session, client) = try brokerWithSession(policy: .hiddenOnly)
        broker.setRemoteGridSuppressed(true)

        attach(client, streamId: 0, cols: 90, rows: 25, priority: false)
        assertGrid(session, cols: 100, rows: 30, "the plain stream alone is suppressed")

        attach(client, streamId: 1, cols: 200, rows: 60, priority: true)
        assertGrid(session, cols: 200, rows: 60, "the priority stream exempts the pane")

        client.handleText(RemoteClientMessage.detach(streamId: 1).encoded())
        assertGrid(session, cols: 100, rows: 30,
                   "the plain stream that remains must not keep the exemption")
    }

    /// DOCUMENTS EXISTING BEHAVIOUR — the exemption is per-PANE, not per-
    /// connection, and this test exists so the next person meets that as a
    /// decision rather than a surprise.
    ///
    /// While a priority client holds a pane, a *plain* client attaching to
    /// the same pane also gets its grid applied, even with the panel up. It
    /// is riding the exemption the priority client earned.
    ///
    /// That is inherent, not an oversight: a pty has exactly one winsize, so
    /// "this pane is exempt" is the only granularity available — there is no
    /// second grid to give the plain client. The alternative (suppress on
    /// behalf of the plain client) would be strictly worse: it would evict
    /// the priority client that legitimately owns the pane.
    ///
    /// It is also bounded. It requires an authenticated client to attach to
    /// the very pane a priority client already holds; it cannot reach any
    /// other pane; and `local_wins` still refuses everyone (asserted below),
    /// so the setting that promises "the desktop always wins" is unaffected.
    func testAPlainClientSharingAPaneRidesThePriorityExemption() throws {
        let (broker, session, priorityClient) = try brokerWithSession(policy: .hiddenOnly)
        let plain = broker.open(host: "plain", sendText: { _ in }, sendBinary: { _, _ in })
        plain.handleText(RemoteClientMessage.auth(token: try auth.token()).encoded())
        broker.setRemoteGridSuppressed(true)

        attach(priorityClient, priority: true)
        assertGrid(session, cols: 200, rows: 60)

        // The pane is exempt, so the plain client's grid lands too.
        attach(plain, cols: 90, rows: 25, priority: false)
        assertGrid(session, cols: 90, rows: 25,
                   "a plain client on an exempt pane shares the exemption")

        // Scope check: it does NOT extend past the pane the priority client
        // holds. Once that client leaves, the plain one is suppressed again.
        priorityClient.handleText(RemoteClientMessage.detach(streamId: 0).encoded())
        assertGrid(session, cols: 100, rows: 30)
    }

    /// …and the same sharing under `local_wins` gets nobody anything, which
    /// is what bounds the behaviour above.
    func testLocalWinsRefusesBothClientsOnASharedPane() throws {
        let (broker, session, priorityClient) = try brokerWithSession(policy: .localWins)
        let plain = broker.open(host: "plain", sendText: { _ in }, sendBinary: { _, _ in })
        plain.handleText(RemoteClientMessage.auth(token: try auth.token()).encoded())
        broker.setRemoteGridSuppressed(true)

        attach(priorityClient, priority: true)
        attach(plain, cols: 90, rows: 25, priority: false)
        assertGrid(session, cols: 100, rows: 30, "local_wins means the desktop always wins")
    }

    // MARK: - local_wins

    /// `local_wins` means the desktop always wins, and must keep meaning it.
    ///
    /// This is the load-bearing case: `local_wins` reaches `PtySession`
    /// through the very same `remoteGridSuppressed` flag that `hidden_only`
    /// uses (`ResizePolicy.suppressesRemoteGrid` returns `true`
    /// unconditionally for it), so a priority exemption that does not check
    /// the policy would silently defeat this setting.
    func testLocalWinsIgnoresPriority() throws {
        let (broker, session, client) = try brokerWithSession(policy: .localWins)
        broker.setRemoteGridSuppressed(true)
        attach(client, priority: true)
        assertGrid(session, cols: 100, rows: 30, "local_wins must ignore gridPriority")
    }

    /// The fan-out path under `local_wins` too: a priority client attached
    /// before the flag arrives must still be overridden by it.
    func testLocalWinsIgnoresPriorityWhenSuppressionArrivesLater() throws {
        let (broker, session, client) = try brokerWithSession(policy: .localWins)
        attach(client, priority: true)
        broker.setRemoteGridSuppressed(true)
        assertGrid(session, cols: 100, rows: 30, "local_wins must ignore gridPriority")
    }

    // MARK: - remote_wins

    /// Under `remote_wins` nothing is ever suppressed, so priority changes
    /// nothing — both kinds of client own the grid.
    func testRemoteWinsGivesEveryClientTheGrid() throws {
        let (broker, session, client) = try brokerWithSession(policy: .remoteWins)
        // What AppDelegate feeds a remote_wins broker, panel visible or not.
        broker.setRemoteGridSuppressed(false)
        attach(client, priority: false)
        assertGrid(session, cols: 200, rows: 60)
        client.handleText(RemoteClientMessage.detach(streamId: 0).encoded())

        attach(client, streamId: 1, cols: 210, rows: 61, priority: true)
        assertGrid(session, cols: 210, rows: 61)
    }

    // MARK: - Codec (additive protocol)

    /// Omitting the field is today's behaviour — the additive-protocol
    /// contract, so an older client keeps working against a new peer.
    func testMissingFieldDecodesAsNonPriority() {
        let decoded = RemoteClientMessage.decode(
            #"{"cols":80,"rows":24,"streamId":0,"target":"%1","type":"attach"}"#)
        XCTAssertEqual(decoded, .attach(target: "%1", streamId: 0, cols: 80,
                                        rows: 24, gridPriority: false))
    }

    /// Every JSON value a peer could put under this key — of ANY type —
    /// that is not the exact string `"client"`.
    ///
    /// The field is a string so a later build can add priority tiers without
    /// another field, but that must not make a wrong-typed value fatal: an
    /// optional protocol addition has to be ignorable, or a mixed-version
    /// peer pair breaks instead of degrading. A bool is the likely mistake,
    /// since semantically that is what the field is.
    ///
    /// Every one of these must produce a valid non-priority `.attach` — not
    /// nil, which `handleText` would turn into `error{code:"protocol"}` and
    /// a closed connection. Case-sensitive: `"Client"` is not `"client"`.
    private static let nonPriorityValues = [
        // Wrong types — the additive-protocol cases.
        "true", "false", "1", "0", "3.5", "null", "[]", #"["client"]"#,
        #"{"tier":"client"}"#,
        // Right type, unrecognised value.
        #""tier2""#, #""""#, #""Client""#, #""none""#, #""CLIENT""#,
    ]

    func testEveryUnrecognisedValueDecodesAsNonPriority() {
        for value in Self.nonPriorityValues {
            let json = #"{"cols":80,"rows":24,"streamId":0,"target":"%1","#
                + #""type":"attach","gridPriority":"# + value + "}"
            XCTAssertEqual(RemoteClientMessage.decode(json),
                           .attach(target: "%1", streamId: 0, cols: 80, rows: 24,
                                   gridPriority: false),
                           "gridPriority:\(value) must decode as a plain attach")
        }
    }

    /// Leniency is scoped to `gridPriority` alone. The required fields keep
    /// failing closed on a wrong type exactly as they always have — this is
    /// the guard against the fix widening to the rest of the message.
    func testTheOtherFieldsStillFailClosed() {
        XCTAssertNil(RemoteClientMessage.decode(
            #"{"type":"attach","target":"%1","streamId":0,"cols":"80","rows":24}"#))
        XCTAssertNil(RemoteClientMessage.decode(
            #"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":true}"#))
        XCTAssertNil(RemoteClientMessage.decode(
            #"{"type":"attach","target":"%1","streamId":"0","cols":80,"rows":24}"#))
        XCTAssertNil(RemoteClientMessage.decode(
            #"{"type":"attach","target":7,"streamId":0,"cols":80,"rows":24}"#))
    }

    /// Decoding to non-nil is only half of it: the requirement is that the
    /// CONNECTION survives. A rejected message reaches the client as
    /// `error{code:"protocol"}` and a close request, so this asserts on the
    /// broker's actual output — no error frame, no close, an `attached` ack,
    /// and the attach honoured as non-priority (suppressed, since the panel
    /// is up under `hidden_only`).
    func testAWrongTypedGridPriorityDoesNotCloseTheConnection() throws {
        for value in Self.nonPriorityValues {
            let (broker, session, client) = try brokerWithSession(policy: .hiddenOnly)
            broker.setRemoteGridSuppressed(true)
            logLock.lock(); textLog = []; closeRequests = 0; logLock.unlock()

            client.handleText(#"{"type":"attach","target":"%1","streamId":0,"#
                + #""cols":200,"rows":60,"gridPriority":"# + value + "}")

            XCTAssertEqual(closes, 0, "gridPriority:\(value) closed the connection")
            XCTAssertFalse(texts.contains { $0.contains(#""type":"error""#) },
                           "gridPriority:\(value) produced \(texts)")
            XCTAssertTrue(texts.contains { $0.contains(#""type":"attached""#) },
                          "gridPriority:\(value) never attached: \(texts)")
            assertGrid(session, cols: 100, rows: 30,
                       "gridPriority:\(value) must attach as non-priority")
        }
    }

    /// The other side of the same coin: `"client"` still grants priority and
    /// an absent field still doesn't, both over a live connection.
    func testTheRecognisedAndAbsentFormsStillBehaveOverTheWire() throws {
        let (brokerA, sessionA, clientA) = try brokerWithSession(policy: .hiddenOnly)
        brokerA.setRemoteGridSuppressed(true)
        clientA.handleText(#"{"type":"attach","target":"%1","streamId":0,"#
            + #""cols":200,"rows":60,"gridPriority":"client"}"#)
        assertGrid(sessionA, cols: 200, rows: 60, #""client" must still grant priority"#)

        let (brokerB, sessionB, clientB) = try brokerWithSession(policy: .hiddenOnly)
        brokerB.setRemoteGridSuppressed(true)
        clientB.handleText(#"{"type":"attach","target":"%1","streamId":0,"cols":200,"rows":60}"#)
        assertGrid(sessionB, cols: 100, rows: 30, "an absent field must still be non-priority")
    }

    /// A priority attach is on the wire as `"client"`, and a plain one omits
    /// the key entirely so the bytes an old peer sees are unchanged.
    func testEncodingIsAdditive() {
        XCTAssertEqual(
            RemoteClientMessage.attach(target: "%1", streamId: 0, cols: 80, rows: 24,
                                       gridPriority: true).encoded(),
            #"{"cols":80,"gridPriority":"client","rows":24,"streamId":0,"target":"%1","type":"attach"}"#)
        XCTAssertEqual(
            RemoteClientMessage.attach(target: "%1", streamId: 0, cols: 80, rows: 24,
                                       gridPriority: false).encoded(),
            #"{"cols":80,"rows":24,"streamId":0,"target":"%1","type":"attach"}"#)
    }

    func testPriorityAttachRoundTrips() {
        let message = RemoteClientMessage.attach(target: "%1", streamId: 3, cols: 80,
                                                 rows: 24, gridPriority: true)
        XCTAssertEqual(RemoteClientMessage.decode(message.encoded()), message)
    }
}
