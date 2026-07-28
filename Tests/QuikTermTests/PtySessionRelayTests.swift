import XCTest
@testable import QuikTermCore
@testable import QuikTermMuxShared

final class PtySessionRelayTests: XCTestCase {
    private func connect(_ path: String) -> Int32 {
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard var addr = UnixSocketAddress.make(path: path) else {
            XCTFail("socket path too long: \(path)")
            return sock
        }
        let rc = UnixSocketAddress.withSockaddr(&addr) {
            Darwin.connect(sock, $0, UnixSocketAddress.size)
        }
        XCTAssertEqual(rc, 0, "connect to \(path)")
        // Bound every read on this socket. Without a receive timeout the
        // deadline in `readUntilContains` is only checked *between* reads,
        // so a regression that stops the data flowing hangs the whole suite
        // inside read(2) instead of failing this test.
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        return sock
    }

    /// Reads `.data` frames from `sock` into `seen` until it contains
    /// `needle` or 5s elapse. `connect` gave `sock` a 1s receive timeout,
    /// so a stalled read returns EAGAIN and the deadline is re-checked
    /// rather than being waited past forever.
    private func readUntilContains(_ sock: Int32, _ decoder: MuxFrameDecoder,
                                    _ seen: inout Data, needle: String) {
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(5)
        while !String(decoding: seen, as: UTF8.self).contains(needle),
              Date() < deadline {
            let n = read(sock, &buf, buf.count)
            guard n > 0 else {
                if n == 0 { return } // EOF: no more data is ever coming
                continue
            }
            for f in decoder.feed(Data(buf[0..<n])) {
                if case .data(let d) = f { seen.append(d) }
            }
        }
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
        readUntilContains(sock, decoder, &seen, needle: "ping")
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

    func testSecondRelayReplacesFirstAndReceivesBacklog() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }

        let first = connect(session.socketPath)
        defer { close(first) }

        // Output produced while the first relay is attached becomes part
        // of the ring's backlog by the time the second relay connects.
        session.write(Data("backlog\n".utf8))
        let firstDecoder = MuxFrameDecoder()
        var firstSeen = Data()
        readUntilContains(first, firstDecoder, &firstSeen, needle: "backlog")
        XCTAssertTrue(String(decoding: firstSeen, as: UTF8.self).contains("backlog"),
                      "first relay must see live output before being replaced")

        // A second relay connects: it replaces the first (which stops
        // receiving further output) and must see the ring backlog
        // immediately, without needing fresh shell output.
        let second = connect(session.socketPath)
        defer { close(second) }
        let secondDecoder = MuxFrameDecoder()
        var secondSeen = Data()
        readUntilContains(second, secondDecoder, &secondSeen, needle: "backlog")
        XCTAssertTrue(String(decoding: secondSeen, as: UTF8.self).contains("backlog"),
                      "second relay must receive the ring backlog on connect")

        // Fresh live output reaches the second (now attached) relay too.
        session.write(Data("live\n".utf8))
        readUntilContains(second, secondDecoder, &secondSeen, needle: "live")
        XCTAssertTrue(String(decoding: secondSeen, as: UTF8.self).contains("live"),
                      "second relay must receive live output once attached")

        // The first relay's connection must have been closed when it was
        // replaced: bound the read so a bug (fd left open, no more data)
        // fails the test instead of hanging it.
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(first, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var probe = [UInt8](repeating: 0, count: 16)
        let rc = read(first, &probe, probe.count)
        XCTAssertEqual(rc, 0, "first relay's connection must be closed once replaced")
    }
}
