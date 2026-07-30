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
        // Reported, never loaded: `currentURL` keeps the address so it is not
        // silently lost, but the web view must never have gone there.
        XCTAssertNotEqual(view.loadedURL?.absoluteString, Self.ourRemote,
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

    // MARK: - the refused address survives

    /// The pane reports the refused address, not the explanation page's
    /// `about:blank`, so a snapshot does not silently lose what the user was
    /// pointed at.
    func testCurrentURLReportsTheRefusedAddress() {
        let view = pane()
        view.load(URL(string: Self.ourRemote)!)
        XCTAssertEqual(view.currentURL?.absoluteString, Self.ourRemote)
    }

    /// And navigating somewhere legitimate drops it immediately, rather than
    /// waiting on the `\.url` KVO -- otherwise a snapshot in that window would
    /// record an address the pane has already left.
    func testANewLoadClearsTheRefusalAtOnce() {
        let view = pane()
        view.load(URL(string: Self.ourRemote)!)
        view.load(URL(string: "http://127.0.0.1:1/")!)
        XCTAssertNil(view.refusedURL)
    }

    /// The refusal page is loaded a runloop turn after it is decided, and it
    /// re-asserts `refusedURL` when it runs (a cancelled redirect makes WebKit
    /// revert the URL, which would otherwise clear it and drop the
    /// explanation). So the "am I still current" test cannot be `refusedURL`
    /// itself -- it is a generation counter, and an intervening legitimate load
    /// has to win. Without that, this pane would snap back to the refusal after
    /// the user had already navigated away.
    func testAPendingRefusalDoesNotPaintOverALaterLoad() {
        let view = pane()
        view.load(URL(string: Self.ourRemote)!)
        view.load(URL(string: "http://127.0.0.1:1/")!)

        let turn = expectation(description: "the deferred refusal has had its turn")
        DispatchQueue.main.async { turn.fulfill() }
        wait(for: [turn], timeout: 5)

        XCTAssertNil(view.refusedURL, "the later load is the latest word")
    }

    // MARK: - refuseIfOwnRemote, the seam for the sweep and didCommit

    func testRefuseIfOwnRemoteDoesNothingWithNothingLoaded() {
        XCTAssertFalse(pane().refuseIfOwnRemote())
    }

    /// Idempotent, which is what keeps a repeated sweep (and `didCommit` on the
    /// explanation page itself) from reloading or recursing.
    func testRefuseIfOwnRemoteIsIdempotent() {
        let view = pane()
        view.load(URL(string: Self.ourRemote)!)
        XCTAssertTrue(view.refuseIfOwnRemote())
        XCTAssertTrue(view.refuseIfOwnRemote())
        XCTAssertEqual(view.refusedURL?.absoluteString, Self.ourRemote)
    }
}

/// The same refusal reached through the app: session restore, saved tabs and
/// bookmarks all funnel into `BrowserPaneView.load`, and `AppDelegate` is what
/// decides what "ours" means.
final class AppDelegateOwnRemoteTests: XCTestCase {
    /// `nil` leaves `ownRemoteServeBase` unset, which is the *production*
    /// state during session restore -- see `OwnRemoteServeBaseSeedTests`. The
    /// default seeds it, which is what most of these tests are about.
    private func makeDelegate(
        serveBase: String? = "https://mac-studio.tail07292f.ts.net:8443"
    ) -> AppDelegate {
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
        delegate.ownRemoteServeBase = serveBase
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
        XCTAssertNotEqual(browser(tab)?.loadedURL?.absoluteString,
                          "https://mac-studio.tail07292f.ts.net:8443/",
                          "the web view must never have gone there")
    }

    /// The refused address is kept, not thrown away.
    ///
    /// A refusal leaves `webView.url` at the explanation page's `about:blank`,
    /// so the naive snapshot would silently replace the user's address with
    /// nothing -- they would come back to a blank browser tab with no way to
    /// know what it used to be. `currentURL` reports the refused address
    /// instead, and restoring it simply re-runs the refusal. What makes that
    /// safe is that the refusal is deterministic at launch (see
    /// `OwnRemoteServeBaseSeedTests`); the loop is not what comes back, the
    /// explanation is.
    func testTheSnapshotKeepsTheRefusedURLRatherThanLosingIt() {
        let delegate = makeDelegate()
        delegate.restoreTab(
            from: TabSession(cwd: NSHomeDirectory(),
                             browserURL: "https://mac-studio.tail07292f.ts.net:8443/"))
        let state = delegate.snapshotSession()

        XCTAssertEqual(state.tabs.count, 1)
        XCTAssertEqual(state.tabs[0].browserURL,
                       "https://mac-studio.tail07292f.ts.net:8443/")
        XCTAssertNotEqual(state.tabs[0].browserURL, "about:blank",
                          "the address must not be silently lost")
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

/// Fix round 1, Critical. The refusal has to hold *at session restore*, and at
/// restore `ownRemoteServeBase` is whatever was in hand before
/// `applicationDidFinishLaunching` began.
///
/// It could not be detection: `restoreTab` runs synchronously inside that
/// method, and `detectServeBase` shells out to the tailscale CLI and hops back
/// to main -- which cannot land until the method returns, under any ordering.
/// The first version of this feature therefore refused nothing at launch, which
/// is the only moment it needed to, because the loop only exists at all thanks
/// to the tab being persisted. So the base is remembered across launches and
/// seeded synchronously, and a sweep covers what the memory cannot.
final class OwnRemoteServeBaseSeedTests: XCTestCase {
    /// Loopback throughout: a real tailnet name would put DNS in the test run.
    /// Nothing listens on 127.0.0.1:1, so a "page" here never leaves the box.
    private static let servedBase = "http://127.0.0.1:1"
    private static let servedURL = "http://127.0.0.1:1/"

    private func makeDelegate() -> (AppDelegate, RemoteServeBaseCache) {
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
        // Deliberately *not* the served port, so nothing but the serve base can
        // make `servedURL` count as ours -- exactly the owner's shape, where
        // the loop URL matched only the tailscale serve address.
        delegate.config.remote.port = 7677
        let cache = RemoteServeBaseCache(
            url: base.appendingPathComponent("remote-serve-base"))
        delegate.serveBaseCache = cache
        return (delegate, cache)
    }

    private func browser(_ tab: Tab) -> BrowserPaneView? {
        tab.panes.first?.paneBrowser
    }

    /// Waits for `webView.url` to report a navigation. The observer has to be
    /// attached before the load or the first change is missed.
    private func navigate(_ pane: BrowserPaneView, to string: String) {
        let urlChanged = expectation(description: "webView.url observed")
        urlChanged.assertForOverFulfill = false
        pane.onURLChange = { _ in urlChanged.fulfill() }
        pane.load(URL(string: string)!)
        wait(for: [urlChanged], timeout: 5)
    }

    // MARK: - the regression itself

    /// The production condition the first version got wrong: nothing has been
    /// detected yet, and restore still has to refuse.
    func testRestoreRefusesWithNoDetectionHavingRunYet() {
        let (delegate, cache) = makeDelegate()
        cache.save(Self.servedBase)          // what the previous launch learned
        XCTAssertNil(delegate.ownRemoteServeBase, "nothing detected this launch")

        delegate.seedOwnRemoteServeBase()    // what applicationDidFinishLaunching does
        let tab = delegate.restoreTab(
            from: TabSession(cwd: NSHomeDirectory(), browserURL: Self.servedURL))

        XCTAssertEqual(browser(tab)?.refusedURL?.absoluteString, Self.servedURL,
                       "the loop must not be re-entered at launch")
    }

    /// And without the seed it does not, which is what makes the test above
    /// mean something rather than passing for an unrelated reason.
    func testWithoutTheSeedTheSameRestoreWouldLoad() {
        let (delegate, _) = makeDelegate()
        let tab = delegate.restoreTab(
            from: TabSession(cwd: NSHomeDirectory(), browserURL: Self.servedURL))
        XCTAssertNil(browser(tab)?.refusedURL)
    }

    func testSeedingIsSkippedWhenTheRemoteIsOff() {
        let (delegate, cache) = makeDelegate()
        cache.save(Self.servedBase)
        delegate.config.remote.enabled = false

        delegate.seedOwnRemoteServeBase()

        XCTAssertNil(delegate.ownRemoteServeBase,
                     "nothing is listening, so nothing is ours")
    }

    // MARK: - the sweep, for the launch the cache cannot help with

    /// First launch ever, or a serve mapping claimed mid-session: the tab is
    /// already open when the address is learned.
    func testDetectionLandingLaterRefusesAnAlreadyOpenTab() {
        let (delegate, _) = makeDelegate()
        let tab = delegate.newBrowserTab(url: nil)
        navigate(browser(tab)!, to: Self.servedURL)
        XCTAssertNil(browser(tab)?.refusedURL, "not known to be ours yet")

        delegate.adoptServeBase(.served(Self.servedBase))

        XCTAssertEqual(browser(tab)?.refusedURL?.absoluteString, Self.servedURL)
    }

    /// A terminal tab, and a browser tab pointed somewhere else, are left alone
    /// by the sweep.
    func testTheSweepLeavesEverythingElseAlone() {
        let (delegate, _) = makeDelegate()
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        let other = delegate.newBrowserTab(url: nil)
        navigate(browser(other)!, to: "http://127.0.0.1:2/")

        delegate.adoptServeBase(.served(Self.servedBase))

        XCTAssertNil(browser(other)?.refusedURL)
        XCTAssertEqual(delegate.tabManager.tabs.count, 2)
    }

    /// Adopting is what makes the *next* launch deterministic, so it has to
    /// write -- and a serve mapping that genuinely went away has to stop being
    /// refused rather than being refused forever.
    func testAdoptingPersistsTheBaseAndAFactRetractsIt() {
        let (delegate, cache) = makeDelegate()

        delegate.adoptServeBase(.served(Self.servedBase))
        XCTAssertEqual(cache.load(), Self.servedBase)
        XCTAssertEqual(delegate.ownRemoteServeBase, Self.servedBase)

        delegate.adoptServeBase(.notServed)
        XCTAssertNil(cache.load(), "a serve that went away is not refused forever")
        XCTAssertNil(delegate.ownRemoteServeBase)
    }

    /// Fix round 2. The failure that re-armed the Critical by an ordinary
    /// route: QuikTerm launches at login before `tailscaled` is ready (or
    /// during a Tailscale restart, or a VPN toggle), detection cannot ask, and
    /// treating that as "nothing serves us" deleted the cache. *That* launch
    /// was fine -- the seed came from the previous one -- but the next seeded
    /// nil, the persisted tab's tailnet URL matched nothing, and the loop
    /// fired.
    func testAFailedQueryLeavesTheRememberedBaseAlone() {
        let (delegate, cache) = makeDelegate()
        cache.save(Self.servedBase)
        delegate.seedOwnRemoteServeBase()

        delegate.adoptServeBase(.unknown)

        XCTAssertEqual(cache.load(), Self.servedBase,
                       "\"I could not ask\" must not delete what we knew")
        XCTAssertEqual(delegate.ownRemoteServeBase, Self.servedBase,
                       "and the seeded value must stand for this session")
    }

    /// And the refusal still holds across such a launch, which is the point.
    func testRestoreStillRefusesAfterAFailedQuery() {
        let (delegate, cache) = makeDelegate()
        cache.save(Self.servedBase)
        delegate.seedOwnRemoteServeBase()
        delegate.adoptServeBase(.unknown)

        let tab = delegate.restoreTab(
            from: TabSession(cwd: NSHomeDirectory(), browserURL: Self.servedURL))

        XCTAssertEqual(browser(tab)?.refusedURL?.absoluteString, Self.servedURL)
    }

    /// Sweeping repeatedly must not re-load the explanation page or recurse:
    /// after a refusal `currentURL` *is* the refused address, so the check has
    /// to notice it has already acted.
    func testSweepingTwiceIsANoOp() {
        let (delegate, _) = makeDelegate()
        let tab = delegate.newBrowserTab(url: nil)
        navigate(browser(tab)!, to: Self.servedURL)

        delegate.adoptServeBase(.served(Self.servedBase))
        XCTAssertTrue(browser(tab)!.refuseIfOwnRemote(), "still ours")
        XCTAssertEqual(browser(tab)?.refusedURL?.absoluteString, Self.servedURL)
    }
}

/// The cache itself.
final class RemoteServeBaseCacheTests: XCTestCase {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
            .appendingPathComponent("remote-serve-base")
    }

    func testRoundTrip() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let cache = RemoteServeBaseCache(url: url)
        cache.save("https://mac-studio.tail07292f.ts.net:8443")
        XCTAssertEqual(cache.load(), "https://mac-studio.tail07292f.ts.net:8443")
    }

    func testMissingFileLoadsNil() {
        XCTAssertNil(RemoteServeBaseCache(url: temporaryURL()).load())
    }

    func testSavingNilRemovesTheFile() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let cache = RemoteServeBaseCache(url: url)
        cache.save("https://a.example:8443")
        cache.save(nil)
        XCTAssertNil(cache.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// A trailing newline from a hand-edit (or a stray empty file) must read as
    /// the base, or as nothing -- never as a whitespace "host" that matches
    /// nothing and hides the real one.
    func testWhitespaceIsTrimmedAndEmptyReadsAsNil() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        try Data("  https://a.example:8443\n".utf8).write(to: url)
        XCTAssertEqual(RemoteServeBaseCache(url: url).load(), "https://a.example:8443")

        try Data("\n \n".utf8).write(to: url)
        XCTAssertNil(RemoteServeBaseCache(url: url).load())
    }
}
