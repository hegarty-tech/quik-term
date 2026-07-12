import XCTest
@testable import QuikTermCore

final class ForegroundCommandTests: XCTestCase {
    func testQuoting() {
        XCTAssertEqual(ForegroundCommand.quoted("vim"), "vim")
        XCTAssertEqual(ForegroundCommand.quoted("/usr/bin/vim"), "/usr/bin/vim")
        XCTAssertEqual(ForegroundCommand.quoted("my file.txt"), "'my file.txt'")
        XCTAssertEqual(ForegroundCommand.quoted("it's"), "'it'\\''s'")
        XCTAssertEqual(ForegroundCommand.quoted(""), "''")
    }

    func testArgvOfCurrentProcess() {
        let argv = ForegroundCommand.argv(of: getpid())
        XCTAssertNotNil(argv)
        XCTAssertFalse(argv!.isEmpty)
    }

    func testCaptureRejectsInvalidPid() {
        XCTAssertNil(ForegroundCommand.capture(pid: 0))
    }

    func testCaptureOfRealProcess() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        defer { process.terminate() }
        let command = ForegroundCommand.capture(pid: UInt64(process.processIdentifier))
        XCTAssertEqual(command, "/bin/sleep 30")
    }

    func testCaptureIgnoresShells() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", "sleep 30"]
        try process.run()
        defer { process.terminate() }
        XCTAssertNil(ForegroundCommand.capture(pid: UInt64(process.processIdentifier)))
    }
}
