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
    /// Blocks the caller until every frame already handed to `send` has
    /// reached the transport, or `deadline` passes. See `PeerClient.flush`.
    func flush(until deadline: DispatchTime)
    /// Bring a pending reconnect forward. See `PeerClient.retryNow`.
    func retryNow()
}

/// Whether this Mac has a usable network path at all.
///
/// A seam, because the behaviour worth testing is what a client does when the
/// path comes **back**, and nothing in a unit test can take a tailnet down and
/// put it up again.
///
/// Deliberately reports only the *transition* into satisfied, and never the
/// first observation: `NWPathMonitor` publishes the current path as soon as it
/// starts, and a client that treated that as "the network came back" would
/// reset its backoff moments after every launch — including in the middle of a
/// curve that had already climbed.
protocol NetworkPathWatching: AnyObject {
    var onPathSatisfied: (() -> Void)? { get set }
    func start(queue: DispatchQueue)
    func cancel()
}

/// `NetworkPathWatching` over the real `NWPathMonitor`.
final class SystemNetworkPathWatcher: NetworkPathWatching {
    var onPathSatisfied: (() -> Void)?
    private let monitor = NWPathMonitor()
    /// Touched only on the queue the monitor was started on. Nil until the
    /// first report, which is the baseline and never a transition.
    private var lastStatus: NWPath.Status?

    /// Whether a report is the network *returning*, as opposed to the first
    /// look at it or one satisfied path replacing another.
    ///
    /// Static and pure because it is the whole rule, and the alternative way
    /// to test it would be to unplug the machine mid-suite.
    static func isReturn(previous: NWPath.Status?, current: NWPath.Status) -> Bool {
        // Nil is the baseline `NWPathMonitor` publishes the moment it starts.
        // Treating that as a return would reset the backoff seconds after
        // every launch — including on a curve that had already climbed.
        guard let previous else { return false }
        // A flapping interface (Wi-Fi changing band, a VPN cycling) is exactly
        // what backoff exists for, so only a real unsatisfied → satisfied edge
        // counts.
        return current == .satisfied && previous != .satisfied
    }

    func start(queue: DispatchQueue) {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let previous = self.lastStatus
            self.lastStatus = path.status
            guard Self.isReturn(previous: previous, current: path.status) else { return }
            self.onPathSatisfied?()
        }
        monitor.start(queue: queue)
    }

    func cancel() {
        monitor.pathUpdateHandler = nil
        monitor.cancel()
    }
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
    /// True between scheduling a retry and that retry running — the only
    /// window in which "try now" has anything to bring forward. Mid-connect
    /// there is already an attempt in flight, and live there is nothing wrong.
    private var awaitingRetry = false
    /// Bumped whenever a retry is scheduled *or* claimed. A scheduled retry
    /// checks it before connecting, so a `retryNow` that took the pending one
    /// over cannot be followed by the timer starting a second `NWConnection`
    /// on the same client. (`ControlScheduling` has no cancel, by design —
    /// the manual scheduler the tests drive is a queue you fire, not a timer
    /// you revoke.)
    private var retrySequence = 0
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

    /// The network-path seam. See `NetworkPathWatching`.
    private let pathWatcher: NetworkPathWatching

    /// `scheduler` is the time seam (`ControlScheduling`); nil means the real
    /// clock. Tests pass a manual one so backoff is asserted rather than
    /// slept through. `pathWatcher` is the same idea for the network coming
    /// back; nil means the real `NWPathMonitor`.
    init(origin: String, token: String, scheduler: ControlScheduling? = nil,
         pathWatcher: NetworkPathWatching? = nil) {
        self.endpoint = Endpoint(origin: origin)
        self.token = token
        self.scheduler = scheduler ?? QueueScheduler(queue: queue)
        self.pathWatcher = pathWatcher ?? SystemNetworkPathWatcher()
    }

    deinit {
        pathWatcher.cancel()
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
            // Inside the `started` guard, not in front of it: `PeerConnections`
            // calls `start()` for every mirror and every browse opened on this
            // peer, and `NWPathMonitor.start` is not something to call twice.
            //
            // Wired before the first `connect` so no path change can fall
            // between them. The watcher publishes on this client's own queue,
            // where every other piece of socket state already lives.
            self.pathWatcher.onPathSatisfied = { [weak self] in self?.retryNow() }
            self.pathWatcher.start(queue: self.queue)
            self.connect()
        }
    }

    /// Bring a pending reconnect forward: reset the backoff curve and connect
    /// **now**.
    ///
    /// Two callers, both of them "the reason to wait has gone away": the
    /// network path becoming satisfied again (a tailnet coming back after an
    /// outage) and the user clicking the reconnect line on a mirrored tab.
    /// Without it a 30s cap means every mirror stays dead for up to half a
    /// minute after the network is demonstrably fine, with no way to say
    /// "try now".
    ///
    /// **A refused client stays refused.** The peer's `RemoteAuth` allows
    /// three failures per 300s per host, so a bad token that retried on every
    /// path change would lock the user out of their own Mac — and a Wi-Fi hop
    /// is something a laptop does several times an hour. `.refused` is the
    /// answer the peer *gave*; nothing about the network changes it. The only
    /// recovery remains re-pairing, which builds a new `PeerClient`.
    ///
    /// **Three independent fences hold that**, and mutation testing found all
    /// three: removing any *one* of them changes nothing observable, because
    /// each alone is sufficient. Recorded here so a future reader does not
    /// delete one as dead code:
    ///
    /// 1. `isTerminal` below, checked before anything is touched;
    /// 2. `awaitingRetry` below — a refusal never leaves a retry parked (see
    ///    `fail`, which is itself terminal-guarded), so there is nothing to
    ///    bring forward;
    /// 3. `connect()`'s own `!isTerminal`, the last line of defence for every
    ///    caller, not just this one.
    ///
    /// A stopped client (the tab was closed) is equally untouchable, and one
    /// that was never started has nothing to bring forward.
    func retryNow() {
        queue.async { [weak self] in
            guard let self, self.started, !self.isStopped, !self.isTerminal else { return }
            self.attempt = 0
            // Only when parked in backoff: mid-connect an attempt is already
            // in flight, and tearing down a live socket to "try now" would be
            // the opposite of responsive.
            guard self.awaitingRetry else { return }
            self.awaitingRetry = false
            self.retrySequence &+= 1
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
        // Belt to `retryNow`'s braces: nothing may reconnect after this, so
        // the path watcher is silenced as well as ignored.
        pathWatcher.cancel()
        queue.async { [weak self] in self?.teardown() }
    }

    /// Blocks the caller until every frame already handed to `send` has been
    /// taken by the transport, or `deadline` passes.
    ///
    /// **The one caller is quitting**, and without this the `detach` a closing
    /// mirror writes never leaves this machine. `send` is asynchronous twice
    /// over — it hops to this client's queue, and `NWConnection.send` then
    /// completes later still — so `applicationWillTerminate` returning is the
    /// end of the process and of every frame still in that pipeline. The peer
    /// would go on holding those streams and their shells until its TCP
    /// connection eventually died of a keepalive.
    ///
    /// FIFO ordering is what makes this correct rather than hopeful: the block
    /// below is enqueued *after* every `send` the caller has already made, so
    /// by the time it runs, each of those has issued its write and is counted.
    ///
    /// `.contentProcessed`, so "flushed" means the bytes are the kernel's, not
    /// that the peer has acknowledged them — which is exactly the guarantee
    /// needed, since an exiting process's socket is drained by the kernel
    /// before the FIN.
    ///
    /// Bounded, never open-ended: a peer that has gone away mid-write must not
    /// be able to hold the quit up.
    func flush(until deadline: DispatchTime) {
        let waiter = DispatchSemaphore(value: 0)
        queue.async { [weak self] in
            guard let self, self.writesInFlight > 0 else { waiter.signal(); return }
            // A previous flush is released rather than stranded — it is waiting
            // on its own deadline, and this one supersedes it.
            self.flushWaiter?.signal()
            self.flushWaiter = waiter
        }
        _ = waiter.wait(timeout: deadline)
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
        // Nothing on the old connection will ever report completion now, so a
        // flush parked behind it is released rather than left to sit out its
        // whole deadline. It has no more to wait for either way.
        writesInFlight = 0
        flushWaiter?.signal()
        flushWaiter = nil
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
        awaitingRetry = true
        retrySequence &+= 1
        let sequence = retrySequence
        setState(.retrying(after: delay))
        // **This work item cannot be cancelled, and that is a decision, not an
        // oversight.** `ControlScheduling` has no cancel by design (the manual
        // scheduler the tests drive is a queue you fire, not a timer you
        // revoke), so `stop()` cannot revoke a retry already parked here.
        //
        // What that costs is a dead timer on this client's queue for up to
        // `maxDelay` after a stop, and *only* that: the block below cannot
        // resurrect anything. Both closure levels are `[weak self]`, so it
        // retains no client, and both re-check `isStopped`/`isTerminal` under
        // the lock before touching a thing — plus `connect()` checks them
        // again. Quitting makes it smaller still: the process is gone.
        //
        // The alternative is a cancellable scheduler, which means changing the
        // seam every other timed path in the app shares to buy back thirty
        // seconds of an idle timer — and adding a cancellation race to the one
        // piece of code that decides whether a mirror ever comes back.
        scheduler.after(delay) { [weak self] in
            guard let self else { return }
            self.queue.async { [weak self] in
                // `sequence`: a `retryNow` may already have taken this retry
                // over and connected. See `retrySequence`.
                guard let self, self.awaitingRetry, sequence == self.retrySequence,
                      !self.isStopped, !self.isTerminal else { return }
                self.awaitingRetry = false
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
        // The second of the two guards keeping a refusal terminal. `retryNow`
        // refuses to act on `isTerminal`, and this stops the network from even
        // asking — so a bad token cannot burn the peer's three-failures-per-300s
        // budget on a laptop that hops Wi-Fi networks all afternoon.
        pathWatcher.cancel()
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

    /// `queue` only — every caller is either a `queue.async` body or an
    /// `NWConnection` callback, and `connection.start(queue:)` puts those on
    /// this same queue.
    private func write(_ data: Data) {
        guard let connection = currentConnection else { return }
        let gen = generation
        writesInFlight += 1
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.wroteOne()
            guard let error else { return }
            self.fail(gen, "write failed: \(error)")
        })
    }

    /// Writes handed to `NWConnection` that have not reported completion, and
    /// whoever is waiting for that count to reach zero. `queue` only; see
    /// `flush`.
    private var writesInFlight = 0
    private var flushWaiter: DispatchSemaphore?

    /// Writes the transport has not finished with. Exists so a test can assert
    /// what `flush` is for — that it returns when this reaches zero, and not
    /// merely at some point afterwards.
    var writesInFlightForTesting: Int { queue.sync { writesInFlight } }

    /// `queue` only.
    private func wroteOne() {
        writesInFlight = max(0, writesInFlight - 1)
        guard writesInFlight == 0, let waiter = flushWaiter else { return }
        flushWaiter = nil
        waiter.signal()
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
