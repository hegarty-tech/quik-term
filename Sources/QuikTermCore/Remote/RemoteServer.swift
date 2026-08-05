import Foundation
import Network

enum RemoteServerError: Error { case badBindAddress, bind(Error) }

/// One TCP port: plain HTTP for the static client, `/ws` upgrades to a
/// WebSocket bridged to RemoteBroker. Hand-rolled HTTP+WS (see plan
/// deviation note 1: NWProtocolWebSocket can't share a port with static
/// file serving).
///
/// Thread-safety: `listener`, `handlers`, `_boundPort`, and `_startError`
/// are only ever touched on `queue` — `accept`, the listener's
/// `stateUpdateHandler`, and every `ConnectionHandler` all run there
/// because the listener and every accepted connection are started with
/// `queue: queue`. Public reads (`boundPort`, `startError`) and `stop()`
/// come in from arbitrary threads (tests, AppDelegate), so they hop onto
/// `queue` with `.sync` — safe because no code path here ever blocks
/// `queue` waiting on `main` (see the note on `main.sync` removal below).
final class RemoteServer {
    private let bind: String
    private let port: UInt16
    private let staticDir: URL?
    private let broker: RemoteBroker
    private let queue = DispatchQueue(label: "quikterm.remote-server")
    private var listener: NWListener?
    private var handlers: [ObjectIdentifier: ConnectionHandler] = [:]
    private var _boundPort: UInt16?
    private var _startError: Error?

    /// Beyond this many simultaneously open connections, new connections
    /// are cancelled immediately in `accept` — an unauthenticated peer on
    /// the LAN/tailnet shouldn't be able to exhaust file descriptors or
    /// memory by opening connections without ever authenticating. Not
    /// `private`: tests pin the eviction/cap semantics against this exact
    /// value rather than hardcoding it.
    static let maxConnections = 32

    var boundPort: UInt16? { queue.sync { _boundPort } }
    var startError: Error? { queue.sync { _startError } }

    /// Set before calling `start()`. Invoked on main when the listener
    /// reports `.failed` (e.g. the port is already in use) — a case
    /// `NWListener(using:)`'s synchronous throw does NOT cover, since bind
    /// failures are usually reported asynchronously through this state
    /// handler instead. Task 15 wires this up to surface the error in the UI.
    var onStartFailure: ((Error) -> Void)?

    /// `leaderKey`/`edge` are the desktop config facts the client mirrors.
    /// Passed at construction because `AppDelegate` rebuilds the server on
    /// every config reload, so there is no stale-value window.
    ///
    /// `resizePolicy` rides along for the same reason. It is NOT redundant
    /// with `setRemoteGridSuppressed`: that carries only the policy's
    /// boolean verdict, and `hidden_only`-with-the-panel-up and `local_wins`
    /// produce the same `true`. The broker has to tell them apart to decide
    /// whether a grid-priority client may be exempted — see
    /// `RemoteBroker.applySuppression`.
    init(bind: String, port: UInt16, staticDir: URL?,
         facade: AppFacade, auth: RemoteAuth,
         leaderKey: String = RemoteConfig().leaderKey,
         edge: String = QuikConfig.default.edge.rawValue,
         resizePolicy: RemoteConfig.ResizePolicy = RemoteConfig().resizePolicy) {
        self.bind = bind
        self.port = port
        self.staticDir = staticDir
        self.broker = RemoteBroker(facade: facade, auth: auth,
                                   leaderKey: leaderKey, edge: edge,
                                   resizePolicy: resizePolicy)
    }

    func start() throws {
        // Keepalive, not just the WebSocket ping below: when the phone
        // locks or walks out of Wi-Fi mid-session the TCP connection goes
        // half-open — no FIN, no error, nothing Network.framework reports —
        // and both layers are needed to notice. Keepalive catches the case
        // where the socket is idle in both directions; the ping catches the
        // case where the server is still successfully writing output into a
        // black hole.
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 30
        tcpOptions.keepaliveInterval = 10
        tcpOptions.keepaliveCount = 3
        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw RemoteServerError.badBindAddress
        }
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(bind), port: nwPort)
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do { listener = try NWListener(using: parameters) }
        catch { throw RemoteServerError.bind(error) }
        listener.stateUpdateHandler = { [weak self] state in
            // Already on `queue`: `listener.start(queue:)` below delivers
            // this handler there, so mutating `_boundPort`/`_startError`
            // directly (no further hop) is safe.
            guard let self else { return }
            switch state {
            case .ready:
                self._boundPort = listener.port?.rawValue
                // A successful (re)start means any previously recorded
                // failure is stale — don't let a fixed-then-restarted
                // server keep reporting the old error to Task 15's UI.
                self._startError = nil
            case .failed(let error):
                self._boundPort = nil
                self._startError = error
                // NWListener does not automatically tear itself down after
                // reporting `.failed` — cancel it explicitly so its
                // resources are released and it can't linger half-alive.
                listener.cancel()
                let callback = self.onStartFailure
                DispatchQueue.main.async { callback?(error) }
            case .cancelled:
                self._boundPort = nil
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        // Safe to block on `queue` here: nothing on `queue` ever calls
        // back into `main.sync` (the earlier per-frame `main.sync` that
        // would have made this a deadlock risk was removed — ordering
        // between text and binary frames is now enforced inside
        // RemoteBroker itself, not by blocking this queue on main).
        queue.sync {
            listener?.cancel()
            listener = nil
            handlers.values.forEach { $0.cancel() }
            handlers.removeAll()
            _boundPort = nil
            _startError = nil
        }
    }

    /// Called from AppDelegate on tab/pwd changes (any thread).
    func tabsChanged() {
        DispatchQueue.main.async { [broker] in broker.broadcastSessions() }
    }

    /// Called from AppDelegate on every panel show/hide, with the
    /// `resize_policy`'s verdict for the new visibility. Forwards straight
    /// to the broker, which takes its own `main` hop before touching any
    /// session (see `RemoteBroker.setRemoteGridSuppressed`).
    func setRemoteGridSuppressed(_ suppressed: Bool) {
        broker.setRemoteGridSuppressed(suppressed)
    }

    /// Whether an attaching client should slide the desktop panel away; see
    /// `RemoteBroker.setHidePanelOnAttach`. Set at start and on config reload.
    func setHidePanelOnAttach(_ hide: Bool) {
        broker.setHidePanelOnAttach(hide)
    }

    /// Runs on `queue` (see the listener's `newConnectionHandler`, started
    /// with `queue: queue`).
    private func accept(_ connection: NWConnection) {
        guard handlers.count < Self.maxConnections else {
            // Silent rejection here would make a connection-cap lockout
            // (deliberate or not) undiagnosable — log it.
            NSLog("quikterm remote: rejecting connection, %d handlers already open (cap %d)",
                  handlers.count, Self.maxConnections)
            connection.cancel()
            return
        }
        let handler = ConnectionHandler(
            connection: connection, staticDir: staticDir, broker: broker,
            queue: queue, authDeadline: authDeadlineOverride ?? 10,
            pingInterval: pingIntervalOverride ?? 30,
            maxOutstandingBytes: maxOutstandingBytesOverride ?? (8 << 20))
        // Capture the id, not `handler`, in `onFinish`. `onFinish` is
        // stored ON `handler`, so capturing `handler` itself here would
        // create handler -> onFinish -> handler, a cycle `handlers`
        // removing its dictionary entry can never break — the object (and
        // its up-to-32MB decoder/HTTP buffers) would leak for the life of
        // the process. A peer that opens a connection, sends a few bytes,
        // and disconnects — repeated — would leak unbounded memory with no
        // authentication required (Critical, found in review).
        let id = ObjectIdentifier(handler)
        handlers[id] = handler
        handler.onFinish = { [weak self] in
            // Already on `queue`: `ConnectionHandler.finish()` only ever
            // runs from its own state handler / receive completion, both
            // delivered on `queue`.
            self?.handlers.removeValue(forKey: id)
        }
        onHandlerCreated?(handler)
        handler.start()
    }

    /// Test-only hook: fired synchronously (on `queue`) right after a
    /// connection's handler is created. Lets tests hold a `weak` reference
    /// to verify the handler actually deallocates once its connection
    /// finishes — see the retain-cycle note in `accept()` above.
    var onHandlerCreated: ((AnyObject) -> Void)?

    /// Test-only override for `ConnectionHandler`'s auth deadline (default
    /// 10s), so tests don't have to wait 10 real seconds to observe an
    /// unauthenticated connection getting cancelled.
    var authDeadlineOverride: TimeInterval?

    /// Test-only override for the WebSocket liveness ping interval (default
    /// 30s; a connection silent for three intervals is dropped). Tests set
    /// it small rather than waiting 90 real seconds.
    var pingIntervalOverride: TimeInterval?

    /// Test-only override for the per-connection outstanding-send cap
    /// (default 8 MB), so a backpressure test doesn't have to actually
    /// generate 8 MB of pty output.
    var maxOutstandingBytesOverride: Int?
}

/// One TCP connection: buffers HTTP until the header ends, then either
/// answers a static GET and closes, or upgrades to WebSocket and pumps
/// frames to/from a broker connection until either side closes.
private final class ConnectionHandler {
    private let connection: NWConnection
    private let staticDir: URL?
    private let broker: RemoteBroker
    private let queue: DispatchQueue
    var onFinish: (() -> Void)?

    private var httpBuffer = Data()
    private var upgraded = false
    private var wsDecoder = WebSocketFrameDecoder()
    private var brokerConnection: RemoteBroker.Connection?
    private var finished = false

    /// Set when a frame is well-formed WebSocket but violates *this*
    /// protocol — currently a binary frame with no stream-id prefix.
    /// Plays the same role as `WebSocketFrameDecoder.failed` one layer up:
    /// once set, no further frames are processed. `queue` only.
    private var protocolFailed = false

    /// Above this many buffered bytes without a complete `\r\n\r\n`, an
    /// unauthenticated peer is trickling a header to pin memory and make
    /// the repeated `range(of:)` header-terminator scan quadratic against
    /// the shared server queue. 32 KB is generously above any real request
    /// line + header set this server ever needs to parse.
    private static let maxHeaderBytes = 32 * 1024

    /// A connection that completes the WebSocket upgrade but never sends a
    /// valid `auth` message within this window is cancelled — an
    /// unauthenticated peer shouldn't be able to hold a socket (and this
    /// handler's buffers) open indefinitely. Injected (default 10s) so
    /// tests can shorten it instead of waiting 10 real seconds.
    private let authDeadline: TimeInterval

    /// How often an upgraded connection is probed with a WebSocket ping,
    /// and — at three times this — how long it may stay silent before being
    /// dropped. See `scheduleLivenessCheck`.
    private let pingInterval: TimeInterval

    /// Cap on bytes handed to `NWConnection.send` but not yet reported
    /// processed. See `enqueue`.
    private let maxOutstandingBytes: Int
    private var outstandingBytes = 0
    private var lagging = false

    /// Last time ANY bytes arrived from the peer — data frames, a pong, or
    /// even a stray HTTP byte. Read/written on `queue` only.
    private var lastInbound = Date()

    /// Real TCP peer host, never a client-supplied header: a spoofable
    /// Host/X-Forwarded-For would let an attacker trigger another device's
    /// auth cooldown or borrow its known-good status.
    private var host: String {
        if case .hostPort(let host, _) = connection.endpoint { return "\(host)" }
        return "unknown"
    }

    init(connection: NWConnection, staticDir: URL?, broker: RemoteBroker,
         queue: DispatchQueue, authDeadline: TimeInterval = 10,
         pingInterval: TimeInterval = 30,
         maxOutstandingBytes: Int = 8 << 20) {
        self.connection = connection
        self.staticDir = staticDir
        self.broker = broker
        self.queue = queue
        self.authDeadline = authDeadline
        self.pingInterval = pingInterval
        self.maxOutstandingBytes = maxOutstandingBytes
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish() }
            if case .cancelled = state { self?.finish() }
        }
        connection.start(queue: queue)
        receive()
        // Scheduled from acceptance, not from a successful upgrade: a peer
        // that completes the TCP handshake and then sends nothing (or
        // drips a partial header forever, under `maxHeaderBytes`) never
        // reaches `route()`'s upgrade path at all, so scheduling this only
        // after upgrading left the pre-upgrade window uncovered — a peer
        // that never sends a byte could hold its `handlers` slot
        // indefinitely. With `maxConnections` capping concurrent
        // connections, that's a full, permanent denial of the feature to
        // the legitimate user (Important, found in review), not just a
        // memory cost.
        scheduleAuthDeadline()
        scheduleLivenessCheck()
    }

    func cancel() { connection.cancel() }

    /// Exactly-once teardown: `NWConnection` can report `.failed` then
    /// `.cancelled` (or either alone), and `receive()`'s completion can also
    /// race a state-handler firing, so this must be idempotent or
    /// `onFinish` / `closed()` could double-fire and corrupt the server's
    /// `handlers` dictionary or the broker's connection bookkeeping.
    private func finish() {
        guard !finished else { return }
        finished = true
        // Main thread: the broker mutates state the facade also touches.
        // Never call `closed()` synchronously from inside the sendText/
        // sendBinary callbacks below — those can run on the pty's private
        // queue, and `closed()` -> `detach()` can `queue.sync` back into
        // that same queue, which would deadlock the pty.
        if let brokerConnection {
            DispatchQueue.main.async { brokerConnection.closed() }
            self.brokerConnection = nil
        }
        onFinish?()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1,
                           maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.consume(data) }
            if isComplete || error != nil {
                self.connection.cancel()
                return
            }
            self.receive()
        }
    }

    private func consume(_ data: Data) {
        lastInbound = Date()
        if upgraded {
            // A decoder that already failed on an earlier batch must not be
            // fed again (it stopped parsing, and `send(thenClose:)` below
            // already has this connection on its way down) — this also
            // means a byte-dripping peer can't make us re-enqueue another
            // close frame for every subsequent read.
            guard !wsDecoder.failed, !protocolFailed else { return }
            let frames = wsDecoder.feed(data)
            // Runs directly on `queue` (this method's own queue), not
            // main: RemoteBroker.Connection.handleText/handleBinary now
            // each take their own `broker.main` hop for any state-changing
            // work, and both go through the SAME FIFO main queue — so an
            // attach text frame's deferred work is guaranteed to land
            // before a binary frame that arrived right behind it in the
            // same batch, without this handler needing to know that or
            // block itself on main. (An earlier version of this file used
            // a per-frame `DispatchQueue.main.sync` here to enforce that
            // ordering from the server side; that depended on undocumented
            // knowledge of the broker's hop depth, handed an
            // unauthenticated peer a lever on the main/UI thread, and would
            // deadlock against `stop()`'s `queue.sync`. Moving the hop into
            // `RemoteBroker.handleBinary` instead fixed the ordering at its
            // actual source.)
            for frame in frames {
                // Stop at the first frame-level protocol violation: the
                // socket is already on its way down, and without this a peer
                // could pipeline thousands of bad frames in one batch and
                // get an error+close pair queued for every one.
                if protocolFailed { break }
                handleFrame(frame)
            }
            if wsDecoder.failed {
                // Protocol violation: stop feeding the decoder (guarded
                // above) and tear the socket down only after the close
                // frame's send actually completes — `thenClose: true`
                // chains the cancel off the send's completion handler
                // rather than firing it right after the send *call*, which
                // could otherwise drop the close frame before it reaches
                // the wire.
                send(WebSocketCodec.encodeFrame(.close, Data()), thenClose: true)
            }
            return
        }
        httpBuffer.append(data)
        guard httpBuffer.count < Self.maxHeaderBytes else {
            connection.cancel()
            return
        }
        guard let request = HTTPRequest.parse(httpBuffer) else { return }
        route(request)
    }

    /// Runs on `queue`.
    private func handleFrame(_ frame: WebSocketFrameDecoder.Frame) {
        switch frame.opcode {
        case .text:
            brokerConnection?.handleText(String(decoding: frame.payload, as: UTF8.self))
        case .binary:
            // Protocol v2: every binary frame is `<stream-id byte><terminal
            // bytes>`. An empty payload names no stream at all, so there is
            // no safe default — writing it to "the" attached pane is exactly
            // the ambiguity stream ids exist to remove. Treated like any
            // other framing violation (see the failed-decoder path in
            // `consume`): error frame, close frame, then cancel.
            guard let streamId = frame.payload.first else {
                protocolFailed = true
                let message = RemoteServerMessage
                    .error(code: "protocol", message: "binary frame missing stream id")
                    .encoded()
                send(WebSocketCodec.encodeFrame(.text, Data(message.utf8)))
                send(WebSocketCodec.encodeFrame(.close, Data()), thenClose: true)
                return
            }
            // `Data(...)` re-bases the slice: `dropFirst()` leaves a
            // non-zero `startIndex`, and everything downstream indexes
            // payloads from 0.
            brokerConnection?.handleBinary(streamId: streamId,
                                           Data(frame.payload.dropFirst()))
        case .ping:
            send(WebSocketCodec.encodeFrame(.pong, frame.payload))
        case .close:
            // Same reasoning as the failed-decoder path: close only after
            // the close frame's send completes.
            send(WebSocketCodec.encodeFrame(.close, Data()), thenClose: true)
        case .pong:
            break
        }
    }

    private func route(_ request: HTTPRequest) {
        if request.path == "/ws" {
            guard isValidUpgrade(request), let key = request.headers["sec-websocket-key"] else {
                // Unlike the success path below (which explicitly clears
                // `httpBuffer` once it extracts the leftover bytes) and
                // `serveStatic` (which does via `defer`), this path left
                // the buffer populated — a peer whose upgrade request was
                // rejected but who then sent more bytes would have them
                // appended to the same rejected request and re-parsed,
                // producing a repeated 400 response per byte instead of
                // ending cleanly (this connection closes right after
                // anyway via `thenClose`, but clearing here keeps the
                // invariant "a rejected request never re-parses" true
                // regardless of that).
                httpBuffer = Data()
                let response = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n"
                    + "Connection: close\r\n\r\n"
                send(Data(response.utf8), thenClose: true)
                return
            }
            let response = "HTTP/1.1 101 Switching Protocols\r\n"
                + "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                + "Sec-WebSocket-Accept: \(WebSocketCodec.acceptKey(key))\r\n\r\n"
            send(Data(response.utf8))
            upgraded = true
            let leftover: Data
            if let headerEnd = httpBuffer.range(of: Data("\r\n\r\n".utf8)) {
                leftover = httpBuffer.suffix(from: headerEnd.upperBound)
            } else {
                leftover = Data()
            }
            httpBuffer = Data()
            brokerConnection = broker.open(
                host: host,
                sendText: { [weak self] text in
                    self?.enqueue(WebSocketCodec.encodeFrame(.text, Data(text.utf8)))
                },
                sendBinary: { [weak self] streamId, data in
                    // The prefix goes on here, at the one place frames are
                    // built, so `enqueue`'s outstanding-bytes accounting
                    // charges the full frame — prefix included — against the
                    // per-connection lagging cap. Backpressure stays per
                    // connection, not per stream: one runaway pane trips the
                    // single 8 MB cap rather than needing 16 budgets.
                    // `encodeBinaryFrame` builds header+prefix+payload in one
                    // allocation; this closure runs per pty output chunk.
                    self?.enqueue(WebSocketCodec.encodeBinaryFrame(
                        streamId: streamId, payload: data))
                },
                close: { [weak self] in
                    // The broker asks for a close when the client commits a
                    // protocol violation (unknown/duplicate stream id). It
                    // runs on main, so hop back onto `queue` before touching
                    // socket state — and go through the same
                    // close-frame-then-cancel path as every other teardown,
                    // letting the state handler drive `finish()` rather than
                    // calling broker lifecycle methods from here.
                    self?.queue.async {
                        guard let self, !self.finished else { return }
                        self.send(WebSocketCodec.encodeFrame(.close, Data()),
                                  thenClose: true)
                    }
                })
            if !leftover.isEmpty { consume(Data(leftover)) }
            return
        }
        serveStatic(request)
    }

    /// A connection that never authenticates within `authDeadline` of
    /// being accepted is cancelled — whether it never even completes the
    /// WebSocket upgrade (no `brokerConnection` at all: a bare TCP
    /// handshake with nothing, or a byte-dripping partial header, sent
    /// after) or upgrades but never sends a valid `auth` message. Runs on
    /// `queue` (scheduled via `queue.asyncAfter`), so it's safe to touch
    /// `connection`/`finish()` state directly.
    private func scheduleAuthDeadline() {
        queue.asyncAfter(deadline: .now() + authDeadline) { [weak self] in
            guard let self else { return }
            // No brokerConnection at all (never upgraded) is, by
            // definition, not authenticated — must be cancelled just like
            // an upgraded-but-unauthenticated one. Only skip the cancel if
            // we have a brokerConnection AND it's authenticated.
            if let brokerConnection = self.brokerConnection, brokerConnection.isAuthenticated {
                return
            }
            self.connection.cancel()
        }
    }

    /// Drops a connection that has gone silent, and keeps a live one
    /// proving it by answering pings.
    ///
    /// A locked iPhone or one that leaves Wi-Fi mid-session takes its TCP
    /// connection half-open: the server sees no FIN and no error, so without
    /// this it stays attached forever — and, because an attached remote
    /// connection owns the pane's grid, the user sitting at the Mac finds
    /// that pane wedged at the phone's size with no way to recover short of
    /// quitting the app. `scheduleAuthDeadline` doesn't cover this; it only
    /// guards the pre-auth window. Dropping the connection detaches it
    /// through the broker's normal `closed()` path, which restores the local
    /// grid.
    ///
    /// Any inbound bytes count as liveness, not just pongs — a client that
    /// is typing is self-evidently alive, and clients aren't required to
    /// answer pings promptly under load. Runs on `queue`.
    private func scheduleLivenessCheck() {
        queue.asyncAfter(deadline: .now() + pingInterval) { [weak self] in
            guard let self, !self.finished else { return }
            // Three intervals of total silence (~90s at the default) rather
            // than one: a single missed ping is normal on a mobile link.
            if Date().timeIntervalSince(self.lastInbound) > self.pingInterval * 3 {
                NSLog("quikterm remote: dropping unresponsive connection from %@", self.host)
                self.finish()
                self.connection.cancel()
                return
            }
            // Pre-upgrade connections have no framing to ping with; the auth
            // deadline covers them.
            if self.upgraded && !self.lagging {
                self.send(WebSocketCodec.encodeFrame(.ping, Data()))
            }
            self.scheduleLivenessCheck()
        }
    }

    /// GET, the WebSocket upgrade headers, protocol version 13, and — for
    /// browser-originated requests only — a same-origin check.
    private func isValidUpgrade(_ request: HTTPRequest) -> Bool {
        guard request.method == "GET",
              request.headers["upgrade"]?.lowercased() == "websocket",
              request.headers["sec-websocket-version"] == "13",
              request.headers["sec-websocket-key"] != nil
        else { return false }
        return originAllowed(request)
    }

    /// Rejects cross-origin browser upgrade attempts. Any web page the
    /// user has open in a browser on this machine can script
    /// `new WebSocket("ws://127.0.0.1:<port>/ws")` — the browser will send
    /// that page's `Origin`, but the request still arrives from
    /// `127.0.0.1`, so the earlier per-TCP-peer host check (see `host`)
    /// doesn't stop it. Without this, an attacker page could silently burn
    /// the legitimate local user's own `RemoteAuth` cooldown. A real
    /// (non-browser) client never sends `Origin` at all, so its absence is
    /// allowed — this only constrains requests a browser actually sent.
    private func originAllowed(_ request: HTTPRequest) -> Bool {
        guard let origin = request.headers["origin"] else { return true }
        guard let host = request.headers["host"],
              let originURL = URL(string: origin),
              let originHost = originURL.host
        else { return false }
        // `URL.host` strips the brackets from an IPv6 literal ("[::1]" ->
        // "::1"), but `Host`/reconstructed-authority strings keep them
        // (RFC 3986 §3.2.2) — without re-bracketing, an IPv6-literal
        // Origin can never match its own Host header, and a legitimate
        // same-origin upgrade over a Tailscale IPv6 address (fd7a::/48)
        // would always get rejected.
        let bracketedHost = originHost.contains(":") ? "[\(originHost)]" : originHost
        let originAuthority = originURL.port.map { "\(bracketedHost):\($0)" } ?? bracketedHost
        return originAuthority.caseInsensitiveCompare(host) == .orderedSame
    }

    private static let contentTypes = [
        "html": "text/html; charset=utf-8",
        "js": "application/javascript",
        "css": "text/css",
    ]

    private func serveStatic(_ request: HTTPRequest) {
        defer { httpBuffer = Data() }
        let name = request.path == "/" ? "index.html"
            : String(request.path.dropFirst())
        // No separators: the file table is flat, and this kills traversal.
        guard request.method == "GET", !name.contains("/"), !name.contains(".."),
              let dir = staticDir,
              let body = try? Data(contentsOf: dir.appendingPathComponent(name))
        else {
            let response = "HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\n"
                + "Connection: close\r\n\r\nnot found"
            send(Data(response.utf8), thenClose: true)
            return
        }
        let type = Self.contentTypes[(name as NSString).pathExtension] ?? "application/octet-stream"
        let headers = "HTTP/1.1 200 OK\r\n"
            + "Content-Type: \(type)\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: close\r\n\r\n"
        var response = Data(headers.utf8)
        response.append(body)
        send(response, thenClose: true)
    }

    /// Broker callbacks arrive on the main thread; socket work stays on
    /// the server queue.
    ///
    /// This is also where output backpressure lives. Nothing upstream throttles
    /// a pty: `yes` in an attached pane produces bytes as fast as the kernel
    /// will schedule it, and handing every one of them straight to
    /// `NWConnection.send` lets Network.framework's own buffers grow without
    /// bound behind a slow phone — unbounded memory growth driven by a link
    /// the app doesn't control. Per the design, a reader that falls too far
    /// behind is dropped with an error and re-attaches via ring replay
    /// (the web client reconnects automatically), so past `maxOutstandingBytes`
    /// still unacknowledged this connection is told `lagging` and closed.
    private func enqueue(_ data: Data) {
        queue.async { [weak self] in
            guard let self, !self.finished, !self.lagging else { return }
            guard self.outstandingBytes + data.count <= self.maxOutstandingBytes else {
                self.lagging = true
                let message = RemoteServerMessage
                    .error(code: "lagging",
                           message: "output backlog exceeded; reattach to resync")
                    .encoded()
                // Same teardown shape as the failed-decoder path: write the
                // error, then a close frame whose completion cancels the
                // socket, and let the state handler drive `finish()`.
                // Calling `finish()` here instead would drop this handler
                // from the server's dictionary — and with it the only strong
                // reference — before those sends completed. Neither send is
                // accounted: the connection is already over its cap and
                // these are the last bytes it gets.
                self.send(WebSocketCodec.encodeFrame(.text, Data(message.utf8)))
                self.send(WebSocketCodec.encodeFrame(.close, Data()), thenClose: true)
                return
            }
            self.outstandingBytes += data.count
            self.send(data, accounted: data.count)
        }
    }

    /// `accounted` is the byte count to release from `outstandingBytes` once
    /// the send completes; 0 for anything `enqueue` didn't charge (HTTP
    /// responses, pings, close frames).
    private func send(_ data: Data, thenClose: Bool = false, accounted: Int = 0) {
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            // Already on `queue`: NWConnection delivers completions on the
            // queue it was started with.
            if let self, accounted > 0 { self.outstandingBytes -= accounted }
            if error != nil {
                // Socket failure detected inside a send: just cancel the
                // connection and let the state handler drive finish() —
                // never call broker-lifecycle methods from here (see
                // finish()'s doc comment on the pty-queue deadlock).
                self?.connection.cancel()
                return
            }
            if thenClose { self?.connection.cancel() }
        })
    }
}
