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
// Length-checked: an over-long path would trap on the raw copyMemory.
guard var addr = UnixSocketAddress.make(path: socketPath) else {
    FileHandle.standardError.write(
        Data("quikterm-relay: socket path too long: \(socketPath)\n".utf8))
    exit(64)
}
let connected = UnixSocketAddress.withSockaddr(&addr) {
    connect(sock, $0, UnixSocketAddress.size)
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
