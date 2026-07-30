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

    /// An IPv6 literal is bracketed in a URL. Splitting the bracketed form on
    /// ":" cannot find the host -- `"::1".split(separator: ":")` drops the
    /// empty subsequences and yields `["1"]` -- which is why the loopback
    /// check needs the bracket case rather than a bare `== "::1"`.
    func testBracketedIPv6LoopbackGetsHTTP() {
        XCTAssertEqual(URLBarInput.url(from: "[::1]:8443")?.absoluteString,
                       "http://[::1]:8443")
        XCTAssertEqual(URLBarInput.url(from: "[::1]:8443/status")?.absoluteString,
                       "http://[::1]:8443/status")
    }

    /// A non-loopback IPv6 literal keeps https, and stays bracketed.
    func testBracketedIPv6NonLoopbackGetsHTTPS() {
        XCTAssertEqual(URLBarInput.url(from: "[fd7a::1]:8443")?.absoluteString,
                       "https://[fd7a::1]:8443")
    }

    func testRejectsEmptyAndWhitespace() {
        XCTAssertNil(URLBarInput.url(from: ""))
        XCTAssertNil(URLBarInput.url(from: "   "))
    }
}
