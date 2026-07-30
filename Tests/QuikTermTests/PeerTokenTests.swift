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

    func testRejectsUnicodeDigits() {
        // Unicode digits must not match. Regression test for isToken using
        // Character.isNumber instead of ASCII-only checks.
        let arabicThree = String(repeating: "\u{0663}", count: 64)
        let fullwidthZero = String(repeating: "\u{FF10}", count: 64)
        let superscriptTwo = String(repeating: "\u{00B2}", count: 64)

        for fragment in [arabicThree, fullwidthZero, superscriptTwo] {
            let url = URL(string: "https://host/#\(fragment)")!
            let (bare, found) = PeerTokenURL.split(url)
            XCTAssertNil(found, "Unicode digits must not be accepted as tokens")
            XCTAssertEqual(bare, url, "URL with Unicode digit fragment must survive untouched")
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

    /// Pins the upsert contract: setting a token twice for the same origin
    /// leaves the second value in place (this is what makes the Keychain
    /// store's add-then-fall-back-to-update path safe), and does not
    /// disturb a different origin's token.
    func testSetOverwrites() {
        let store = InMemoryPeerTokenStore()
        store.setToken("old", for: "https://one:8443")
        store.setToken("untouched", for: "https://two:8443")
        store.setToken("new", for: "https://one:8443")
        XCTAssertEqual(store.token(for: "https://one:8443"), "new")
        XCTAssertEqual(store.token(for: "https://two:8443"), "untouched")
    }

    func testRemove() {
        let store = InMemoryPeerTokenStore()
        store.setToken("aaa", for: "https://one:8443")
        store.removeToken(for: "https://one:8443")
        XCTAssertNil(store.token(for: "https://one:8443"))
    }
}
