import XCTest
@testable import QuikTermCore

final class PtySessionTests: XCTestCase {
    /// The sibling of `RemotePaneSessionTests`'
    /// `testAPaneSocketIsNamedForThisProcessAndThisSession`, and the one that
    /// matters more: a local pane's socket had exactly the same one-random-draw
    /// name, `unlink`ed before `bind` for exactly the same reason, and a window
    /// opens far more local panes in a run than it does mirrored ones. Two live
    /// sessions colliding meant one of them deleting the other's live socket.
    func testAPaneSocketIsNamedForThisProcessAndThisSession() throws {
        let first = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { first.terminate() }
        let second = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { second.terminate() }
        XCTAssertNotEqual(first.socketPath, second.socketPath)
        for path in [first.socketPath, second.socketPath] {
            XCTAssertTrue((path as NSString).lastPathComponent
                .hasPrefix("qtmux-\(getpid())-"),
                          "\(path) is not scoped to this process")
        }
    }

    // /bin/cat on a fresh pty: tty echo turns written input into output.
    func testEchoRoundTrip() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        let got = expectation(description: "output")
        got.assertForOverFulfill = false
        var received = Data()
        _ = session.addSink(id: UUID()) { data in
            received.append(data)
            if String(decoding: received, as: UTF8.self).contains("hi") {
                got.fulfill()
            }
        }
        session.write(Data("hi\n".utf8))
        wait(for: [got], timeout: 5)
    }

    func testReplayFromRing() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        let got = expectation(description: "output")
        got.assertForOverFulfill = false
        _ = session.addSink(id: UUID()) { _ in got.fulfill() }
        session.write(Data("replayme\n".utf8))
        wait(for: [got], timeout: 5)
        // A later sink must receive the same bytes as replay.
        let replay = session.addSink(id: UUID()) { _ in }
        XCTAssertTrue(String(decoding: replay, as: UTF8.self).contains("replayme"))
    }

    func testForegroundPIDIsChild() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        // The child acquires the controlling tty asynchronously.
        let deadline = Date().addingTimeInterval(5)
        while session.foregroundPID != session.childPID, Date() < deadline {
            usleep(50_000)
        }
        XCTAssertEqual(session.foregroundPID, session.childPID)
    }

    func testOnExitFires() throws {
        let session = try PtySession(shell: "/usr/bin/true", cwd: nil, environment: [:])
        let exited = expectation(description: "exit")
        session.onExit = { exited.fulfill() }
        wait(for: [exited], timeout: 5)
    }

    func testCwdIsRespected() throws {
        let session = try PtySession(shell: "/bin/sh", cwd: "/private/tmp",
                                     environment: ["PS1": "$ "])
        defer { session.terminate() }
        let got = expectation(description: "pwd output")
        got.assertForOverFulfill = false
        var received = Data()
        _ = session.addSink(id: UUID()) { data in
            received.append(data)
            if String(decoding: received, as: UTF8.self).contains("/tmp") {
                got.fulfill()
            }
        }
        session.write(Data("pwd\n".utf8))
        wait(for: [got], timeout: 5)
    }
}
