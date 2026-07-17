import XCTest
@testable import QuikTermCore

final class PaneTitleTests: XCTestCase {
    func testCustomTitleWins() {
        XCTAssertEqual(paneDisplayTitle(customTitle: "Build", cwd: "/tmp/x"), "Build")
    }

    func testEmptyCustomTitleFallsBackToDirectory() {
        XCTAssertEqual(paneDisplayTitle(customTitle: "", cwd: "/Users/me/quik-term"), "quik-term")
        XCTAssertEqual(paneDisplayTitle(customTitle: nil, cwd: "/Users/me/quik-term"), "quik-term")
    }

    func testHomeDirectoryShowsTilde() {
        XCTAssertEqual(paneDisplayTitle(customTitle: nil, cwd: NSHomeDirectory()), "~")
        XCTAssertEqual(paneDisplayTitle(customTitle: nil, cwd: "~"), "~")
    }

    func testNoTitleNoCwdIsTerminal() {
        XCTAssertEqual(paneDisplayTitle(customTitle: nil, cwd: nil), "Terminal")
        XCTAssertEqual(paneDisplayTitle(customTitle: "  ", cwd: ""), "Terminal")
    }
}
