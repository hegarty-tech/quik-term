import XCTest
@testable import QuikTermCore

/// Two properties nothing else covered, both of which turn into
/// user-visible disasters when they regress:
///
/// 1. **The child actually dies.** Closing a pane must end its shell.
///    `RemoteBroker.Connection` holds a strong `PtySession` for every
///    attached client, so "the view went away" is not enough — without an
///    explicit `terminate()` the shell survives with no UI anywhere,
///    invisible to `listTabs()` yet still fully interactive for the
///    remote peer.
/// 2. **Writing to the pty never blocks.** `masterFD` is non-blocking and
///    over-long writes are buffered, so a foreground process that isn't
///    reading stdin can't park the session's serial queue — and through it
///    the main thread, which polls `foregroundPID` on several timers and
///    once per pane on every `listTabs()`.
final class PtySessionLifecycleTests: XCTestCase {
    /// True once `pid` is gone *and reaped* — a zombie still answers
    /// `kill(pid, 0)`, so ESRCH is the real "no trace left" signal.
    /// Bounded wait: `terminate()` sends SIGHUP and reaps on a detached
    /// queue, so the child's death is asynchronous by design.
    private func waitForChildGone(_ pid: pid_t, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if kill(pid, 0) == -1 && errno == ESRCH { return true }
            usleep(50_000)
        } while Date() < deadline
        return kill(pid, 0) == -1 && errno == ESRCH
    }

    // MARK: - Reaping

    func testTerminateKillsAndReapsChild() throws {
        let session = try PtySession(shell: "/bin/sh", cwd: nil, environment: [:])
        let pid = session.childPID
        XCTAssertEqual(kill(pid, 0), 0, "child must be alive before terminate()")
        session.terminate()
        XCTAssertTrue(waitForChildGone(pid),
                      "terminate() must leave no orphan shell (pid \(pid))")
    }

    func testTerminateIsIdempotent() throws {
        let session = try PtySession(shell: "/bin/sh", cwd: nil, environment: [:])
        let pid = session.childPID
        session.terminate()
        session.terminate()
        session.terminate()
        XCTAssertTrue(waitForChildGone(pid))
    }

    /// The ARC path: dropping the last reference must be as final as
    /// `terminate()`. `GhosttySurfaceView.deinit` calls `terminate()`
    /// explicitly because *this* path only runs when no one else (the
    /// remote broker) still holds the session — but when it does run it
    /// must still reap.
    func testDroppingLastReferenceKillsAndReapsChild() throws {
        var session: PtySession? = try PtySession(shell: "/bin/sh", cwd: nil,
                                                  environment: [:])
        let pid = session!.childPID
        XCTAssertEqual(kill(pid, 0), 0, "child must be alive while referenced")
        session = nil
        XCTAssertTrue(waitForChildGone(pid),
                      "releasing the last PtySession reference must reap the child")
    }

    // MARK: - Non-blocking writes

    /// Regression guard for the blocking-write hang: a foreground process
    /// that never reads stdin fills the pty's input queue within ~1 KB, at
    /// which point a blocking `write(2)` on the master parks whoever called
    /// it — here, the session's own serial queue — until the process
    /// finally reads (or, as below, for the full `sleep`).
    func testWriteDoesNotBlockWhenForegroundProcessIgnoresStdin() throws {
        let session = try PtySession(shell: "/bin/sh", cwd: nil, environment: [:])
        defer { session.terminate() }

        // `sleep` becomes the pty's foreground job and never reads stdin;
        // the shell itself is blocked waiting on it, so nothing drains the
        // input queue for the next 5 seconds.
        session.write(Data("sleep 5\n".utf8))
        let ready = Date().addingTimeInterval(10)
        while Date() < ready {
            let fg = session.foregroundPID
            if let fg, fg != session.childPID { break }
            usleep(50_000)
        }
        let foreground = session.foregroundPID
        XCTAssertNotNil(foreground)
        XCTAssertNotEqual(foreground, session.childPID,
                          "`sleep` must have taken the pty's foreground pgrp")

        // Raw mode only *after* the shell has handed the tty to `sleep`:
        // bash resets termios each time it takes the terminal back, and raw
        // is the state that makes the master write block rather than let
        // the line discipline discard the overflow. Real panes are in raw
        // mode whenever a TUI is running.
        session.setRawModeForTesting()

        // Far more than any pty input queue (macOS blocks past ~1 KB raw).
        let payload = Data(repeating: UInt8(ascii: "x"), count: 512 << 10)
        let started = Date()
        session.write(payload)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0,
                          "write() must never block its caller")

        // The actual regression: with a blocking master fd the session's
        // serial queue is now parked inside write(2) for the whole `sleep`,
        // so any queue.sync from another thread parks behind it...
        let queueResponsive = expectation(description: "session queue still responsive")
        DispatchQueue.global().async {
            _ = session.gridForTesting() // raw queue.sync
            queueResponsive.fulfill()
        }
        // ...and `foregroundPID` (polled from the main thread in the real
        // app, once per pane on every listTabs()) must not touch that queue
        // at all.
        let pidReadable = expectation(description: "foregroundPID read promptly")
        DispatchQueue.global().async {
            _ = session.foregroundPID
            pidReadable.fulfill()
        }
        wait(for: [queueResponsive, pidReadable], timeout: 2)

        // And the bytes the pty refused are buffered — neither blocked on
        // nor silently dropped.
        XCTAssertGreaterThan(session.pendingMasterBytesForTesting(), 0,
                             "the un-writable remainder must be queued, not dropped")
    }

    /// The buffered bytes are not lost or reordered: a write far larger
    /// than the pty will take in one go is handed over piecemeal by the
    /// write source as the reader drains, and the trailing marker still
    /// arrives last. This is the half the old code got wrong in the other
    /// direction — it abandoned the remainder of the buffer on EINTR.
    func testBufferedInputDrainsInOrderOnceThePtyAcceptsAgain() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        // Raw: no echo and no ~1 KB canonical input limit, so `cat` is the
        // only thing draining and every byte written must come back.
        session.setRawModeForTesting()

        let echoed = expectation(description: "queued input echoed back in full")
        echoed.assertForOverFulfill = false
        let lock = NSLock()
        var count = 0
        var sawMarker = false
        let filler = 256 << 10
        _ = session.addSink(id: UUID()) { data in
            lock.lock()
            defer { lock.unlock() }
            if let range = data.range(of: Data("MARKER".utf8)) {
                sawMarker = true
                count += range.lowerBound - data.startIndex
            } else if !sawMarker {
                count += data.count
            }
            if sawMarker { echoed.fulfill() }
        }
        // Far more than one write(2) into the pty can take.
        session.write(Data(repeating: UInt8(ascii: "y"), count: filler))
        session.write(Data("MARKER".utf8))
        wait(for: [echoed], timeout: 60)

        lock.lock()
        let delivered = count
        lock.unlock()
        XCTAssertEqual(delivered, filler,
                       "every buffered byte must reach the pty before the marker")
        XCTAssertEqual(session.pendingMasterBytesForTesting(), 0,
                       "the buffer must be fully drained once the reader caught up")
    }

    /// A terminated session reports no foreground process, even though the
    /// pgid was cached while it was alive — otherwise a dead pane could
    /// report a *recycled* fd's pgid as its own.
    func testForegroundPIDIsNilAfterTerminate() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        let ready = Date().addingTimeInterval(5)
        while session.foregroundPID == nil, Date() < ready { usleep(50_000) }
        XCTAssertNotNil(session.foregroundPID, "precondition: pgid was cached")
        session.terminate()
        XCTAssertNil(session.foregroundPID)
    }
}

// MARK: - redraw nudge (remote attach)

extension PtySessionLifecycleTests {
    /// A shell sitting at a prompt is the foreground process group itself, so
    /// the nudge is delivered — this is the attach-time redraw a remote client
    /// depends on to clear replay laid out at another width.
    func testNudgeReachesAnIdleShell() throws {
        let session = try PtySession(shell: "/bin/sh", cwd: nil,
                                     environment: ["PS1": "$ "])
        defer { session.terminate() }
        let got = expectation(description: "shell reacted")
        got.assertForOverFulfill = false
        var seen = Data()
        _ = session.addSink(id: UUID()) { data in
            seen.append(data)
            // /bin/sh echoes the control character back; any response proves
            // the byte reached the shell rather than being dropped.
            if !seen.isEmpty { got.fulfill() }
        }
        // Let the shell take the terminal before testing idleness.
        let deadline = Date().addingTimeInterval(5)
        while session.foregroundPID != session.childPID, Date() < deadline {
            usleep(50_000)
        }
        session.writeIfForegroundIdle(Data([0x0C]))
        wait(for: [got], timeout: 5)
    }

    /// With a command in the foreground the pane's process group is no longer
    /// the shell, so the nudge must be withheld — delivered there it would be
    /// a keystroke into that program, not a redraw.
    func testNudgeIsWithheldWhileACommandRuns() throws {
        let session = try PtySession(shell: "/bin/sh", cwd: nil,
                                     environment: ["PS1": "$ "])
        defer { session.terminate() }
        session.write(Data("sleep 5\n".utf8))
        // Wait until something other than the shell owns the terminal.
        let deadline = Date().addingTimeInterval(5)
        while session.foregroundPID == session.childPID, Date() < deadline {
            usleep(50_000)
        }
        XCTAssertNotEqual(session.foregroundPID, session.childPID,
                          "sleep should hold the foreground group")
        var afterNudge = Data()
        _ = session.addSink(id: UUID()) { afterNudge.append($0) }
        session.writeIfForegroundIdle(Data([0x0C]))
        // Give the write a chance to land if it were going to.
        usleep(400_000)
        XCTAssertFalse(afterNudge.contains(0x0C),
                       "the nudge must not be written while a command runs")
    }
}
