import AppKit
import QuikTermControl
import XCTest

@testable import QuikTermCore

/// The `quikterm browser` verbs: routing against the fake facade, and the
/// real facade's own-remote refusal.
///
/// Local by construction: these are `ControlRouter` commands, which the
/// network never reaches — `RemoteBroker` has an entirely separate message
/// set, so no remote filter exists or is needed here.
final class BrowserCLIRoutingTests: XCTestCase {
    private var facade = FakeFacade()
    private var scheduler = ManualScheduler()
    private lazy var router = ControlRouter(facade: facade, scheduler: scheduler)

    private func response(for line: String) -> ControlResponse {
        var result: ControlResponse?
        router.handle(line: line) { result = $0 }
        return result ?? ControlResponse(ok: false, error: "no completion")
    }

    private func request(_ cmd: String, _ args: ControlArgs? = nil) -> String {
        let data = try! JSONEncoder().encode(ControlRequest(v: 1, cmd: cmd, args: args))
        return String(decoding: data, as: UTF8.self)
    }

    func testBrowserVerbOpensTheURL() {
        let resp = response(for: request("browser", ControlArgs(text: "https://example.com")))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(facade.openedBrowserURLs, ["https://example.com"])
    }

    func testBrowserOpenFailurePropagates() {
        facade.failEverythingWith = ControlFailure(code: .badRequest, message: "own remote")
        let resp = response(for: request("browser", ControlArgs(text: "https://us.example")))
        XCTAssertFalse(resp.ok)
        XCTAssertEqual(resp.code, "bad_request")
        XCTAssertEqual(resp.error, "own remote")
    }

    func testBrowserWithNoURLIsABadRequest() {
        let resp = response(for: request("browser"))
        XCTAssertFalse(resp.ok)
        XCTAssertEqual(resp.code, "bad_request")
        XCTAssertEqual(facade.openedBrowserURLs, [])
    }

    func testBrowserURLReadsTheAddress() {
        facade.browserURLReturn = .success("https://example.com/docs")
        let resp = response(for: request("browser-url"))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.data?.url, "https://example.com/docs")
        XCTAssertEqual(facade.browserURLTargets, [nil])
    }

    /// `browser --url dash` goes through the same name resolution as every
    /// other targeted verb: the facade sees the resolved id, not the name.
    func testBrowserURLResolvesATabName() {
        facade.tabs = [TabInfo(id: "@1", position: 1, title: "dash", active: true, panes: [])]
        facade.browserURLReturn = .success("https://grafana.example")
        XCTAssertTrue(response(for: request("browser-url", ControlArgs(target: "dash"))).ok)
        XCTAssertEqual(facade.browserURLTargets, ["@1"])
    }

    func testBrowserURLFailurePropagates() {
        facade.browserURLReturn = .failure(
            .init(code: .notFound, message: "active tab is not a browser tab"))
        let resp = response(for: request("browser-url"))
        XCTAssertEqual(resp.code, "not_found")
        XCTAssertEqual(resp.error, "active tab is not a browser tab")
    }
}

/// The real `AppControlFacade`, built the way `RemoteSessionsPayloadTests`
/// builds it, with the browser effects injected as closures.
final class BrowserCLIFacadeTests: XCTestCase {
    private var opened: [URL] = []

    private func makeFacade(
        _ tabManager: TabManager,
        isOwnRemote: @escaping (URL) -> Bool = { _ in false }
    ) -> AppControlFacade {
        AppControlFacade(
            tabManager: tabManager, appVersion: "test",
            focusPane: { _ in }, persist: {},
            commandStore: CommandStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/commands.json")),
            savedTabStore: SavedTabStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/saved-tabs.json")),
            openSavedTab: { _ in }, saveActiveTab: { _ in },
            reloadConfig: {}, openExternally: { _ in },
            openBrowser: { [self] in opened.append($0) },
            isOwnRemoteURL: isOwnRemote)
    }

    private func emptyManager() -> TabManager {
        TabManager(viewFactory: { _ in NSView() })
    }

    // MARK: - Opening

    func testOpeningOurOwnRemoteURLIsRefusedAndOpensNothing() {
        let facade = makeFacade(emptyManager(), isOwnRemote: { _ in true })
        let failure = facade.openBrowser(url: "https://mac-studio.tail07292f.ts.net/#token")
        XCTAssertNotNil(failure)
        XCTAssertEqual(failure?.code, .badRequest)
        XCTAssertEqual(opened, [], "a script must be told, not handed a "
                               + "window showing a refusal page")
    }

    func testOpeningAnOrdinaryURLGoesThrough() {
        let facade = makeFacade(emptyManager())
        XCTAssertNil(facade.openBrowser(url: "https://example.com/dash"))
        XCTAssertEqual(opened, [URL(string: "https://example.com/dash")!])
    }

    func testOpeningASchemelessStringIsRefused() {
        let facade = makeFacade(emptyManager())
        let failure = facade.openBrowser(url: "example.com")
        XCTAssertEqual(failure?.code, .badRequest)
        XCTAssertEqual(opened, [])
    }

    /// Only http(s) reaches a browser tab. A `file:` or `javascript:` URL
    /// would render nothing useful, but it would still reach
    /// `BrowserPaneView.load`'s `#token=` handling -- a keychain write for
    /// an arbitrary caller-chosen origin. Refused the same way a malformed
    /// URL is: an error, and nothing opens.
    func testNonHTTPSchemesAreRefused() {
        let facade = makeFacade(emptyManager())
        for string in ["file:///etc/hosts",
                       "javascript:alert(1)",
                       "ftp://example.com/",
                       "data:text/html,hi"] {
            let failure = facade.openBrowser(url: string)
            XCTAssertEqual(failure?.code, .badRequest, string)
        }
        XCTAssertEqual(opened, [], "no tab may open for a refused scheme")
    }

    // MARK: - Reading

    func testBrowserURLWithNoTabsIsNotFound() {
        let facade = makeFacade(emptyManager())
        guard case .failure(let failure) = facade.browserURL(target: nil) else {
            return XCTFail("expected a failure with no tabs at all")
        }
        XCTAssertEqual(failure.code, .notFound)
    }

    func testBrowserURLOfATerminalTabIsNotFound() {
        let manager = emptyManager()
        _ = manager.newTab(cwd: "/tmp")
        let facade = makeFacade(manager)
        // Active tab, tab id, and pane id: all three target forms answer
        // "not a browser", none crash.
        let tab = facade.listTabs()[0]
        for target in [nil, tab.id, tab.panes[0].id] {
            guard case .failure(let failure) = facade.browserURL(target: target) else {
                return XCTFail("expected not_found for \(target ?? "nil")")
            }
            XCTAssertEqual(failure.code, .notFound)
        }
    }

    func testBrowserURLOfANeverNavigatedBrowserTabIsNotFound() {
        let manager = emptyManager()
        _ = manager.newTab(pane: BrowserPaneView(tokens: InMemoryPeerTokenStore()), cwd: nil)
        let facade = makeFacade(manager)
        guard case .failure(let failure) = facade.browserURL(target: nil) else {
            return XCTFail("a fresh browser tab has no address to report")
        }
        XCTAssertEqual(failure.code, .notFound)
    }

    /// End to end against a real (never-connecting) navigation: the pane is
    /// pointed at a reserved port, so `webView.url` reports the address
    /// without the network being touched — same technique as
    /// `BrowserTabWiringTests.navigate`.
    func testBrowserURLReportsTheNavigatedAddressForEveryTargetForm() {
        let manager = emptyManager()
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        _ = manager.newTab(pane: pane, cwd: nil)
        let urlChanged = expectation(description: "webView.url observed")
        urlChanged.assertForOverFulfill = false
        pane.onURLChange = { _ in urlChanged.fulfill() }
        pane.load(URL(string: "http://127.0.0.1:1/dash")!)
        wait(for: [urlChanged], timeout: 5)

        let facade = makeFacade(manager)
        let tab = facade.listTabs()[0]
        for target in [nil, tab.id, tab.panes[0].id] {
            XCTAssertEqual(try? facade.browserURL(target: target).get(),
                           "http://127.0.0.1:1/dash", "target \(target ?? "nil")")
        }
    }
}
