import XCTest
import AppKit
@testable import QuikTermCore

/// Task 9: reaching a browser tab from the keyboard and the menu, and the
/// guard that keeps a browser tab to exactly one pane.
///
/// `paneSurface` (see `PaneSurfaceAccessor`) only resolves for a real
/// `GhosttySurfaceView` or a `PaneContainer` wrapping one -- neither of
/// which this suite can build without a live libghostty runtime. But the
/// split guard reads `paneBrowser`, not `paneSurface`, so a plain `NSView()`
/// "terminal" pane and a `BrowserPaneView` are *not* identical from here:
/// only the latter has one. That's what makes the split tests below
/// meaningful rather than a vacuous stand-in -- a browser tab specifically
/// is never split, and the new chords fall through (return false) when
/// there is no browser pane to claim them.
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
        Self.redirectStores(delegate)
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
        delegate.savedTabStore = SavedTabStore(
            url: base.appendingPathComponent("saved-tabs.json"))
        Self.redirectStores(delegate, base: base)
        return delegate
    }

    /// Nothing here may touch the developer's real state. Without this,
    /// `newBrowserTab` -> `pane.load` reaches `KeychainPeerTokenStore` and runs
    /// a real `SecItemCopyMatching` against the login keychain during `swift
    /// test`, and the palette reads the real bookmarks.json.
    static func redirectStores(_ delegate: AppDelegate, base: URL? = nil) {
        let base = base ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        delegate.peerTokens = InMemoryPeerTokenStore()
        delegate.bookmarkStore = BookmarkStore(
            url: base.appendingPathComponent("bookmarks.json"))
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

    /// cmd+shift+= (and cmd+shift+plus, the same physical chord on most
    /// layouts) is the browser tab's other route to page zoom -- untested
    /// since Task 9, unlike its cmd+=/-/0 siblings above.
    func testCmdShiftEqualsZoomsTheBrowserPageInABrowserTab() {
        let delegate = makeDelegate()
        _ = addBrowserTab(to: delegate)
        XCTAssertTrue(delegate.handleShortcut(keyEvent("=", [.command, .shift])))
        XCTAssertTrue(delegate.handleShortcut(keyEvent("+", [.command, .shift])))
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

    // MARK: - Final review, Finding 2: a browser tab cannot be saved

    /// The desktop half of the guard `AppControlFacade.saveCurrentTab`
    /// already carries. Unguarded, the browser tab's *page title* became a
    /// SavedTab, which `paletteEntries()` puts on the wire -- so a remote
    /// client would see the title of a local browser tab.
    func testSaveActiveTabRefusesABrowserTab() {
        let delegate = makeRichDelegate()
        let tab = delegate.newBrowserTab(url: nil)
        delegate.saveActiveTab(named: "leaky")
        XCTAssertEqual(delegate.savedTabs, [])
        XCTAssertEqual(delegate.savedTabStore.load(), [])
        XCTAssertNil(tab.customName, "the tab's label must not freeze to a saved name")
    }

    func testSaveActiveTabStillWorksForATerminalTab() {
        let delegate = makeRichDelegate()
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        delegate.saveActiveTab(named: "work")
        XCTAssertEqual(delegate.savedTabs.map(\.name), ["work"])
    }

    /// cmd+shift+s is swallowed rather than opening a form that would
    /// discard on return: the palette is never even created.
    func testCmdShiftSIsSwallowedInABrowserTab() {
        let delegate = makeRichDelegate()
        _ = delegate.newBrowserTab(url: nil)
        XCTAssertTrue(delegate.handleShortcut(keyEvent("s", [.command, .shift])))
        XCTAssertNil(delegate.commandPalette)
        XCTAssertEqual(delegate.savedTabs, [])
    }

    /// And the palette's own gate: `canSaveTab` is what hides the entry, so
    /// the palette route cannot reach `saveActiveTab` either.
    func testPaletteDoesNotOfferSaveTabInABrowserTab() {
        let delegate = makeRichDelegate()
        _ = delegate.newBrowserTab(url: nil)
        let palette = delegate.ensureCommandPalette()
        XCTAssertEqual(palette.canSaveTab?(), false)
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        XCTAssertEqual(palette.canSaveTab?(), true)
    }

    // MARK: - Final review, Finding 6: browser-ness survives with no URL

    /// `webView.url` is nil until a load starts, so a never-navigated
    /// cmd+shift+t tab used to persist `browserURL: nil` -- and restore as a
    /// terminal at $HOME.
    func testSnapshotRecordsABrowserTabThatWasNeverNavigated() {
        let delegate = makeRichDelegate()
        _ = delegate.newBrowserTab(url: nil)
        let state = delegate.snapshotSession()
        XCTAssertEqual(state.tabs.count, 1)
        XCTAssertEqual(state.tabs[0].browserURL, "",
                       "present-but-empty is what marks it a browser tab")
        XCTAssertNil(state.tabs[0].layout)
    }

    func testRestoreRebuildsAnEmptyBrowserTab() {
        let delegate = makeRichDelegate()
        let tab = delegate.restoreTab(from: TabSession(
            cwd: NSHomeDirectory(), browserURL: ""))
        XCTAssertTrue(tab.isBrowser)
        XCTAssertNil(tab.panes[0].paneBrowser?.currentURL)
    }

    func testRestoreRebuildsANavigatedBrowserTab() {
        let delegate = makeRichDelegate()
        let tab = delegate.restoreTab(from: TabSession(
            cwd: NSHomeDirectory(), browserURL: "about:blank"))
        XCTAssertTrue(tab.isBrowser)
    }

    /// The other direction stays untouched: no key at all is a terminal tab.
    func testRestoreWithoutABrowserURLIsATerminalTab() {
        let delegate = makeRichDelegate()
        let tab = delegate.restoreTab(from: TabSession(cwd: "/tmp"))
        XCTAssertFalse(tab.isBrowser)
        XCTAssertEqual(tab.lastCwd, "/tmp")
    }

    /// End to end through the file format, which is where the nil used to be
    /// introduced.
    func testBrowserTabRoundTripsThroughASnapshot() {
        let delegate = makeRichDelegate()
        _ = delegate.newBrowserTab(url: nil)
        let restored = makeRichDelegate()
        for session in delegate.snapshotSession().tabs {
            restored.restoreTab(from: session)
        }
        XCTAssertEqual(restored.tabManager.tabs.count, 1)
        XCTAssertTrue(restored.tabManager.tabs[0].isBrowser)
    }

    // MARK: - Final review, Finding 9: bookmarks upsert by URL

    func testAddBookmarkReplacesTheEntryForTheSameURL() {
        let delegate = makeRichDelegate()
        let url = URL(string: "https://example.test/docs")!
        delegate.addBookmark(named: "Docs", url: url)
        delegate.addBookmark(named: "Docs (renamed)", url: url)
        XCTAssertEqual(delegate.bookmarkStore.load().map(\.name), ["Docs (renamed)"])
    }

    func testAddBookmarkKeepsDistinctURLs() {
        let delegate = makeRichDelegate()
        delegate.addBookmark(named: "A", url: URL(string: "https://a.test")!)
        delegate.addBookmark(named: "B", url: URL(string: "https://b.test")!)
        XCTAssertEqual(delegate.bookmarkStore.load().map(\.name), ["A", "B"])
    }

    // MARK: - Final review, Finding 18: closing the tab stops the page

    /// WebKit's dealloc is delayed, so a closed browser tab keeps running JS
    /// (and playing audio) until it runs. Only the wiring is assertable here
    /// -- that WebKit really stops is not observable from this process.
    func testClosingABrowserTabTearsThePaneDown() {
        let delegate = makeRichDelegate()
        let tab = delegate.newBrowserTab(url: nil)
        let pane = tab.panes[0].paneBrowser
        XCTAssertEqual(pane?.isClosed, false)
        delegate.tabManager.closeTab(at: 0)
        XCTAssertEqual(pane?.isClosed, true)
    }

    func testClosingATerminalTabIsUnaffected() {
        let delegate = makeRichDelegate()
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        delegate.tabManager.closeTab(at: 0)
        XCTAssertEqual(delegate.tabManager.tabs.count, 0)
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

/// Final review, Finding 1: the browser tab was keyboard-dead. Every focus
/// path in the app (`PanelContentView.setTerminalView(_:focus:)`,
/// `PanelController.preferredFirstResponder`, `AppDelegate.focusPane`) calls
/// `makeFirstResponder` on the *pane*.
///
/// Measured, not assumed: `makeFirstResponder` does *not* consult
/// `acceptsFirstResponder` -- it only sends `becomeFirstResponder`, whose
/// `NSView` default returns true. So an unfixed `BrowserPaneView` did take
/// first responder and then swallowed every keystroke, which is why the
/// assertions below check *which* view ends up focused rather than merely that
/// `makeFirstResponder` succeeded.
final class BrowserPaneResponderTests: XCTestCase {
    private func window() -> NSWindow {
        NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                 styleMask: [.borderless], backing: .buffered, defer: false)
    }

    func testBrowserPaneAcceptsFirstResponder() {
        XCTAssertTrue(BrowserPaneView(tokens: InMemoryPeerTokenStore())
            .acceptsFirstResponder)
    }

    /// The behaviour that matters: focusing the pane lands the keyboard
    /// *inside* the pane (the web view, or whatever WebKit hands off to)
    /// rather than failing and leaving the previous responder in place.
    func testFocusingThePaneForwardsIntoTheWebView() {
        let window = window()
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        pane.frame = window.contentView!.bounds
        window.contentView?.addSubview(pane)

        XCTAssertTrue(window.makeFirstResponder(pane))
        let responder = window.firstResponder as? NSView
        XCTAssertNotNil(responder)
        XCTAssertFalse(responder === pane,
                       "the pane itself as first responder is the bug: it "
                       + "accepts the role and then drops every keystroke")
        XCTAssertTrue(responder?.isDescendant(of: pane) == true,
                      "first responder should be the web view under the pane, "
                      + "not \(String(describing: responder))")
    }

    /// Focus really moves off the outgoing tab's view -- `setTerminalView`
    /// detaches it before focusing the new one, so anything that left the
    /// window's first responder behind would point at a detached view.
    func testSwitchingToABrowserPaneMovesFocusOffTheOldView() {
        let window = window()
        let content = PanelContentView(tabBar: TabBarView())
        content.frame = window.contentView!.bounds
        window.contentView?.addSubview(content)

        let terminalish = FocusableView()
        content.setTerminalView(terminalish, focus: terminalish)
        XCTAssertTrue(window.firstResponder === terminalish)

        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        content.setTerminalView(pane, focus: pane)
        XCTAssertFalse(window.firstResponder === terminalish,
                       "focus must not stay on the detached outgoing view")
        XCTAssertFalse(window.firstResponder === pane)
        XCTAssertTrue((window.firstResponder as? NSView)?
            .isDescendant(of: pane) == true)
    }

    /// Stand-in for a pane that takes focus (a real `PaneContainer` needs a
    /// live libghostty surface, which this suite cannot build).
    private final class FocusableView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    /// The other half of `newBrowserTab`: with no URL supplied (a fresh
    /// cmd+shift+t tab), it focuses the URL bar instead of the web view.
    /// Reaching that through the real `AppDelegate` call needs `contentView`
    /// wired into an actual window and `tabManager.onChange` wired to
    /// `tabsDidChange()` -- both are set up by the app at launch, neither by
    /// `BrowserTabWiringTests`'s harnesses, so this test assembles them by
    /// hand rather than adding an untested seam to the shared helpers.
    func testFreshBrowserTabFocusesTheURLBar() {
        let window = window()
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        delegate.contentView = PanelContentView(tabBar: TabBarView())
        delegate.contentView.frame = window.contentView!.bounds
        window.contentView?.addSubview(delegate.contentView)
        delegate.panelController = PanelController(
            config: .default, thickness: (450, 650))
        delegate.tabManager.onChange = { [weak delegate] in delegate?.tabsDidChange() }
        BrowserTabWiringTests.redirectStores(delegate)

        let tab = delegate.newBrowserTab(url: nil)
        let pane = tab.panes[0].paneBrowser!

        // `NSTextField.becomeFirstResponder` hands off to a shared field
        // editor rather than becoming first responder itself, so identity
        // against the (private) url field isn't available -- assert on the
        // field editor instead: it conforms to `NSText` (a `WKWebView`'s
        // internal responder does not) and, like the web view in
        // `testFocusingThePaneForwardsIntoTheWebView` above, is hosted as a
        // descendant of the pane.
        XCTAssertTrue(window.firstResponder is NSText,
                      "a fresh browser tab should focus the URL field's "
                      + "field editor, not the web view")
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: pane) == true)
    }
}
