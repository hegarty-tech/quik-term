import AppKit
import WebKit

/// A pane that is a web view: URL bar on top, WKWebView filling the rest.
///
/// Deliberately *not* a `PaneContainer`: it has no `GhosttySurfaceView`, so
/// `paneSurface` returns nil for it, which every existing pane call site
/// already tolerates.
public final class BrowserPaneView: NSView {
    private static let barHeight: CGFloat = 30

    private let webView: WKWebView
    private let urlField = NSTextField()
    private let backButton = NSButton()
    private let forwardButton = NSButton()
    private let bookmarkButton = NSButton()
    private let bookmarksButton = NSButton()
    private let tokens: PeerTokenStoring

    public var onTitleChange: ((String?) -> Void)?
    public var onURLChange: ((URL?) -> Void)?
    /// (url, suggested name) — the page title makes the default name.
    public var onBookmarkRequested: ((URL, String?) -> Void)?
    public var onShowBookmarks: (() -> Void)?

    /// The token-free URL, which is what gets bookmarked and persisted. The
    /// page scrubs its own fragment via replaceState, so `webView.url` is
    /// normally already bare; this strips it again rather than trusting that.
    public var currentURL: URL? {
        webView.url.map { PeerTokenURL.split($0).bare }
    }

    public init(tokens: PeerTokenStoring) {
        self.tokens = tokens
        let config = WKWebViewConfiguration()
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        webView.allowsBackForwardNavigationGestures = true
        webView.isInspectable = true          // macOS 13.3+; target is 14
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

        urlField.placeholderString = "Search or enter address"
        urlField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        urlField.target = self
        urlField.action = #selector(urlEntered)
        addSubview(urlField)

        observeWebView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    // MARK: layout

    public override func layout() {
        super.layout()
        let h = Self.barHeight
        let buttonW: CGFloat = 28
        webView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - h))
        let barY = bounds.height - h
        var x: CGFloat = 4
        for button in [backButton, forwardButton] {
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
    public func load(_ url: URL) {
        let (bare, inlineToken) = PeerTokenURL.split(url)
        let origin = PeerTokenURL.origin(of: bare)
        if let inlineToken {
            tokens.setToken(inlineToken, for: origin)
        }
        let target = tokens.token(for: origin).map { PeerTokenURL.join(bare, token: $0) } ?? bare
        webView.load(URLRequest(url: target))
    }

    public func goBack() { webView.goBack() }
    public func goForward() { webView.goForward() }
    public func reload() { webView.reload() }

    public func focusURLBar() {
        window?.makeFirstResponder(urlField)
        urlField.selectText(nil)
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
    @objc private func bookmarksClicked() { onShowBookmarks?() }

    @objc private func bookmarkClicked() { requestBookmark() }

    @objc private func urlEntered() {
        guard let url = URLBarInput.url(from: urlField.stringValue) else { return }
        load(url)
    }

    // MARK: observation

    private var observations: [NSKeyValueObservation] = []

    private func observeWebView() {
        observations = [
            webView.observe(\.url) { [weak self] webView, _ in
                guard let self else { return }
                let bare = webView.url.map { PeerTokenURL.split($0).bare }
                // Never show a token in the URL bar, even for the instant
                // before the page scrubs it.
                self.urlField.stringValue = bare?.absoluteString ?? ""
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
}
