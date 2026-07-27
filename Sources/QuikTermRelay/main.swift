import Foundation
import QuikTermMuxShared

// quikterm-relay: ghostty runs this instead of a shell. Its stdin/stdout
// ARE ghostty's pty; the real shell lives on the app-owned pty at the
// other end of QUIKTERM_MUX_SOCKET.

guard let socketPath = ProcessInfo.processInfo.environment["QUIKTERM_MUX_SOCKET"]
else {
    FileHandle.standardError.write(Data("quikterm-relay: QUIKTERM_MUX_SOCKET not set\n".utf8))
    exit(64)
}

let sock = socket(AF_UNIX, SOCK_STREAM, 0)
var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
withUnsafeMutableBytes(of: &addr.sun_path) { raw in
    _ = socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
}
let size = socklen_t(MemoryLayout<sockaddr_un>.size)
let connected = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(sock, $0, size) }
}
guard connected == 0 else {
    FileHandle.standardError.write(Data("quikterm-relay: cannot reach session\n".utf8))
    exit(69)
}

// Raw mode: ghostty's pty must not echo or cook — the REAL pty's line
// discipline does that. Without this every keystroke doubles.
var termios = Darwin.termios()
if tcgetattr(0, &termios) == 0 {
    var raw = termios
    cfmakeraw(&raw)
    tcsetattr(0, TCSANOW, &raw)
}

// SIGWINCH → self-pipe → winsize frame (signal-safe: handler only writes).
var winchWriteFD: Int32 = -1
var winchPipe: [Int32] = [0, 0]
pipe(&winchPipe)
winchWriteFD = winchPipe[1]
signal(SIGWINCH) { _ in
    var byte: UInt8 = 1
    _ = write(winchWriteFD, &byte, 1)
}

RelayLoop.sendWinsize(ttyFD: 0, socketFD: sock) // initial grid
RelayLoop.run(ttyFD: 0, socketFD: sock, winchFD: winchPipe[0])
exit(0)
