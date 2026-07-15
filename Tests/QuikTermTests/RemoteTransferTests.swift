import XCTest
@testable import QuikTermCore

final class RemoteTransferArgsTests: XCTestCase {
    private let dest = SSHDestination(destination: "devbox", port: "2222", login: "bill")

    func testSSHArgs() {
        let args = RemoteTransfer.sshArgs(dest: dest, controlPath: "/cp", batch: true,
                                          remoteCommand: ["mkdir", "-p", "/tmp/qt"])
        XCTAssertEqual(args, [
            "-o", "ControlMaster=auto", "-o", "ControlPath=/cp/%C",
            "-o", "ControlPersist=10m", "-o", "ConnectTimeout=10",
            "-o", "BatchMode=yes",
            "-p", "2222", "-l", "bill", "devbox", "mkdir", "-p", "/tmp/qt",
        ])
    }

    func testSCPArgsUsesCapitalPAndLoginPrefix() {
        let args = RemoteTransfer.scpArgs(dest: dest, controlPath: "/cp", batch: false,
                                          localPaths: ["/a/x.png"], remoteDir: "/tmp/qt")
        XCTAssertEqual(args, [
            "-r",
            "-o", "ControlMaster=auto", "-o", "ControlPath=/cp/%C",
            "-o", "ControlPersist=10m", "-o", "ConnectTimeout=10",
            "-P", "2222",
            "--", "/a/x.png", "bill@devbox:/tmp/qt/",
        ])
    }

    func testSCPLoginNotDuplicatedWhenDestinationHasUser() {
        let d = SSHDestination(destination: "bill@devbox", port: nil, login: "bill")
        let args = RemoteTransfer.scpArgs(dest: d, controlPath: "/cp", batch: true,
                                          localPaths: ["/a/x.png"], remoteDir: "/tmp/qt")
        XCTAssertEqual(args.last, "bill@devbox:/tmp/qt/")
    }

    func testSCPArgsGuardsLeadingDashPaths() {
        let args = RemoteTransfer.scpArgs(dest: dest, controlPath: "/cp", batch: false,
                                          localPaths: ["-oProxyCommand=evil"], remoteDir: "/tmp/qt")
        guard let dashIndex = args.firstIndex(of: "--"),
              let evilIndex = args.firstIndex(of: "-oProxyCommand=evil") else {
            XCTFail("Expected '--' and '-oProxyCommand=evil' in args")
            return
        }
        XCTAssertLessThan(dashIndex, evilIndex, "-- should appear before the malicious path")
    }

    func testRemotePathsPreserveBasenames() {
        XCTAssertEqual(
            RemoteTransfer.remotePaths(localPaths: ["/a/report.pdf", "/b/dir"],
                                       remoteDir: "/tmp/qt"),
            ["/tmp/qt/report.pdf", "/tmp/qt/dir"])
    }

    func testEnsureAskpassWritesExecutableScript() throws {
        let path = try RemoteTransfer.ensureAskpass()
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: path, isDirectory: &isDir))
        XCTAssertFalse(isDir.boolValue)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: path))
        let content = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertTrue(content.contains("osascript"))
        XCTAssertTrue(content.contains("hidden answer"))
    }
}
