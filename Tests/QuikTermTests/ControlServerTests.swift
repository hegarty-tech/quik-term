import XCTest

@testable import QuikTermCore

final class ControlServerTests: XCTestCase {
    private var dir: URL!
    private var server: ControlServer?

    override func setUpWithError() throws {
        // sun_path caps socket paths at 104 bytes, so the default temporaryDirectory
        // (/var/folders/…) is too long — tests must use /tmp.
        let suffix = UUID().uuidString.prefix(8)
        dir = URL(fileURLWithPath: "/tmp/qt-ctl-\(suffix)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        server?.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    private var socketPath: String { dir.appendingPathComponent("control.sock").path }

    /// Connect to the socket without sending anything; fd must be closed by caller.
    private func connectedSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            _ = socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, size)
            }
        }
        XCTAssertEqual(connected, 0, "connect failed: \(String(cString: strerror(errno)))")
        return fd
    }

    /// Minimal blocking test client: connect, send one line, read reply.
    private func roundTrip(_ line: String) throws -> String {
        let fd = try connectedSocket()
        defer { Darwin.close(fd) }
        let payload = line + "\n"
        _ = payload.withCString { Darwin.write(fd, $0, strlen($0)) }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
            if buf[0..<n].contains(UInt8(ascii: "\n")) { break }
        }
        return String(decoding: out, as: UTF8.self)
            .trimmingCharacters(in: .newlines)
    }

    func testEchoRoundTripAndPermissions() throws {
        let server = ControlServer(socketPath: socketPath) { line, reply in
            reply("got:" + line)
        }
        self.server = server
        try server.start()

        let perms = try FileManager.default
            .attributesOfItem(atPath: socketPath)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600) // validity: a wrong mode must fail here

        XCTAssertEqual(try roundTrip(#"{"cmd":"ping"}"#), #"got:{"cmd":"ping"}"#)
        XCTAssertEqual(try roundTrip("second"), "got:second") // fresh connection each time
    }

    func testStaleSocketFileIsReplaced() throws {
        FileManager.default.createFile(atPath: socketPath, contents: Data("stale".utf8))
        let server = ControlServer(socketPath: socketPath) { line, reply in reply(line) }
        self.server = server
        try server.start() // must not throw EADDRINUSE
        XCTAssertEqual(try roundTrip("x"), "x")
    }

    func testAsyncReplyDelivered() throws {
        // Replies may come later and from another queue (run --wait).
        let server = ControlServer(socketPath: socketPath) { line, reply in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { reply("late:" + line) }
        }
        self.server = server
        try server.start()
        XCTAssertEqual(try roundTrip("hello"), "late:hello")
    }

    func testReplyToClosedPeerDoesNotCrash() throws {
        // Synchronize on the request actually being read before we vanish:
        // accept() on a peer that has *already* fully closed before the
        // server even gets to it is a distinct (and uninteresting) macOS
        // edge case. The scenario under test is the real one — server has
        // the request, client is gone by the time the reply is attempted.
        let received = expectation(description: "handler received line")
        let replied = expectation(description: "handler replied")
        let server = ControlServer(socketPath: socketPath) { line, reply in
            received.fulfill()
            // Delay so the client is gone before the reply write happens.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                reply("late:" + line)
                replied.fulfill()
            }
        }
        self.server = server
        try server.start()
        let fd = try connectedSocket()
        _ = "hello\n".withCString { Darwin.write(fd, $0, strlen($0)) }
        wait(for: [received], timeout: 5)
        Darwin.close(fd) // vanish before the reply
        wait(for: [replied], timeout: 5)
        // Surviving to this line IS the assertion: without SO_NOSIGPIPE the
        // write raises SIGPIPE and kills the test process.
        XCTAssertTrue(true)
    }

    func testSilentClientIsDisconnected() throws {
        // Server must not hold a connect-and-say-nothing client forever.
        let server = ControlServer(socketPath: socketPath, readTimeout: 0.3) { line, reply in
            reply(line)
        }
        self.server = server
        try server.start()
        let fd = try connectedSocket()
        defer { Darwin.close(fd) }
        // send nothing; the server's read should time out and close its side:
        // our read() then sees EOF (0) rather than blocking forever.
        var buf = [UInt8](repeating: 0, count: 16)
        let start = Date()
        let n = Darwin.read(fd, &buf, buf.count)
        XCTAssertLessThanOrEqual(n, 0, "server should close a silent connection")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "must be bounded, not hung")
    }
}
