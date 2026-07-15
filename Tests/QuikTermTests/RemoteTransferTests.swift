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
            ["/tmp/qt/0/report.pdf", "/tmp/qt/1/dir"])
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

final class RemoteTransferUploadTests: XCTestCase {
    private let dest = SSHDestination(destination: "devbox", port: nil, login: nil)

    /// Records each invocation and replies with scripted exit codes.
    private final class FakeRunner {
        var calls: [(tool: String, args: [String], env: [String: String])] = []
        var codes: [Int32]
        init(codes: [Int32]) { self.codes = codes }
        func run(_ tool: String, _ args: [String], _ env: [String: String],
                 _ done: @escaping (Int32) -> Void) {
            calls.append((tool, args, env))
            done(codes.removeFirst())
        }
    }

    func testHappyPathBatch() {
        let fake = FakeRunner(codes: [0, 0])  // mkdir ok, scp ok
        var result: Result<[String], RemoteTransfer.Failure>?
        RemoteTransfer.upload(localPaths: ["/a/x.png"], to: dest,
                              runner: fake.run) { result = $0 }
        XCTAssertEqual(fake.calls.count, 2)
        XCTAssertEqual(fake.calls[0].tool, "/usr/bin/ssh")
        XCTAssertTrue(fake.calls[0].args.contains("BatchMode=yes"))
        XCTAssertTrue(fake.calls[0].env.isEmpty)
        XCTAssertEqual(fake.calls[1].tool, "/usr/bin/scp")
        guard case .success(let paths)? = result else {
            return XCTFail("expected success, got \(String(describing: result))")
        }
        XCTAssertEqual(paths.count, 1)
        XCTAssertTrue(paths[0].hasPrefix("/tmp/quikterm-"))
        XCTAssertTrue(paths[0].hasSuffix("/x.png"))
    }

    func testBatchAuthFailureRetriesWithAskpass() {
        let fake = FakeRunner(codes: [255, 0, 0])  // batch mkdir fails → retry
        var result: Result<[String], RemoteTransfer.Failure>?
        RemoteTransfer.upload(localPaths: ["/a/x.png"], to: dest,
                              runner: fake.run) { result = $0 }
        XCTAssertEqual(fake.calls.count, 3)
        // Retry drops BatchMode and gains the askpass environment.
        XCTAssertFalse(fake.calls[1].args.contains("BatchMode=yes"))
        XCTAssertNotNil(fake.calls[1].env["SSH_ASKPASS"])
        XCTAssertEqual(fake.calls[1].env["SSH_ASKPASS_REQUIRE"], "force")
        guard case .success? = result else { return XCTFail("expected success") }
    }

    func testBothAttemptsFailingIsFailure() {
        let fake = FakeRunner(codes: [255, 255])  // batch mkdir, askpass mkdir
        var result: Result<[String], RemoteTransfer.Failure>?
        RemoteTransfer.upload(localPaths: ["/a/x.png"], to: dest,
                              runner: fake.run) { result = $0 }
        guard case .failure? = result else { return XCTFail("expected failure") }
    }

    func testSCPFailureAfterRetryIsFailure() {
        let fake = FakeRunner(codes: [0, 1])  // mkdir ok, scp fails (batch)…
        // …then retry: mkdir ok, scp fails again.
        fake.codes += [0, 1]
        var result: Result<[String], RemoteTransfer.Failure>?
        RemoteTransfer.upload(localPaths: ["/a/x.png"], to: dest,
                              runner: fake.run) { result = $0 }
        XCTAssertEqual(fake.calls.count, 4)
        guard case .failure? = result else { return XCTFail("expected failure") }
    }

    func testMultipleFilesGetDistinctRemoteSubdirs() {
        let fake = FakeRunner(codes: [0, 0, 0])  // mkdir ok, scp #0 ok, scp #1 ok
        var result: Result<[String], RemoteTransfer.Failure>?
        var completions = 0
        RemoteTransfer.upload(localPaths: ["/a/Screenshot.png", "/b/Screenshot.png"], to: dest,
                              runner: fake.run) { result = $0; completions += 1 }
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(fake.calls.count, 3)
        XCTAssertEqual(fake.calls[0].tool, "/usr/bin/ssh")
        XCTAssertTrue(fake.calls[0].args.contains { $0.hasSuffix("/0") })
        XCTAssertTrue(fake.calls[0].args.contains { $0.hasSuffix("/1") })
        XCTAssertEqual(fake.calls[1].tool, "/usr/bin/scp")
        XCTAssertEqual(fake.calls[2].tool, "/usr/bin/scp")
        guard case .success(let paths)? = result else {
            return XCTFail("expected success, got \(String(describing: result))")
        }
        XCTAssertEqual(paths.count, 2)
        XCTAssertNotEqual(paths[0], paths[1])
        XCTAssertTrue(paths.contains { $0.contains("/0/Screenshot.png") })
        XCTAssertTrue(paths.contains { $0.contains("/1/Screenshot.png") })
    }

    func testMultiFileSecondScpFailureIsFailure() {
        // batch: mkdir ok, scp0 ok, scp1 fail → retry: mkdir ok, scp0 ok, scp1 fail
        let fake = FakeRunner(codes: [0, 0, 1, 0, 0, 1])
        var result: Result<[String], RemoteTransfer.Failure>?
        var completions = 0
        RemoteTransfer.upload(localPaths: ["/a/x.png", "/b/x.png"], to: dest,
                              runner: fake.run) { result = $0; completions += 1 }
        XCTAssertEqual(completions, 1)
        guard case .failure? = result else { return XCTFail("expected failure") }
    }
}
