import Foundation

/// Accepts connections on a Unix socket; one newline-terminated request
/// per connection, one response line back, then the server closes. All
/// socket work stays on private queues — the handler decides threading.
final class ControlServer {
    private let socketPath: String
    private let readTimeout: Double
    private let handler: (String, @escaping (String) -> Void) -> Void
    private let queue = DispatchQueue(label: "quikterm.control-server")
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    /// Requests have no business being big; cap protects the app from a
    /// runaway client.
    private static let maxRequestBytes = 1 << 20

    init(socketPath: String,
         readTimeout: Double = 10,
         handler: @escaping (String, @escaping (String) -> Void) -> Void) {
        self.socketPath = socketPath
        self.readTimeout = readTimeout
        self.handler = handler
    }

    deinit { stop() }

    func start() throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlServerError.socket(errno) }
        unlink(socketPath) // stale file from a previous run

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard socketPath.utf8.count <= maxLen else {
            Darwin.close(fd)
            throw ControlServerError.pathTooLong
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            _ = socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, size)
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            throw ControlServerError.bind(errno)
        }
        // The socket is a command channel into the user's shells — owner only.
        // chmod failure is exercised only by inspection (requires /tmp mount RO or similar).
        guard chmod(socketPath, 0o600) == 0 else {
            Darwin.close(fd)
            unlink(socketPath)
            throw ControlServerError.chmod(errno)
        }
        guard Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            throw ControlServerError.listen(errno)
        }

        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        // Capture fd by value (mirroring the cancel handler below) rather than
        // reading self.listenFD from the event handler: stop() writes -1 to
        // that property from the caller's thread, racing this queue's reads.
        source.setEventHandler { [weak self] in self?.acceptOne(listenFD: fd) }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        acceptSource = source
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
        unlink(socketPath)
    }

    private func acceptOne(listenFD: Int32) {
        let fd = accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        // A reply to a client that's already gone (e.g. `quikterm run --wait`
        // interrupted before the reply, up to `readTimeout` later) must fail
        // with EPIPE, not raise SIGPIPE and kill the app.
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        // SO_RCVTIMEO is per-read; a slow-trickling client is bounded by the 1MB cap, not the timeout.
        let floorTimeout = floor(readTimeout)
        var tv = timeval(tv_sec: Int(floorTimeout), tv_usec: Int32((readTimeout - floorTimeout) * 1_000_000))
        guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            // A connection we can't bound we don't serve.
            Darwin.close(fd)
            return
        }
        // Same bound on the write side: a connected-but-not-reading client
        // gets dropped rather than stalling the server on a full send buffer.
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        // Each connection is tiny (one line in, one out); a global-queue
        // blocking read keeps the code simple and can't wedge the main thread.
        DispatchQueue.global(qos: .userInitiated).async { [handler] in
            guard let line = Self.readLine(fd) else {
                Darwin.close(fd)
                return
            }
            handler(line) { response in
                // The handler may invoke this from any thread it likes (main,
                // for most commands); hop the write+close off so a stalled or
                // vanished client can never block the caller.
                DispatchQueue.global(qos: .userInitiated).async {
                    let payload = response + "\n"
                    // Best-effort reply; the connection is closed either way.
                    payload.withCString { _ = Darwin.write(fd, $0, strlen($0)) }
                    Darwin.close(fd)
                }
            }
        }
    }

    private static func readLine(_ fd: Int32) -> String? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while data.count < maxRequestBytes {
            let n = Darwin.read(fd, &buf, buf.count)
            guard n > 0 else { return nil }
            if let newline = buf[0..<n].firstIndex(of: UInt8(ascii: "\n")) {
                data.append(contentsOf: buf[0..<newline])
                return String(decoding: data, as: UTF8.self)
            }
            data.append(contentsOf: buf[0..<n])
        }
        return nil
    }
}

enum ControlServerError: Error {
    case socket(Int32), bind(Int32), listen(Int32), chmod(Int32), pathTooLong
}
