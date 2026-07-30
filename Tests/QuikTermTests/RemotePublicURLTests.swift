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

    // MARK: - three-way detection

    /// Fix round 2. `nil` used to mean all of "no CLI", "the CLI failed" and
    /// "the CLI answered, nothing serves us" -- and the caller deleted its
    /// remembered serve base on any of them. A login that beats `tailscaled`
    /// to it therefore wiped the cache, and the *next* launch re-entered the
    /// self-referential loop. Only a fact may retract, so detection has to
    /// distinguish "no" from "I don't know".
    func testAFailedQueryIsUnknownRatherThanNotServed() {
        XCTAssertEqual(RemotePublicURL.detectServe(port: 7677) { _, _ in nil },
                       .unknown)
    }

    func testAnAnswerWithNoMappingForOurPortIsNotServed() {
        // Valid serve status, but it proxies a different port than ours.
        let json = serveJSON(proxy: "http://127.0.0.1:9999")
        let detection = RemotePublicURL.detectServe(port: 7677) { _, _ in json }
        // Only asserts when a CLI is actually installed; without one there is
        // nothing to run and `.unknown` is the right answer.
        if detection != .unknown {
            XCTAssertEqual(detection, .notServed)
        }
    }

    /// Unreadable output is not a fact about serve either -- it is a fact about
    /// our ability to ask, so it must not be allowed to retract anything.
    func testUnreadableOutputIsUnknown() {
        let garbage = Data("not json at all".utf8)
        XCTAssertEqual(RemotePublicURL.detectServe(port: 7677) { _, _ in garbage },
                       .unknown)
    }

    func testAMatchingMappingIsServed() {
        let json = serveJSON()
        let detection = RemotePublicURL.detectServe(port: 7677) { _, _ in json }
        if detection != .unknown {
            XCTAssertEqual(detection,
                           .served("https://mac-studio.tail07292f.ts.net"))
        }
    }
}

/// Recognising *our own* remote address, which a browser tab must refuse to
/// load. Pointing a browser tab at this machine's remote URL made QuikTerm
/// attach to itself, hide its own panel, and hand its pane grid to the
/// "remote" -- on every launch, because the tab was restored.
final class OwnRemoteRecognitionTests: XCTestCase {
    private let serveBase = "https://mac-studio.tail07292f.ts.net:8443"

    private func isOwn(_ string: String, bind: String = "127.0.0.1",
                       port: UInt16 = 7677, serveBase: String? = nil) -> Bool {
        RemotePublicURL.isOwnRemote(URL(string: string)!, bind: bind,
                                    port: port, serveBase: serveBase)
    }

    // MARK: - the address that caused this

    func testTheTailscaleServeURLIsOurs() {
        XCTAssertTrue(isOwn("https://mac-studio.tail07292f.ts.net:8443/",
                            serveBase: serveBase))
    }

    /// The URL as the menu bar hands it over, token fragment and all. The
    /// caller strips the token first, but the fragment must not be what
    /// decides the answer either way.
    func testTheServeURLWithAFragmentIsStillOurs() {
        XCTAssertTrue(isOwn("https://mac-studio.tail07292f.ts.net:8443/#anchor",
                            serveBase: serveBase))
    }

    // MARK: - bind and loopback

    func testTheBindAndPortAreOurs() {
        XCTAssertTrue(isOwn("http://127.0.0.1:7677/"))
        XCTAssertTrue(isOwn("http://192.168.1.5:7677/", bind: "192.168.1.5"))
    }

    /// How the address is actually typed: the bind is loopback by design when
    /// serve fronts us, and there are three spellings of it.
    func testEveryLoopbackSpellingOnOurPortIsOurs() {
        for host in ["127.0.0.1", "localhost", "[::1]", "127.0.0.2",
                     "LOCALHOST", "localhost.", "[0:0:0:0:0:0:0:1]"] {
            XCTAssertTrue(isOwn("http://\(host):7677/"),
                          "\(host):7677 reaches our own server")
        }
    }

    /// Whatever answers on our host and port is us; `https` against a plain
    /// http server is a typo for ourselves, not a different machine.
    func testTheSchemeDoesNotChangeTheAnswer() {
        XCTAssertTrue(isOwn("https://127.0.0.1:7677/"))
        XCTAssertTrue(isOwn("ws://localhost:7677/"))
    }

    // MARK: - the headline use case must keep working

    /// Another machine's QuikTerm is the reason browser tabs exist. Nothing
    /// here may refuse one.
    func testAnotherMachinesQuikTermIsNotOurs() {
        XCTAssertFalse(isOwn("https://laptop.tail07292f.ts.net:8443/",
                             serveBase: serveBase))
        XCTAssertFalse(isOwn("http://192.168.1.9:7677/"))
        XCTAssertFalse(isOwn("https://laptop.tail07292f.ts.net:8443/#" +
                             String(repeating: "a", count: 64),
                             serveBase: serveBase))
    }

    func testAnotherPortOnOurOwnHostIsNotOurs() {
        XCTAssertFalse(isOwn("http://127.0.0.1:3000/"))
        XCTAssertFalse(isOwn("http://localhost:8080/"))
        // Our serve host, but not the port serve answers on.
        XCTAssertFalse(isOwn("https://mac-studio.tail07292f.ts.net/",
                             serveBase: serveBase))
    }

    func testOrdinaryWebsitesAreNotOurs() {
        XCTAssertFalse(isOwn("https://example.com/"))
        XCTAssertFalse(isOwn("https://example.com/127.0.0.1:7677"))
        XCTAssertFalse(isOwn("about:blank"))
        XCTAssertFalse(isOwn("file:///tmp/index.html"))
    }

    /// With no serve base supplied there is nothing to compare a public name
    /// against, and guessing would refuse innocent hosts. So this is the right
    /// answer *for this function* — and precisely why the caller must never be
    /// in this state when it matters.
    ///
    /// The first version of the feature let `AppDelegate.ownRemoteServeBase` be
    /// nil during session restore, which turned this correct-in-isolation
    /// behaviour into "the loop re-runs at every launch". Fixed one layer up,
    /// not here: `seedOwnRemoteServeBase` reads a remembered base before the
    /// restore loop, and `adoptServeBase` sweeps what is already open. See
    /// `OwnRemoteServeBaseSeedTests`.
    func testWithoutAServeBaseOnlyBindAndLoopbackCount() {
        XCTAssertFalse(isOwn("https://mac-studio.tail07292f.ts.net:8443/"))
        XCTAssertFalse(isOwn("https://mac-studio.tail07292f.ts.net:8443/",
                             serveBase: ""))
        XCTAssertTrue(isOwn("http://127.0.0.1:7677/"))
    }

    /// A serve base with the 443 elided, as `parseServeStatus` returns it.
    func testAnElidedServePortStillMatchesTheDefault() {
        let base = "https://mac-studio.tail07292f.ts.net"
        XCTAssertTrue(isOwn("https://mac-studio.tail07292f.ts.net/", serveBase: base))
        XCTAssertTrue(isOwn("https://MAC-STUDIO.tail07292f.ts.net:443/", serveBase: base))
        XCTAssertFalse(isOwn("https://mac-studio.tail07292f.ts.net:8443/", serveBase: base))
    }

    // MARK: - the helpers

    func testHostNormalisation() {
        XCTAssertEqual(RemotePublicURL.normalizedHost("EXAMPLE.com."), "example.com")
        XCTAssertEqual(RemotePublicURL.normalizedHost("[::1]"), "::1")
        XCTAssertEqual(RemotePublicURL.normalizedHost("0:0:0:0:0:0:0:1"), "::1")
        XCTAssertNil(RemotePublicURL.normalizedHost(nil))
        XCTAssertNil(RemotePublicURL.normalizedHost(""))
    }

    func testEffectivePortFillsInTheSchemeDefault() {
        XCTAssertEqual(
            RemotePublicURL.effectivePort(of: URL(string: "http://a/")!), 80)
        XCTAssertEqual(
            RemotePublicURL.effectivePort(of: URL(string: "https://a/")!), 443)
        XCTAssertEqual(
            RemotePublicURL.effectivePort(of: URL(string: "https://a:9/")!), 9)
        XCTAssertNil(
            RemotePublicURL.effectivePort(of: URL(string: "mailto:a@b.c")!))
    }
}
