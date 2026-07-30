# Browser Tab Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a local-only browser tab to QuikTerm — a WKWebView with a URL bar, bookmarks, and the Web Inspector — that no remote client can see or address.

**Architecture:** A browser tab is an ordinary `Tab` whose single pane is a `BrowserPaneView: NSView` instead of a terminal surface, so `paneSurface` returns nil for it and the tab bar, ordering, ⌘1-9 and colours need no changes. "Not replicated to a remote" is enforced as two rules at `RemoteBroker` — filtered out of the `sessions` payload, and rejected with the existing `not_found` when a client-supplied target names one. Bookmarks to another QuikTerm store the bare origin, with the auth token held in the Keychain and re-appended in memory on navigation.

**Tech Stack:** Swift 5.9 / AppKit / WebKit (new), XCTest, TOMLKit (existing, untouched here), SwiftPM.

**Spec:** `docs/superpowers/specs/2026-07-30-browser-tab-design.md`

## Global Constraints

- Deployment target is **macOS 14** (`Package.swift: platforms: [.macOS(.v14)]`), so `WKWebView.isInspectable` (13.3+) is available unconditionally.
- **`swift test` must run serially.** `swift test --parallel` reports "0 tests in 0 suites" on this machine and silently disables the suite. Never add `--parallel`.
- Tests are **XCTest**, not Swift Testing. `import XCTest` + `@testable import QuikTermCore`.
- `make check-client` must stay at **226 passing**. The browser client is not touched by this work; if that number moves, something is wrong.
- **Never run `make app` or launch QuikTerm while the user's instance is running** without asking. `pgrep -f "MacOS/QuikTerm$"` is a hard abort. The user's daily driver runs from `/Applications/QuikTerm.app`; the safe sequence is build first, then quit, then `ditto` into `/Applications`, then `open -a`.
- WebKit needs **no `Package.swift` change** — SwiftPM links system frameworks on `import WebKit`.
- A QuikTerm auth token is **exactly 64 lowercase hex characters** (`RemoteAuth` mints 32 random bytes as `%02x`). Every token heuristic uses `^[0-9a-f]{64}$` and nothing looser.
- Commit style: `type: lowercase summary`, a prose body explaining *why*, `--` for em dashes, and the trailer `Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>`.
- Never persist or log a token. Bookmarks and `session.json` store token-free URLs only.

## Deviation from the spec (deliberate, please note)

The spec says `paletteEntries()` filters the bookmarks section out of the payload sent to the remote. While mapping files it turned out the **desktop palette and the wire payload are different types**: `CommandPaletteView.PaletteEntry` (desktop-only enum) versus `PalettePayload(commands:savedTabs:actions:)` (wire). So bookmarks are added only to the desktop enum and never enter `PalettePayload` at all.

The guarantee is the same but stronger — by construction rather than by filter — and it deletes one test and one filter. Task 9 covers it; the spec line should be amended to match.

## File Structure

**Created**

| File | Responsibility |
| --- | --- |
| `Sources/QuikTermCore/Browser/Bookmark.swift` | `Bookmark` model + `BookmarkStore` (JSON persistence) |
| `Sources/QuikTermCore/Browser/PeerTokenURL.swift` | Pure split/join of a QuikTerm token fragment from a URL |
| `Sources/QuikTermCore/Browser/PeerTokenStore.swift` | `PeerTokenStoring` protocol, Keychain impl, in-memory double |
| `Sources/QuikTermCore/Browser/URLBarInput.swift` | Pure normalisation of what the user types into a URL |
| `Sources/QuikTermCore/Browser/BrowserPaneView.swift` | The pane: WKWebView + URL bar + buttons |
| `Sources/QuikTermCore/Browser/PaneBrowserAccessor.swift` | `NSView.paneBrowser` / `Tab.isBrowser`, mirroring `PaneSurfaceAccessor` |
| `Tests/QuikTermTests/BookmarkStoreTests.swift` | Task 1 |
| `Tests/QuikTermTests/PeerTokenTests.swift` | Tasks 2 and 3 |
| `Tests/QuikTermTests/URLBarInputTests.swift` | Task 4 |
| `Tests/QuikTermTests/BrowserTabPayloadTests.swift` | Tasks 5-7 |

**Modified**

| File | Change |
| --- | --- |
| `Sources/QuikTermControl/QuikPaths.swift` | `bookmarkStore()` |
| `Sources/QuikTermControl/ControlProtocol.swift` | `TabInfo.kind: String?` |
| `Sources/QuikTermCore/Tabs/TabManager.swift` | `newTab(pane:cwd:)` overload |
| `Sources/QuikTermCore/Control/AppControlFacade.swift` | populate `kind`; refuse `saveCurrentTab` on a browser tab |
| `Sources/QuikTermCore/Remote/RemoteBroker.swift` | visibility filter + control guard |
| `Sources/QuikTermCore/Session/SessionStore.swift` | `TabSession.browserURL: String?` |
| `Sources/QuikTermCore/App/AppDelegate.swift` | new-browser-tab action, chords, split guard, persist/restore |
| `Sources/QuikTermCore/Commands/CommandPaletteView.swift` | `.bookmark` palette entry |
| `Sources/QuikTermCore/App/HelpView.swift` | browser-tab key section |
| `Tests/QuikTermTests/SessionStoreTests.swift` | `browserURL` round-trip + old-file decode |

---

### Task 1: Bookmark model and store

**Files:**
- Create: `Sources/QuikTermCore/Browser/Bookmark.swift`
- Modify: `Sources/QuikTermControl/QuikPaths.swift` (after `savedTabStore`, ~line 195)
- Test: `Tests/QuikTermTests/BookmarkStoreTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces: `Bookmark(id: UUID, name: String, url: String)`; `BookmarkStore(url: URL)` with `load() -> [Bookmark]` and `save(_ bookmarks: [Bookmark])`; `BookmarkStore.defaultURL`; `QuikPaths.bookmarkStore(environment:) -> URL`.

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/BookmarkStoreTests.swift`:

```swift
import XCTest
@testable import QuikTermCore
@testable import QuikTermControl

final class BookmarkStoreTests: XCTestCase {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("bookmarks.json")
    }

    func testLoadMissingReturnsEmpty() {
        XCTAssertEqual(BookmarkStore(url: tempURL()).load(), [])
    }

    func testRoundTrip() {
        let store = BookmarkStore(url: tempURL())
        let marks = [
            Bookmark(name: "Studio", url: "https://mac-studio.tail07292f.ts.net:8443"),
            Bookmark(name: "Ghostty docs", url: "https://ghostty.org/docs#install"),
        ]
        store.save(marks)
        XCTAssertEqual(store.load(), marks)
    }

    /// The fragment is part of an ordinary bookmark and must survive; only a
    /// QuikTerm token is ever stripped, and that happens before this layer.
    func testFragmentIsPreservedVerbatim() {
        let store = BookmarkStore(url: tempURL())
        store.save([Bookmark(name: "anchor", url: "https://example.com/x#L42")])
        XCTAssertEqual(store.load().first?.url, "https://example.com/x#L42")
    }

    func testBookmarkStorePathSitsBesideSavedTabs() {
        let env = ["QUIKTERM_HOME": "/tmp/qt-bookmark-path-test"]
        XCTAssertEqual(
            QuikPaths.bookmarkStore(environment: env).lastPathComponent,
            "bookmarks.json")
        XCTAssertEqual(
            QuikPaths.bookmarkStore(environment: env).deletingLastPathComponent(),
            QuikPaths.savedTabStore(environment: env).deletingLastPathComponent())
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter BookmarkStoreTests 2>&1 | tail -20`
Expected: compile failure — `cannot find 'BookmarkStore' in scope`, `cannot find 'Bookmark' in scope`, no member `bookmarkStore`.

- [ ] **Step 3: Add the QuikPaths entry**

In `Sources/QuikTermControl/QuikPaths.swift`, directly after `savedTabStore`:

```swift
    public static func bookmarkStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment).appendingPathComponent("bookmarks.json")
    }
```

- [ ] **Step 4: Write the model and store**

Create `Sources/QuikTermCore/Browser/Bookmark.swift`. This mirrors `SavedTabStore` deliberately — same JSON formatting, same failure behaviour — so the two read alike:

```swift
import Foundation
import QuikTermControl

/// A bookmark for a browser tab. `url` is always token-free: a QuikTerm
/// peer token is split out into the Keychain before a bookmark is built
/// (see `PeerTokenURL` and `PeerTokenStore`), because a token left in a
/// bookmark is exactly what `Resources/remote/protocol.js` scrubs the URL
/// to prevent.
public struct Bookmark: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var url: String

    public init(id: UUID = UUID(), name: String, url: String) {
        self.id = id
        self.name = name
        self.url = url
    }
}

/// Persists bookmarks as pretty-printed JSON next to saved-tabs.json.
public final class BookmarkStore {
    private let url: URL

    public static var defaultURL: URL { QuikPaths.bookmarkStore() }

    public init(url: URL) {
        self.url = url
    }

    public func load() -> [Bookmark] {
        guard let data = try? Data(contentsOf: url),
              let marks = try? JSONDecoder().decode([Bookmark].self, from: data)
        else { return [] }
        return marks
    }

    public func save(_ bookmarks: [Bookmark]) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(bookmarks)
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("QuikTerm: bookmark save failed: \(error)")
        }
    }
}
```

- [ ] **Step 5: Run test to verify it passes**

Run: `swift test --filter BookmarkStoreTests 2>&1 | tail -10`
Expected: 4 tests, all passing.

- [ ] **Step 6: Commit**

```bash
git add Sources/QuikTermCore/Browser/Bookmark.swift \
        Sources/QuikTermControl/QuikPaths.swift \
        Tests/QuikTermTests/BookmarkStoreTests.swift
git commit -m "$(cat <<'EOF'
feat: bookmark model and store for browser tabs

Mirrors SavedTabStore in shape, formatting and failure behaviour so the two
read alike, and lands bookmarks.json beside saved-tabs.json in the existing
0700 support directory. Not config.toml: writeConfigBack() does not preserve
comments, so a UI that wrote bookmarks there would eat hand-written config.

`url` is documented as token-free at the type. Splitting a peer token out to
the Keychain is a separate concern and lands next.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 2: Split a peer token out of a URL

**Files:**
- Create: `Sources/QuikTermCore/Browser/PeerTokenURL.swift`
- Test: `Tests/QuikTermTests/PeerTokenTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces: `PeerTokenURL.split(_ url: URL) -> (bare: URL, token: String?)`, `PeerTokenURL.join(_ url: URL, token: String) -> URL`, `PeerTokenURL.origin(of: URL) -> String`.

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/PeerTokenTests.swift`:

```swift
import XCTest
@testable import QuikTermCore

final class PeerTokenURLTests: XCTestCase {
    /// RemoteAuth mints 32 random bytes as lowercase hex, so a real token is
    /// always exactly 64 hex characters.
    private let token = String(repeating: "ab", count: 32)

    func testSplitsARealToken() {
        let url = URL(string: "https://host:8443/#\(token)")!
        let (bare, found) = PeerTokenURL.split(url)
        XCTAssertEqual(found, token)
        XCTAssertEqual(bare.absoluteString, "https://host:8443/")
    }

    func testKeepsOrdinaryAnchors() {
        for fragment in ["installation", "L42", "section-3", ""] {
            let url = URL(string: "https://example.com/docs#\(fragment)")!
            let (bare, found) = PeerTokenURL.split(url)
            XCTAssertNil(found, "#\(fragment) is not a token")
            XCTAssertEqual(bare, url, "#\(fragment) must survive untouched")
        }
    }

    func testRejectsNearMisses() {
        // 63 and 65 hex chars, and uppercase hex: none are QuikTerm tokens.
        let misses = [String(repeating: "a", count: 63),
                      String(repeating: "a", count: 65),
                      String(repeating: "AB", count: 32)]
        for fragment in misses {
            let url = URL(string: "https://host/#\(fragment)")!
            XCTAssertNil(PeerTokenURL.split(url).token, "\(fragment) is not a token")
        }
    }

    func testNoFragmentIsUnchanged() {
        let url = URL(string: "https://example.com/a/b")!
        let (bare, found) = PeerTokenURL.split(url)
        XCTAssertNil(found)
        XCTAssertEqual(bare, url)
    }

    func testJoinRoundTrips() {
        let bare = URL(string: "https://host:8443/")!
        let joined = PeerTokenURL.join(bare, token: token)
        XCTAssertEqual(joined.absoluteString, "https://host:8443/#\(token)")
        XCTAssertEqual(PeerTokenURL.split(joined).token, token)
    }

    func testOriginIgnoresPathAndFragment() {
        let url = URL(string: "https://host:8443/deep/path#\(token)")!
        XCTAssertEqual(PeerTokenURL.origin(of: url), "https://host:8443")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PeerTokenURLTests 2>&1 | tail -20`
Expected: compile failure — `cannot find 'PeerTokenURL' in scope`.

- [ ] **Step 3: Write the implementation**

Create `Sources/QuikTermCore/Browser/PeerTokenURL.swift`:

```swift
import Foundation

/// Splitting a QuikTerm auth token out of a URL, and putting it back.
///
/// `Resources/remote/protocol.js` keeps the token in the URL fragment and
/// scrubs it on load precisely so it never reaches "the address bar, history,
/// iOS Safari's iCloud-synced open tabs, or any bookmark". Bookmarking a
/// remote QuikTerm therefore stores the bare URL and stashes the token in the
/// Keychain; navigation puts it back in memory only.
public enum PeerTokenURL {
    /// Exactly what `RemoteAuth.token()` mints: 32 random bytes rendered as
    /// lowercase hex. Deliberately exact — a looser pattern would eat
    /// ordinary anchors like `#installation`.
    static func isToken(_ fragment: String) -> Bool {
        fragment.count == 64 && fragment.allSatisfy {
            $0.isNumber || ("a"..."f").contains($0)
        }
    }

    /// The URL without its token, plus the token if there was one. A
    /// fragment that is not a token is left completely alone.
    public static func split(_ url: URL) -> (bare: URL, token: String?) {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let fragment = parts.fragment, isToken(fragment)
        else { return (url, nil) }
        parts.fragment = nil
        return (parts.url ?? url, fragment)
    }

    /// Reattaches a token as the fragment, for an in-memory navigation.
    public static func join(_ url: URL, token: String) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        parts.fragment = token
        return parts.url ?? url
    }

    /// Keychain account key for a peer: scheme, host and port, no path.
    public static func origin(of url: URL) -> String {
        guard let scheme = url.scheme, let host = url.host else {
            return url.absoluteString
        }
        if let port = url.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter PeerTokenURLTests 2>&1 | tail -10`
Expected: 6 tests, all passing.

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Browser/PeerTokenURL.swift \
        Tests/QuikTermTests/PeerTokenTests.swift
git commit -m "$(cat <<'EOF'
feat: split a QuikTerm token out of a bookmarked URL

protocol.js keeps the auth token in the fragment and scrubs it on load so it
never lands in a bookmark. A bookmark to another QuikTerm has to honour that,
so this is the split: bare URL one side, token the other, to be stored apart.

The pattern is exactly 64 lowercase hex characters, which is exactly what
RemoteAuth mints, rather than "looks like a hex string". Anything looser eats
ordinary anchors -- #installation, #L42 -- and the tests pin 63 chars, 65
chars and uppercase as near misses that must survive untouched.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 3: Keychain store for peer tokens

**Files:**
- Create: `Sources/QuikTermCore/Browser/PeerTokenStore.swift`
- Test: `Tests/QuikTermTests/PeerTokenTests.swift` (append a second class)

**Interfaces:**
- Consumes: `PeerTokenURL.origin(of:)` from Task 2.
- Produces: `protocol PeerTokenStoring { func token(for origin: String) -> String?; func setToken(_ token: String, for origin: String); func removeToken(for origin: String) }`; `KeychainPeerTokenStore: PeerTokenStoring`; `InMemoryPeerTokenStore: PeerTokenStoring`.

- [ ] **Step 1: Write the failing test**

Append to `Tests/QuikTermTests/PeerTokenTests.swift`:

```swift
/// The Keychain implementation is deliberately not exercised here: a real
/// Keychain in `swift test` prompts, needs an entitlement, and pollutes the
/// developer's login keychain. `PeerTokenStoring` exists so everything above
/// it is testable against a double, and `KeychainPeerTokenStore` is kept thin
/// enough to review by eye.
final class InMemoryPeerTokenStoreTests: XCTestCase {
    func testRoundTripPerOrigin() {
        let store = InMemoryPeerTokenStore()
        store.setToken("aaa", for: "https://one:8443")
        store.setToken("bbb", for: "https://two:8443")
        XCTAssertEqual(store.token(for: "https://one:8443"), "aaa")
        XCTAssertEqual(store.token(for: "https://two:8443"), "bbb")
        XCTAssertNil(store.token(for: "https://three:8443"))
    }

    func testSetOverwrites() {
        let store = InMemoryPeerTokenStore()
        store.setToken("old", for: "https://one:8443")
        store.setToken("new", for: "https://one:8443")
        XCTAssertEqual(store.token(for: "https://one:8443"), "new")
    }

    func testRemove() {
        let store = InMemoryPeerTokenStore()
        store.setToken("aaa", for: "https://one:8443")
        store.removeToken(for: "https://one:8443")
        XCTAssertNil(store.token(for: "https://one:8443"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter InMemoryPeerTokenStoreTests 2>&1 | tail -20`
Expected: compile failure — `cannot find 'InMemoryPeerTokenStore' in scope`.

- [ ] **Step 3: Write the implementation**

Create `Sources/QuikTermCore/Browser/PeerTokenStore.swift`:

```swift
import Foundation
import Security

/// Where another QuikTerm's auth token lives. A protocol so the browser tab
/// and its tests do not need a real Keychain.
public protocol PeerTokenStoring: AnyObject {
    func token(for origin: String) -> String?
    func setToken(_ token: String, for origin: String)
    func removeToken(for origin: String)
}

/// The real thing: one generic-password item per origin.
///
/// `ThisDeviceOnly` is the same instinct as the `readToken` comment in
/// protocol.js -- a token that syncs is a token that leaks to devices the
/// user was not thinking about. `AfterFirstUnlock` so a bookmark opened after
/// a reboot-and-login still works without a prompt.
public final class KeychainPeerTokenStore: PeerTokenStoring {
    private let service: String

    public init(service: String = "com.hegartytech.quikterm.peer-token") {
        self.service = service
    }

    private func baseQuery(_ origin: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: origin]
    }

    public func token(for origin: String) -> String? {
        var query = baseQuery(origin)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setToken(_ token: String, for origin: String) {
        removeToken(for: origin)
        var attributes = baseQuery(origin)
        attributes[kSecValueData as String] = Data(token.utf8)
        attributes[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status != errSecSuccess {
            // Never log the token itself.
            NSLog("QuikTerm: keychain write failed for \(origin): \(status)")
        }
    }

    public func removeToken(for origin: String) {
        SecItemDelete(baseQuery(origin) as CFDictionary)
    }
}

/// Test double, and the fallback if the Keychain is unavailable.
public final class InMemoryPeerTokenStore: PeerTokenStoring {
    private var tokens: [String: String] = [:]

    public init() {}

    public func token(for origin: String) -> String? { tokens[origin] }
    public func setToken(_ token: String, for origin: String) { tokens[origin] = token }
    public func removeToken(for origin: String) { tokens[origin] = nil }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter InMemoryPeerTokenStoreTests 2>&1 | tail -10`
Expected: 3 tests, all passing.

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Browser/PeerTokenStore.swift \
        Tests/QuikTermTests/PeerTokenTests.swift
git commit -m "$(cat <<'EOF'
feat: keep peer QuikTerm tokens in the keychain

One generic-password item per origin, ThisDeviceOnly so a token cannot sync
to a device the user was not thinking about -- the same instinct as the
readToken comment in protocol.js -- and AfterFirstUnlock so a bookmark opened
after a reboot still works without a prompt.

Behind a protocol on purpose. A real keychain in `swift test` prompts, wants
an entitlement and pollutes the developer's login keychain, so everything
above this layer tests against an in-memory double and the keychain path is
kept thin enough to review by eye. Note this is deliberately more careful
than our own token, which lives in a 0600 file: a peer token is someone
else's credential that we chose to store.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 4: URL bar input normalisation and the browser pane

**Files:**
- Create: `Sources/QuikTermCore/Browser/URLBarInput.swift`
- Create: `Sources/QuikTermCore/Browser/BrowserPaneView.swift`
- Test: `Tests/QuikTermTests/URLBarInputTests.swift`

**Interfaces:**
- Consumes: `PeerTokenURL`, `PeerTokenStoring` (Tasks 2-3).
- Produces: `URLBarInput.url(from: String) -> URL?`; `BrowserPaneView(tokens: PeerTokenStoring)` with `var currentURL: URL?`, `func load(_ url: URL)`, `func goBack()`, `func goForward()`, `func reload()`, `func focusURLBar()`, `func zoom(steps: Int)`, `var onTitleChange: ((String?) -> Void)?`, `var onURLChange: ((URL?) -> Void)?`, `var onBookmarkRequested: ((URL, String?) -> Void)?`, `var onShowBookmarks: (() -> Void)?`.

The pure normaliser is tested; the view is verified by running the app in Task 9.

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/URLBarInputTests.swift`:

```swift
import XCTest
@testable import QuikTermCore

final class URLBarInputTests: XCTestCase {
    func testAddsHTTPSToABareHost() {
        XCTAssertEqual(URLBarInput.url(from: "example.com")?.absoluteString,
                       "https://example.com")
    }

    func testKeepsAnExplicitScheme() {
        XCTAssertEqual(URLBarInput.url(from: "http://example.com")?.absoluteString,
                       "http://example.com")
    }

    /// A loopback or bare-port host is almost always a local dev server, and
    /// almost never speaking TLS -- QuikTerm's own remote server binds
    /// 127.0.0.1:7677 over plain http.
    func testLoopbackGetsHTTP() {
        XCTAssertEqual(URLBarInput.url(from: "127.0.0.1:7677")?.absoluteString,
                       "http://127.0.0.1:7677")
        XCTAssertEqual(URLBarInput.url(from: "localhost:7677")?.absoluteString,
                       "http://localhost:7677")
    }

    func testTrimsWhitespace() {
        XCTAssertEqual(URLBarInput.url(from: "  example.com  ")?.absoluteString,
                       "https://example.com")
    }

    func testKeepsAFragment() {
        XCTAssertEqual(URLBarInput.url(from: "example.com/docs#install")?.absoluteString,
                       "https://example.com/docs#install")
    }

    func testRejectsEmptyAndWhitespace() {
        XCTAssertNil(URLBarInput.url(from: ""))
        XCTAssertNil(URLBarInput.url(from: "   "))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter URLBarInputTests 2>&1 | tail -20`
Expected: compile failure — `cannot find 'URLBarInput' in scope`.

- [ ] **Step 3: Write the normaliser**

Create `Sources/QuikTermCore/Browser/URLBarInput.swift`:

```swift
import Foundation

/// Turns what someone types in the URL bar into a URL. Pure, so it is
/// testable without a web view.
public enum URLBarInput {
    public static func url(from typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.contains("://") { return URL(string: text) }
        // Loopback and bare-port hosts are dev servers, and QuikTerm's own
        // remote binds plain http on 127.0.0.1:7677, so do not force TLS.
        let host = text.split(separator: "/").first.map(String.init) ?? text
        let bareHost = host.split(separator: ":").first.map(String.init) ?? host
        let isLocal = bareHost == "localhost" || bareHost == "127.0.0.1" || bareHost == "::1"
        return URL(string: "\(isLocal ? "http" : "https")://\(text)")
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter URLBarInputTests 2>&1 | tail -10`
Expected: 6 tests, all passing.

- [ ] **Step 5: Write the browser pane**

Create `Sources/QuikTermCore/Browser/BrowserPaneView.swift`. The URL bar is pinned at the top the way `PaneTitleBar` pins above a surface:

```swift
import AppKit
import WebKit

/// A pane that is a web view: URL bar on top, WKWebView filling the rest.
///
/// Deliberately *not* a `PaneContainer`: it has no `GhosttySurfaceView`, so
/// `paneSurface` returns nil for it, which every existing pane call site
/// already tolerates.
public final class BrowserPaneView: NSView, WKNavigationDelegate {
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
        webView.navigationDelegate = self
        addSubview(webView)

        for (button, symbol, action) in [
            (backButton, "chevron.left", #selector(goBackClicked)),
            (forwardButton, "chevron.right", #selector(goForwardClicked)),
            (bookmarkButton, "star", #selector(bookmarkClicked)),
            (bookmarksButton, "book", #selector(bookmarksClicked)),
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.isBordered = false
            button.target = self
            button.action = action
            addSubview(button)
        }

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

    @objc private func bookmarkClicked() {
        guard let url = webView.url else { return }
        // Pass the raw URL: the sheet decides whether a token was present so
        // it can say the token was moved to the keychain.
        onBookmarkRequested?(url, webView.title)
    }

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
```

- [ ] **Step 6: Verify the whole suite still builds and passes**

Run: `swift build 2>&1 | tail -5 && swift test 2>&1 | tail -8`
Expected: build succeeds (WebKit links with no `Package.swift` change), all tests pass. Do **not** add `--parallel`.

- [ ] **Step 7: Commit**

```bash
git add Sources/QuikTermCore/Browser/URLBarInput.swift \
        Sources/QuikTermCore/Browser/BrowserPaneView.swift \
        Tests/QuikTermTests/URLBarInputTests.swift
git commit -m "$(cat <<'EOF'
feat: the browser pane itself

A WKWebView with a URL bar pinned above it, the way PaneTitleBar pins above
a surface. Deliberately not a PaneContainer: it has no GhosttySurfaceView, so
paneSurface returns nil and the existing pane call sites -- none of which
force-unwrap it -- carry it unchanged.

Two details worth keeping: currentURL and the URL bar both strip a token
rather than trusting the page to have scrubbed it, so a token never appears
on screen even for the frame before replaceState runs; and typed input
resolves loopback and bare-port hosts to http, because QuikTerm's own remote
server binds plain http on 127.0.0.1:7677 and forcing TLS there just fails.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 5: Teach the model and the facade about browser tabs

**Files:**
- Create: `Sources/QuikTermCore/Browser/PaneBrowserAccessor.swift`
- Modify: `Sources/QuikTermControl/ControlProtocol.swift` (`TabInfo`, ~lines 75-92)
- Modify: `Sources/QuikTermCore/Tabs/TabManager.swift` (after `newTab(cwd:)`, ~line 304)
- Modify: `Sources/QuikTermCore/Control/AppControlFacade.swift` (`listTabs`, ~line 84)
- Test: `Tests/QuikTermTests/BrowserTabPayloadTests.swift`

**Interfaces:**
- Consumes: `BrowserPaneView` (Task 4).
- Produces: `NSView.paneBrowser: BrowserPaneView?`; `Tab.isBrowser: Bool`; `TabInfo.kind: String?` with the constant `TabInfo.browserKind = "browser"`; `TabManager.newTab(pane: NSView, cwd: String?) -> Tab`.

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/BrowserTabPayloadTests.swift`:

```swift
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
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter BrowserTabModelTests 2>&1 | tail -20`
Expected: compile failure — no member `paneBrowser`, no member `isBrowser`.

- [ ] **Step 3: Write the accessors**

Create `Sources/QuikTermCore/Browser/PaneBrowserAccessor.swift`, mirroring `PaneSurfaceAccessor`:

```swift
import AppKit

extension NSView {
    /// The browser pane, if this pane is one. The counterpart to
    /// `paneSurface`: a pane has one or the other, never both.
    public var paneBrowser: BrowserPaneView? { self as? BrowserPaneView }
}

extension Tab {
    /// A browser tab is one whose only pane is a browser. Splitting a
    /// browser tab is refused, so "single pane" is an invariant, not a
    /// coincidence -- but it is checked rather than assumed.
    public var isBrowser: Bool {
        panes.count == 1 && panes[0].paneBrowser != nil
    }
}
```

- [ ] **Step 4: Add `kind` to the wire type**

In `Sources/QuikTermControl/ControlProtocol.swift`, add to `TabInfo` — additive and optional, exactly like `color` and `layout`, so older clients and older CLI builds are unaffected:

```swift
    /// `"browser"` for a local browser tab, nil for a terminal tab.
    /// Additive/optional. `RemoteBroker` filters browser tabs out of the
    /// payload entirely, so a remote client never sees this set; it exists
    /// for the local CLI (`quikterm list`) and for that filter to key on.
    public var kind: String?

    public static let browserKind = "browser"
```

Add `kind: String? = nil` as the last parameter of `TabInfo.init`, assigned `self.kind = kind`, so every existing call site keeps compiling.

- [ ] **Step 5: Add the pane-taking `newTab` overload**

In `Sources/QuikTermCore/Tabs/TabManager.swift`, after `newTab(cwd:)`. `TabManager` must not import WebKit — the caller supplies the view:

```swift
    /// Adds a tab around an already-built pane. Used for a browser tab,
    /// whose view `viewFactory` cannot make: keeping the factory
    /// terminal-only is what stops TabManager needing WebKit.
    public func newTab(pane: NSView, cwd: String?) -> Tab {
        let tab = Tab(pane: pane, cwd: cwd)
        tabs.append(tab)
        activeIndex = tabs.count - 1
        onChange?()
        return tab
    }
```

- [ ] **Step 6: Populate `kind` in the facade**

In `Sources/QuikTermCore/Control/AppControlFacade.swift`, inside the `TabInfo(` construction at ~line 84, add as the final argument:

```swift
                kind: tab.isBrowser ? TabInfo.browserKind : nil
```

- [ ] **Step 7: Run tests to verify they pass**

Run: `swift test --filter BrowserTabModelTests 2>&1 | tail -10`
Expected: 4 tests passing.
Then the whole suite: `swift test 2>&1 | tail -8` — expected all passing, since `kind` defaults to nil everywhere else.

- [ ] **Step 8: Commit**

```bash
git add Sources/QuikTermCore/Browser/PaneBrowserAccessor.swift \
        Sources/QuikTermControl/ControlProtocol.swift \
        Sources/QuikTermCore/Tabs/TabManager.swift \
        Sources/QuikTermCore/Control/AppControlFacade.swift \
        Tests/QuikTermTests/BrowserTabPayloadTests.swift
git commit -m "$(cat <<'EOF'
feat: the model and control protocol learn about browser tabs

paneBrowser mirrors paneSurface -- a pane has one or the other, never both --
and Tab.isBrowser is the single question everything else asks. TabInfo gains
an additive optional `kind`, so existing clients and CLI builds are
unaffected and the remote filter has something to key on.

newTab(pane:cwd:) takes an already-built view rather than going through
viewFactory. That is what keeps TabManager free of WebKit: the factory stays
terminal-only and the caller supplies a browser pane.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 6: Browser tabs are invisible to the remote

**Files:**
- Modify: `Sources/QuikTermCore/Remote/RemoteBroker.swift` (`sessionsMessage()`, ~line 89-91)
- Test: `Tests/QuikTermTests/BrowserTabPayloadTests.swift` (append)

**Interfaces:**
- Consumes: `TabInfo.kind`, `TabInfo.browserKind` (Task 5).
- Produces: `RemoteBroker.remoteVisibleTabs(_ tabs: [TabInfo]) -> [TabInfo]` (internal, so it is directly testable without a live socket).

- [ ] **Step 1: Write the failing test**

Append to `Tests/QuikTermTests/BrowserTabPayloadTests.swift`:

```swift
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
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter RemoteVisibilityTests 2>&1 | tail -20`
Expected: compile failure — no member `remoteVisibleTabs`.

- [ ] **Step 3: Write the filter**

In `Sources/QuikTermCore/Remote/RemoteBroker.swift`, replace the body of `sessionsMessage()` and add the helper beside it:

```swift
    fileprivate func sessionsMessage() -> RemoteServerMessage {
        .sessions(Self.remoteVisibleTabs(facade.listTabs()), edge: edge)
    }

    /// Browser tabs are local: there is no pty to stream, and mirroring
    /// whatever page is open onto whatever device happens to be attached is
    /// not something the user asked for. This is the only gate between
    /// `listTabs()` and the wire, and `ControlRouter` does not use it, so
    /// `quikterm list` still shows browser tabs locally.
    ///
    /// Positions are deliberately left as the desktop numbered them. The
    /// client never reads `position` (see `parseSessions` in state.js), so
    /// renumbering would be churn with no observable effect.
    static func remoteVisibleTabs(_ tabs: [TabInfo]) -> [TabInfo] {
        tabs.filter { $0.kind != TabInfo.browserKind }
    }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter RemoteVisibilityTests 2>&1 | tail -10`
Expected: 3 tests passing.
Then `swift test --filter RemoteSessionsPayload 2>&1 | tail -8` — expected still passing, since terminal-only lists are unchanged.

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Remote/RemoteBroker.swift \
        Tests/QuikTermTests/BrowserTabPayloadTests.swift
git commit -m "$(cat <<'EOF'
feat: browser tabs never reach a remote client

sessionsMessage is the one place `sessions` is built, and listTabs has
exactly two consumers -- ControlRouter for the CLI and this -- so the filter
belongs here. `quikterm list` keeps showing browser tabs locally.

No client change is needed, which was checked rather than hoped: parseSessions
copies only id, title, color, layout and panes, so the numbering gaps this
leaves are invisible, and the client's active tab already comes from its own
activeTabId with a `|| tabs[0]` fallback. A test pins the positions as-is so
a future tidy-up has to argue with it.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 7: Browser tabs are unaddressable from the remote

**Files:**
- Modify: `Sources/QuikTermCore/Remote/RemoteBroker.swift` (the `case .closeTab`, `.split`, `.changeDirectory`, `.muxSession` and `palette-run` handlers)
- Modify: `Sources/QuikTermCore/Control/AppControlFacade.swift` (`saveCurrentTab`)
- Test: `Tests/QuikTermTests/BrowserTabPayloadTests.swift` (append)

**Interfaces:**
- Consumes: `Tab.isBrowser` (Task 5), `RemoteBroker.remoteVisibleTabs` (Task 6).
- Produces: `RemoteBroker.isRemotelyAddressable(_ target: String) -> Bool`.

Visibility is not enough on its own: `RemoteBroker` hands a client-supplied `target` to `facade.close(target:)`, and `ControlNameResolver` accepts names and paths, not just ids — so a remote could otherwise name a tab it cannot see.

- [ ] **Step 1: Write the failing test**

Append to `Tests/QuikTermTests/BrowserTabPayloadTests.swift`:

```swift
final class RemoteAddressabilityTests: XCTestCase {
    /// A target that resolves to a browser tab or its pane is refused with
    /// the existing not_found, which is also what a stale palette entry
    /// returns -- so this leaks nothing about what exists.
    func testBrowserTargetsAreNotAddressable() {
        let tabs = [
            TabInfo(id: "@1", position: 1, title: "Terminal", active: true,
                    panes: [PaneInfo(id: "%1", name: nil, pwd: "/tmp", busy: false,
                                     focused: true, width: 80, height: 24)]),
            TabInfo(id: "@2", position: 2, title: "Docs", active: false,
                    panes: [PaneInfo(id: "%2", name: "Docs", pwd: nil, busy: false,
                                     focused: false, width: 80, height: 24)],
                    kind: TabInfo.browserKind),
        ]
        XCTAssertTrue(RemoteBroker.isRemotelyAddressable("@1", tabs: tabs))
        XCTAssertTrue(RemoteBroker.isRemotelyAddressable("%1", tabs: tabs))
        XCTAssertFalse(RemoteBroker.isRemotelyAddressable("@2", tabs: tabs))
        XCTAssertFalse(RemoteBroker.isRemotelyAddressable("%2", tabs: tabs))
        XCTAssertFalse(RemoteBroker.isRemotelyAddressable("Docs", tabs: tabs),
                       "a name must not reach a tab the remote cannot see")
    }

    func testUnknownTargetsStayAddressableSoTheFacadeAnswers() {
        // Not our job to decide an unknown target is invalid -- the facade
        // already answers not_found for those, with its own message.
        XCTAssertTrue(RemoteBroker.isRemotelyAddressable("@99", tabs: []))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter RemoteAddressabilityTests 2>&1 | tail -20`
Expected: compile failure — no member `isRemotelyAddressable`.

- [ ] **Step 3: Write the guard**

In `Sources/QuikTermCore/Remote/RemoteBroker.swift`, beside `remoteVisibleTabs`:

```swift
    /// Whether a client-supplied target may be acted on. Anything that
    /// resolves to a browser tab -- by id, by pane id, or by name -- is
    /// refused; `ControlNameResolver` accepts all three, so filtering the
    /// payload alone would still leave a browser tab nameable.
    ///
    /// An *unknown* target stays addressable on purpose: the facade already
    /// answers not_found for those, with a better message than we could.
    static func isRemotelyAddressable(_ target: String, tabs: [TabInfo]) -> Bool {
        let hidden = tabs.filter { $0.kind == TabInfo.browserKind }
        for tab in hidden {
            if target == tab.id || target == tab.title { return false }
            if tab.panes.contains(where: { $0.id == target || $0.name == target }) {
                return false
            }
        }
        return true
    }

    /// Instance convenience: resolves against the live tab list.
    func isRemotelyAddressable(_ target: String) -> Bool {
        Self.isRemotelyAddressable(target, tabs: facade.listTabs())
    }
```

- [ ] **Step 4: Apply the guard at every target-taking handler**

In the same file, wrap each handler that takes a client-supplied target. `closeTab` becomes:

```swift
            case .closeTab(let target):
                guard broker.isRemotelyAddressable(target) else {
                    send(.error(code: "not_found", message: "no such tab or pane"))
                    return
                }
                if let failure = facade.close(target: target) {
                    send(.error(code: failure.code.rawValue, message: failure.message))
                } else {
                    broker.broadcastSessions()
                }
```

Apply the identical guard, with the same `not_found` reply, to the handlers for `.changeDirectory`, `.muxSession`, the `split` path (which uses `stream.target`), and `runPaletteCommand(pane:)`. Use the exact code string `"not_found"` so it matches what `protocol.js` and the palette already handle.

- [ ] **Step 5: Refuse saving a browser tab**

In `Sources/QuikTermCore/Control/AppControlFacade.swift`, at the top of `saveCurrentTab`:

```swift
        // A saved browser tab would be a tab the remote can neither see nor
        // open, so refuse rather than mint one.
        if tabManager.activeTab?.isBrowser == true {
            return ControlFailure(code: .notFound, message: "cannot save a browser tab")
        }
```

Match the surrounding style for constructing a `ControlFailure`; if the existing code returns a different failure shape, follow that instead of this literal.

- [ ] **Step 6: Run tests to verify they pass**

Run: `swift test --filter RemoteAddressabilityTests 2>&1 | tail -10`
Expected: 2 tests passing.
Then `swift test 2>&1 | tail -8` — the whole suite, serially. Expected all passing.

- [ ] **Step 7: Commit**

```bash
git add Sources/QuikTermCore/Remote/RemoteBroker.swift \
        Sources/QuikTermCore/Control/AppControlFacade.swift \
        Tests/QuikTermTests/BrowserTabPayloadTests.swift
git commit -m "$(cat <<'EOF'
fix: a remote cannot address a browser tab it cannot see

Hiding browser tabs from the sessions payload was not enough on its own.
RemoteBroker hands a client-supplied target straight to facade.close, and
ControlNameResolver accepts ids, pane ids and names -- so a remote could
still have named a tab that was filtered out of its view.

Every handler taking a client target now goes through one guard and answers
the existing not_found, which is what a stale palette entry already returns,
so nothing new leaks and no new error path appears in the client. An unknown
target deliberately stays addressable: the facade answers those better than
we can. saveCurrentTab refuses on a browser tab for the same reason -- the
remote would be minting a saved tab it can neither see nor open.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 8: Browser tabs survive a restart

**Files:**
- Modify: `Sources/QuikTermCore/Session/SessionStore.swift` (`TabSession`, ~lines 135-149)
- Modify: `Sources/QuikTermCore/App/AppDelegate.swift` (persist ~line 332-349, restore ~line 168-179)
- Test: `Tests/QuikTermTests/SessionStoreTests.swift` (append)

**Interfaces:**
- Consumes: `Tab.isBrowser`, `NSView.paneBrowser` (Task 5), `BrowserPaneView.currentURL` (Task 4).
- Produces: `TabSession.browserURL: String?`.

- [ ] **Step 1: Write the failing test**

Append to `Tests/QuikTermTests/SessionStoreTests.swift`:

```swift
    func testBrowserURLRoundTrips() throws {
        let state = SessionState(
            tabs: [TabSession(cwd: NSHomeDirectory(),
                              browserURL: "https://example.com/docs")],
            activeTabIndex: 0)
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(SessionState.self, from: data)
        XCTAssertEqual(decoded.tabs.first?.browserURL, "https://example.com/docs")
    }

    /// Existing session.json files predate this field and must still load.
    func testOldFileWithoutBrowserURLStillDecodes() throws {
        let json = """
        {"tabs":[{"cwd":"/tmp"}],"activeTabIndex":0,
         "horizontalThickness":450,"verticalThickness":650}
        """
        let state = try JSONDecoder().decode(SessionState.self, from: Data(json.utf8))
        XCTAssertEqual(state.tabs.count, 1)
        XCTAssertNil(state.tabs[0].browserURL)
        XCTAssertEqual(state.tabs[0].cwd, "/tmp")
    }
```

Note: if `SessionState`'s memberwise init is not public with those labels, construct it the way the existing tests in this file do.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter SessionStoreTests 2>&1 | tail -20`
Expected: compile failure — no argument `browserURL`.

- [ ] **Step 3: Add the field**

In `Sources/QuikTermCore/Session/SessionStore.swift`, add to `TabSession`:

```swift
    /// Set for a browser tab; its URL, always token-free -- a peer token is
    /// re-fetched from the keychain on load and never written here. Nil for a
    /// terminal tab, and absent in files written before browser tabs, so old
    /// sessions decode unchanged.
    public var browserURL: String?
```

Add `browserURL: String? = nil` to the end of `TabSession.init` and assign it, so existing call sites keep compiling.

- [ ] **Step 4: Persist a browser tab**

In `Sources/QuikTermCore/App/AppDelegate.swift`, in the `state.tabs = tabManager.tabs.map { tab in` closure at ~line 332, return early before the layout snapshot:

```swift
            if let browser = tab.panes.first?.paneBrowser {
                // cwd stays required in the file format, so browser tabs
                // record home and are recognised by browserURL instead.
                return TabSession(
                    cwd: NSHomeDirectory(),
                    color: tab.color?.rawValue,
                    layout: nil,
                    name: tab.customName,
                    browserURL: browser.currentURL?.absoluteString)
            }
```

- [ ] **Step 5: Restore a browser tab**

In the restore loop at ~line 168, make `browserURL` the first branch:

```swift
            for tabSession in session.tabs {
                let tab: Tab
                if let string = tabSession.browserURL, let url = URL(string: string) {
                    tab = newBrowserTab(url: url)
                } else if let layout = tabSession.layout {
                    tab = openTab(from: layout)
                    tab.lastCwd = SessionStore.validatedCwd(tabSession.cwd)
                } else {
                    tab = tabManager.newTab(cwd: SessionStore.validatedCwd(tabSession.cwd))
                }
                tab.color = tabSession.color.flatMap(TabColor.init(rawValue:))
                tab.customName = tabSession.name
            }
```

`newBrowserTab(url:)` is added in Task 9. Until then this will not compile, so **do Steps 4-5 and Task 9 Step 3 together** if you are running tasks strictly in order — or add the one-line helper from Task 9 Step 3 now and commit it here.

- [ ] **Step 6: Run tests to verify they pass**

Run: `swift test --filter SessionStoreTests 2>&1 | tail -10`
Expected: all existing tests plus the 2 new ones passing.

- [ ] **Step 7: Commit**

```bash
git add Sources/QuikTermCore/Session/SessionStore.swift \
        Sources/QuikTermCore/App/AppDelegate.swift \
        Tests/QuikTermTests/SessionStoreTests.swift
git commit -m "$(cat <<'EOF'
feat: browser tabs come back after a restart

TabSession gains an optional browserURL, so a browser tab reopens where it
was the way a terminal tab reopens its cwd. The URL is written token-free and
the peer token is re-fetched from the keychain on load: the secret is never
persisted in two places.

Additive and optional, so existing session.json files decode unchanged --
pinned by a test that decodes a pre-field file. `cwd` stays required and gets
home for a browser tab, which leaves the file format readable by an older
build; that build restores the tab as a home-directory terminal, which is
harmless and documented in the design.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 9: Wire it into the app — creation, chords, palette, help

**Files:**
- Modify: `Sources/QuikTermCore/App/AppDelegate.swift` (key handler ~566-600, status menu ~954-1028, split action)
- Modify: `Sources/QuikTermCore/Commands/CommandPaletteView.swift` (`PaletteEntry`, ~lines 20-48)
- Modify: `Sources/QuikTermCore/App/HelpView.swift` (~line 94 area)

**Interfaces:**
- Consumes: everything above.
- Produces: `AppDelegate.newBrowserTab(url: URL?) -> Tab`; `PaletteEntry.bookmark(Bookmark)`.

Bookmarks are added **only** to `CommandPaletteView.PaletteEntry`, never to the wire `PalettePayload`. See "Deviation from the spec" at the top: this makes the remote guarantee hold by construction rather than by filter.

- [ ] **Step 1: Add the browser-tab factory and stores**

In `AppDelegate`, add stored properties beside the existing stores:

```swift
    let bookmarkStore = BookmarkStore(url: BookmarkStore.defaultURL)
    let peerTokens: PeerTokenStoring = KeychainPeerTokenStore()
```

- [ ] **Step 2: Write the factory**

```swift
    /// Builds a browser tab. The pane is constructed here rather than in
    /// TabManager's viewFactory, which stays terminal-only so TabManager
    /// needs no WebKit.
    @discardableResult
    func newBrowserTab(url: URL?) -> Tab {
        let pane = BrowserPaneView(tokens: peerTokens)
        let tab = tabManager.newTab(pane: pane, cwd: nil)
        tab.title = "Browser"
        pane.onTitleChange = { [weak self, weak tab] title in
            guard let tab else { return }
            tab.title = title?.isEmpty == false ? title! : "Browser"
            self?.refreshTabBar()
        }
        pane.onURLChange = { [weak self] _ in self?.persistSession() }
        pane.onBookmarkRequested = { [weak self] url, suggested in
            self?.presentBookmarkSheet(url: url, suggestedName: suggested)
        }
        pane.onShowBookmarks = { [weak self] in self?.showBookmarksMenu(for: pane) }
        if let url { pane.load(url) }
        refreshTabBar()
        return tab
    }
```

Use the app's existing names for "save the session now" and "refresh the tab bar" — `refreshTabBar()` exists at ~line 529; find the session-persist entry point near the `state.tabs` builder at ~line 332 and call that.

- [ ] **Step 3: Add the chords**

In `handleShortcut`, inside the `if flags == .command` switch, route the browser-tab chords before the terminal defaults:

```swift
            case "l":
                guard let browser = tabManager.activeTab?.panes.first?.paneBrowser
                else { return false }
                browser.focusURLBar()
                return true
            case "r":
                guard let browser = tabManager.activeTab?.panes.first?.paneBrowser
                else { return false }
                browser.reload()
                return true
```

Change the existing `"d"`, `"]"`/`"["` and `"="`/`"-"`/`"0"` cases to check for a browser pane first and fall through to today's behaviour otherwise. For `"d"`:

```swift
            case "d":
                if let browser = tabManager.activeTab?.panes.first?.paneBrowser {
                    guard let url = browser.currentURL else { return true }
                    presentBookmarkSheet(url: url, suggestedName: nil)
                    return true
                }
                splitAndFocus(sideBySide: true)
                return true
```

For `"]"`/`"["`, call `browser.goForward()` / `browser.goBack()` when the active pane is a browser, else the existing `focusPane(...)`. For `"="`/`"-"`/`"0"`, call `browser.zoom(steps: 1 / -1 / 0)` when it is a browser, else the existing `zoomActivePane`.

Add `⌘⇧T` beside the existing `[.command, .shift]` handlers:

```swift
        if flags == [.command, .shift], chars == "t" {
            newBrowserTab(url: nil)
            return true
        }
```

- [ ] **Step 4: Guard splitting**

In `splitAndFocus` (and the `[.command, .shift] "d"` path), return early when the active pane has no surface, so a browser tab is never split:

```swift
        guard tabManager.activeTab?.activePane?.paneSurface != nil else { return }
```

Apply the same guard in `facade.split` if the CLI can reach it — check `AppControlFacade.split` and add an equivalent early `ControlFailure` there so `quikterm split` on a browser tab reports rather than misbehaves.

- [ ] **Step 5: Verify ⌘R does not collide**

The status menu carries `keyEquivalent: "r"` for Reload Config (`AppDelegate` ~line 1012). A status item's menu is not the main menu, and this app is `LSUIElement`, so it should not fire globally — but confirm by hand:

```bash
# with the panel focused on a TERMINAL tab, press cmd+R and confirm the
# config is NOT reloaded (no config-reloaded notification / no status change)
```

If it does fire, move page reload to `⌘⇧R` and update `HelpView` and the design doc's key table to match.

- [ ] **Step 6: Add the palette entry**

In `CommandPaletteView.swift`, add the case and its two switch arms:

```swift
    case bookmark(Bookmark)
```

```swift
        case .bookmark(let mark): return mark.name          // in `name`
```

```swift
        case .bookmark(let mark): return "open bookmark — \(mark.url)"   // in `detail`
```

Populate the list from `bookmarkStore.load()` where the palette's entries are assembled, and on selection: navigate the active browser pane if there is one, else `newBrowserTab(url:)`.

- [ ] **Step 7: Add the bookmark sheet and menu**

```swift
    /// Adding a bookmark: a sheet pre-filled with the page title, and an
    /// explicit line when a peer token was moved to the keychain so the
    /// stripping is never silent.
    func presentBookmarkSheet(url: URL, suggestedName: String?) {
        let (bare, token) = PeerTokenURL.split(url)
        if let token {
            peerTokens.setToken(token, for: PeerTokenURL.origin(of: bare))
        }
        let alert = NSAlert()
        alert.messageText = "Add Bookmark"
        alert.informativeText = token == nil
            ? bare.absoluteString
            : "\(bare.absoluteString)\n\nThis QuikTerm's access token was saved to your keychain and left out of the bookmark."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = suggestedName ?? bare.host ?? bare.absoluteString
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var marks = bookmarkStore.load()
        marks.append(Bookmark(name: field.stringValue, url: bare.absoluteString))
        bookmarkStore.save(marks)
    }

    /// The ▾ button: a plain menu of bookmarks, navigating on click.
    func showBookmarksMenu(for pane: BrowserPaneView) {
        let menu = NSMenu()
        for mark in bookmarkStore.load() {
            let item = NSMenuItem(title: mark.name, action: #selector(openBookmark(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = mark.url
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            menu.addItem(NSMenuItem(title: "No bookmarks yet", action: nil, keyEquivalent: ""))
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc func openBookmark(_ sender: NSMenuItem) {
        guard let string = sender.representedObject as? String,
              let url = URL(string: string) else { return }
        if let browser = tabManager.activeTab?.panes.first?.paneBrowser {
            browser.load(url)
        } else {
            newBrowserTab(url: url)
        }
    }
```

- [ ] **Step 8: Add the menu item and help section**

Add "New Browser Tab" to the status menu near the other actions (~line 954-1028), calling `newBrowserTab(url: nil)`.

In `HelpView.swift`, add a section beside the existing ones — the contextual chords are a trap if undocumented:

```swift
            Section(title: "Browser Tab", items: [
                ("⌘⇧T", "new browser tab"),
                ("⌘L", "focus the URL bar"),
                ("⌘[ / ⌘]", "back / forward"),
                ("⌘R", "reload the page"),
                ("⌘D", "bookmark this page (splits a terminal tab)"),
                ("⌘= / ⌘- / ⌘0", "page zoom"),
                ("⌥⌘I", "web inspector"),
            ]),
```

Match `HelpView`'s actual `Section`/item shape — check line ~94 for the existing tuple or struct form and follow it.

- [ ] **Step 9: Run the full suite**

```bash
swift build 2>&1 | tail -5
swift test 2>&1 | tail -8          # serially — never --parallel
make check-client 2>&1 | grep -E "^ℹ (tests|pass|fail)"
```
Expected: build clean, all Swift tests pass, client still 226 passing.

- [ ] **Step 10: Verify by hand in the running app**

**Ask the user before building and swapping** — this replaces their daily driver and ends the shells in their tabs.

```bash
make app
osascript -e 'tell application "QuikTerm" to quit'
rm -rf /Applications/QuikTerm.app && ditto build/QuikTerm.app /Applications/QuikTerm.app
open -a /Applications/QuikTerm.app
```

Then check:
1. ⌘⇧T opens a browser tab; the tab bar shows it and ⌘1-9 reaches it.
2. Type `example.com` in the URL bar → loads over https.
3. ⌘[ / ⌘] navigate; ⌘R reloads; ⌘=/-/0 zoom the page.
4. ⌥⌘I opens the Web Inspector.
5. ⌘D offers the sheet; the bookmark appears in the ▾ menu and in ⌘⇧P.
6. Paste this Mac's own remote URL with `#<token>` → it loads, **and the URL bar shows no token**. Bookmark it: the sheet says the token went to the keychain. Open the bookmark in a new browser tab → it authenticates with no token visible.
7. `quikterm list` shows the browser tab.
8. Attach a remote client from a phone or another machine: the browser tab is **absent** from its tab strip, and its own active tab is unchanged.
9. Quit and relaunch: the browser tab returns at its URL.
10. ⌘d on a browser tab bookmarks instead of splitting; ⌘d on a terminal tab still splits.

- [ ] **Step 11: Commit**

```bash
git add Sources/QuikTermCore/App/AppDelegate.swift \
        Sources/QuikTermCore/Commands/CommandPaletteView.swift \
        Sources/QuikTermCore/App/HelpView.swift
git commit -m "$(cat <<'EOF'
feat: a browser tab you can actually reach

Wires the pane into the app: cmd+shift+T and a menu item to open one, a
bookmark sheet that says out loud when a peer token was moved to the
keychain, a bookmarks menu on the URL bar, and a bookmarks section in the
command palette.

Several chords are contextual, which the help overlay now documents because
an undocumented contextual chord is a trap. cmd+[ and cmd+] were already
no-ops in a single-pane tab, so back/forward takes nothing away; cmd+D is the
universal bookmark chord and split is refused in a browser tab anyway, so it
means bookmark there and split everywhere else.

Bookmarks are added to the desktop palette's own PaletteEntry enum and never
to the wire PalettePayload, so the rule that a remote cannot see them holds
by construction rather than by a filter someone has to remember. That differs
from the design doc, which assumed one palette type; the doc is amended.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

- [ ] **Step 12: Amend the spec to match the palette decision**

Edit `docs/superpowers/specs/2026-07-30-browser-tab-design.md`, in "Control", replacing the bookmarks-filter bullet with the by-construction wording, then:

```bash
git add docs/superpowers/specs/2026-07-30-browser-tab-design.md
git commit -m "$(cat <<'EOF'
docs: bookmarks stay off the wire by construction, not by filter

The design assumed paletteEntries() would filter bookmarks out of the remote
payload. The desktop palette and the wire payload turned out to be different
types -- CommandPaletteView.PaletteEntry versus PalettePayload -- so
bookmarks are only ever added to the desktop enum and never enter the wire
shape at all. Same guarantee, one fewer thing to remember.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Self-Review

**Spec coverage.** Every section maps to a task: architecture and the browser pane → Tasks 4-5; keyboard and UI surface → Task 9 (with the ⌘R collision as an explicit hand-verification step); remote visibility → Task 6; remote control → Task 7; bookmarks and peer tokens → Tasks 1-3 and Task 9's sheet; persistence → Task 8; error handling → WKWebView's own error page (Task 4) plus the existing `not_found` path (Task 7); testing → the test file in every task. The one spec line not implemented as written is the palette filter, which Task 9 replaces with a stronger by-construction guarantee and Task 9 Step 12 amends in the doc.

**Placeholders.** None. Two steps intentionally say "match the surrounding style" (`ControlFailure` construction in Task 7 Step 5, `HelpView.Section` shape in Task 9 Step 8) because those types were not read line-by-line; both name the file and line to look at. Task 9 Step 5 is a deliberate hand-verification, not an unresolved question.

**Type consistency.** `PeerTokenStoring` is the protocol name in Tasks 3, 4, 5 and 9. `PeerTokenURL.split` returns `(bare:token:)` and is destructured that way in Tasks 4 and 9. `Tab.isBrowser` is used in Tasks 5, 7 and 8; `NSView.paneBrowser` in Tasks 5, 8 and 9. `TabInfo.browserKind` is the constant in Tasks 5, 6 and 7. `BrowserPaneView.currentURL` is defined in Task 4 and consumed in Tasks 8 and 9. `newBrowserTab(url:)` is defined in Task 9 Step 2 and used in Task 8 Step 5 — flagged inline there, since Task 8 will not compile without it.

**Ordering note.** Task 8 Step 5 depends on Task 9 Step 2. Either run 9 before 8, or add the `newBrowserTab` helper during Task 8 as its step says.
