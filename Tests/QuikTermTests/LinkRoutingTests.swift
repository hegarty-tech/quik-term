import XCTest
@testable import QuikTermCore

final class LinkRoutingTests: XCTestCase {
    private func route(_ string: String, setting: Bool,
                       openWith: [String: String] = [:],
                       ownRemote: Bool = false) -> LinkDestination {
        LinkRouting.destination(
            for: URL(string: string)!, openInBrowserTab: setting,
            openWith: openWith, isOwnRemote: { _ in ownRemote })
    }

    func testTheSettingOffKeepsTodaysBehaviour() {
        XCTAssertEqual(route("https://example.com", setting: false), .external)
    }

    func testTheSettingOnSendsHTTPAndHTTPSToABrowserTab() {
        XCTAssertEqual(route("https://example.com", setting: true), .browserTab)
        XCTAssertEqual(route("http://example.com", setting: true), .browserTab)
    }

    /// An explicit per-scheme mapping is a deliberate instruction and
    /// outranks a general setting.
    func testAnExplicitOpenWithEntryWins() {
        XCTAssertEqual(
            route("https://example.com", setting: true,
                  openWith: ["https": "Firefox"]),
            .external)
    }

    /// An open_with entry for a different scheme must not interfere.
    func testAnUnrelatedOpenWithEntryDoesNotInterfere() {
        XCTAssertEqual(
            route("https://example.com", setting: true,
                  openWith: ["pdf": "Preview"]),
            .browserTab)
    }

    /// A browser tab would only show the refusal page; the default browser
    /// is where opening your own remote client actually works.
    func testOurOwnRemoteURLGoesToTheDefaultBrowser() {
        XCTAssertEqual(
            route("https://mac-studio.example.ts.net:8443/",
                  setting: true, ownRemote: true),
            .external)
    }

    func testNonHTTPSchemesAreUntouched() {
        XCTAssertEqual(route("mailto:a@b.c", setting: true), .external)
        XCTAssertEqual(route("ssh://host", setting: true), .external)
        XCTAssertEqual(route("file:///tmp/x", setting: true), .external)
    }

    /// open_with keys are lowercased on parse; a scheme must match anyway.
    func testSchemeMatchingIsCaseInsensitive() {
        XCTAssertEqual(
            route("HTTPS://example.com", setting: true,
                  openWith: ["https": "Firefox"]),
            .external)
    }
}
