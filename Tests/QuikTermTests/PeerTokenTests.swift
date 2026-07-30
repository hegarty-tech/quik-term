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
