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
}
