import XCTest
@testable import QuikTermCore

final class SSHDestinationTests: XCTestCase {
    func testPlainHost() {
        XCTAssertEqual(SSHDestination.parse(argv: ["ssh", "devbox"]),
                       SSHDestination(destination: "devbox", port: nil, login: nil))
    }

    func testUserAtHost() {
        XCTAssertEqual(SSHDestination.parse(argv: ["ssh", "bill@10.0.0.5"])?.destination,
                       "bill@10.0.0.5")
    }

    func testSeparatePortAndLogin() {
        let d = SSHDestination.parse(argv: ["ssh", "-p", "2222", "-l", "bill", "devbox"])
        XCTAssertEqual(d, SSHDestination(destination: "devbox", port: "2222", login: "bill"))
    }

    func testInlinePortValue() {
        XCTAssertEqual(SSHDestination.parse(argv: ["ssh", "-p2222", "devbox"])?.port, "2222")
    }

    func testBooleanFlagsSkipped() {
        // -A and -t take no value; host must not be eaten as their value.
        XCTAssertEqual(SSHDestination.parse(argv: ["ssh", "-A", "-t", "devbox"])?.destination,
                       "devbox")
    }

    func testValueFlagConsumesItsValue() {
        // "-i key" — "key" must not be mistaken for the destination.
        let d = SSHDestination.parse(argv: ["ssh", "-i", "~/.ssh/id_ed25519", "devbox"])
        XCTAssertEqual(d?.destination, "devbox")
    }

    func testRemoteCommandIgnored() {
        // Everything after the destination is the remote command.
        let d = SSHDestination.parse(argv: ["ssh", "devbox", "tmux", "attach"])
        XCTAssertEqual(d, SSHDestination(destination: "devbox", port: nil, login: nil))
    }

    func testJumpHostOptionPassesThrough() {
        // -J takes a value; destination is still found. (The -J value itself
        // is not replayed — scp resolves ProxyJump from ~/.ssh/config.)
        XCTAssertEqual(SSHDestination.parse(argv: ["ssh", "-J", "bastion", "inner"])?.destination,
                       "inner")
    }

    func testNoDestinationReturnsNil() {
        XCTAssertNil(SSHDestination.parse(argv: ["ssh", "-p", "2222"]))
        XCTAssertNil(SSHDestination.parse(argv: ["ssh"]))
    }

    func testURIFormUnsupported() {
        XCTAssertNil(SSHDestination.parse(argv: ["ssh", "ssh://bill@devbox:22"]))
    }
}

final class SSHDetectTests: XCTestCase {
    /// Fake process table: pid → (ppid, comm), pid → argv.
    private func detect(start: pid_t,
                        tree: [pid_t: (pid_t, String)],
                        argvs: [pid_t: [String]]) -> SSHDestination? {
        SSHDestination.detect(startingAt: start,
                              info: { tree[$0] },
                              argv: { argvs[$0] })
    }

    func testForegroundIsSSH() {
        let d = detect(start: 300,
                       tree: [300: (200, "ssh"), 200: (1, "zsh")],
                       argvs: [300: ["ssh", "devbox"]])
        XCTAssertEqual(d?.destination, "devbox")
    }

    func testSSHIsAncestorOfForeground() {
        // e.g. ssh spawned a local ProxyCommand child that is foreground.
        let d = detect(start: 400,
                       tree: [400: (300, "nc"), 300: (200, "ssh"), 200: (1, "zsh")],
                       argvs: [300: ["ssh", "-p", "2222", "devbox"]])
        XCTAssertEqual(d?.port, "2222")
    }

    func testStopsAtShell() {
        // An idle shell (or anything non-ssh above it) is not a session.
        XCTAssertNil(detect(start: 200,
                            tree: [200: (1, "zsh")],
                            argvs: [:]))
    }

    func testNonSSHForegroundIsNil() {
        XCTAssertNil(detect(start: 300,
                            tree: [300: (200, "vim"), 200: (1, "zsh")],
                            argvs: [300: ["vim", "notes.md"]]))
    }

    func testUnknownPidIsNil() {
        XCTAssertNil(detect(start: 999, tree: [:], argvs: [:]))
    }
}
