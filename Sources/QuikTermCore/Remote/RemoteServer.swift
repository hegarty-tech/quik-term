import Foundation
import Network

enum RemoteServerError: Error { case badBindAddress, bind(Error) }

/// One TCP port: plain HTTP for the static client, `/ws` upgrades to a
/// WebSocket bridged to RemoteBroker. Hand-rolled HTTP+WS (see plan
/// deviation note 1: NWProtocolWebSocket can't share a port with static
/// file serving).
final class RemoteServer {
    private let bind: String
    private let port: UInt16
    private let staticDir: URL?
    private let broker: RemoteBroker
    private let queue = DispatchQueue(label: "quikterm.remote-server")
    private var listener: NWListener?
    private var handlers: [ObjectIdentifier: ConnectionHandler] = [:]
    private(set) var boundPort: UInt16?

    init(bind: String, port: UInt16, staticDir: URL?,
         facade: AppFacade, auth: RemoteAuth) {
        self.bind = bind
        self.port = port
        self.staticDir = staticDir
        self.broker = RemoteBroker(facade: facade, auth: auth)
    }

    func start() throws {
        let parameters = NWParameters.tcp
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
            if case .ready = state {
                self?.boundPort = listener.port?.rawValue
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        handlers.values.forEach { $0.cancel() }
        handlers.removeAll()
        boundPort = nil
    }

    /// Called from AppDelegate on tab/pwd changes (any thread).
    func tabsChanged() {
        DispatchQueue.main.async { [broker] in broker.broadcastSessions() }
    }

    private func accept(_ connection: NWConnection) {
        let handler = ConnectionHandler(
            connection: connection, staticDir: staticDir, broker: broker,
            queue: queue)
        handlers[ObjectIdentifier(handler)] = handler
        handler.onFinish = { [weak self] in
            self?.handlers.removeValue(forKey: ObjectIdentifier(handler))
        }
        handler.start()
    }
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

    /// Real TCP peer host, never a client-supplied header: a spoofable
    /// Host/X-Forwarded-For would let an attacker trigger another device's
    /// auth cooldown or borrow its known-good status.
    private var host: String {
        if case .hostPort(let host, _) = connection.endpoint { return "\(host)" }
        return "unknown"
    }

    init(connection: NWConnection, staticDir: URL?, broker: RemoteBroker,
         queue: DispatchQueue) {
        self.connection = connection
        self.staticDir = staticDir
        self.broker = broker
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish() }
            if case .cancelled = state { self?.finish() }
        }
        connection.start(queue: queue)
        receive()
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
        if upgraded {
            let frames = wsDecoder.feed(data)
            // Each frame is dispatched to main *individually*, not as one
            // batch: RemoteBroker.Connection.handleText defers stateful
            // work (e.g. attach) to a further `DispatchQueue.main.async`
            // hop of its own, even when already called from main. A real
            // client can fire an attach followed immediately by binary
            // input without waiting for the "attached" ack, so both frames
            // can arrive in the same `receive()` batch. Submitting each
            // frame as its own `main.sync` call lets that deferred hop's
            // block interleave *between* our per-frame calls on the main
            // queue's FIFO — so by the time the binary frame's handler
            // runs, the preceding attach has actually landed. Wrapping the
            // whole loop in one `main.sync` would NOT work: the deferred
            // hop can't run until we yield back to the main run loop,
            // which only happens between separate `main.sync` calls.
            for frame in frames {
                DispatchQueue.main.sync { [weak self] in self?.handleFrame(frame) }
            }
            if wsDecoder.failed {
                // Protocol violation: stop feeding the decoder and tear
                // the socket down after a best-effort close frame.
                enqueue(WebSocketCodec.encodeFrame(.close, Data()))
                queue.async { [weak self] in self?.connection.cancel() }
            }
            return
        }
        httpBuffer.append(data)
        guard httpBuffer.count < 1 << 20 else {
            connection.cancel()
            return
        }
        guard let request = HTTPRequest.parse(httpBuffer) else { return }
        route(request)
    }

    /// Runs on main (see `consume`'s dispatch). Must never touch
    /// `NWConnection` directly — route all socket I/O back through
    /// `enqueue`/`queue`, which are the only things safe to call off the
    /// connection's own queue.
    private func handleFrame(_ frame: WebSocketFrameDecoder.Frame) {
        switch frame.opcode {
        case .text:
            brokerConnection?.handleText(String(decoding: frame.payload, as: UTF8.self))
        case .binary:
            brokerConnection?.handleBinary(frame.payload)
        case .ping:
            enqueue(WebSocketCodec.encodeFrame(.pong, frame.payload))
        case .close:
            enqueue(WebSocketCodec.encodeFrame(.close, Data()))
            queue.async { [weak self] in self?.connection.cancel() }
        case .pong:
            break
        }
    }

    private func route(_ request: HTTPRequest) {
        if request.path == "/ws",
           request.headers["upgrade"]?.lowercased() == "websocket",
           let key = request.headers["sec-websocket-key"] {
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
                sendBinary: { [weak self] data in
                    self?.enqueue(WebSocketCodec.encodeFrame(.binary, data))
                })
            if !leftover.isEmpty { consume(Data(leftover)) }
            return
        }
        serveStatic(request)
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
    private func enqueue(_ data: Data) {
        queue.async { [weak self] in self?.send(data) }
    }

    private func send(_ data: Data, thenClose: Bool = false) {
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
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
