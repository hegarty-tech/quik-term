import XCTest
@testable import QuikTermCore

final class PtySessionWinsizeTests: XCTestCase {
    private func currentGrid(_ session: PtySession) -> (cols: UInt16, rows: UInt16) {
        // Read back through a fresh fd on the pty via the session's
        // internal master — expose a test hook instead of ioctl-from-afar:
        session.gridForTesting()
    }

    // Tuple types can't conform to Equatable, so XCTAssertEqual can't
    // compare (cols:rows:) tuples directly — compare fields separately.
    private func assertGrid(_ session: PtySession, cols: UInt16, rows: UInt16,
                             file: StaticString = #filePath, line: UInt = #line) {
        let grid = currentGrid(session)
        XCTAssertEqual(grid.cols, cols, file: file, line: line)
        XCTAssertEqual(grid.rows, rows, file: file, line: line)
    }

    func testLocalGridApplies() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        session.setLocalGrid(cols: 200, rows: 60)
        assertGrid(session, cols: 200, rows: 60)
    }

    func testRemoteWinsWhileAttached() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        session.setLocalGrid(cols: 200, rows: 60)
        session.setRemoteGrid(cols: 81, rows: 25)
        assertGrid(session, cols: 81, rows: 25)
        // Local changes while remote attached do NOT apply…
        session.setLocalGrid(cols: 190, rows: 55)
        assertGrid(session, cols: 81, rows: 25)
        // …but are restored on detach.
        session.clearRemoteGrid()
        assertGrid(session, cols: 190, rows: 55)
    }

    /// The panel sliding in must snap the pty back to what the user is
    /// looking at, without the remote having to say anything.
    func testSuppressionIgnoresTheRemoteGridAndReAppliesOnEveryTransition() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        session.setLocalGrid(cols: 200, rows: 60)
        session.setRemoteGrid(cols: 81, rows: 25)
        assertGrid(session, cols: 81, rows: 25)

        // Panel shown: local wins immediately, no further remote traffic.
        session.setRemoteGridSuppressed(true)
        assertGrid(session, cols: 200, rows: 60)

        // Panel hidden again: the remote grid it never forgot comes back.
        session.setRemoteGridSuppressed(false)
        assertGrid(session, cols: 81, rows: 25)

        // And again, so this is a transition rule and not a one-shot.
        session.setRemoteGridSuppressed(true)
        assertGrid(session, cols: 200, rows: 60)
    }

    /// While suppressed the remote may still resize (the browser is a live
    /// client); it just doesn't reach the pty until suppression lifts.
    func testRemoteResizeWhileSuppressedIsRememberedNotApplied() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        session.setLocalGrid(cols: 200, rows: 60)
        session.setRemoteGridSuppressed(true)
        session.setRemoteGrid(cols: 81, rows: 25)
        assertGrid(session, cols: 200, rows: 60)
        session.setRemoteGridSuppressed(false)
        assertGrid(session, cols: 81, rows: 25)
    }

    /// Suppression with nothing attached is a no-op, not a resize.
    func testSuppressionWithoutARemoteGridKeepsTheLocalGrid() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        session.setLocalGrid(cols: 120, rows: 40)
        session.setRemoteGridSuppressed(true)
        assertGrid(session, cols: 120, rows: 40)
        session.setLocalGrid(cols: 130, rows: 45)
        assertGrid(session, cols: 130, rows: 45)
    }
}
