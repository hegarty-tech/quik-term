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
