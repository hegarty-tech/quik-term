import XCTest
import AppKit
@testable import QuikTermCore

final class TabManagerTests: XCTestCase {
    func makeManager() -> TabManager {
        TabManager(viewFactory: { _ in NSView() })
    }

    func testNewTabAppendsAndSelects() {
        let m = makeManager()
        _ = m.newTab(cwd: nil)
        _ = m.newTab(cwd: "/tmp")
        XCTAssertEqual(m.tabs.count, 2)
        XCTAssertEqual(m.activeIndex, 1)
    }

    func testCloseActiveSelectsNeighbor() {
        let m = makeManager()
        _ = m.newTab(cwd: nil)
        _ = m.newTab(cwd: nil)
        _ = m.newTab(cwd: nil)
        m.select(index: 1)
        m.closeTab(at: 1)
        XCTAssertEqual(m.tabs.count, 2)
        XCTAssertEqual(m.activeIndex, 1) // the tab after it slid into index 1
    }

    func testCloseLastIndexClampsActive() {
        let m = makeManager()
        _ = m.newTab(cwd: nil)
        _ = m.newTab(cwd: nil)
        m.closeTab(at: 1)
        XCTAssertEqual(m.activeIndex, 0)
    }

    func testCloseFinalTabLeavesEmpty() {
        let m = makeManager()
        _ = m.newTab(cwd: nil)
        m.closeTab(at: 0)
        XCTAssertTrue(m.isEmpty)
        XCTAssertNil(m.activeTab)
    }

    func testSelectNextWraps() {
        let m = makeManager()
        _ = m.newTab(cwd: nil)
        _ = m.newTab(cwd: nil)
        m.select(index: 1)
        m.selectNext()
        XCTAssertEqual(m.activeIndex, 0)
        m.selectPrevious()
        XCTAssertEqual(m.activeIndex, 1)
    }

    func testSelectOutOfRangeIgnored() {
        let m = makeManager()
        _ = m.newTab(cwd: nil)
        m.select(index: 5)
        XCTAssertEqual(m.activeIndex, 0)
    }

    func testTabForView() {
        let m = makeManager()
        let t = m.newTab(cwd: nil)
        XCTAssertIdentical(m.tab(for: t.view), t)
        XCTAssertNil(m.tab(for: NSView()))
    }

    func testOnChangeFires() {
        let m = makeManager()
        var count = 0
        m.onChange = { count += 1 }
        _ = m.newTab(cwd: nil)
        m.closeTab(at: 0)
        XCTAssertEqual(count, 2)
    }

    func testDisplayTitleUsesCwdBasename() {
        let m = makeManager()
        let tab = m.newTab(cwd: "/Users/someone/work/quik-term")
        XCTAssertEqual(tab.displayTitle, "quik-term")
    }

    func testDisplayTitleHomeShowsTilde() {
        let m = makeManager()
        let tab = m.newTab(cwd: NSHomeDirectory())
        XCTAssertEqual(tab.displayTitle, "~")
    }

    func testDisplayTitleFallsBackToTitlePath() {
        let m = makeManager()
        let tab = m.newTab(cwd: nil)
        tab.title = "user@machine: ~/work/projects"
        XCTAssertEqual(tab.displayTitle, "projects")
    }

    func testDisplayTitleIgnoresNonPathTitle() {
        let m = makeManager()
        let tab = m.newTab(cwd: nil)
        tab.title = "user@machine: vim"
        XCTAssertEqual(tab.displayTitle, "Terminal")
    }
}
