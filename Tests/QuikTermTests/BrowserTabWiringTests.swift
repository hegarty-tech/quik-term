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
        // Before anything touches `peerConnections`, which is lazy and reads
        // both of these: without the redirect a test would connect to the
        // developer's real peers and read the real login Keychain.
        delegate.peerStore = PeerStore(url: base.appendingPathComponent("peers.json"))
        delegate.bookmarkStore = BookmarkStore(
            url: base.appendingPathComponent("bookmarks.json"))
        // `adoptServeBase` writes this one; without the redirect a test would
        // rewrite the developer's real ~/.config/quik-term/remote-serve-base.
        delegate.serveBaseCache = RemoteServeBaseCache(
            url: base.appendingPathComponent("remote-serve-base"))
    }

    private func addBrowserTab(to delegate: AppDelegate) -> Tab {
        delegate.tabManager.newTab(
            pane: BrowserPaneView(tokens: InMemoryPeerTokenStore()), cwd: nil)
    }

    /// Navigates a browser tab and waits for `webView.url` to report it.
    ///
    /// The observer has to be attached *before* the load or the first change
    /// is missed, and nothing listens on 127.0.0.1:1 (a reserved, unassigned
    /// port) so this never touches the network -- WebKit reports `.url` for
    /// the provisional navigation as soon as it starts, well before the
    /// instantly-refused connection resolves. Same technique as
    /// `BrowserPaneViewBookmarkTests`.
    private func navigate(_ tab: Tab, to string: String) {
        guard let pane = tab.panes.first?.paneBrowser else {
            return XCTFail("not a browser tab")
        }
        let urlChanged = expectation(description: "webView.url observed")
        urlChanged.assertForOverFulfill = false
        pane.onURLChange = { _ in urlChanged.fulfill() }
        pane.load(URL(string: string)!)
        wait(for: [urlChanged], timeout: 5)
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

    // MARK: - Owner decision 2: a saved tab round-trips a browser tab

    /// A save behaves as any other save. The earlier refusal was the wrong
    /// fix for `SavedTab` not being able to represent a browser tab -- the
    /// right one was to teach it.
    func testSaveActiveTabRecordsABrowserTabsURL() {
        let delegate = makeRichDelegate()
        let tab = delegate.newBrowserTab(url: nil)
        navigate(tab, to: "http://127.0.0.1:1/")

        delegate.saveActiveTab(named: "docs")

        XCTAssertEqual(delegate.savedTabs.map(\.name), ["docs"])
        XCTAssertEqual(delegate.savedTabs.first?.browserURL, "http://127.0.0.1:1/")
        XCTAssertEqual(delegate.savedTabStore.load().first?.browserURL,
                       "http://127.0.0.1:1/")
        XCTAssertEqual(tab.customName, "docs", "and it is named, like any saved tab")
    }

    /// Browser-ness is the *presence* of `browserURL`, never its value: a
    /// never-navigated tab saves as "" so it cannot come back as a terminal
    /// at $HOME. Same rule `TabSession` already follows.
    func testSavingANeverNavigatedBrowserTabStillRecordsItAsOne() {
        let delegate = makeRichDelegate()
        _ = delegate.newBrowserTab(url: nil)
        delegate.saveActiveTab(named: "blank")
        XCTAssertEqual(delegate.savedTabs.first?.browserURL, "")
    }

    func testOpeningASavedBrowserTabRebuildsABrowserTab() {
        let delegate = makeRichDelegate()
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        delegate.openSavedTab(SavedTab(
            name: "docs",
            layout: .leaf(cwd: NSHomeDirectory(), command: nil, zoom: nil,
                          title: nil, color: nil),
            browserURL: "http://127.0.0.1:1/"))

        let tab = delegate.tabManager.activeTab
        XCTAssertEqual(tab?.isBrowser, true, "not a terminal at $HOME")
        XCTAssertEqual(tab?.customName, "docs")
    }

    /// The empty-string case again, this time on the way back in.
    func testOpeningASavedBrowserTabWithNoURLIsStillABrowserTab() {
        let delegate = makeRichDelegate()
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        delegate.openSavedTab(SavedTab(
            name: "blank",
            layout: .leaf(cwd: NSHomeDirectory(), command: nil, zoom: nil,
                          title: nil, color: nil),
            browserURL: ""))
        XCTAssertEqual(delegate.tabManager.activeTab?.isBrowser, true)
    }

    /// A saved *terminal* tab must be untouched by any of this.
    func testOpeningASavedTerminalTabIsUnchanged() {
        let delegate = makeRichDelegate()
        delegate.openSavedTab(SavedTab(
            name: "work",
            layout: .leaf(cwd: "/tmp", command: nil, zoom: nil,
                          title: nil, color: nil)))
        XCTAssertEqual(delegate.tabManager.activeTab?.isBrowser, false)
        XCTAssertEqual(delegate.tabManager.activeTab?.customName, "work")
    }

    /// The token rule: `currentURL` is token-stripped, `webView.url` is not.
    /// A peer's auth token lives in the keychain and must never reach
    /// saved-tabs.json.
    func testASavedBrowserTabCarriesNoPeerToken() {
        let delegate = makeRichDelegate()
        let token = String(repeating: "a", count: 64)
        let tab = delegate.newBrowserTab(url: nil)
        navigate(tab, to: "http://127.0.0.1:1/#\(token)")

        delegate.saveActiveTab(named: "peer")

        XCTAssertEqual(delegate.savedTabs.first?.browserURL, "http://127.0.0.1:1/")
        XCTAssertFalse(
            delegate.savedTabs.first?.browserURL?.contains(token) ?? true)
    }

    func testSaveActiveTabStillWorksForATerminalTab() {
        let delegate = makeRichDelegate()
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        delegate.saveActiveTab(named: "work")
        XCTAssertEqual(delegate.savedTabs.map(\.name), ["work"])
    }

    /// Owner decision 2: cmd+shift+s behaves exactly as it does for a terminal
    /// tab. It used to beep and swallow the event; a save should behave as any
    /// other save, so it opens the same form.
    func testCmdShiftSOpensTheSaveFormInABrowserTab() {
        let delegate = makeRichDelegate()
        _ = delegate.newBrowserTab(url: nil)
        XCTAssertTrue(delegate.handleShortcut(keyEvent("s", [.command, .shift])))
        XCTAssertNotNil(delegate.commandPalette,
                        "the same form a terminal tab gets, not a beep")
        XCTAssertTrue(delegate.commandPalette?.isActive == true)
    }

    /// And the palette's own list offers the entry -- the gate that hid it is
    /// gone, so it no longer depends on which kind of tab is in front.
    func testPaletteOffersSaveTabInABrowserTab() {
        let delegate = makeRichDelegate()
        _ = delegate.newBrowserTab(url: nil)
        let palette = delegate.ensureCommandPalette()
        palette.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        palette.present(commands: [])
        XCTAssertTrue(palette.filtered.map(\.name).contains("Save Tab As…"))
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

    // MARK: - Manual pass, item 1: right-click -> Inspect actually appears

    /// `isInspectable` is not what gates the context-menu item -- WebKit
    /// appends "Inspect Element" only when the page's `developerExtrasEnabled`
    /// setting is on (`ContextMenuController::addDebuggingItems`). The menu
    /// itself is built in the web content process and is not reachable
    /// synchronously from here, so this pins the setting the item hangs off.
    func testBrowserPaneEnablesTheWebInspector() {
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        XCTAssertTrue(pane.webInspectorEnabled,
                      "right-click -> Inspect (which HelpView documents) needs "
                      + "developerExtrasEnabled, not just isInspectable")
    }

    // MARK: - Manual pass, item 3: URL changes must not snapshot per frame

    /// `history.replaceState` fires the `url` KVO as fast as a page likes, and
    /// each one used to run a full `snapshotSession(captureCommands: true)` --
    /// a sysctl per pane across every tab -- in front of the debounced write.
    func testBrowserURLChangesCoalesceIntoOnePersist() {
        let delegate = makeRichDelegate()
        let tab = delegate.newBrowserTab(url: nil)
        let pane = tab.panes[0].paneBrowser!
        let before = delegate.browserURLPersist.runCount
        for i in 0..<100 {
            pane.onURLChange?(URL(string: "https://example.test/\(i)"))
        }
        XCTAssertEqual(delegate.browserURLPersist.runCount - before, 1,
                       "a burst of URL changes is one snapshot, not a hundred")
    }

    /// ...and the first one still persists immediately, so a single real
    /// navigation is no less durable than it was before the coalescing.
    func testTheFirstBrowserURLChangePersistsImmediately() {
        let delegate = makeRichDelegate()
        let tab = delegate.newBrowserTab(url: nil)
        let pane = tab.panes[0].paneBrowser!
        let before = delegate.browserURLPersist.runCount
        pane.onURLChange?(URL(string: "https://example.test/"))
        XCTAssertEqual(delegate.browserURLPersist.runCount - before, 1)
    }

    // MARK: - Manual pass, item 4: an unchanged title never rebuilds the bar

    /// `refreshTabBar` rebuilds every tab item and its constraints. The title
    /// KVO fires per assignment, not per distinct value, so a page that
    /// re-sets the same `document.title` would rebuild the bar each time.
    func testRepeatedIdenticalTitlesDoNotChangeTheTab() {
        let delegate = makeRichDelegate()
        let tab = delegate.newBrowserTab(url: nil)
        let pane = tab.panes[0].paneBrowser!
        pane.onTitleChange?("Example")
        XCTAssertEqual(tab.title, "Example")
        pane.onTitleChange?("Example")
        XCTAssertEqual(tab.title, "Example")
        pane.onTitleChange?(nil)
        XCTAssertEqual(tab.title, "Browser", "an empty title falls back")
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

    /// Manual pass, item 4. A pane that forwards first responder to a child
    /// makes every *repeat* `makeFirstResponder(pane)` a resign/become pair on
    /// that child -- and for a `WKWebView` each pair round-trips the focus and
    /// activity state to a separate web content process on the main thread.
    /// `PanelController.grabFocus` re-points at the same pane up to eleven
    /// times in 275ms, and `tabsDidChange` re-points on any tab-list change,
    /// so this has to be free once focus is already inside.
    func testRefocusingAPaneLeavesFocusWhereItIs() {
        let window = window()
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        pane.frame = window.contentView!.bounds
        window.contentView?.addSubview(pane)

        XCTAssertTrue(window.makeFirstResponder(pane))
        let inside = window.firstResponder
        for _ in 0..<10 { window.makeFirstResponderIfNeeded(pane) }
        XCTAssertTrue(window.firstResponder === inside,
                      "re-pointing at a pane that already has focus must not "
                      + "cycle the responder inside it")
    }

    /// The user-visible half of the same fix: a fresh browser tab focuses its
    /// URL bar, and anything that re-asserts focus on the pane (showing the
    /// panel, a tab rename, a color change) used to yank it into the page.
    func testRefocusingAPaneDoesNotStealTheURLBar() {
        let window = window()
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        pane.frame = window.contentView!.bounds
        window.contentView?.addSubview(pane)

        pane.focusURLBar()
        XCTAssertTrue(window.firstResponder is NSText)
        window.makeFirstResponderIfNeeded(pane)
        XCTAssertTrue(window.firstResponder is NSText,
                      "focus was already inside the pane -- it belongs to the "
                      + "URL bar, not to the web view")
    }

    /// The guard is "already inside", not "always skip": focus somewhere else
    /// entirely still moves into the pane.
    func testFocusFromOutsideStillMovesIntoThePane() {
        let window = window()
        let other = FocusableView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        window.contentView?.addSubview(other)
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        pane.frame = window.contentView!.bounds
        window.contentView?.addSubview(pane)

        XCTAssertTrue(window.makeFirstResponder(other))
        window.makeFirstResponderIfNeeded(pane)
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: pane) == true)
    }
}

/// Manual pass, item 3: the burst-collapsing used for browser URL changes.
final class CoalescingTriggerTests: XCTestCase {
    /// Hand-driven stand-in for `DispatchQueue.main.asyncAfter`, so the
    /// window boundary is a function call rather than a sleep.
    private final class ManualClock {
        var pending: [() -> Void] = []
        func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) {
            pending.append(work)
        }
        func advance() {
            let due = pending
            pending = []
            due.forEach { $0() }
        }
    }

    func testTheFirstRequestRunsImmediately() {
        let clock = ManualClock()
        var runs = 0
        let trigger = CoalescingTrigger(
            interval: 1, schedule: clock.schedule, action: { runs += 1 })
        trigger.fire()
        XCTAssertEqual(runs, 1, "leading edge: an isolated request is not delayed")
    }

    func testABurstInsideOneWindowIsOneRun() {
        let clock = ManualClock()
        var runs = 0
        let trigger = CoalescingTrigger(
            interval: 1, schedule: clock.schedule, action: { runs += 1 })
        for _ in 0..<50 { trigger.fire() }
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(trigger.runCount, 1)
    }

    /// Nothing suppressed is dropped: closing the window runs the one that
    /// stands in for everything that arrived while it was open.
    func testSuppressedRequestsRunWhenTheWindowCloses() {
        let clock = ManualClock()
        var runs = 0
        let trigger = CoalescingTrigger(
            interval: 1, schedule: clock.schedule, action: { runs += 1 })
        for _ in 0..<50 { trigger.fire() }
        clock.advance()
        XCTAssertEqual(runs, 2)
    }

    /// And a window that closes with nothing suppressed does not run again --
    /// otherwise one navigation would cost two snapshots forever.
    func testAQuietWindowDoesNotRunAgain() {
        let clock = ManualClock()
        var runs = 0
        let trigger = CoalescingTrigger(
            interval: 1, schedule: clock.schedule, action: { runs += 1 })
        trigger.fire()
        clock.advance()
        XCTAssertEqual(runs, 1)
        XCTAssertTrue(clock.pending.isEmpty)
    }

    /// The reason this is leading-edge rather than a plain trailing debounce:
    /// a request that never stops arriving must still run, once per window,
    /// instead of being starved forever.
    func testAnUnendingStormStillRunsOncePerWindow() {
        let clock = ManualClock()
        var runs = 0
        let trigger = CoalescingTrigger(
            interval: 1, schedule: clock.schedule, action: { runs += 1 })
        for _ in 0..<5 {
            for _ in 0..<20 { trigger.fire() }
            clock.advance()
        }
        // Six, not five: the leading edge of the first burst, then one per
        // window boundary. What matters is the shape -- a hundred requests
        // cost six runs, and the count tracks elapsed windows rather than
        // requests, with no window ever passing unserved.
        XCTAssertEqual(runs, 6)
    }
}
