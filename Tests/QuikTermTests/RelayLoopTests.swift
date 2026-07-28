import XCTest
@testable import QuikTermMuxShared

final class RelayLoopTests: XCTestCase {
    // socketpair stands in for both the ghostty pty and the app socket.
    // The test's own end gets a receive timeout: the read loops below check
    // their deadline only *between* reads, so an unbounded read(2) would
    // turn a regression into a hung suite instead of a failing test.
    private func makePair() -> (Int32, Int32) {
        var fds: [Int32] = [0, 0]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fds[0], SOL_SOCKET, SO_RCVTIMEO, &tv,
                   socklen_t(MemoryLayout<timeval>.size))
        return (fds[0], fds[1])
    }

    func testShuttlesBothDirections() {
        let (ttyOurs, ttyRelay) = makePair()
        let (sockOurs, sockRelay) = makePair()
        let winchPipe = Pipe()
        let done = expectation(description: "loop ended")
        DispatchQueue.global().async {
            RelayLoop.run(ttyFD: ttyRelay, socketFD: sockRelay,
                          winchFD: winchPipe.fileHandleForReading.fileDescriptor)
            done.fulfill()
        }
        // tty → socket: framed as data.
        Data("typed".utf8).withUnsafeBytes { _ = write(ttyOurs, $0.baseAddress, $0.count) }
        let decoder = MuxFrameDecoder()
        var got: [MuxFrame] = []
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(5)
        while got.isEmpty, Date() < deadline {
            let n = read(sockOurs, &buf, buf.count)
            if n > 0 { got += decoder.feed(Data(buf[0..<n])) }
        }
        XCTAssertEqual(got.first, .data(Data("typed".utf8)))
        // socket → tty: unframed bytes out.
        let frame = MuxFrameCodec.encode(.data(Data("shellout".utf8)))
        frame.withUnsafeBytes { _ = write(sockOurs, $0.baseAddress, $0.count) }
        var out = Data()
        while !String(decoding: out, as: UTF8.self).contains("shellout"),
              Date() < deadline {
            let n = read(ttyOurs, &buf, buf.count)
            if n > 0 { out.append(contentsOf: buf[0..<n]) }
        }
        XCTAssertTrue(String(decoding: out, as: UTF8.self).contains("shellout"))
        // Closing the socket ends the loop.
        close(sockOurs)
        wait(for: [done], timeout: 5)
        close(ttyOurs); close(ttyRelay); close(sockRelay)
    }
}
