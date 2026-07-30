import XCTest
@testable import QuikTermCore
@testable import QuikTermControl

final class BrowserTabModelTests: XCTestCase {
    func testPaneBrowserIsNilForAPlainPane() {
        XCTAssertNil(NSView().paneBrowser)
    }

    func testPaneBrowserFindsABrowserPane() {
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        XCTAssertTrue(pane.paneBrowser === pane)
    }

    func testTabIsBrowserOnlyWithASingleBrowserPane() {
        let browser = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        XCTAssertTrue(Tab(pane: browser, cwd: nil).isBrowser)
        XCTAssertFalse(Tab(pane: NSView(), cwd: nil).isBrowser)
    }

    /// A browser pane has no terminal, and nothing may force-unwrap one.
    func testBrowserPaneHasNoSurface() {
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        XCTAssertNil(pane.paneSurface)
    }
}

final class RemoteVisibilityTests: XCTestCase {
    private func tab(_ id: String, kind: String? = nil) -> TabInfo {
        TabInfo(id: id, position: 1, title: id, active: false, panes: [], kind: kind)
    }

    func testBrowserTabsAreDroppedFromThePayload() {
        let visible = RemoteBroker.remoteVisibleTabs([
            tab("@1"),
            tab("@2", kind: TabInfo.browserKind),
            tab("@3"),
        ])
        XCTAssertEqual(visible.map(\.id), ["@1", "@3"])
    }

    func testTerminalOnlyListIsUnchanged() {
        let tabs = [tab("@1"), tab("@2")]
        XCTAssertEqual(RemoteBroker.remoteVisibleTabs(tabs).map(\.id), ["@1", "@2"])
    }

    /// The client never reads `position`, so filtering deliberately leaves
    /// the desktop's numbering alone rather than renumbering. Pinned so a
    /// future "tidy the gaps" change has to argue with a test.
    func testPositionsAreNotRenumbered() {
        let visible = RemoteBroker.remoteVisibleTabs([
            TabInfo(id: "@1", position: 1, title: "a", active: false, panes: []),
            TabInfo(id: "@2", position: 2, title: "b", active: false,
                    panes: [], kind: TabInfo.browserKind),
            TabInfo(id: "@3", position: 3, title: "c", active: false, panes: []),
        ])
        XCTAssertEqual(visible.map(\.position), [1, 3])
    }
}
