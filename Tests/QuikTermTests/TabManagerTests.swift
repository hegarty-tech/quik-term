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
        XCTAssertIdentical(m.tab(for: t.panes[0]), t)
        XCTAssertNil(m.tab(for: t.view)) // the container is not a pane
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

    func testMoveTabReordersAndTracksActive() {
        let m = makeManager()
        let a = m.newTab(cwd: "/a")
        let b = m.newTab(cwd: "/b")
        let c = m.newTab(cwd: "/c")
        m.select(index: 0) // a active
        m.moveTab(from: 0, to: 2)
        XCTAssertIdentical(m.tabs[0], b)
        XCTAssertIdentical(m.tabs[1], c)
        XCTAssertIdentical(m.tabs[2], a)
        XCTAssertEqual(m.activeIndex, 2) // active tab followed the move

        // Moving another tab across the active one shifts the index.
        m.moveTab(from: 0, to: 2) // b to end: [c, a, b], a active at 1
        XCTAssertEqual(m.activeIndex, 1)
        XCTAssertIdentical(m.activeTab, a)
    }

    func testMoveTabInvalidIndicesIgnored() {
        let m = makeManager()
        _ = m.newTab(cwd: nil)
        var changes = 0
        m.onChange = { changes += 1 }
        m.moveTab(from: 0, to: 0)
        m.moveTab(from: 0, to: 5)
        m.moveTab(from: -1, to: 0)
        XCTAssertEqual(changes, 0)
    }

    func testSplitAddsPaneAndFocusesIt() {
        let m = makeManager()
        let tab = m.newTab(cwd: nil)
        let original = tab.panes[0]
        let newPane = m.splitActivePane(cwd: nil, sideBySide: true)
        XCTAssertNotNil(newPane)
        XCTAssertEqual(tab.panes.count, 2)
        XCTAssertIdentical(tab.activePane, newPane)
        XCTAssertIdentical(m.tab(for: newPane!), tab)
        XCTAssertIdentical(m.tab(for: original), tab)
        XCTAssertTrue(original.superview is PaneSplitView)
    }

    func testClosePaneCollapsesSplit() {
        let m = makeManager()
        let tab = m.newTab(cwd: nil)
        let original = tab.panes[0]
        let newPane = m.splitActivePane(cwd: nil, sideBySide: false)!
        m.closePane(newPane)
        XCTAssertEqual(tab.panes.count, 1)
        XCTAssertEqual(m.tabs.count, 1)
        XCTAssertIdentical(tab.activePane, original)
        XCTAssertIdentical(original.superview, tab.view)
    }

    func testCloseLastPaneClosesTab() {
        let m = makeManager()
        let tab = m.newTab(cwd: nil)
        m.closePane(tab.panes[0])
        XCTAssertTrue(m.isEmpty)
    }

    func testCloseActivePaneOrTabPrefersPane() {
        let m = makeManager()
        let tab = m.newTab(cwd: nil)
        _ = m.splitActivePane(cwd: nil, sideBySide: true)
        m.closeActivePaneOrTab()
        XCTAssertEqual(m.tabs.count, 1)
        XCTAssertEqual(tab.panes.count, 1)
        m.closeActivePaneOrTab()
        XCTAssertTrue(m.isEmpty)
    }

    private func overlayHidden(_ pane: NSView, _ typeName: String) -> Bool? {
        pane.subviews.first {
            String(describing: type(of: $0)).contains(typeName)
        }?.isHidden
    }

    func testFocusDimmingAndRing() {
        let m = makeManager()
        let tab = m.newTab(cwd: nil)
        _ = m.splitActivePane(cwd: nil, sideBySide: true)
        let inactive = tab.panes[0]
        let active = tab.panes[1] // the new pane took focus

        XCTAssertEqual(overlayHidden(active, "Dim"), true)
        XCTAssertEqual(overlayHidden(active, "Ring"), false)
        XCTAssertEqual(overlayHidden(inactive, "Dim"), false)
        XCTAssertEqual(overlayHidden(inactive, "Ring"), true)

        // App loses focus: everything renders unfocused.
        tab.appearsFocused = false
        XCTAssertEqual(overlayHidden(active, "Dim"), false)
        XCTAssertEqual(overlayHidden(active, "Ring"), true)
        XCTAssertEqual(overlayHidden(inactive, "Dim"), false)

        // Focus returns: highlight is restored.
        tab.appearsFocused = true
        XCTAssertEqual(overlayHidden(active, "Dim"), true)
        XCTAssertEqual(overlayHidden(active, "Ring"), false)
    }

    func testSinglePaneDimsOnlyWhenAppUnfocused() {
        let m = makeManager()
        let tab = m.newTab(cwd: nil)
        let pane = tab.panes[0]
        XCTAssertEqual(overlayHidden(pane, "Dim"), true)
        XCTAssertEqual(overlayHidden(pane, "Ring"), true) // no ring without a split
        tab.appearsFocused = false
        XCTAssertEqual(overlayHidden(pane, "Dim"), false)
        XCTAssertEqual(overlayHidden(pane, "Ring"), true)
    }

    func testNeighborFindsPaneAcrossSplit() {
        let m = makeManager()
        let tab = m.newTab(cwd: nil)
        tab.view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        tab.view.layoutSubtreeIfNeeded()
        let left = tab.panes[0]
        let right = m.splitActivePane(cwd: nil, sideBySide: true)!
        tab.view.layoutSubtreeIfNeeded()
        XCTAssertIdentical(tab.neighbor(.left), left)
        tab.activePane = left
        XCTAssertIdentical(tab.neighbor(.right), right)
        XCTAssertNil(tab.neighbor(.up))
        XCTAssertNil(tab.neighbor(.left))
    }

    func testConsecutiveSplitsKeepPanesOnScreen() {
        let m = makeManager()
        let tab = m.newTab(cwd: nil)
        tab.view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        tab.view.layoutSubtreeIfNeeded()
        _ = m.splitActivePane(cwd: nil, sideBySide: false)
        tab.view.layoutSubtreeIfNeeded()
        _ = m.splitActivePane(cwd: nil, sideBySide: false)
        tab.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(tab.panes.count, 3)
        let container = tab.view.bounds
        for pane in tab.panes {
            let f = pane.convert(pane.bounds, to: tab.view)
            XCTAssertGreaterThan(f.width, 1, "pane collapsed: \(f)")
            XCTAssertGreaterThan(f.height, 1, "pane collapsed: \(f)")
            XCTAssertGreaterThanOrEqual(f.minX, container.minX - 0.5, "off screen: \(f)")
            XCTAssertGreaterThanOrEqual(f.minY, container.minY - 0.5, "off screen: \(f)")
            XCTAssertLessThanOrEqual(f.maxX, container.maxX + 0.5, "off screen: \(f)")
            XCTAssertLessThanOrEqual(f.maxY, container.maxY + 0.5, "off screen: \(f)")
        }
    }

    func testNewTabFromLayoutRebuildsTree() {
        let m = makeManager()
        let layout = PaneLayoutSession.split(
            sideBySide: true, ratio: 0.25,
            first: .leaf(cwd: "/tmp", command: nil, zoom: nil,
                        title: nil, color: nil),
            second: .split(sideBySide: false, ratio: 0.5,
                           first: .leaf(cwd: "/usr", command: nil, zoom: nil,
                                       title: nil, color: nil),
                           second: .leaf(cwd: "/", command: nil, zoom: nil,
                                        title: nil, color: nil)))
        let tab = m.newTab(layout: layout)
        XCTAssertEqual(tab.panes.count, 3)
        XCTAssertIdentical(tab.activePane, tab.panes[0])
        XCTAssertEqual(tab.lastCwd, "/tmp")

        // Snapshot of the rebuilt tree preserves structure and ratios.
        var leafIndex = 0
        let cwds = ["/tmp", "/usr", "/"]
        let snapshot = tab.layoutSnapshot(cwdFor: { _ in
            defer { leafIndex += 1 }
            return cwds[leafIndex]
        })
        guard case .split(true, let ratio,
                          .leaf(cwd: "/tmp", command: _, zoom: _, title: _, color: _),
                          .split(false, _,
                                 .leaf(cwd: "/usr", command: _, zoom: _, title: _, color: _),
                                 .leaf(cwd: "/", command: _, zoom: _, title: _, color: _)))
            = snapshot else {
            return XCTFail("structure lost: \(snapshot)")
        }
        XCTAssertEqual(ratio, 0.25, accuracy: 0.05)
    }

    func testSingleTabSnapshotIsLeaf() {
        let m = makeManager()
        let tab = m.newTab(cwd: "/tmp")
        guard case .leaf = tab.layoutSnapshot(cwdFor: { _ in "/tmp" }) else {
            return XCTFail("expected leaf")
        }
    }

    func testPaneAfterWraps() {
        let m = makeManager()
        let tab = m.newTab(cwd: nil)
        let first = tab.panes[0]
        let second = m.splitActivePane(cwd: nil, sideBySide: true)!
        XCTAssertIdentical(tab.pane(after: second, offset: 1), first)
        XCTAssertIdentical(tab.pane(after: first, offset: -1), second)
    }

    private final class FocusView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    func testSplitPaneCanTakeFirstResponder() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: .borderless, backing: .buffered, defer: false)
        let m = TabManager(viewFactory: { _ in FocusView() })
        let tab = m.newTab(cwd: nil)
        tab.view.frame = window.contentView!.bounds
        window.contentView!.addSubview(tab.view)
        XCTAssertTrue(window.makeFirstResponder(tab.panes[0]))
        let newPane = m.splitActivePane(cwd: nil, sideBySide: true)!
        XCTAssertTrue(window.makeFirstResponder(newPane))
        XCTAssertIdentical(window.firstResponder, newPane)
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

    /// A browser tab has no cwd, so it used to fall through the shell-title
    /// salvage above straight to the hardcoded "Terminal" -- this pins the
    /// fix: its own title (page title, or "Browser" before one loads) wins.
    func testDisplayTitleUsesTitleForABrowserTab() {
        let m = makeManager()
        let tab = m.newTab(pane: BrowserPaneView(tokens: InMemoryPeerTokenStore()), cwd: nil)
        tab.title = "Example Domain"
        XCTAssertEqual(tab.displayTitle, "Example Domain")
    }

    /// customName still wins over the page title for a browser tab, exactly
    /// as it does over a terminal tab's cwd.
    func testDisplayTitlePrefersCustomNameOverBrowserTitle() {
        let m = makeManager()
        let tab = m.newTab(pane: BrowserPaneView(tokens: InMemoryPeerTokenStore()), cwd: nil)
        tab.title = "Example Domain"
        tab.customName = "Docs"
        XCTAssertEqual(tab.displayTitle, "Docs")
    }

    func testSplitSpecificPaneSplitsThatPaneNotTheActiveOne() {
        let manager = TabManager(viewFactory: { _ in NSView() })
        let tab = manager.newTab(cwd: nil)
        let first = tab.panes[0]
        manager.splitActivePane(cwd: nil, sideBySide: true) // active is now pane 2
        let newPane = manager.split(pane: first, cwd: nil, sideBySide: false)
        XCTAssertNotNil(newPane)
        XCTAssertEqual(tab.panes.count, 3)
        // The new pane sits right after `first` in pane order.
        XCTAssertTrue(tab.panes[1] === newPane)
    }

    func testSplitUnknownPaneReturnsNil() {
        let manager = TabManager(viewFactory: { _ in NSView() })
        manager.newTab(cwd: nil)
        XCTAssertNil(manager.split(pane: NSView(), cwd: nil, sideBySide: true))
    }
}
