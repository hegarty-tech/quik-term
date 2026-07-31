import AppKit
import WebKit

/// A pane that is a web view: URL bar on top, WKWebView filling the rest.
///
/// Deliberately *not* a `PaneContainer`: it has no `GhosttySurfaceView`, so
/// `paneSurface` returns nil for it, which every existing pane call site
/// already tolerates.
public final class BrowserPaneView: NSView, WKUIDelegate, WKNavigationDelegate {
    private static let barHeight: CGFloat = 30

    private let webView: WKWebView
    private let urlField = NSTextField()
    private let backButton = NSButton()
    private let forwardButton = NSButton()
    private let reloadButton = NSButton()
    private let bookmarkButton = NSButton()
    private let bookmarksButton = NSButton()
    private let tokens: PeerTokenStoring
    /// Whether a URL addresses *this* QuikTerm's own remote server -- see
    /// `RemotePublicURL.isOwnRemote`. Injected rather than read from the config
    /// here so the pane keeps knowing nothing about `AppDelegate`, and so a
    /// test can decide what "ourselves" means without a running server.
    private let isOwnRemote: (URL) -> Bool

    /// The address most recently refused for being our own remote, or nil if
    /// nothing has been. Cleared by the next navigation that is allowed.
    ///
    /// Two jobs: it keeps the refused address in the URL bar (the explanation
    /// page below has no URL of its own, so WebKit reports `about:blank` and
    /// the bar would otherwise lose what the user asked for), and it is the
    /// observable a test can assert on without driving a real navigation.
    public private(set) var refusedURL: URL?

    public var onTitleChange: ((String?) -> Void)?
    public var onURLChange: ((URL?) -> Void)?
    /// (url, suggested name) — the page title makes the default name.
    public var onBookmarkRequested: ((URL, String?) -> Void)?
    public var onShowBookmarks: (() -> Void)?
    /// Whether `close()` has run -- the observable half of a teardown whose
    /// real effect (WebKit stopping the page) this process cannot assert on.
    public private(set) var isClosed = false

    /// The token-free URL, which is what gets bookmarked and persisted. The
    /// page scrubs its own fragment via replaceState, so `webView.url` is
    /// normally already bare; this strips it again rather than trusting that.
    ///
    /// A refused address wins over the web view's `about:blank`. The pane *is*
    /// showing that address' refusal, and reporting `about:blank` instead would
    /// silently drop the URL out of the session and out of any saved tab -- the
    /// user would come back to a blank browser tab with no way to know what it
    /// used to be. Restoring it re-runs the refusal, which is cheap and honest;
    /// it cannot re-enter the loop, because the refusal is what restore hits.
    public var currentURL: URL? {
        refusedURL ?? webView.url.map { PeerTokenURL.split($0).bare }
    }

    /// What the web view itself is showing, with no refusal shadowing it.
    ///
    /// The distinction `currentURL` deliberately blurs, and the only way to
    /// state the property that matters most here: a refused address is
    /// *reported* but never *loaded*.
    var loadedURL: URL? { webView.url }

    public init(tokens: PeerTokenStoring,
                isOwnRemote: @escaping (URL) -> Bool = { _ in false }) {
        self.tokens = tokens
        self.isOwnRemote = isOwnRemote
        let config = WKWebViewConfiguration()
        // Before the web view exists: the preference is copied into the page
        // when the web view is created, so setting it afterwards would only
        // reach the *next* page.
        Self.enableWebInspector(on: config.preferences)
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        webView.allowsBackForwardNavigationGestures = true
        // Necessary but *not* sufficient for the right-click Inspect item --
        // see `enableWebInspector`. This is what lets an inspector attach at
        // all (and what lists the view in Safari's Develop menu).
        webView.isInspectable = true          // macOS 13.3+; target is 14
        // Without a uiDelegate, WKWebView silently drops every
        // `createWebViewWith:` and every JS dialog -- so target="_blank"
        // links and window.open() do nothing at all. See the delegate
        // methods at the bottom of this file.
        webView.uiDelegate = self
        // The backstop for the own-remote refusal: `load(_:)` is the funnel for
        // every *explicit* navigation (URL bar, bookmark, session restore, the
        // menu), but a link click, a server redirect and `window.open()` never
        // pass through it. `decidePolicyFor` sees all three.
        webView.navigationDelegate = self
        addSubview(webView)

        backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")
        backButton.isBordered = false
        backButton.target = self
        backButton.action = #selector(goBackClicked)
        backButton.isEnabled = false
        addSubview(backButton)

        forwardButton.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward")
        forwardButton.isBordered = false
        forwardButton.target = self
        forwardButton.action = #selector(goForwardClicked)
        forwardButton.isEnabled = false
        addSubview(forwardButton)

        reloadButton.image = NSImage(systemSymbolName: "arrow.clockwise",
                                     accessibilityDescription: "Reload")
        reloadButton.isBordered = false
        reloadButton.target = self
        reloadButton.action = #selector(reloadClicked)
        addSubview(reloadButton)

        bookmarkButton.image = NSImage(systemSymbolName: "star", accessibilityDescription: "Bookmark")
        bookmarkButton.isBordered = false
        bookmarkButton.target = self
        bookmarkButton.action = #selector(bookmarkClicked)
        addSubview(bookmarkButton)

        bookmarksButton.image = NSImage(systemSymbolName: "book", accessibilityDescription: "Bookmarks")
        bookmarksButton.isBordered = false
        bookmarksButton.target = self
        bookmarksButton.action = #selector(bookmarksClicked)
        addSubview(bookmarksButton)

        // "Enter address", not "Search or ...": search is out of scope, and a
        // placeholder promising it made unparseable input look broken.
        urlField.placeholderString = "Enter address"
        urlField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        urlField.target = self
        urlField.action = #selector(urlEntered)
        addSubview(urlField)

        observeWebView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    // MARK: web inspector

    private static let developerExtrasKey = "developerExtrasEnabled"
    private static let developerExtrasGetter = Selector(("_developerExtrasEnabled"))
    private static let developerExtrasSetter = Selector(("_setDeveloperExtrasEnabled:"))

    /// Turns on the right-click "Inspect Element" item.
    ///
    /// `isInspectable` alone does not do it, and neither does the folklore
    /// `UserDefaults.register(["WebKitDeveloperExtras": true])`. WebKit gates
    /// the menu item on the *page setting*: `ContextMenuController` only
    /// appends the Inspect Element item from `addDebuggingItems()`, which
    /// `showContextMenu` calls only when
    /// `m_page->settings().developerExtrasEnabled()` is true. Measured on
    /// macOS 27 (see the task report): a fresh `WKPreferences` reads
    /// `_developerExtrasEnabled == 0`, setting `isInspectable = true` leaves
    /// it at 0, and registering `WebKitDeveloperExtras` before any WebKit
    /// call leaves it at 0 too -- that default is read by legacy WebKit1
    /// `WebView` only, never by `WKWebView`, so registering it would have
    /// been a no-op that merely looked like a fix.
    ///
    /// So the setting has to be poked directly. `WKPreferences` exposes only
    /// the private `-_setDeveloperExtrasEnabled:`; it is reached by KVC
    /// (`setValue(_:forKey:)` finds `_set<Key>:`) behind a `responds(to:)`
    /// guard, so an SDK that ever drops it degrades to "no Inspect item"
    /// rather than an unrecognised-selector crash.
    static func enableWebInspector(on preferences: WKPreferences) {
        guard preferences.responds(to: developerExtrasSetter) else { return }
        preferences.setValue(true, forKey: developerExtrasKey)
    }

    /// Readback of the setting above, so a test can pin it without having to
    /// pop a real context menu (which WebKit builds in the web content
    /// process and never exposes synchronously).
    var webInspectorEnabled: Bool {
        let preferences = webView.configuration.preferences
        guard preferences.responds(to: Self.developerExtrasGetter) else { return false }
        return (preferences.value(forKey: Self.developerExtrasKey) as? NSNumber)?
            .boolValue ?? false
    }

    // MARK: first responder

    // Every focus path in the app targets the *pane*
    // (`PanelContentView.setTerminalView(_:focus:)`,
    // `PanelController.preferredFirstResponder`, `AppDelegate.focusPane`), and
    // a bare `NSView` accepts the role without doing anything with it: it
    // takes first responder happily (`makeFirstResponder` only asks
    // `becomeFirstResponder`, never `acceptsFirstResponder`) and then drops
    // every keystroke, so the browser tab was keyboard-dead until it was
    // clicked. Forwarding to the web view, the same shape as `PaneContainer`
    // forwarding to its surface, is what makes typing, space and arrows reach
    // the page. `acceptsFirstResponder` matters for the paths that *do* ask:
    // click-to-focus and the key-view loop.

    public override var acceptsFirstResponder: Bool { true }

    public override func becomeFirstResponder() -> Bool {
        window?.makeFirstResponder(webView) ?? false
    }

    // MARK: layout

    public override func layout() {
        super.layout()
        let h = Self.barHeight
        let buttonW: CGFloat = 28
        webView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - h))
        let barY = bounds.height - h
        var x: CGFloat = 4
        for button in [backButton, forwardButton, reloadButton] {
            button.frame = NSRect(x: x, y: barY + 4, width: buttonW, height: h - 8)
            x += buttonW
        }
        let trailing = buttonW * 2 + 8
        urlField.frame = NSRect(x: x + 4, y: barY + 4,
                                width: max(0, bounds.width - x - trailing - 8), height: h - 8)
        x = bounds.width - trailing
        for button in [bookmarkButton, bookmarksButton] {
            button.frame = NSRect(x: x, y: barY + 4, width: buttonW, height: h - 8)
            x += buttonW
        }
    }

    // MARK: navigation

    /// Loads `url`, attaching a stored peer token in memory if we have one
    /// for this origin. The page's own `readToken` scrubs the fragment on
    /// load, so it never lingers in the URL bar.
    ///
    /// The single funnel for every explicit navigation -- the URL bar, a
    /// bookmark, session restore, `newBrowserTab(url:)` -- which is why the
    /// own-remote refusal sits here rather than at any one of them.
    public func load(_ url: URL) {
        let (bare, inlineToken) = PeerTokenURL.split(url)
        // Before the keychain write on purpose: our own token is already on
        // disk, and a refused load must not leave a side effect behind.
        guard !isOwnRemote(bare) else { return refuse(bare) }
        let origin = PeerTokenURL.origin(of: bare)
        if let inlineToken {
            tokens.setToken(inlineToken, for: origin)
        }
        let target = tokens.token(for: origin).map { PeerTokenURL.join(bare, token: $0) } ?? bare
        // Cleared here rather than waiting for the `\.url` KVO: until it is,
        // `currentURL` still reports the refused address, and anything that
        // snapshots in that window (the session heartbeat, cmd+shift+s) would
        // record an address the pane has already navigated away from. Bumping
        // the generation is what stops a still-pending refusal from painting
        // over this load a moment later.
        navigationGeneration += 1
        refusedURL = nil
        webView.load(URLRequest(url: target))
    }

    /// Refuses `url` if it turns out to be our own remote after all.
    ///
    /// The seam for the two cases `load(_:)` cannot catch by itself: a page
    /// already open when the app *learns* its own public address (see
    /// `AppDelegate.adoptServeBase`), and a navigation that reached
    /// `didCommit` without the action policy stopping it.
    ///
    /// Idempotent: after a refusal `currentURL` is the refused address, whose
    /// re-refusal is a no-op assignment, so a repeated sweep neither loops nor
    /// reloads the explanation page.
    @discardableResult
    public func refuseIfOwnRemote() -> Bool {
        guard let url = currentURL, isOwnRemote(url) else { return false }
        guard refusedURL != url else { return true }
        refuse(url)
        return true
    }

    /// Says why a load was refused, in the pane itself.
    ///
    /// A generated page rather than an `NSAlert`: this is reachable from the
    /// global key-monitor callback (cmd+l, a bookmark chord) where a modal
    /// `runModal()` is already suspected of wedging the app, and it is
    /// reachable from session restore at launch, where a modal would greet the
    /// user before the panel is even up. It also cannot be missed the way a
    /// beep or a log line can -- the requirement was not to leave the user
    /// staring at a blank page.
    ///
    /// The state moves synchronously (so `currentURL`, the URL bar and every
    /// caller see the refusal at once) but the page itself is loaded on the
    /// next main-queue turn. Two of the three callers are WebKit delegate
    /// callbacks, and starting a load from inside one -- particularly from the
    /// `decidePolicyFor` decision handler -- is a known way to have the load
    /// silently dropped. A dropped explanation page would leave the pane blank,
    /// which is the one outcome this whole mechanism exists to avoid.
    private func refuse(_ url: URL) {
        navigationGeneration += 1
        let generation = navigationGeneration
        refusedURL = url
        urlField.stringValue = url.absoluteString
        DispatchQueue.main.async { [weak self] in
            guard let self, self.navigationGeneration == generation, !self.isClosed
            else { return }
            // Re-asserted rather than assumed: cancelling a *redirect* cancels
            // a navigation already in flight, so WebKit reverts `webView.url`
            // to the previously committed page. That fires the `\.url` KVO,
            // which clears `refusedURL` -- and a guard that re-read it would
            // conclude it had been superseded and drop the explanation
            // silently, leaving the user with a reverted URL bar and no idea
            // why the link did nothing. The generation counter is the honest
            // test of "am I still the latest word", because only a load or a
            // newer refusal bumps it; WebKit reverting a URL does not.
            self.refusedURL = url
            self.urlField.stringValue = url.absoluteString
            self.webView.stopLoading()
            self.webView.loadHTMLString(Self.ownRemoteRefusalHTML(for: url), baseURL: nil)
        }
    }

    /// Bumped by anything that decides what this pane should be showing: an
    /// allowed load, or a refusal. Lets a deferred refusal tell whether it is
    /// still current without re-reading state WebKit is free to change under
    /// it (see `refuse`).
    private var navigationGeneration = 0

    /// The refusal page. Static and pure so its wording can be tested without
    /// a web view.
    static func ownRemoteRefusalHTML(for url: URL) -> String {
        """
        <!doctype html>
        <html><head><meta charset="utf-8"><title>Blocked</title><style>
        :root { color-scheme: light dark; }
        body { font: 14px/1.55 -apple-system, system-ui, sans-serif;
               margin: 0; padding: 3rem 2rem; max-width: 34rem; }
        h1 { font-size: 1.15rem; margin: 0 0 1rem; }
        code { font: 12px ui-monospace, Menlo, monospace; word-break: break-all; }
        p { opacity: 0.85; }
        </style></head><body>
        <h1>QuikTerm won't open its own remote</h1>
        <p><code>\(escapeHTML(url.absoluteString))</code> is this QuikTerm's own
        remote address.</p>
        <p>Loading it here would attach this Mac to itself as a remote client:
        the panel would hide itself on attach, the remote would take over the
        pane grid, and the tab you are reading would slide off the screen --
        every time the app launched.</p>
        <p>Another machine's QuikTerm is fine. This one is not.</p>
        </body></html>
        """
    }

    /// Minimal HTML escaping for the one interpolation above. The URL comes
    /// from a bookmark file or the URL bar, so it is untrusted text going into
    /// markup, however unlikely a payload is.
    static func escapeHTML(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "&", with: "&amp;")
        out = out.replacingOccurrences(of: "<", with: "&lt;")
        out = out.replacingOccurrences(of: ">", with: "&gt;")
        out = out.replacingOccurrences(of: "\"", with: "&quot;")
        return out.replacingOccurrences(of: "'", with: "&#39;")
    }

    public func goBack() { webView.goBack() }
    public func goForward() { webView.goForward() }
    public func reload() { webView.reload() }

    public func focusURLBar() {
        window?.makeFirstResponder(urlField)
        urlField.selectText(nil)
    }

    /// Stops the page when its tab closes. WebKit's own teardown is delayed,
    /// so without this a closed browser tab keeps running JS -- and keeps
    /// playing audio and video -- for as long as the web view survives.
    /// Navigating to about:blank (not just `stopLoading()`) is what actually
    /// tears the media elements down.
    public func close() {
        guard !isClosed else { return }
        isClosed = true
        // Dropped first: the about:blank navigation below would otherwise
        // report a URL/title change for a tab that no longer exists -- and
        // drive `didCommit`, and through it the own-remote sweep, during
        // teardown.
        observations = []
        webView.navigationDelegate = nil
        refusedURL = nil
        webView.stopLoading()
        webView.load(URLRequest(url: URL(string: "about:blank")!))
    }

    /// Fires `onBookmarkRequested` with the *raw* URL (token intact, if
    /// present) and the page title — the one path to bookmarking, shared by
    /// the ★ button and cmd+d, so both report a moved-to-keychain token
    /// identically. `webView.url` is deliberately used here rather than
    /// `currentURL`: the latter is always token-stripped, which would make
    /// the sheet's "token moved to keychain" case unreachable from here.
    public func requestBookmark() {
        guard let url = webView.url else { return }
        onBookmarkRequested?(url, webView.title)
    }

    /// 0 resets, matching `zoomActivePane(steps: 0)` for terminals.
    public func zoom(steps: Int) {
        if steps == 0 {
            webView.pageZoom = 1.0
        } else {
            webView.pageZoom = max(0.5, min(3.0, webView.pageZoom + 0.1 * Double(steps)))
        }
    }

    // MARK: actions

    @objc private func goBackClicked() { goBack() }
    @objc private func goForwardClicked() { goForward() }
    @objc private func reloadClicked() { reload() }
    @objc private func bookmarksClicked() { onShowBookmarks?() }

    @objc private func bookmarkClicked() { requestBookmark() }

    @objc private func urlEntered() {
        guard let url = URLBarInput.url(from: urlField.stringValue) else {
            // There is no search provider (out of scope), so anything that
            // isn't a URL cannot be acted on -- say so rather than swallowing
            // the return key silently.
            NSSound.beep()
            return
        }
        load(url)
    }

    // MARK: observation

    private var observations: [NSKeyValueObservation] = []

    private func observeWebView() {
        observations = [
            webView.observe(\.url) { [weak self] webView, _ in
                guard let self else { return }
                let bare = webView.url.map { PeerTokenURL.split($0).bare }
                // The refusal page is loaded with no base URL, so WebKit
                // reports `about:blank` for it. Showing that would throw away
                // the address the user actually asked for; keeping it means it
                // can be read and edited. Any other navigation clears the
                // refusal -- including the `about:blank` of `close()`, which
                // drops these observations first.
                if let refused = self.refusedURL, bare?.absoluteString == "about:blank" {
                    self.urlField.stringValue = refused.absoluteString
                } else {
                    self.refusedURL = nil
                    // Never show a token in the URL bar, even for the instant
                    // before the page scrubs it.
                    self.urlField.stringValue = bare?.absoluteString ?? ""
                }
                self.onURLChange?(bare)
            },
            webView.observe(\.title) { [weak self] webView, _ in
                self?.onTitleChange?(webView.title)
            },
            webView.observe(\.canGoBack) { [weak self] webView, _ in
                self?.backButton.isEnabled = webView.canGoBack
            },
            webView.observe(\.canGoForward) { [weak self] webView, _ in
                self?.forwardButton.isEnabled = webView.canGoForward
            },
        ]
    }

    // MARK: WKNavigationDelegate

    /// The catch-all for the own-remote refusal.
    ///
    /// `load(_:)` covers every navigation QuikTerm itself starts, but the page
    /// can start its own: a link to our remote URL, a redirect that lands on
    /// it, and the `window.open()` that `createWebViewWith` below turns into an
    /// in-place load. All three arrive here, so the loop cannot be reached
    /// around the front door.
    public func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            return decisionHandler(.allow)
        }
        let bare = PeerTokenURL.split(url).bare
        guard isOwnRemote(bare) else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        // Only a main-frame navigation earns the explanation page: replacing
        // the whole pane because some iframe pointed at us would destroy the
        // page the user is actually reading, and cancelling the subframe has
        // already stopped the loop.
        if navigationAction.targetFrame?.isMainFrame ?? true {
            refuse(bare)
        }
    }

    /// The last line: whatever actually committed, check it.
    ///
    /// `decidePolicyFor` above is re-invoked for a main-frame redirect in
    /// practice, but WebKit does not *guarantee* it -- and that policy is the
    /// only thing standing between an already-loaded page and a 30x into the
    /// loop. Checking the committed URL costs one comparison per navigation and
    /// does not care how the URL got here, so it covers redirects and anything
    /// else that slips past the action policy with a single check.
    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        refuseIfOwnRemote()
    }

    // MARK: WKUIDelegate

    /// A browser tab holds exactly one web view (design: "no multiple web
    /// views inside one tab"), so a request for a new window navigates this
    /// one instead. Returning nil without loading anything is what WebKit
    /// does by default when there is no `uiDelegate` at all, and it makes
    /// every `target="_blank"` link and `window.open()` a dead click.
    public func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // A bare `window.open()` -- no URL, or about:blank for a window the
        // script means to write into itself -- must be ignored rather than
        // navigated to: replacing the page the user is reading with a blank
        // one would be worse than the dead click this fixes.
        guard let url = navigationAction.request.url,
              url.absoluteString != "about:blank" else { return nil }
        webView.load(navigationAction.request)
        return nil
    }

    /// The JS dialogs. Unimplemented, WebKit drops them: `alert()` never
    /// appears and `confirm()`/`prompt()` resolve as if cancelled, which reads
    /// as a broken page. Deliberately minimal -- an NSAlert each, no chrome.
    public func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        completionHandler()
    }

    public func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        completionHandler(alert.runModal() == .alertFirstButtonReturn)
    }

    public func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = prompt
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        NSApp.activate(ignoringOtherApps: true)
        // Cancel means nil, not "" -- an empty string is a value the page
        // would treat as the user having answered.
        completionHandler(
            alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil)
    }
}
