import Foundation

/// The relay's whole job: sit between ghostty's pty (fds 0/1 in the real
/// binary) and the app's session socket, shuttling bytes. Kept in the
/// shared library so it is testable with socketpairs.
public enum RelayLoop {
    public static func run(ttyFD: Int32, socketFD: Int32, winchFD: Int32) {
        let decoder = MuxFrameDecoder()
        var buf = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            var fds = [
                pollfd(fd: ttyFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: winchFD, events: Int16(POLLIN), revents: 0),
            ]
            guard poll(&fds, 3, -1) >= 0 || errno == EINTR else { return }

            if fds[0].revents & Int16(POLLIN) != 0 {
                let n = read(ttyFD, &buf, buf.count)
                guard n > 0 else { return }
                writeAll(socketFD, MuxFrameCodec.encode(.data(Data(buf[0..<n]))))
            }
            if fds[1].revents & Int16(POLLIN) != 0 {
                let n = read(socketFD, &buf, buf.count)
                guard n > 0 else { return }
                for frame in decoder.feed(Data(buf[0..<n])) {
                    if case .data(let payload) = frame { writeAll(ttyFD, payload) }
                }
            }
            if fds[2].revents & Int16(POLLIN) != 0 {
                var one = [UInt8](repeating: 0, count: 64)
                _ = read(winchFD, &one, one.count)
                sendWinsize(ttyFD: ttyFD, socketFD: socketFD)
            }
            if fds[0].revents & Int16(POLLHUP | POLLERR) != 0 { return }
            if fds[1].revents & Int16(POLLHUP | POLLERR) != 0 { return }
        }
    }

    /// TIOCGWINSZ on a non-tty fails silently (tests use socketpairs).
    public static func sendWinsize(ttyFD: Int32, socketFD: Int32) {
        var ws = winsize()
        guard ioctl(ttyFD, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0 else { return }
        writeAll(socketFD, MuxFrameCodec.encode(
            .winsize(cols: ws.ws_col, rows: ws.ws_row)))
    }

    static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                guard n > 0 else { return }
                offset += n
            }
        }
    }
}
