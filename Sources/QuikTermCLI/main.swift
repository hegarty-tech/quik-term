import Darwin
import Foundation
import QuikTermControl

/// quikterm — control a running QuikTerm. Thin by design: parse argv,
/// one request over the control socket, print, exit. Logic lives in
/// QuikTermControl where it is unit-tested.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let invocation: CLIInvocation
switch CLICommand.parse(Array(CommandLine.arguments.dropFirst())) {
case .failure(let error): fail(error.message)
case .success(let inv): invocation = inv
}

let socketPath = FileManager.default.urls(for: .applicationSupportDirectory,
                                          in: .userDomainMask)[0]
    .appendingPathComponent("QuikTerm/control.sock").path

let fd = socket(AF_UNIX, SOCK_STREAM, 0)
guard fd >= 0 else { fail("socket() failed") }
var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
guard socketPath.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else {
    fail("socket path too long: \(socketPath)")
}
withUnsafeMutableBytes(of: &addr.sun_path) { raw in
    _ = socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
}
let connected = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
}
guard connected == 0 else {
    fail("QuikTerm isn't running (or is an old version without the control socket)")
}
// A server reply after we've already given up (or a peer that vanishes
// mid-write) must fail with EPIPE, not raise SIGPIPE and kill the CLI
// with signal 141 instead of printing an error.
var noSigPipe: Int32 = 1
setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

let payload = ControlCodec.encodeRequestLine(invocation.request) + "\n"
let bytes = Array(payload.utf8)
var sent = 0
while sent < bytes.count {
    let n = bytes[sent...].withUnsafeBytes { raw in
        write(fd, raw.baseAddress, raw.count)
    }
    guard n > 0 else { fail("could not send request to QuikTerm (write failed)") }
    sent += n
}

var response = Data()
var buf = [UInt8](repeating: 0, count: 65536)
// The server writes exactly one line per connection, so bytes after
// the newline can't occur — the first newline always ends the response.
while true {
    let n = read(fd, &buf, buf.count)
    if n <= 0 { break }
    response.append(contentsOf: buf[0..<n])
    if buf[0..<n].contains(UInt8(ascii: "\n")) { break }
}
close(fd)

let rawLine = String(decoding: response, as: UTF8.self)
    .trimmingCharacters(in: .newlines)
guard let decoded = try? JSONDecoder().decode(ControlResponse.self, from: Data(rawLine.utf8))
else { fail("unreadable response: \(rawLine)") }

let rendered = CLIOutput.render(decoded, rawLine: rawLine, json: invocation.json)
print(rendered.text)
exit(rendered.exitCode)
