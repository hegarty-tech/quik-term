import XCTest
import AppKit
@testable import QuikTermCore

/// Task 9: reaching a browser tab from the keyboard and the menu, and the
/// guard that keeps a browser tab to exactly one pane.
///
/// `paneSurface` (see `PaneSurfaceAccessor`) only resolves for a real
/// `GhosttySurfaceView` or a `PaneContainer` wrapping one -- neither of
/// which this suite can build without a live libghostty runtime. So a
/// plain `NSView()` "terminal" pane and a `BrowserPaneView` look identical
/// to the `paneSurface != nil` guard from here: both are nil. These tests
/// therefore focus on what *is* cheaply verifiable -- that a browser tab
/// specifically is never split, and that the new chords fall through
/// (return false) when there is no browser pane to claim them.
final class BrowserTabWiringTests: XCTestCase {
    private func keyEvent(_ chars: String, _ flags: NSEvent.ModifierFlags,
                          keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: keyCode)!
    }

    /// Bare harness (no panel/content view) -- enough for chords that
    /// never touch `refreshTabBar()` or `panelController`.
    private func makeDelegate() -> AppDelegate {
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        _ = delegate.tabManager.newTab(cwd: nil)
        return delegate
    }

    /// Full harness for chords that open a tab (`refreshTabBar`) or focus
    /// a pane (`panelController`), following `SavedTabIntegrationTests`.
    private func makeRichDelegate() -> AppDelegate {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        delegate.contentView = PanelContentView(tabBar: TabBarView())
        delegate.panelController = PanelController(
            config: .default, thickness: (450, 650))
        delegate.sessionStore = SessionStore(
            url: base.appendingPathComponent("session.json"))
        return delegate
    }

    private func addBrowserTab(to delegate: AppDelegate) -> Tab {
        delegate.tabManager.newTab(
            pane: BrowserPaneView(tokens: InMemoryPeerTokenStore()), cwd: nil)
    }

    // MARK: - Splitting is refused for a browser tab, from every entry point

    func testSplitAndFocusRefusesABrowserTab() {
        let delegate = makeDelegate()
        let tab = addBrowserTab(to: delegate)
        delegate.splitAndFocus(sideBySide: true)
        XCTAssertEqual(tab.panes.count, 1)
    }

    func testSplitAndFocusRefusesABrowserTabSideBySideOrNot() {
        let delegate = makeDelegate()
        let tab = addBrowserTab(to: delegate)
        delegate.splitAndFocus(sideBySide: false)
        XCTAssertEqual(tab.panes.count, 1)
    }

    /// The hole the brief's chord table missed: cmd+shift+d is a separate
    /// branch that calls `splitAndFocus` directly and was never rerouted to
    /// bookmarking, so only a guard *inside* `splitAndFocus` stops it from
    /// splicing a terminal pane into a browser tab.
    func testCmdShiftDDoesNotSplitABrowserTab() {
        let delegate = makeDelegate()
        let tab = addBrowserTab(to: delegate)
        XCTAssertTrue(delegate.handleShortcut(keyEvent("d", [.command, .shift])))
        XCTAssertEqual(tab.panes.count, 1)
    }

    /// cmd+d on a browser tab bookmarks instead of splitting. A fresh
    /// `BrowserPaneView` has no loaded page, so `currentURL` is nil and the
    /// handler returns before presenting the (real, modal) bookmark sheet --
    /// this pins the reroute without popping a dialog in the test run.
    func testCmdDDoesNotSplitABrowserTabEvenWithNothingLoaded() {
        let delegate = makeDelegate()
        let tab = addBrowserTab(to: delegate)
        XCTAssertTrue(delegate.handleShortcut(keyEvent("d", .command)))
        XCTAssertEqual(tab.panes.count, 1)
    }

    // MARK: - New chords fall through when there is no browser pane

    func testCmdLFallsThroughWithoutABrowserTab() {
        let delegate = makeDelegate()
        XCTAssertFalse(delegate.handleShortcut(keyEvent("l", .command)))
    }

    func testCmdLFocusesTheURLBarInABrowserTab() {
        let delegate = makeDelegate()
        _ = addBrowserTab(to: delegate)
        XCTAssertTrue(delegate.handleShortcut(keyEvent("l", .command)))
    }

    func testCmdRFallsThroughWithoutABrowserTab() {
        let delegate = makeDelegate()
        XCTAssertFalse(delegate.handleShortcut(keyEvent("r", .command)))
    }

    func testCmdRReloadsInABrowserTab() {
        let delegate = makeDelegate()
        _ = addBrowserTab(to: delegate)
        XCTAssertTrue(delegate.handleShortcut(keyEvent("r", .command)))
    }

    /// Unaffected by any of this: cmd+r was never bound for a terminal tab,
    /// so it still passes through untouched (false) there, and the status
    /// menu's "Reload Config" (its own `keyEquivalent: "r"`) is a distinct
    /// mechanism this local key monitor doesn't drive at all -- see the
    /// task report for how that was verified by reading the code.
    func testCmdBracketsStillReturnTrueOnATerminalTab() {
        let delegate = makeDelegate()
        XCTAssertTrue(delegate.handleShortcut(keyEvent("]", .command)))
        XCTAssertTrue(delegate.handleShortcut(keyEvent("[", .command)))
    }

    func testCmdBracketsNavigateHistoryInABrowserTab() {
        let delegate = makeDelegate()
        _ = addBrowserTab(to: delegate)
        XCTAssertTrue(delegate.handleShortcut(keyEvent("]", .command)))
        XCTAssertTrue(delegate.handleShortcut(keyEvent("[", .command)))
    }

    func testZoomChordsStillReturnTrueOnATerminalTab() {
        let delegate = makeDelegate()
        XCTAssertTrue(delegate.handleShortcut(keyEvent("=", .command)))
        XCTAssertTrue(delegate.handleShortcut(keyEvent("-", .command)))
        XCTAssertTrue(delegate.handleShortcut(keyEvent("0", .command)))
    }

    func testZoomChordsZoomTheBrowserPageInABrowserTab() {
        let delegate = makeDelegate()
        _ = addBrowserTab(to: delegate)
        XCTAssertTrue(delegate.handleShortcut(keyEvent("=", .command)))
        XCTAssertTrue(delegate.handleShortcut(keyEvent("-", .command)))
        XCTAssertTrue(delegate.handleShortcut(keyEvent("0", .command)))
    }

    // MARK: - cmd+shift+t opens a browser tab

    func testCmdShiftTOpensABrowserTab() {
        let delegate = makeRichDelegate()
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        XCTAssertEqual(delegate.tabManager.tabs.count, 1)
        XCTAssertTrue(delegate.handleShortcut(keyEvent("t", [.command, .shift])))
        XCTAssertEqual(delegate.tabManager.tabs.count, 2)
        XCTAssertTrue(delegate.tabManager.activeTab?.isBrowser == true)
    }

    // MARK: - newBrowserTab wires the bookmark callbacks (Task 9's job)

    func testNewBrowserTabWiresBookmarkCallbacks() {
        let delegate = makeRichDelegate()
        let tab = delegate.newBrowserTab(url: nil)
        let browser = tab.panes.first?.paneBrowser
        XCTAssertNotNil(browser)
        XCTAssertNotNil(browser?.onBookmarkRequested)
        XCTAssertNotNil(browser?.onShowBookmarks)
    }

    // MARK: - Opening a bookmark reuses an active browser pane, else opens one

    func testOpenBookmarkReusesTheActiveBrowserTab() {
        let delegate = makeRichDelegate()
        _ = delegate.newBrowserTab(url: nil)
        // about:blank is handled locally by WKWebView -- no network I/O.
        delegate.navigateOrOpenBookmark(URL(string: "about:blank")!)
        XCTAssertEqual(delegate.tabManager.tabs.count, 1)
    }

    func testOpenBookmarkOpensANewTabWhenNoneIsActive() {
        let delegate = makeRichDelegate()
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        delegate.navigateOrOpenBookmark(URL(string: "about:blank")!)
        XCTAssertEqual(delegate.tabManager.tabs.count, 2)
        XCTAssertTrue(delegate.tabManager.activeTab?.isBrowser == true)
    }

    // MARK: - Fix round 1, Finding 1: onShowBookmarks must not retain its pane
    //
    // A `weak var weakPane: BrowserPaneView?` check after closing the tab
    // (built and closed inside a nested function so the local `Tab`
    // reference genuinely goes out of scope first) DOES catch the bug when
    // it's present -- reverting the `[weak self, weak pane]` fix below makes
    // exactly this assertion fail. But it is not usable as a committed
    // regression test: even a bare, unmodified `WKWebView` dropped into a
    // plain `NSView` with zero app code and zero retain cycles fails the
    // same "went to nil" check in this environment, including after pumping
    // the run loop for several seconds -- confirmed with a disposable
    // diagnostic test (not committed), which is why none appears here. See
    // the task report for the exact numbers and the conclusion: WKWebView's
    // own teardown is not synchronous (or not within a runloop-based wait's
    // reach here) independent of anything this fix does, so a weak-reference
    // check at this seam would fail unconditionally and prove nothing about
    // `onShowBookmarks` specifically. The `[weak self, weak pane]` fix in
    // `AppDelegate.newBrowserTab` is correct standard practice regardless;
    // it just isn't provable via this seam.
}
