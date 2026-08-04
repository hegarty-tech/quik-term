import Foundation
import Network

/// The write half of a peer connection.
///
/// Exists so `RemoteTabController` can be driven by a fake in tests without
/// standing up a socket.
///
/// `AnyObject`-constrained so the controller can hold the connection
/// **weakly**: one `PeerClient` is shared by every mirrored tab from that
/// peer, the connection layer owns it and routes its pushes back into each
/// controller, and a strong reference the other way closes that into a
/// retain cycle. The cost is that a test double must be a class — which a
/// recorder shared across threads wants to be anyway.
protocol PeerSending: AnyObject {
    func send(_ message: RemoteClientMessage)
    func sendBinary(streamId: UInt8, _ data: Data)
}

/// The whole of a peer connection, as `PeerConnections` uses it: the write
/// half above, plus the three callbacks and the two lifecycle calls.
///
/// Exists so the registry — retention, fan-out, the reconnect re-attach — is
/// testable without a socket. `PeerClient`'s own tests drive a real one
/// against a fake server; a test of the *routing* wants to hand a `sessions`
/// push straight to the layer under test, and standing up a WebSocket to do
/// that would be slower, flakier and would test the wrong thing.
protocol PeerConnecting: PeerSending {
    var onMessage: ((RemoteServerMessage) -> Void)? { get set }
    var onBinary: ((UInt8, Data) -> Void)? { get set }
    var onStateChange: ((PeerClient.State) -> Void)? { get set }
    func start()
    func stop()
}

/// One WebSocket to one peer QuikTerm. Shared by every mirrored tab from
/// that peer — streams, not connections, are per-pane, so a peer with two
/// mirrored tabs still holds one socket.
///
/// Uses `NWConnection` rather than raw sockets, matching `RemoteServer` on
/// the other end of the same wire.
///
/// **Callback queue.** `onMessage`, `onBinary` and `onStateChange` are all
/// invoked on this client's private serial queue, in wire order. That
/// ordering is load-bearing: an `attached` ack and the first bytes of that
/// pane's output can arrive in one TCP read, and the caller must see them in
/// that order. A caller that needs main (Task 11 does, for AppKit) should
/// `DispatchQueue.main.async` from inside the callback, which preserves the
/// order because the main queue is FIFO.
///
/// **Threading.** Socket state (`_connection`, buffers, decoder, `attempt`,
/// `generation`) is touched only on `queue`, except `_connection`, which is
/// lock-guarded so `deinit` can release the socket from whatever thread drops
/// the last reference. Everything a caller can read from another thread
/// (`isLive`) or write (`stop()`) goes through `lock`.
final class PeerClient: PeerConnecting {
    enum State: Equatable {
        case connecting
        case live
        case retrying(after: TimeInterval)
        /// Terminal: the peer answered and said no, or there is nothing
        /// valid to connect to. Never retried — see `refuse`.
        case refused(String)
    }

    /// The parsed form of an `origin` string.
    ///
    /// Split out (and `Equatable`) so the parsing rules are testable without
    /// a socket: origin strings come from config and from a paired peer's
    /// URL, and getting the default port wrong is silent — it just never
    /// connects.
    struct Endpoint: Equatable {
        let host: String
        let port: UInt16
        let useTLS: Bool
        let path: String

        init(host: String, port: UInt16, useTLS: Bool, path: String) {
            self.host = host
            self.port = port
            self.useTLS = useTLS
            self.path = path
        }

        /// `ws`/`wss` and their `http`/`https` spellings are all accepted:
        /// the user pairs a peer by pasting the URL they already have, which
        /// is the `http(s)` one the "Copy Remote URL" menu item produces.
        /// Anything else — a bare hostname, a typo, a `file:` URL — is nil,
        /// and `PeerClient` turns that into `.refused` rather than a retry
        /// loop that would hide the typo forever.
        init?(origin: String) {
            let trimmed = origin.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  let host = url.host, !host.isEmpty
            else { return nil }
            switch scheme {
            case "ws", "http": useTLS = false
            case "wss", "https": useTLS = true
            default: return nil
            }
            self.host = host
            // Defaults mirror the two ways a peer is actually reachable: a
            // direct `ws://` hit on `[remote] port`, or a `wss://` hit on
            // whatever `tailscale serve` fronted at 443.
            if let explicit = url.port, let narrowed = UInt16(exactly: explicit) {
                port = narrowed
            } else {
                port = useTLS ? 443 : QuikConfig.default.remote.port
            }
            let urlPath = url.path
            path = urlPath.isEmpty || urlPath == "/" ? "/ws" : urlPath
        }

        /// The `Host` header's authority. `URL.host` strips the brackets from
        /// an IPv6 literal ("[fd7a::1]" -> "fd7a::1"), and a Tailscale peer is
        /// routinely addressed by one — without re-bracketing (RFC 3986
        /// §3.2.2) the header would read `fd7a::1:7677`, where the port is
        /// indistinguishable from another hextet.
        var authority: String {
            host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
        }
    }

    /// Set these **before** `start()`. They are read from this client's
    /// private queue, so assigning one while the socket is already running is
    /// a data race — the same contract `RemoteServer`'s `onStartFailure`
    /// carries.

    var onMessage: ((RemoteServerMessage) -> Void)?
    var onBinary: ((UInt8, Data) -> Void)?
    var onStateChange: ((State) -> Void)?

    private let endpoint: Endpoint?
    private let token: String
    private let scheduler: ControlScheduling
    private let queue = DispatchQueue(label: "quikterm.peer-client")

    // `queue` only.
    private var handshakeKey = ""
    private var handshakeBuffer = Data()
    private var upgraded = false
    private var decoder = WebSocketFrameDecoder()
    private var attempt = 0
    private var started = false
    /// Bumped on every connect and every teardown, and captured by every
    /// `NWConnection` callback. A cancelled connection still delivers
    /// `.cancelled` and a final receive completion; without this a teardown
    /// would immediately be reported back as a fresh transport failure and
    /// schedule a spurious retry — including right after a refusal.
    private var generation = 0

    private let lock = NSLock()
    private var _connection: NWConnection?
    private var _live = false
    private var _stopped = false
    /// Set by `refuse`. Terminal: nothing reconnects afterwards.
    private var _terminal = false

    /// 1s doubling to a 30s cap. The cap matters more than the curve: a
    /// laptop lid closed overnight should reconnect within half a minute of
    /// opening, not after an hour of exponential growth.
    private static let baseDelay: TimeInterval = 1
    private static let maxDelay: TimeInterval = 30

    /// Above this many bytes with no `\r\n\r\n`, whatever is on the other
    /// end is not answering a WebSocket handshake. Same reasoning (and the
    /// same 32 KB) as `RemoteServer`'s `maxHeaderBytes`, from the other
    /// direction.
    private static let maxHandshakeBytes = 32 * 1024

    /// GCD-backed scheduler wrapping this client's own queue, so retries land
    /// where every other piece of socket state is already confined. Built in
    /// `init` rather than as a default argument because a default argument
    /// cannot reference `self.queue`.
    private final class QueueScheduler: ControlScheduling {
        private let queue: DispatchQueue
        init(queue: DispatchQueue) { self.queue = queue }
        func after(_ seconds: Double, _ work: @escaping () -> Void) {
            queue.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    /// `scheduler` is the time seam (`ControlScheduling`); nil means the real
    /// clock. Tests pass a manual one so backoff is asserted rather than
    /// slept through.
    init(origin: String, token: String, scheduler: ControlScheduling? = nil) {
        self.endpoint = Endpoint(origin: origin)
        self.token = token
        self.scheduler = scheduler ?? QueueScheduler(queue: queue)
    }

    deinit {
        // Releases the file descriptor if the owner dropped the client
        // without calling `stop()`. `_connection` is lock-guarded precisely
        // so this is safe from an arbitrary thread.
        let connection = takeConnection()
        connection?.stateUpdateHandler = nil
        connection?.cancel()
    }

    var isLive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _live
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.started else { return }
            self.started = true
            self.connect()
        }
    }

    /// The user closing the mirrored tab. Terminal from the caller's point of
    /// view: `isLive` goes false immediately (synchronously, so a caller can
    /// trust it on the next line) and no scheduled retry will reconnect.
    func stop() {
        lock.lock()
        _stopped = true
        _live = false
        lock.unlock()
        queue.async { [weak self] in self?.teardown() }
    }

    // MARK: - PeerSending

    /// Dropped if the socket is not upgraded yet. Buffering instead would
    /// mean an unbounded queue behind a peer that never answers, and the
    /// caller already has `onStateChange` to know when it is worth speaking.
    func send(_ message: RemoteClientMessage) {
        let payload = Data(message.encoded().utf8)
        queue.async { [weak self] in
            guard let self, self.upgraded else { return }
            self.write(WebSocketClientCodec.encodeMasked(.text, payload))
        }
    }

    /// Binary frames are `[streamId:1][raw bytes]` in both directions.
    func sendBinary(streamId: UInt8, _ data: Data) {
        var framed = Data([streamId])
        framed.append(data)
        queue.async { [weak self] in
            guard let self, self.upgraded else { return }
            self.write(WebSocketClientCodec.encodeMasked(.binary, framed))
        }
    }

    // MARK: - Connection lifecycle

    /// `queue` only.
    private func connect() {
        guard !isStopped, !isTerminal else { return }
        guard let endpoint, let port = NWEndpoint.Port(rawValue: endpoint.port) else {
            // Nothing to back off to: a retry loop against an unparseable
            // address would spin forever and hide the mistake.
            refuse("not a usable peer address")
            return
        }
        generation += 1
        let gen = generation
        upgraded = false
        handshakeBuffer = Data()
        decoder = WebSocketFrameDecoder()
        handshakeKey = WebSocketClientCodec.randomKey()
        setState(.connecting)

        // Keepalive for the same reason `RemoteServer` sets it: a phone or a
        // closed lid takes the TCP connection half-open with no FIN and no
        // error, and only the keepalive notices.
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 10
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: endpoint.useTLS ? NWProtocolTLS.Options() : nil,
                                      tcp: tcp)
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host),
                                      port: port, using: parameters)
        setConnection(connection)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.sendHandshake(gen)
            case .waiting(let error):
                // NOT a no-op: a refused connection (nothing listening)
                // parks an NWConnection in `.waiting` indefinitely, retrying
                // on its own schedule and never reporting `.failed`. Backoff
                // is this client's job, so waiting counts as a failure.
                self.fail(gen, "connection waiting: \(error)")
            case .failed(let error):
                self.fail(gen, "connection failed: \(error)")
            // `.cancelled` is deliberately absent: `teardown()` nils this
            // handler before cancelling, so the only cancellations that reach
            // an installed handler cannot happen. Treating it as a failure
            // here would be dead code that reads like a retry path.
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(connection, gen)
    }

    /// `queue` only. Idempotent.
    private func teardown() {
        generation += 1
        let connection = takeConnection()
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        upgraded = false
        handshakeBuffer = Data()
        decoder = WebSocketFrameDecoder()
        lock.lock()
        _live = false
        lock.unlock()
    }

    /// Transport-level failure: retried with backoff. Distinct from
    /// `refuse`, which is terminal — see that method.
    private func fail(_ gen: Int, _ reason: String) {
        guard gen == generation, !isStopped, !isTerminal else { return }
        teardown()
        let delay = min(Self.baseDelay * pow(2, Double(attempt)), Self.maxDelay)
        attempt += 1
        setState(.retrying(after: delay))
        scheduler.after(delay) { [weak self] in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self, !self.isStopped, !self.isTerminal else { return }
                self.connect()
            }
        }
    }

    /// The peer answered and said no. **Never retried.**
    ///
    /// `RemoteAuth` allows three failures per 300s per host before a
    /// five-minute cooldown, so a client that backs off and retries against a
    /// rotated token locks the user out of their own Mac — and the user meets
    /// it as a device that worked yesterday mysteriously failing, with
    /// nothing on screen connecting the two. The only recovery is the user
    /// re-pairing with the right token, which builds a new `PeerClient`.
    private func refuse(_ reason: String) {
        lock.lock()
        guard !_terminal else { lock.unlock(); return }
        _terminal = true
        lock.unlock()
        teardown()
        setState(.refused(reason))
    }

    // MARK: - Handshake and framing

    private func sendHandshake(_ gen: Int) {
        guard gen == generation, let endpoint else { return }
        let request = WebSocketClientCodec.handshakeRequest(
            host: endpoint.authority, path: endpoint.path, key: handshakeKey)
        write(request)
    }

    private func receive(_ connection: NWConnection, _ gen: Int) {
        connection.receive(minimumIncompleteLength: 1,
                           maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            guard let self, gen == self.generation else { return }
            if let data, !data.isEmpty { self.consume(data, gen) }
            // `consume` may have torn the connection down (a refusal, a
            // failed decoder); re-check before deciding what a completion
            // means or starting another read.
            guard gen == self.generation else { return }
            if isComplete || error != nil {
                self.fail(gen, error.map { "read failed: \($0)" }
                    ?? "peer closed the connection")
                return
            }
            self.receive(connection, gen)
        }
    }

    private func consume(_ data: Data, _ gen: Int) {
        guard !upgraded else {
            consumeFrames(data, gen)
            return
        }
        handshakeBuffer.append(data)
        // Terminator first, cap second. The cap is a guard against a peer
        // that never terminates its header — it must not reject a handshake
        // that *is* terminated and merely arrived alongside a large first read
        // (the 101 and the peer's first frames routinely land together), which
        // is what checking the byte count first would do.
        guard let end = handshakeBuffer.range(of: Data("\r\n\r\n".utf8)) else {
            if handshakeBuffer.count > Self.maxHandshakeBytes {
                fail(gen, "handshake response never terminated")
            }
            return
        }
        let header = Data(handshakeBuffer[..<end.upperBound])
        guard WebSocketClientCodec.acceptsHandshake(header, key: handshakeKey) else {
            // 401/403 is the peer deciding, at the HTTP layer, that this
            // client may not connect — the same class of answer as an `auth`
            // error frame, and retrying it would burn the same budget. Any
            // other non-101 (a 400, a stray web server, a proxy error page)
            // is treated as transport noise and retried.
            if let status = Self.statusCode(header), status == 401 || status == 403 {
                refuse("peer rejected the connection (HTTP \(status))")
            } else {
                fail(gen, "peer did not accept the WebSocket upgrade")
            }
            return
        }
        // The 101 response and the peer's first WebSocket frames routinely
        // arrive in ONE TCP read — `RemoteServer` sends `hello` immediately
        // after the upgrade. Dropping this remainder loses that frame with no
        // symptom other than a mirror that never populates.
        let remainder = Data(handshakeBuffer[end.upperBound...])
        handshakeBuffer = Data()
        upgraded = true
        let auth = RemoteClientMessage.auth(token: token).encoded()
        write(WebSocketClientCodec.encodeMasked(.text, Data(auth.utf8)))
        if !remainder.isEmpty { consumeFrames(remainder, gen) }
    }

    private func consumeFrames(_ data: Data, _ gen: Int) {
        let frames = decoder.feed(data)
        for frame in frames {
            guard gen == generation else { return }
            handle(frame, gen)
        }
        // `WebSocketFrameDecoder` does not recover once `failed` is set —
        // every later `feed` returns `[]`. Left unchecked, this client would
        // sit on a connection it believes is live and silently process
        // nothing forever.
        if decoder.failed, gen == generation {
            fail(gen, "peer sent a malformed WebSocket frame")
        }
    }

    private func handle(_ frame: WebSocketFrameDecoder.Frame, _ gen: Int) {
        switch frame.opcode {
        case .text:
            let text = String(decoding: frame.payload, as: UTF8.self)
            // An unknown message type decodes to nil. Ignoring it is the
            // protocol's additive contract (see `RemoteServerMessage.decode`),
            // not an error.
            guard let message = RemoteServerMessage.decode(text) else { return }
            handle(message)
        case .binary:
            // A binary frame with no stream id names no pane. There is no
            // safe default — dropping it is the mirror of what the server
            // does with the same violation from a client.
            guard let streamId = frame.payload.first else { return }
            // `Data(...)` re-bases the slice: `dropFirst()` leaves a non-zero
            // `startIndex`, and callers index payloads from 0.
            onBinary?(streamId, Data(frame.payload.dropFirst()))
        case .ping:
            write(WebSocketClientCodec.encodeMasked(.pong, frame.payload))
        case .pong:
            break
        case .close:
            write(WebSocketClientCodec.encodeMasked(.close, Data()))
            fail(gen, "peer closed the connection")
        }
    }

    private func handle(_ message: RemoteServerMessage) {
        switch message {
        case .authed:
            // Reset the curve here, not on TCP connect: a peer that accepts
            // connections and then drops them is still broken, and only a
            // completed authentication proves otherwise.
            attempt = 0
            onMessage?(message)
            lock.lock()
            _live = true
            lock.unlock()
            setState(.live)
        case .error(let code, let text) where code == "auth":
            onMessage?(message)
            refuse(text.isEmpty ? "the peer rejected this token" : text)
        default:
            onMessage?(message)
        }
    }

    // MARK: - Plumbing

    private func write(_ data: Data) {
        guard let connection = currentConnection else { return }
        let gen = generation
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, let error else { return }
            self.fail(gen, "write failed: \(error)")
        })
    }

    /// The state is *pushed*, never stored: `onStateChange` is the only
    /// consumer, and `PeerConnections.lastState` is where the last value is
    /// kept for the replay a newly-opened mirror needs. A second copy here
    /// would be a second source of truth that nothing read.
    private func setState(_ new: State) {
        onStateChange?(new)
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _stopped
    }

    private var isTerminal: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _terminal
    }

    private var currentConnection: NWConnection? {
        lock.lock()
        defer { lock.unlock() }
        return _connection
    }

    private func setConnection(_ connection: NWConnection?) {
        lock.lock()
        _connection = connection
        lock.unlock()
    }

    private func takeConnection() -> NWConnection? {
        lock.lock()
        defer { lock.unlock() }
        let connection = _connection
        _connection = nil
        return connection
    }

    /// The numeric status of an HTTP response head, or nil if it does not
    /// look like one.
    private static func statusCode(_ header: Data) -> Int? {
        let text = String(decoding: header.prefix(128), as: UTF8.self)
        guard let statusLine = text.split(separator: "\r\n").first else { return nil }
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        return Int(parts[1])
    }
}
