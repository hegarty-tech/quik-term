import XCTest
@testable import QuikTermCore
@testable import QuikTermMuxShared

final class PtySessionRelayTests: XCTestCase {
    private func connect(_ path: String) -> Int32 {
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            _ = path.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(sock, $0, size)
            }
        }
        XCTAssertEqual(rc, 0, "connect to \(path)")
        return sock
    }

    func testRelayReceivesOutputAndInjectsInput() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        let sock = connect(session.socketPath)
        defer { close(sock) }
        // Relay input → shell; echo returns as data frames to the relay.
        let frame = MuxFrameCodec.encode(.data(Data("ping\n".utf8)))
        frame.withUnsafeBytes { _ = write(sock, $0.baseAddress, $0.count) }
        let decoder = MuxFrameDecoder()
        var seen = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(5)
        while !String(decoding: seen, as: UTF8.self).contains("ping"),
              Date() < deadline {
            let n = read(sock, &buf, buf.count)
            guard n > 0 else { continue }
            for f in decoder.feed(Data(buf[0..<n])) {
                if case .data(let d) = f { seen.append(d) }
            }
        }
        XCTAssertTrue(String(decoding: seen, as: UTF8.self).contains("ping"))
    }

    func testRelayWinsizeSetsLocalGrid() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        let sock = connect(session.socketPath)
        defer { close(sock) }
        let frame = MuxFrameCodec.encode(.winsize(cols: 150, rows: 42))
        frame.withUnsafeBytes { _ = write(sock, $0.baseAddress, $0.count) }
        let deadline = Date().addingTimeInterval(5)
        while session.gridForTesting() != (150, 42), Date() < deadline {
            usleep(50_000)
        }
        XCTAssertEqual(session.gridForTesting().cols, 150)
        XCTAssertEqual(session.gridForTesting().rows, 42)
    }
}
