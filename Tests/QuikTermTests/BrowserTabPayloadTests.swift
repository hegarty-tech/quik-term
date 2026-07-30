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
