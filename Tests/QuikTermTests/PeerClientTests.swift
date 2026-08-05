import XCTest
import Network
import QuikTermControl
@testable import QuikTermCore

/// AppFacade stub for the peer-client tests. Deliberately a private copy
/// rather than a shared helper, matching every other Remote* suite in this
/// target (`ServerFakeFacade`, `GridPriorityFakeFacade`, …): each file owns
/// its own so concurrent edits to one suite can't break another.
private final class PeerFakeFacade: AppFacade {
    let session: PtySession
    /// A genuinely different pty behind "%2", so stream multiplexing is
    /// observable at all.
    let session2: PtySession
    init(session: PtySession, session2: PtySession) {
        self.session = session
        self.session2 = session2
    }

    func appVersion() -> String { "test" }
    func listTabs() -> [TabInfo] {
        [TabInfo(id: "@1", position: 1, title: "t", active: true,
                 panes: [PaneInfo(id: "%1", name: nil, pwd: nil, busy: false,
                                  focused: true, width: 100, height: 100),
                         PaneInfo(id: "%2", name: nil, pwd: nil, busy: false,
                                  focused: false, width: 100, height: 100)])]
    }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) { ("@2", "%2") }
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
        switch target {
        case nil, "%1": return .success(session)
        case "%2": return .success(session2)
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

/// Manual clock, so backoff is asserted rather than slept through.
///
/// Named `PeerManualScheduler`, not the brief's `ManualScheduler`: that name
/// is already taken by an *internal* (not `private`) class in
/// `ControlRouterTests.swift` in this same test target, and redeclaring it
/// would be a compile error. Also lock-guarded, which the brief's sketch was
/// not — `after` is called from PeerClient's own serial queue while the test
/// thread reads `delays`, so an unsynchronized array is a genuine data race
/// (and TSan-visible), not a theoretical one.
private final class PeerManualScheduler: ControlScheduling {
    private let lock = NSLock()
    private var storedDelays: [Double] = []
    private var pending: [() -> Void] = []

    var delays: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return storedDelays
    }
    var scheduledCount: Int { delays.count }

    func after(_ seconds: Double, _ work: @escaping () -> Void) {
        lock.lock()
        storedDelays.append(seconds)
        pending.append(work)
        lock.unlock()
    }

    /// Runs the oldest pending item outside the lock — the work re-enters
    /// `after` on the client's queue, so holding the lock across it could
    /// deadlock.
    @discardableResult
    func fireNext() -> Bool {
        lock.lock()
        guard !pending.isEmpty else { lock.unlock(); return false }
        let work = pending.removeFirst()
        lock.unlock()
        work()
        return true
    }
}

/// Manual network path, so "the tailnet came back" is an event a test can
/// produce.
///
/// `fire()` deliberately works even after `cancel()`: the claim under test is
/// that the *client* ignores a returning path once it is refused, not merely
/// that nobody bothered to tell it. `cancelled` is asserted separately, as the
/// second half of the same guarantee.
private final class FakePathWatcher: NetworkPathWatching {
    var onPathSatisfied: (() -> Void)?

    private let lock = NSLock()
    private var _started = false
    private var _cancelled = false

    var started: Bool { lock.lock(); defer { lock.unlock() }; return _started }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }

    func start(queue: DispatchQueue) {
        lock.lock(); _started = true; lock.unlock()
    }

    func cancel() {
        lock.lock(); _cancelled = true; lock.unlock()
    }

    func firePathSatisfied() { onPathSatisfied?() }
}

/// A deliberately misbehaving WebSocket peer, for the handful of wire
/// conditions a real `RemoteServer` will not produce on demand.
///
/// This is NOT a substitute for the real-server tests below — those are what
/// exercise the handshake, masking and `RemoteAuth` end to end. It exists
/// only to make two otherwise-incidental behaviours deterministic: frames
/// that share a TCP read with the 101 response, and a frame that trips
/// `WebSocketFrameDecoder.failed`.
private final class StubPeer {
    enum Behaviour {
        /// The 101 response and two WebSocket frames in a SINGLE write, so
        /// they provably land in one TCP segment on loopback. A client that
        /// discards the bytes after `\r\n\r\n` sees neither frame.
        case coalescedFrames
        /// HTTP 401 instead of an upgrade.
        case unauthorized
        /// 101, then a fragmented control frame — RFC 6455 §5.5 forbids it
        /// and `WebSocketFrameDecoder` marks itself `failed`, permanently.
        case malformedFrame
        /// A perfectly valid 101 whose headers are larger than the client's
        /// 32 KB handshake cap. The cap exists to bound a peer that never
        /// sends `\r\n\r\n` at all; this one does, so the upgrade must
        /// succeed. See `testAnOversizeButTerminatedHandshakeIsAccepted`.
        case oversizeButTerminatedHandshake
        /// 101, then a binary frame with a ZERO-length payload (no stream
        /// id byte), then a well-formed one. The first names no pane and
        /// must be dropped; the second proves the guard did not simply
        /// break binary handling.
        case emptyBinaryFrame
    }

    private let behaviour: Behaviour
    private let listener: NWListener
    private let queue = DispatchQueue(label: "quikterm.peer-stub")
    private let lock = NSLock()
    private var open: [NWConnection] = []
    private var _accepted = 0

    /// A `var` (not a `let`) only so every stored property is initialized
    /// before `init` installs the connection handler, which captures `self`.
    private(set) var port: UInt16 = 0

    var acceptedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _accepted
    }

    init(behaviour: Behaviour) throws {
        self.behaviour = behaviour
        let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 0)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        self.listener = listener
        // Set BEFORE `start`: a listener started without a
        // newConnectionHandler drops whatever arrives before one is
        // installed, and the whole stub silently accepts nothing.
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        let deadline = Date().addingTimeInterval(5)
        while (listener.port?.rawValue ?? 0) == 0, Date() < deadline { usleep(20_000) }
        port = listener.port?.rawValue ?? 0
    }

    func stop() {
        listener.cancel()
        lock.lock()
        let connections = open
        open = []
        lock.unlock()
        connections.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        lock.lock()
        _accepted += 1
        open.append(connection)
        lock.unlock()
        var buffer = Data()
        var replied = false
        func read() {
            connection.receive(minimumIncompleteLength: 1,
                               maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
                guard let self else { return }
                if let data { buffer.append(data) }
                if !replied, let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    replied = true
                    self.reply(on: connection,
                               head: String(decoding: buffer[..<end.upperBound], as: UTF8.self))
                }
                if isComplete || error != nil { connection.cancel(); return }
                read()
            }
        }
        connection.start(queue: queue)
        read()
    }

    private func reply(on connection: NWConnection, head: String) {
        let key = head.split(separator: "\r\n")
            .first { $0.lowercased().hasPrefix("sec-websocket-key:") }
            .map { $0.dropFirst("sec-websocket-key:".count)
                .trimmingCharacters(in: .whitespaces) } ?? ""
        let upgrade = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(WebSocketCodec.acceptKey(key))\r\n\r\n"
        var out: Data
        switch behaviour {
        case .unauthorized:
            out = Data(("HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n"
                        + "Connection: close\r\n\r\n").utf8)
        case .coalescedFrames:
            out = Data(upgrade.utf8)
            out.append(WebSocketCodec.encodeFrame(
                .text, Data(RemoteServerMessage.hello(version: 2, leaderKey: "ctrl+b",
                                                      features: [])
                    .encoded().utf8)))
            out.append(WebSocketCodec.encodeFrame(
                .text, Data(RemoteServerMessage.authed.encoded().utf8)))
        case .malformedFrame:
            out = Data(upgrade.utf8)
            out.append(Data([0x09, 0x00])) // FIN=0, opcode=9 (ping), length 0
        case .oversizeButTerminatedHandshake:
            // 40 KB of padding header, comfortably past the client's 32 KB
            // cap, with the terminator still present and correct.
            let padded = upgrade.replacingOccurrences(
                of: "\r\n\r\n",
                with: "\r\nX-Padding: \(String(repeating: "p", count: 40 * 1024))\r\n\r\n")
            out = Data(padded.utf8)
            out.append(WebSocketCodec.encodeFrame(
                .text, Data(RemoteServerMessage.authed.encoded().utf8)))
        case .emptyBinaryFrame:
            out = Data(upgrade.utf8)
            out.append(WebSocketCodec.encodeFrame(.binary, Data()))
            out.append(WebSocketCodec.encodeFrame(.binary, Data([7, 0x68, 0x69])))
            // A text frame after both, purely as a sentinel: when this has
            // been delivered the two binary frames provably have been too,
            // so "onBinary fired once" is an assertion about a settled state
            // rather than a race against the next read.
            out.append(WebSocketCodec.encodeFrame(
                .text, Data(RemoteServerMessage.authed.encoded().utf8)))
        }
        connection.send(content: out, completion: .contentProcessed { _ in })
    }
}

/// Every test here points a real `PeerClient` at a real loopback
/// `RemoteServer` on an ephemeral port. A mocked peer would not exercise the
/// HTTP upgrade, client-side masking, or `RemoteAuth` — the three things
/// most likely to be wrong and the three a mock would happily fake.
final class PeerClientTests: XCTestCase {
    private var servers: [RemoteServer] = []
    private var ptys: [PtySession] = []
    private var tokenURL: URL?
    private var auth: RemoteAuth?
    private var facade: PeerFakeFacade?

    /// Copied from `RemoteServerTests.setUpWithError`, minus the static dir
    /// (no HTTP file serving is involved here). The ptys, the auth and the
    /// token file are held on the test case so they outlive the call and get
    /// cleaned up in `tearDown` — a local-only pty would deallocate and take
    /// the server's `muxSession` target with it.
    ///
    /// `port` is non-zero only for the one test that needs a peer to come
    /// *back* on the address a client is already retrying; that call reuses
    /// the same `RemoteAuth`, so the token stays valid across the restart.
    private func liveServer(port: UInt16 = 0) throws -> (RemoteServer, UInt16, String) {
        let auth: RemoteAuth
        if let existing = self.auth {
            auth = existing
        } else {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("qt-peer-token-\(UUID().uuidString)")
            tokenURL = url
            auth = RemoteAuth(tokenURL: url)
            self.auth = auth
        }
        let token = try auth.token()
        let facade: PeerFakeFacade
        if let existing = self.facade {
            facade = existing
        } else {
            let one = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
            let two = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
            ptys = [one, two]
            facade = PeerFakeFacade(session: one, session2: two)
            self.facade = facade
        }
        let server = RemoteServer(bind: "127.0.0.1", port: port, staticDir: nil,
                                  facade: facade, auth: auth)
        try server.start()
        servers.append(server)
        // NWListener readiness is async; boundPort appears when ready.
        let deadline = Date().addingTimeInterval(5)
        while server.boundPort == nil, Date() < deadline { usleep(50_000) }
        let bound = try XCTUnwrap(server.boundPort, "listener never became ready")
        return (server, bound, token)
    }

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
        facade = nil
        auth = nil
        ptys.forEach { $0.terminate() }
        ptys = []
        if let tokenURL { try? FileManager.default.removeItem(at: tokenURL) }
        tokenURL = nil
        super.tearDown()
    }

    // MARK: - Connect / auth

    func testConnectsAuthenticatesAndReceivesSessions() throws {
        let (server, port, token) = try liveServer()
        defer { server.stop() }
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)", token: token)
        let tabs = Locked<[TabInfo]>([])
        client.onMessage = { if case .sessions(let t, _) = $0 { tabs.set(t) } }
        client.start()
        defer { client.stop() }
        waitUntil("sessions push") { !tabs.value.isEmpty }
        XCTAssertEqual(tabs.value.first?.id, "@1", "an authed client is pushed sessions")
    }

    /// `.live` must not be published until the peer has actually said
    /// `authed` — a client that goes live on the TCP connect would let Task
    /// 11 start attaching streams the peer will answer with `unauthorized`.
    /// Asserted as an ordered event log rather than "live appears
    /// eventually", which would pass even if `.live` were emitted on connect.
    func testGoesLiveOnlyAfterAuthed() throws {
        let (server, port, token) = try liveServer()
        defer { server.stop() }
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)", token: token)
        let events = Locked<[String]>([])
        client.onStateChange = { state in events.with { $0.append("state:\(state)") } }
        client.onMessage = { message in
            switch message {
            case .hello: events.with { $0.append("msg:hello") }
            case .authed: events.with { $0.append("msg:authed") }
            default: break
            }
        }
        client.start()
        defer { client.stop() }
        waitUntil("live") { events.value.contains("state:live") }

        let log = events.value
        XCTAssertEqual(log.first, "state:connecting", "connecting is published first")
        let live = try XCTUnwrap(log.firstIndex(of: "state:live"))
        let authed = try XCTUnwrap(log.firstIndex(of: "msg:authed"))
        XCTAssertLessThan(authed, live, "live must follow authed, not precede it")
        // `hello` is the peer's very first frame and routinely shares a TCP
        // read with the 101 response. Seeing it here is what proves the
        // handshake parser feeds the post-header remainder to the frame
        // decoder instead of dropping it.
        XCTAssertTrue(log.contains("msg:hello"), "the peer's hello frame is not dropped")
        XCTAssertTrue(client.isLive)
    }

    /// A wrong token must NOT retry: `RemoteAuth` allows 3 failures per 300s
    /// per host, so backing off against a rotated token locks the user out of
    /// their own Mac for five minutes at a time.
    func testABadTokenRefusesWithoutRetrying() throws {
        let (server, port, _) = try liveServer()
        defer { server.stop() }
        let scheduler = PeerManualScheduler()
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)",
                                token: "definitely-wrong", scheduler: scheduler)
        let refused = Locked(false)
        let states = Locked<[String]>([])
        client.onStateChange = { state in
            states.with { $0.append("\(state)") }
            if case .refused = state { refused.set(true) }
        }
        client.start()
        defer { client.stop() }
        waitUntil("refusal") { refused.value }
        XCTAssertTrue(refused.value)
        XCTAssertFalse(client.isLive)
        XCTAssertEqual(scheduler.scheduledCount, 0, "auth failure must not schedule a retry")

        // The peer leaves a rejected connection open until its 10s auth
        // deadline, so the socket close arrives *after* the refusal. Settle
        // past the refusal and re-check: a client that treated that close as
        // a transport failure would schedule a retry here, and an assertion
        // taken only at the moment of refusal would never see it.
        pump(for: 0.75)
        XCTAssertEqual(scheduler.scheduledCount, 0,
                       "a socket close after a refusal must not resurrect the retry loop")
        XCTAssertFalse(states.value.contains { $0.contains("retrying") })
    }

    func testRefusalCarriesThePeersReason() throws {
        let (server, port, _) = try liveServer()
        defer { server.stop() }
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)",
                                token: "definitely-wrong",
                                scheduler: PeerManualScheduler())
        let reason = Locked<String?>(nil)
        client.onStateChange = { if case .refused(let why) = $0 { reason.set(why) } }
        client.start()
        defer { client.stop() }
        waitUntil("refusal") { reason.value != nil }
        XCTAssertEqual(reason.value, "invalid token")
    }

    // MARK: - Backoff

    /// A dead peer retries with growing delays, capped. Distinct from the
    /// auth path above on purpose: "it retried" alone would pass even if a
    /// rejected token retried too.
    func testTransportFailureBacksOffAndCaps() {
        let scheduler = PeerManualScheduler()
        // Port 1 has nothing listening; loopback answers RST immediately.
        let client = PeerClient(origin: "ws://127.0.0.1:1", token: "t",
                                scheduler: scheduler)
        let states = Locked<[String]>([])
        client.onStateChange = { state in states.with { $0.append("\(state)") } }
        client.start()
        defer { client.stop() }
        waitUntil("first retry scheduled") { scheduler.scheduledCount >= 1 }
        // Each fired retry reconnects, fails, and schedules the next one, so
        // wait for the count to actually grow rather than firing eight times
        // into a queue that is still empty.
        for step in 1...8 {
            scheduler.fireNext()
            waitUntil("retry \(step + 1) scheduled") { scheduler.scheduledCount >= step + 1 }
        }
        XCTAssertEqual(scheduler.delays, [1, 2, 4, 8, 16, 30, 30, 30, 30],
                       "1s doubling, capped at 30s")
        XCTAssertTrue(states.value.contains { $0.contains("retrying(after: 1.0)") })
        XCTAssertFalse(states.value.contains { $0.contains("refused") },
                       "a transport failure is not a refusal")
    }

    /// A peer whose address does not resolve — the tailnet is down, the Mac
    /// is asleep, the hostname is stale — parks `NWConnection` in `.waiting`
    /// **indefinitely**: no `.failed` state, and the pending `receive` never
    /// completes either (verified against Network.framework directly; a
    /// *refused* connection does complete the receive, which is why the
    /// loopback test above cannot cover this). Without treating `.waiting` as
    /// a failure, this client would sit in `.connecting` forever, never
    /// retrying and never telling the UI anything.
    ///
    /// `.invalid` is reserved by RFC 6761 and guaranteed not to resolve.
    func testAnUnresolvablePeerRetriesInsteadOfWaitingForever() {
        let scheduler = PeerManualScheduler()
        let client = PeerClient(origin: "ws://quikterm-no-such-peer.invalid:7677",
                                token: "t", scheduler: scheduler)
        let states = Locked<[String]>([])
        client.onStateChange = { state in states.with { $0.append("\(state)") } }
        client.start()
        defer { client.stop() }
        waitUntil("retry for an unresolvable peer", timeout: 10) {
            scheduler.scheduledCount >= 1
        }
        XCTAssertEqual(scheduler.delays.first, 1)
        XCTAssertTrue(states.value.contains { $0.contains("retrying") })
    }

    /// A completed authentication resets the curve, so a peer that flaps once
    /// a day doesn't creep up to a 30s reconnect. Asserted after the curve has
    /// actually climbed and the peer has come *back*: measuring only the first
    /// disconnect would pass even with no reset at all, since `attempt` is
    /// still 0 there.
    func testBackoffResetsAfterASuccessfulConnection() throws {
        let (first, port, token) = try liveServer()
        let scheduler = PeerManualScheduler()
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)", token: token,
                                scheduler: scheduler)
        client.start()
        defer { client.stop() }
        waitUntil("live") { client.isLive }

        // Drop the peer out from under a live client and let the curve climb.
        first.stop()
        waitUntil("first retry") { scheduler.scheduledCount >= 1 }
        scheduler.fireNext()
        waitUntil("second retry") { scheduler.scheduledCount >= 2 }
        scheduler.fireNext()
        waitUntil("third retry") { scheduler.scheduledCount >= 3 }
        XCTAssertEqual(scheduler.delays, [1, 2, 4])

        // The peer comes back on the same address, with the same token.
        let (second, _, _) = try liveServer(port: port)
        scheduler.fireNext()
        waitUntil("live again") { client.isLive }

        second.stop()
        waitUntil("retry after the second peer went away") { scheduler.scheduledCount >= 4 }
        XCTAssertEqual(scheduler.delays.last, 1,
                       "a completed authentication resets the backoff curve")
    }

    /// `stop()` is the user closing the tab. Nothing may reconnect after it.
    func testStopEndsTheRetryLoop() {
        let scheduler = PeerManualScheduler()
        let client = PeerClient(origin: "ws://127.0.0.1:1", token: "t",
                                scheduler: scheduler)
        client.start()
        waitUntil("first retry scheduled") { scheduler.scheduledCount >= 1 }
        client.stop()
        let before = scheduler.scheduledCount
        scheduler.fireNext()
        pump(for: 0.5)
        XCTAssertEqual(scheduler.scheduledCount, before,
                       "a retry that fires after stop() must not reconnect")
        XCTAssertFalse(client.isLive)
    }

    // MARK: - Flushing at quit

    /// **The bug this exists for.** Quitting closes every mirror, and each
    /// close writes a `detach` per stream. `send` is asynchronous twice over —
    /// a hop to this client's queue, then `NWConnection.send`'s own completion
    /// — so `applicationWillTerminate` returning killed the process with those
    /// frames still in the pipeline, and the peer went on holding the streams
    /// and their shells until a keepalive eventually noticed.
    ///
    /// The burst is deliberately large enough that the transport cannot
    /// possibly have finished with it by the time `flush` is entered: a
    /// no-op flush leaves writes outstanding here every time.
    func testFlushReturnsOnlyWhenTheTransportHasTakenEveryFrame() throws {
        let (server, port, token) = try liveServer()
        defer { server.stop() }
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)", token: token)
        let live = Locked(false)
        client.onStateChange = { if case .live = $0 { live.set(true) } }
        client.start()
        defer { client.stop() }
        _ = waitUntil("live") { live.value }

        // Stream 15 is attached to nothing, so the peer reads these and drops
        // them — the point is the bytes leaving here, not what they mean.
        for _ in 0..<256 { client.sendBinary(streamId: 15, Data(count: 64 * 1024)) }
        client.flush(until: .now() + 10)

        XCTAssertEqual(client.writesInFlightForTesting, 0,
                       "flush returned with frames the transport had not taken")
    }

    /// And it is **bounded**. A peer that has gone away mid-write must not be
    /// able to hold the quit up: the deadline is the whole contract, because
    /// the caller is `applicationWillTerminate` and macOS is already counting.
    func testFlushGivesUpAtItsDeadlineRatherThanHangingTheQuit() {
        // Port 1 has nothing listening, so this client never upgrades and its
        // writes never complete.
        let client = PeerClient(origin: "ws://127.0.0.1:1", token: "t",
                                scheduler: PeerManualScheduler())
        client.start()
        defer { client.stop() }
        let started = Date()
        client.flush(until: .now() + 0.2)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3,
                          "flush must obey its deadline, not the peer's")
    }

    /// A client with nothing outstanding must not pay the deadline either —
    /// the overwhelmingly common case at quit is a healthy socket with one
    /// small frame on it, and half a second of dead wait per peer would be a
    /// visible cost for nothing.
    func testFlushWithNothingOutstandingReturnsAtOnce() {
        let client = PeerClient(origin: "ws://127.0.0.1:1", token: "t",
                                scheduler: PeerManualScheduler())
        let started = Date()
        client.flush(until: .now() + 30)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    // MARK: - The network coming back

    /// A tailscale outage ends and every mirror is still dead for up to 30s,
    /// because the curve had already climbed and nothing tells it the reason
    /// to wait has gone.
    ///
    /// Asserted **after** the curve has climbed, for the reason
    /// `testBackoffResetsAfterASuccessfulConnection` gives: measuring the
    /// first delay would pass with no reset at all, since `attempt` is 0 there
    /// anyway.
    func testAReturningNetworkPathResetsTheBackoffAndRetriesAtOnce() {
        let scheduler = PeerManualScheduler()
        let watcher = FakePathWatcher()
        // Port 1 has nothing listening; loopback answers RST immediately.
        let client = PeerClient(origin: "ws://127.0.0.1:1", token: "t",
                                scheduler: scheduler, pathWatcher: watcher)
        client.start()
        defer { client.stop() }
        waitUntil("the watcher is running") { watcher.started }
        waitUntil("first retry scheduled") { scheduler.scheduledCount >= 1 }
        scheduler.fireNext()
        waitUntil("second retry scheduled") { scheduler.scheduledCount >= 2 }
        scheduler.fireNext()
        waitUntil("third retry scheduled") { scheduler.scheduledCount >= 3 }
        XCTAssertEqual(scheduler.delays, [1, 2, 4], "precondition: the curve has climbed")

        watcher.firePathSatisfied()

        waitUntil("a retry provoked by the path change") { scheduler.scheduledCount >= 4 }
        XCTAssertEqual(scheduler.delays, [1, 2, 4, 1],
                       "the network coming back resets the curve and reconnects now")
    }

    /// The retry the path change overtook must not *also* fire.
    /// `ControlScheduling` has no cancel, so the stale timer arrives
    /// regardless — and a second `connect()` would leave two `NWConnection`s
    /// racing on one client.
    func testTheOvertakenRetryDoesNotAlsoConnect() {
        let scheduler = PeerManualScheduler()
        let watcher = FakePathWatcher()
        let client = PeerClient(origin: "ws://127.0.0.1:1", token: "t",
                                scheduler: scheduler, pathWatcher: watcher)
        client.start()
        defer { client.stop() }
        waitUntil("first retry scheduled") { scheduler.scheduledCount >= 1 }

        watcher.firePathSatisfied()
        waitUntil("the path change reconnected and failed") { scheduler.scheduledCount >= 2 }

        // The original timer, arriving late.
        let before = scheduler.scheduledCount
        scheduler.fireNext()
        pump(for: 0.5)
        XCTAssertEqual(scheduler.scheduledCount, before,
                       "the overtaken retry connected a second time")
    }

    /// **The rule this whole feature is fenced around.** `RemoteAuth` allows
    /// three failures per 300s per host, so a client that retried a bad token
    /// on every path change would lock the user out of their own Mac — and a
    /// laptop changes network path several times an hour.
    ///
    /// Driven against the real server, so the refusal is a real `error auth`
    /// off the wire rather than a state poked into the client.
    func testAPathChangeCannotResurrectARefusedClient() throws {
        let (server, port, _) = try liveServer()
        defer { server.stop() }
        let scheduler = PeerManualScheduler()
        let watcher = FakePathWatcher()
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)",
                                token: "definitely-wrong",
                                scheduler: scheduler, pathWatcher: watcher)
        let refused = Locked(false)
        let states = Locked<[String]>([])
        client.onStateChange = { state in
            states.with { $0.append("\(state)") }
            if case .refused = state { refused.set(true) }
        }
        client.start()
        defer { client.stop() }
        waitUntil("refusal") { refused.value }
        XCTAssertEqual(scheduler.scheduledCount, 0, "precondition: no retry was scheduled")

        // The network "returns" repeatedly — a laptop waking, a VPN cycling.
        for _ in 0..<5 { watcher.firePathSatisfied() }
        pump(for: 0.75)

        XCTAssertEqual(scheduler.scheduledCount, 0,
                       "a path change scheduled a retry on a refused client")
        XCTAssertFalse(states.value.contains { $0.contains("retrying") },
                       "a refused client must never re-enter the retry loop")
        XCTAssertFalse(states.value.dropFirst().contains { $0.contains("connecting") },
                       "a refused client must not reconnect")
        XCTAssertFalse(client.isLive)
        // And the other half of the guarantee: it stops listening at all.
        XCTAssertTrue(watcher.cancelled, "a refusal silences the path watcher")
    }

    /// `stop()` is the user closing the tab. A path change afterwards is no
    /// more entitled to reconnect than a scheduled retry is.
    func testAPathChangeAfterStopReconnectsNothing() {
        let scheduler = PeerManualScheduler()
        let watcher = FakePathWatcher()
        let client = PeerClient(origin: "ws://127.0.0.1:1", token: "t",
                                scheduler: scheduler, pathWatcher: watcher)
        client.start()
        waitUntil("first retry scheduled") { scheduler.scheduledCount >= 1 }
        client.stop()
        let before = scheduler.scheduledCount

        watcher.firePathSatisfied()
        pump(for: 0.5)

        XCTAssertEqual(scheduler.scheduledCount, before)
        XCTAssertTrue(watcher.cancelled)
        XCTAssertFalse(client.isLive)
    }

    /// A live connection is not torn down to "try now": there is nothing to
    /// bring forward, and dropping a healthy socket on a Wi-Fi hop would cost
    /// the user their mirrors for the sake of responsiveness they already had.
    func testAPathChangeLeavesALiveConnectionAlone() throws {
        let (server, port, token) = try liveServer()
        defer { server.stop() }
        let scheduler = PeerManualScheduler()
        let watcher = FakePathWatcher()
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)", token: token,
                                scheduler: scheduler, pathWatcher: watcher)
        client.start()
        defer { client.stop() }
        waitUntil("live") { client.isLive }

        watcher.firePathSatisfied()
        pump(for: 0.5)

        XCTAssertTrue(client.isLive, "a live socket was dropped by a path change")
        XCTAssertEqual(scheduler.scheduledCount, 0)
    }

    /// The transition rule itself. `NWPathMonitor` publishes the current path
    /// the moment it starts, and treating that as "the network came back"
    /// would reset the backoff seconds after every launch.
    func testOnlyARealReturnCounts() {
        XCTAssertFalse(SystemNetworkPathWatcher.isReturn(previous: nil, current: .satisfied),
                       "the first report is a baseline, not a return")
        XCTAssertTrue(SystemNetworkPathWatcher.isReturn(previous: .unsatisfied,
                                                        current: .satisfied))
        XCTAssertFalse(SystemNetworkPathWatcher.isReturn(previous: .satisfied,
                                                         current: .satisfied),
                       "one satisfied path replacing another is not a return")
        XCTAssertFalse(SystemNetworkPathWatcher.isReturn(previous: .satisfied,
                                                         current: .unsatisfied))
    }

    // MARK: - Framing

    func testBinaryFramesAreRoutedByStreamId() throws {
        let (server, port, token) = try liveServer()
        defer { server.stop() }
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)", token: token)
        let got = Locked<[(UInt8, Data)]>([])
        let attached = Locked(false)
        client.onBinary = { id, data in got.with { $0.append((id, data)) } }
        client.onMessage = {
            if case .attached(_, let streamId) = $0, streamId == 3 { attached.set(true) }
        }
        client.start()
        defer { client.stop() }
        waitUntil("live") { client.isLive }
        client.send(.attach(target: "%1", streamId: 3, cols: 80, rows: 24,
                            gridPriority: true))
        waitUntil("attached ack") { attached.value }
        client.sendBinary(streamId: 3, Data("echo hi\n".utf8))
        waitUntil("echoed bytes") { !got.value.isEmpty }
        XCTAssertEqual(got.value.first?.0, 3, "output is tagged with its stream id")
        XCTAssertTrue(got.value.allSatisfy { $0.0 == 3 })
        // The stream-id prefix belongs to the framing, not the payload.
        let text = got.value.map { String(decoding: $0.1, as: UTF8.self) }.joined()
        XCTAssertFalse(text.hasPrefix("\u{3}"), "the id byte is stripped from the payload")
    }

    /// The whole exchange above only happens because every client frame is
    /// masked (RFC 6455 §5.1) and the handshake actually completed — but
    /// `gridPriority` is the one field the peer reads as a *string*, and a
    /// bool would silently degrade to non-priority rather than fail. Pinned
    /// here so the client can never start sending the JSON bool.
    func testAttachClaimsGridPriorityAsAString() {
        let encoded = RemoteClientMessage
            .attach(target: "%1", streamId: 3, cols: 80, rows: 24, gridPriority: true)
            .encoded()
        XCTAssertTrue(encoded.contains("\"gridPriority\":\"client\""), encoded)
    }

    // MARK: - Wire edge cases (stub peer)

    /// The peer's `hello` is sent immediately after the 101, so the two
    /// routinely share a TCP read. Pinned deterministically here: the stub
    /// writes the response and both frames in one `send`, so a client that
    /// throws away the bytes after `\r\n\r\n` sees neither frame and never
    /// goes live.
    func testFramesSharingTheHandshakeReadAreNotDropped() throws {
        let peer = try StubPeer(behaviour: .coalescedFrames)
        defer { peer.stop() }
        let client = PeerClient(origin: "ws://127.0.0.1:\(peer.port)", token: "t",
                                scheduler: PeerManualScheduler())
        let seen = Locked<[String]>([])
        client.onMessage = { message in
            switch message {
            case .hello: seen.with { $0.append("hello") }
            case .authed: seen.with { $0.append("authed") }
            default: break
            }
        }
        client.start()
        defer { client.stop() }
        waitUntil("frames that shared the handshake read") { seen.value.count == 2 }
        XCTAssertEqual(seen.value, ["hello", "authed"])
        XCTAssertTrue(client.isLive)
    }

    /// `WebSocketFrameDecoder` never recovers once `failed` is set — every
    /// later `feed` returns `[]`. A client that does not check it sits on a
    /// connection it believes is live, silently processing nothing forever.
    func testAMalformedFrameTearsTheConnectionDownAndRetries() throws {
        let peer = try StubPeer(behaviour: .malformedFrame)
        defer { peer.stop() }
        let scheduler = PeerManualScheduler()
        let client = PeerClient(origin: "ws://127.0.0.1:\(peer.port)", token: "t",
                                scheduler: scheduler)
        let states = Locked<[String]>([])
        client.onStateChange = { state in states.with { $0.append("\(state)") } }
        client.start()
        defer { client.stop() }
        waitUntil("retry scheduled after a bad frame") { scheduler.scheduledCount >= 1 }
        XCTAssertTrue(states.value.contains { $0.contains("retrying") })
        XCTAssertFalse(client.isLive)
        let accepted = peer.acceptedCount
        scheduler.fireNext()
        waitUntil("reconnect") { peer.acceptedCount > accepted }
    }

    /// The 32 KB handshake cap is a guard against a peer that never
    /// terminates its response head — NOT a limit on how much may have
    /// arrived by the time it *is* terminated. Checking the byte count before
    /// looking for `\r\n\r\n` rejects a handshake that is entirely valid and
    /// merely large (or, far more commonly in this app, one whose 101 shares
    /// a read with the peer's first frames), and the user meets that as a
    /// peer that simply never connects.
    func testAnOversizeButTerminatedHandshakeIsAccepted() throws {
        let peer = try StubPeer(behaviour: .oversizeButTerminatedHandshake)
        defer { peer.stop() }
        let scheduler = PeerManualScheduler()
        let client = PeerClient(origin: "ws://127.0.0.1:\(peer.port)", token: "t",
                                scheduler: scheduler)
        let authed = Locked(false)
        client.onMessage = { if case .authed = $0 { authed.set(true) } }
        client.start()
        defer { client.stop() }
        waitUntil("the upgrade to be accepted") { authed.value }
        XCTAssertTrue(client.isLive)
        XCTAssertEqual(scheduler.scheduledCount, 0,
                       "a valid handshake must not be retried as a failure")
    }

    /// A binary frame is `[streamId:1][bytes]`, so an empty payload names no
    /// pane. There is no safe default — routing it to stream 0 would deliver
    /// another pane's bytes — so it is dropped, and the guard that drops it
    /// must not also drop the well-formed frame behind it.
    func testAZeroLengthBinaryFrameIsDroppedWithoutFiringOnBinary() throws {
        let peer = try StubPeer(behaviour: .emptyBinaryFrame)
        defer { peer.stop() }
        let client = PeerClient(origin: "ws://127.0.0.1:\(peer.port)", token: "t",
                                scheduler: PeerManualScheduler())
        let binaries = Locked<[(UInt8, Data)]>([])
        let authed = Locked(false)
        client.onBinary = { streamId, data in
            binaries.with { $0.append((streamId, data)) }
        }
        client.onMessage = { if case .authed = $0 { authed.set(true) } }
        client.start()
        defer { client.stop() }
        // The sentinel: it is sent after both binary frames and the client
        // processes frames in wire order, so its arrival means both have
        // already been handled.
        waitUntil("the sentinel that follows both binary frames") { authed.value }
        XCTAssertEqual(binaries.value.count, 1,
                       "the empty frame must not reach onBinary")
        XCTAssertEqual(binaries.value.first?.0, 7)
        XCTAssertEqual(binaries.value.first?.1, Data([0x68, 0x69]))
    }

    /// A peer that answers the upgrade with 401 has decided at the HTTP layer
    /// that this client may not connect. Same class of answer as an `auth`
    /// error frame, so it must not retry either.
    func testA401RefusesWithoutRetrying() throws {
        let peer = try StubPeer(behaviour: .unauthorized)
        defer { peer.stop() }
        let scheduler = PeerManualScheduler()
        let client = PeerClient(origin: "ws://127.0.0.1:\(peer.port)", token: "t",
                                scheduler: scheduler)
        let refused = Locked(false)
        client.onStateChange = { if case .refused = $0 { refused.set(true) } }
        client.start()
        defer { client.stop() }
        waitUntil("refusal") { refused.value }
        pump(for: 0.5)
        XCTAssertEqual(scheduler.scheduledCount, 0)
        XCTAssertEqual(peer.acceptedCount, 1, "a refused client does not reconnect")
    }

    // MARK: - Origin parsing

    func testOriginParsing() {
        XCTAssertEqual(PeerClient.Endpoint(origin: "ws://box.ts.net:1234/ws"),
                       PeerClient.Endpoint(host: "box.ts.net", port: 1234,
                                           useTLS: false, path: "/ws"))
        XCTAssertEqual(PeerClient.Endpoint(origin: "ws://box.ts.net"),
                       PeerClient.Endpoint(host: "box.ts.net", port: 7677,
                                           useTLS: false, path: "/ws"))
        XCTAssertEqual(PeerClient.Endpoint(origin: "wss://box.ts.net"),
                       PeerClient.Endpoint(host: "box.ts.net", port: 443,
                                           useTLS: true, path: "/ws"))
        XCTAssertEqual(PeerClient.Endpoint(origin: "https://box.ts.net"),
                       PeerClient.Endpoint(host: "box.ts.net", port: 443,
                                           useTLS: true, path: "/ws"))
        XCTAssertEqual(PeerClient.Endpoint(origin: "http://127.0.0.1:7677"),
                       PeerClient.Endpoint(host: "127.0.0.1", port: 7677,
                                           useTLS: false, path: "/ws"))
        XCTAssertNil(PeerClient.Endpoint(origin: "not a url at all"))
        XCTAssertNil(PeerClient.Endpoint(origin: "box.ts.net:7677"), "no scheme")
        XCTAssertNil(PeerClient.Endpoint(origin: "file:///tmp/x"))
        XCTAssertNil(PeerClient.Endpoint(origin: ""))
    }

    /// A Tailscale peer is routinely an IPv6 literal, and `URL.host` hands
    /// those back unbracketed — so the `Host` header has to put the brackets
    /// back or the port reads as another hextet.
    func testIPv6OriginsKeepTheirBracketsInTheHostHeader() throws {
        let endpoint = try XCTUnwrap(PeerClient.Endpoint(origin: "ws://[fd7a::1]:7677"))
        XCTAssertEqual(endpoint.host, "fd7a::1")
        XCTAssertEqual(endpoint.port, 7677)
        XCTAssertEqual(endpoint.authority, "[fd7a::1]:7677")
        let v4 = try XCTUnwrap(PeerClient.Endpoint(origin: "ws://127.0.0.1:7677"))
        XCTAssertEqual(v4.authority, "127.0.0.1:7677")
    }

    /// A `PeerClient` built from an unparseable origin must refuse, not spin:
    /// there is nothing to back off to, and a retry loop against a typo would
    /// hide the typo forever.
    func testAnUnparseableOriginRefusesImmediately() {
        let scheduler = PeerManualScheduler()
        let client = PeerClient(origin: "totally bogus", token: "t", scheduler: scheduler)
        let refused = Locked(false)
        client.onStateChange = { if case .refused = $0 { refused.set(true) } }
        client.start()
        defer { client.stop() }
        waitUntil("refusal") { refused.value }
        XCTAssertEqual(scheduler.scheduledCount, 0)
    }

    // MARK: - Helpers

    /// Polls `condition` while keeping the main run loop turning.
    /// `RemoteBroker` does all its real work on `DispatchQueue.main`, so a
    /// bare `usleep` poll on the test thread (which *is* main) would starve
    /// the very hop these tests observe — the brief's sketch had exactly that
    /// bug. Deadline-bounded, so no test here can hang the suite.
    @discardableResult
    private func waitUntil(_ what: String, timeout: TimeInterval = 5,
                           file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        let met = condition()
        XCTAssertTrue(met, "timed out waiting for \(what)", file: file, line: line)
        return met
    }

    /// Runs the main run loop for a fixed window, for "and then nothing else
    /// happened" assertions.
    private func pump(for seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}
