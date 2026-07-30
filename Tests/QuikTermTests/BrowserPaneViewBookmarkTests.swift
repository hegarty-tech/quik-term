import XCTest
@testable import QuikTermCore

/// Fix round 1, Finding 2: cmd+d and the star button must take exactly one
/// path (`BrowserPaneView.requestBookmark()`), using the *raw* URL so a peer
/// token can be reported as moved to the keychain from either entry point.
final class BrowserPaneViewBookmarkTests: XCTestCase {
    private static let token = String(repeating: "a", count: 64)

    func testRequestBookmarkDoesNothingWithNoPageLoaded() {
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        var fired = false
        pane.onBookmarkRequested = { _, _ in fired = true }
        pane.requestBookmark()
        XCTAssertFalse(fired, "nothing loaded yet -- webView.url is nil")
    }

    /// The regression this finding exists to close: `requestBookmark` must
    /// read `webView.url` (raw, token intact) rather than `currentURL`
    /// (always stripped) -- otherwise a token attached in memory can never
    /// be reported as "moved to the keychain" from the keyboard, only from
    /// the star button.
    ///
    /// Nothing listens on 127.0.0.1:1 (a reserved, unassigned port), so this
    /// never touches the network -- WKWebView reports `.url` for the
    /// provisional navigation as soon as it starts, well before the
    /// (instantly refused) connection attempt resolves. A real http(s) URL
    /// -- the only kind this mechanism is ever used with in production --
    /// keeps its fragment (unlike `about:blank`/`data:`, which WebKit
    /// normalizes away), so the raw and bare URLs provably differ here.
    func testRequestBookmarkPassesTheRawURLNotTheStrippedOne() {
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        let loaded = URL(string: "http://127.0.0.1:1/#\(Self.token)")!

        let urlChanged = expectation(description: "webView.url observed")
        pane.onURLChange = { _ in urlChanged.fulfill() }
        pane.load(loaded)
        wait(for: [urlChanged], timeout: 5)

        // `currentURL` (used elsewhere for persistence/display) is bare --
        // if `requestBookmark` used this instead of the raw URL, the two
        // would be indistinguishable and the bug would still be there.
        XCTAssertNil(pane.currentURL?.fragment)

        var bookmarkedURL: URL?
        pane.onBookmarkRequested = { url, _ in bookmarkedURL = url }
        pane.requestBookmark()

        XCTAssertEqual(bookmarkedURL?.fragment, Self.token,
                       "requestBookmark must hand back the raw, token-bearing URL")
    }

    /// The other half of the finding: the star button has always offered
    /// `webView.title` as the suggested bookmark name; cmd+d used to
    /// hardcode `nil` instead. Unified through `requestBookmark`, both now
    /// offer the title. A `data:` URI sets a title with no network needed.
    func testRequestBookmarkOffersThePageTitleAsTheSuggestedName() {
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        let loaded = URL(string: "data:text/html,<title>Data Page</title>")!

        let titleChanged = expectation(description: "webView.title observed")
        pane.onTitleChange = { _ in titleChanged.fulfill() }
        pane.load(loaded)
        wait(for: [titleChanged], timeout: 5)

        var bookmarkedName: String?
        pane.onBookmarkRequested = { _, name in bookmarkedName = name }
        pane.requestBookmark()

        XCTAssertEqual(bookmarkedName, "Data Page")
    }
}
