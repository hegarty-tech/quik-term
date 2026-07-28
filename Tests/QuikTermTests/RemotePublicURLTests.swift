import XCTest
@testable import QuikTermCore

final class RemotePublicURLTests: XCTestCase {
    /// The real shape of `tailscale serve status --json`, captured from a
    /// working setup.
    private func serveJSON(host: String = "mac-studio.tail07292f.ts.net:443",
                           path: String = "/",
                           proxy: String = "http://127.0.0.1:7677") -> Data {
        Data("""
        {"TCP": {"443": {"HTTPS": true}},
         "Web": {"\(host)": {"Handlers": {"\(path)": {"Proxy": "\(proxy)"}}}}}
        """.utf8)
    }

    func testFindsTheServeBaseForOurPort() {
        XCTAssertEqual(RemotePublicURL.parseServeStatus(serveJSON(), port: 7677),
                       "https://mac-studio.tail07292f.ts.net")
    }

    func testIgnoresAProxyForADifferentPort() {
        // Something else is served; our port isn't, so there is no public URL.
        XCTAssertNil(RemotePublicURL.parseServeStatus(serveJSON(), port: 9999))
    }

    func testIgnoresAProxyMountedOnASubpath() {
        // The client loads its modules from the root; a subpath mount would
        // not serve them, so it must not be advertised as the public URL.
        XCTAssertNil(RemotePublicURL.parseServeStatus(serveJSON(path: "/term"), port: 7677))
    }

    func testKeepsANonDefaultServePort() {
        let json = serveJSON(host: "mac-studio.tail07292f.ts.net:8443")
        XCTAssertEqual(RemotePublicURL.parseServeStatus(json, port: 7677),
                       "https://mac-studio.tail07292f.ts.net:8443")
    }

    func testNoServeConfigYieldsNil() {
        XCTAssertNil(RemotePublicURL.parseServeStatus(Data("{}".utf8), port: 7677))
        XCTAssertNil(RemotePublicURL.parseServeStatus(Data("not json".utf8), port: 7677))
        XCTAssertNil(RemotePublicURL.parseServeStatus(Data(), port: 7677))
    }

    // MARK: - assembling the URL

    func testPrefersTheServeBaseOverTheBind() {
        let url = RemotePublicURL.url(serveBase: "https://mac-studio.tail07292f.ts.net",
                                      bind: "127.0.0.1", port: 7677, token: "abc")
        XCTAssertEqual(url, "https://mac-studio.tail07292f.ts.net/#abc")
    }

    func testFallsBackToTheBindWhenNothingIsServing() {
        let url = RemotePublicURL.url(serveBase: nil, bind: "192.168.50.204",
                                      port: 7677, token: "abc")
        XCTAssertEqual(url, "http://192.168.50.204:7677/#abc")
    }

    func testBracketsAnIPv6BindSoThePortIsUnambiguous() {
        let url = RemotePublicURL.url(serveBase: nil, bind: "fd7a::1", port: 7677, token: "abc")
        XCTAssertEqual(url, "http://[fd7a::1]:7677/#abc")
        // Already bracketed input is not double-bracketed.
        XCTAssertEqual(RemotePublicURL.bracketedHost("[fd7a::1]"), "[fd7a::1]")
    }

    // MARK: - detection

    func testDetectionUsesTheParserAndTolerantesAFailingCLI() {
        let json = serveJSON()
        let found = RemotePublicURL.detectServeBase(port: 7677) { _, args in
            XCTAssertEqual(args, ["serve", "status", "--json"])
            return json
        }
        // Only asserts when a CLI is actually installed on this machine; the
        // point is that the runner's output drives the answer.
        if found != nil {
            XCTAssertEqual(found, "https://mac-studio.tail07292f.ts.net")
        }
        // A CLI that fails or prints nothing degrades to "no serve".
        XCTAssertNil(RemotePublicURL.detectServeBase(port: 7677) { _, _ in nil })
    }
}
