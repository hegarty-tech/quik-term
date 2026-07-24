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

    /// Minimal blocking test client: connect, send one line, read reply.
    private func roundTrip(_ line: String) throws -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }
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
}
