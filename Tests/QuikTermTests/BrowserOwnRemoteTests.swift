import XCTest
import AppKit
@testable import QuikTermCore

/// Owner decision 1: a browser tab refuses to load *this* QuikTerm's own
/// remote URL.
///
/// Pointing one at `https://mac-studio.tail07292f.ts.net:8443/` made the app
/// serve the remote client to itself. The client attached,
/// `hide_panel_on_attach` slid the panel away, and under the `hidden_only`
/// resize policy the hidden panel handed the pane grid to the "remote". The
/// tab was the active one, so it happened again at every launch and the only
/// way out was a force-quit.
final class BrowserOwnRemoteRefusalTests: XCTestCase {
    private static let ourRemote = "https://mac-studio.tail07292f.ts.net:8443/"

    /// A pane that considers exactly `ourRemote`'s host ours -- the injection
    /// point `AppDelegate` fills from `RemotePublicURL.isOwnRemote`.
    private func pane(tokens: PeerTokenStoring = InMemoryPeerTokenStore())
        -> BrowserPaneView {
        BrowserPaneView(tokens: tokens,
                        isOwnRemote: { $0.host == "mac-studio.tail07292f.ts.net" })
    }

    // MARK: - the refusal itself

    func testLoadingOurOwnRemoteIsRefused() {
        let view = pane()
        view.load(URL(string: Self.ourRemote)!)

        XCTAssertEqual(view.refusedURL?.absoluteString, Self.ourRemote)
        XCTAssertNotEqual(view.currentURL?.absoluteString, Self.ourRemote,
                          "the loop must not be entered")
    }

    /// Nothing listens on 127.0.0.1:1, so this starts and instantly fails a
    /// navigation without touching the network -- the point is only that an
    /// ordinary address is *not* refused.
    func testAnAddressThatIsNotOursLoadsNormally() {
        let view = pane()
        view.load(URL(string: "http://127.0.0.1:1/")!)
        XCTAssertNil(view.refusedURL)
    }

    /// The refusal must land before the keychain write in `load`: our own
    /// token is already on disk, and a refused navigation must not leave a
    /// side effect behind.
    func testARefusedLoadStoresNoPeerToken() {
        let tokens = InMemoryPeerTokenStore()
        let view = pane(tokens: tokens)
        let token = String(repeating: "a", count: 64)
        view.load(URL(string: "\(Self.ourRemote)#\(token)")!)

        XCTAssertNil(tokens.token(for: "https://mac-studio.tail07292f.ts.net:8443"))
        XCTAssertEqual(view.refusedURL?.absoluteString, Self.ourRemote,
                       "the token is split off before the check, so the bare URL is refused")
    }

    // MARK: - how the user is told

    /// Not an `NSAlert`: this is reachable from the global key-monitor
    /// callback and from session restore at launch, and it must not leave the
    /// user looking at a blank pane either.
    func testTheExplanationNamesTheURLAndSaysWhy() {
        let html = BrowserPaneView.ownRemoteRefusalHTML(
            for: URL(string: Self.ourRemote)!)

        XCTAssertTrue(html.contains(Self.ourRemote),
                      "the user must see which address was refused")
        XCTAssertTrue(html.lowercased().contains("own remote"),
                      "the page must say it is our own remote")
        XCTAssertTrue(html.contains("<html"), "a real page, not a bare string")
    }

    func testTheExplanationEscapesTheURLItQuotes() {
        let html = BrowserPaneView.ownRemoteRefusalHTML(
            for: URL(string: "https://mac-studio.tail07292f.ts.net:8443/?a=1&b=2")!)
        XCTAssertTrue(html.contains("a=1&amp;b=2"))
        XCTAssertFalse(html.contains("a=1&b=2"))
    }

    func testEscapingCoversTheMarkupCharacters() {
        XCTAssertEqual(BrowserPaneView.escapeHTML("<a href=\"x\">&'"),
                       "&lt;a href=&quot;x&quot;&gt;&amp;&#39;")
    }
}

/// The same refusal reached through the app: session restore, saved tabs and
/// bookmarks all funnel into `BrowserPaneView.load`, and `AppDelegate` is what
/// decides what "ours" means.
final class AppDelegateOwnRemoteTests: XCTestCase {
    private func makeDelegate() -> AppDelegate {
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
        BrowserTabWiringTests.redirectStores(delegate, base: base)
        delegate.config.remote.enabled = true
        delegate.config.remote.bind = "127.0.0.1"
        delegate.config.remote.port = 7677
        delegate.ownRemoteServeBase = "https://mac-studio.tail07292f.ts.net:8443"
        return delegate
    }

    private func browser(_ tab: Tab) -> BrowserPaneView? {
        tab.panes.first?.paneBrowser
    }

    // MARK: - what counts as ours

    func testOurBindLoopbackAndServeBaseAreAllOurs() {
        let delegate = makeDelegate()
        for string in ["http://127.0.0.1:7677/", "http://localhost:7677/",
                       "http://[::1]:7677/",
                       "https://mac-studio.tail07292f.ts.net:8443/"] {
            XCTAssertTrue(delegate.isOwnRemoteURL(URL(string: string)!), string)
        }
    }

    /// The headline use case: another machine's QuikTerm.
    func testAnotherMachinesRemoteIsNotOurs() {
        let delegate = makeDelegate()
        for string in ["https://laptop.tail07292f.ts.net:8443/",
                       "http://192.168.1.9:7677/", "https://example.com/"] {
            XCTAssertFalse(delegate.isOwnRemoteURL(URL(string: string)!), string)
        }
    }

    /// With the remote off nothing is listening, so `127.0.0.1:7677` is
    /// somebody else's server (or nothing) and refusing it would be a bug.
    func testNothingIsOursWhenTheRemoteIsDisabled() {
        let delegate = makeDelegate()
        delegate.config.remote.enabled = false
        XCTAssertFalse(delegate.isOwnRemoteURL(URL(string: "http://127.0.0.1:7677/")!))
    }

    // MARK: - session restore self-heals

    /// The owner's `session.json` already held the offending URL, which is why
    /// the loop re-ran at every launch. Restore must not resurrect it.
    func testRestoringATabPointedAtOurOwnRemoteDoesNotLoadIt() {
        let delegate = makeDelegate()
        let tab = delegate.restoreTab(
            from: TabSession(cwd: NSHomeDirectory(),
                             browserURL: "https://mac-studio.tail07292f.ts.net:8443/"))

        XCTAssertTrue(tab.isBrowser, "it still comes back as a browser tab")
        XCTAssertEqual(browser(tab)?.refusedURL?.absoluteString,
                       "https://mac-studio.tail07292f.ts.net:8443/")
        XCTAssertNotEqual(browser(tab)?.currentURL?.absoluteString,
                          "https://mac-studio.tail07292f.ts.net:8443/")
    }

    /// And the next save neutralises the stored URL, so the file stops
    /// carrying it forward.
    func testTheNextSnapshotNoLongerCarriesTheRefusedURL() {
        let delegate = makeDelegate()
        delegate.restoreTab(
            from: TabSession(cwd: NSHomeDirectory(),
                             browserURL: "https://mac-studio.tail07292f.ts.net:8443/"))
        let state = delegate.snapshotSession()

        XCTAssertEqual(state.tabs.count, 1)
        XCTAssertNotNil(state.tabs[0].browserURL, "still a browser tab")
        XCTAssertNotEqual(state.tabs[0].browserURL,
                          "https://mac-studio.tail07292f.ts.net:8443/")
    }

    /// A restored terminal tab is untouched by any of this.
    func testRestoringAnOrdinaryBrowserTabStillLoadsIt() {
        let delegate = makeDelegate()
        let tab = delegate.restoreTab(
            from: TabSession(cwd: NSHomeDirectory(), browserURL: "http://127.0.0.1:1/"))
        XCTAssertNil(browser(tab)?.refusedURL)
    }

    // MARK: - bookmarks

    /// A bookmark added before this rule existed (or hand-written into
    /// bookmarks.json) is refused on open, in an existing browser tab and in a
    /// new one alike. Creation needs no separate guard: the only way to make a
    /// bookmark is from the page you are on, and this rule means you can never
    /// be on that page.
    func testOpeningABookmarkAtOurOwnRemoteIsRefusedInANewTab() {
        let delegate = makeDelegate()
        delegate.navigateOrOpenBookmark(
            URL(string: "https://mac-studio.tail07292f.ts.net:8443/")!)

        let tab = delegate.tabManager.activeTab
        XCTAssertEqual(tab?.isBrowser, true)
        XCTAssertEqual(browser(tab!)?.refusedURL?.absoluteString,
                       "https://mac-studio.tail07292f.ts.net:8443/")
    }

    func testOpeningABookmarkAtOurOwnRemoteIsRefusedInTheActiveBrowserTab() {
        let delegate = makeDelegate()
        let tab = delegate.newBrowserTab(url: nil)
        delegate.navigateOrOpenBookmark(
            URL(string: "https://mac-studio.tail07292f.ts.net:8443/")!)

        XCTAssertEqual(browser(tab)?.refusedURL?.absoluteString,
                       "https://mac-studio.tail07292f.ts.net:8443/")
    }
}
