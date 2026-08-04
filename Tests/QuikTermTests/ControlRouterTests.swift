import QuikTermControl
import XCTest

@testable import QuikTermCore

final class FakeFacade: AppFacade {
    var tabs: [TabInfo] = []
    var busy = false
    var busyError: ControlFailure?
    var busyAnswers: [Bool] = []
    var ranCommands: [(pane: String?, command: String)] = []
    var named: [(pane: String?, name: String)] = []
    var titled: [(tab: String, title: String)] = []
    var focused: [String] = []
    var closed: [String] = []
    var failEverythingWith: ControlFailure?
    var screenText = "screen"

    func appVersion() -> String { "test-1.0" }
    func listTabs() -> [TabInfo] { tabs }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) { ("@9", "%9") }
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        if let f = failEverythingWith { return .failure(f) }
        return .success("%8")
    }
    func setSplitRatio(pane: String, ratio: Double) -> ControlFailure? { failEverythingWith }
    func focus(target: String) -> ControlFailure? {
        focused.append(target); return failEverythingWith
    }
    func close(target: String) -> ControlFailure? {
        closed.append(target); return failEverythingWith
    }
    func namePane(_ pane: String?, name: String) -> ControlFailure? {
        named.append((pane, name)); return failEverythingWith
    }
    func titleTab(_ tab: String, title: String) -> ControlFailure? {
        titled.append((tab, title)); return failEverythingWith
    }
    func colorPane(_ pane: String?, color: String?) -> ControlFailure? { nil }
    func colorTab(_ tab: String, color: String?) -> ControlFailure? { nil }
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> {
        if let e = busyError { return .failure(e) }
        if !busyAnswers.isEmpty { return .success(busyAnswers.removeFirst()) }
        return .success(busy)
    }
    func run(pane: String?, command: String) -> ControlFailure? {
        ranCommands.append((pane, command)); return failEverythingWith
    }
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> {
        if let f = failEverythingWith { return .failure(f) }
        return .success(screenText)
    }
    func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
        .failure(.init(code: .notFound, message: "no mux"))
    }
    func paletteEntries() -> PalettePayload {
        PalettePayload(commands: [], savedTabs: [], actions: [])
    }
    func runPaletteCommand(id: String, pane: String?) -> ControlFailure? { failEverythingWith }
    func openSavedTab(id: String) -> ControlFailure? { failEverythingWith }
    func saveCurrentTab(name: String) -> ControlFailure? { failEverythingWith }
    func runPaletteAction(id: String) -> ControlFailure? { failEverythingWith }
    func listDirectory(path: String?) -> Result<FsListing, ControlFailure> {
        .failure(.init(code: .notFound, message: "no fs"))
    }
    func changeDirectory(pane: String?, path: String) -> ControlFailure? { failEverythingWith }
    func openPath(_ path: String) -> ControlFailure? { failEverythingWith }

    var panelVisibleValue = false
    var panelSets: [Bool] = []
    func panelVisible() -> Bool { panelVisibleValue }
    func setPanelVisible(_ visible: Bool) {
        panelSets.append(visible)
        panelVisibleValue = visible
    }

    var openedBrowserURLs: [String] = []
    var browserURLReturn: Result<String, ControlFailure> =
        .failure(.init(code: .notFound, message: "no browser"))
    var browserURLTargets: [String?] = []
    func openBrowser(url: String) -> ControlFailure? {
        if let f = failEverythingWith { return f }
        openedBrowserURLs.append(url)
        return nil
    }
    func browserURL(target: String?) -> Result<String, ControlFailure> {
        browserURLTargets.append(target)
        return browserURLReturn
    }
}

/// Test scheduler: work runs only when the test calls advance().
final class ManualScheduler: ControlScheduling {
    private var queue: [(Double, () -> Void)] = []
    private(set) var now: Double = 0

    func after(_ seconds: Double, _ work: @escaping () -> Void) {
        queue.append((now + seconds, work))
    }

    func advance(by seconds: Double) {
        let target = now + seconds
        while let i = queue.firstIndex(where: { $0.0 <= target }) {
            let (time, work) = queue.remove(at: i)
            now = time
            work()
        }
        now = target
    }
}

final class ControlRouterTests: XCTestCase {
    private var facade = FakeFacade()
    private var scheduler = ManualScheduler()
    private lazy var router = ControlRouter(facade: facade, scheduler: scheduler)

    private func response(for line: String) -> ControlResponse {
        var result: ControlResponse?
        router.handle(line: line) { result = $0 }
        return result ?? ControlResponse(ok: false, error: "no completion")
    }

    private func request(_ cmd: String, _ args: ControlArgs? = nil, v: Int = 1) -> String {
        let encoder = JSONEncoder()
        let data = try! encoder.encode(ControlRequest(v: v, cmd: cmd, args: args))
        return String(decoding: data, as: UTF8.self)
    }

    func testMalformedLineIsBadRequest() {
        let resp = response(for: "🥕 not json")
        XCTAssertEqual(resp.code, "bad_request")
    }

    func testWrongVersionIsBadRequest() {
        XCTAssertEqual(response(for: request("ping", v: 2)).code, "bad_request")
    }

    func testUnknownCommandIsBadRequest() {
        XCTAssertEqual(response(for: request("teleport")).code, "bad_request")
    }

    func testPing() {
        let resp = response(for: request("ping"))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.data?.version, "test-1.0")
    }

    func testListReturnsFacadeTabs() {
        facade.tabs = [TabInfo(id: "@1", position: 1, title: "t", active: true, panes: [])]
        XCTAssertEqual(response(for: request("list")).data?.tabs, facade.tabs)
    }

    func testNewTabReturnsIDs() {
        let resp = response(for: request("new-tab"))
        XCTAssertEqual(resp.data?.tab, "@9")
        XCTAssertEqual(resp.data?.pane, "%9")
    }

    func testSplitMapsDirection() {
        let resp = response(for: request("split", ControlArgs(direction: "right")))
        XCTAssertEqual(resp.data?.pane, "%8")
        XCTAssertEqual(response(for: request("split", ControlArgs(direction: "diagonal"))).code,
                       "bad_request")
    }

    func testRunRefusesBusyPane() {
        facade.busy = true
        let resp = response(for: request("run", ControlArgs(text: "ls")))
        XCTAssertEqual(resp.code, "pane_busy")
        XCTAssertTrue(facade.ranCommands.isEmpty)
    }

    func testRunTypesIntoIdlePane() {
        let resp = response(for: request("run", ControlArgs(pane: "%2", text: "ls")))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(facade.ranCommands.first?.pane, "%2")
        XCTAssertEqual(facade.ranCommands.first?.command, "ls")
    }

    func testRunRequiresText() {
        XCTAssertEqual(response(for: request("run")).code, "bad_request")
    }

    func testNotFoundPropagates() {
        facade.failEverythingWith = ControlFailure(code: .notFound, message: "no pane %7")
        let resp = response(for: request("focus", ControlArgs(target: "%7")))
        XCTAssertEqual(resp.code, "not_found")
        XCTAssertEqual(resp.error, "no pane %7")
    }

    func testNameTitleFocusCloseReadHappyPaths() {
        XCTAssertTrue(response(for: request("name", ControlArgs(text: "api"))).ok)
        XCTAssertEqual(facade.named.first?.name, "api")
        XCTAssertTrue(response(for: request("title", ControlArgs(tab: "@1", text: "x"))).ok)
        XCTAssertEqual(facade.titled.first?.tab, "@1")
        XCTAssertTrue(response(for: request("focus", ControlArgs(target: "@1"))).ok)
        XCTAssertTrue(response(for: request("close", ControlArgs(target: "%1"))).ok)
        let read = response(for: request("read"))
        XCTAssertEqual(read.data?.text, "screen")
    }

    func testWaitCompletesEvenIfRouterReferenceDropped() {
        var localRouter: ControlRouter? = ControlRouter(facade: facade, scheduler: scheduler)
        var result: ControlResponse?
        localRouter?.handle(line: request("run", ControlArgs(text: "ls", wait: true))) { result = $0 }
        localRouter = nil
        scheduler.advance(by: 0.5)
        XCTAssertNotNil(result, "completion must fire even when the caller drops the router")
    }

    func testWaitReturnsScreenWhenPaneGoesIdle() {
        facade.busyAnswers = [false, true, true, false] // submit, poll, poll, poll
        var result: ControlResponse?
        router.handle(line: request("run", ControlArgs(text: "make", wait: true))) {
            result = $0
        }
        XCTAssertNil(result)
        scheduler.advance(by: 0.5) // poll 1: busy
        scheduler.advance(by: 0.5) // poll 2: busy
        XCTAssertNil(result)
        scheduler.advance(by: 0.5) // poll 3: idle → read screen
        let resp = try! XCTUnwrap(result)
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.data?.text, "screen")
    }

    func testWaitTimesOutWithScreenIncluded() {
        facade.busy = true
        facade.busyAnswers = [false] // idle at submit; busy forever after
        var result: ControlResponse?
        router.handle(line: request("run", ControlArgs(text: "sleep 999", wait: true,
                                                       timeout: 2))) {
            result = $0
        }
        scheduler.advance(by: 2.5)
        let resp = try! XCTUnwrap(result)
        XCTAssertEqual(resp.code, "wait_timeout")
        XCTAssertEqual(resp.data?.text, "screen")
    }

    func testWaitBusyCheckBeforeTypingStillApplies() {
        // busy at request time refuses immediately even with --wait
        facade.busy = true
        facade.busyError = nil
        // note: same as testRunRefusesBusyPane — but --wait must not
        // change the refusal into a wait-for-my-turn.
        let resp = response(for: request("run", ControlArgs(text: "ls", wait: true)))
        XCTAssertEqual(resp.code, "pane_busy")
    }

    /// build: %1 "logs" (focused) • deploy: %2 "logs"
    private func namedWorld() {
        facade.tabs = [
            TabInfo(id: "@1", position: 1, title: "build", active: true, panes: [
                PaneInfo(id: "%1", name: "logs", pwd: nil, busy: false,
                         focused: true, width: 80, height: 24)
            ]),
            TabInfo(id: "@2", position: 2, title: "deploy", active: false, panes: [
                PaneInfo(id: "%2", name: "logs", pwd: nil, busy: false,
                         focused: false, width: 80, height: 24)
            ]),
        ]
    }

    func testRunResolvesPathTargetToPaneID() {
        namedWorld()
        let resp = response(for: request("run", ControlArgs(pane: "deploy/logs", text: "ls")))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(facade.ranCommands.first?.pane, "%2")
    }

    func testAmbiguousNameReturnsStructuredCandidates() {
        namedWorld()
        let resp = response(for: request("read", ControlArgs(pane: "logs")))
        XCTAssertEqual(resp.code, "ambiguous")
        XCTAssertEqual(resp.data?.candidates, [
            CandidateInfo(id: "%1", kind: "pane", tab: "build", name: "logs"),
            CandidateInfo(id: "%2", kind: "pane", tab: "deploy", name: "logs"),
        ])
    }

    func testFocusResolvesUniquePaneNameAndPaneWinsOverTab() {
        facade.tabs = [
            TabInfo(id: "@1", position: 1, title: "logs", active: true, panes: [
                PaneInfo(id: "%1", name: "logs", pwd: nil, busy: false,
                         focused: true, width: 80, height: 24)
            ])
        ]
        XCTAssertTrue(response(for: request("focus", ControlArgs(target: "logs"))).ok)
        XCTAssertEqual(facade.focused, ["%1"])
    }

    func testTitleResolvesTabName() {
        namedWorld()
        XCTAssertTrue(response(for: request("title", ControlArgs(tab: "deploy", text: "x"))).ok)
        XCTAssertEqual(facade.titled.first?.tab, "@2")
    }

    func testUnknownNameIsNotFound() {
        namedWorld()
        XCTAssertEqual(response(for: request("read", ControlArgs(pane: "nope"))).code,
                       "not_found")
    }

    func testWaitRunsAgainstResolvedPane() {
        namedWorld()
        facade.busyAnswers = [false, false] // idle at submit; idle at first poll
        var result: ControlResponse?
        router.handle(line: request("run", ControlArgs(pane: "deploy/logs", text: "ls",
                                                       wait: true))) {
            result = $0
        }
        XCTAssertEqual(facade.ranCommands.first?.pane, "%2")
        scheduler.advance(by: 0.5)
        XCTAssertEqual(try? XCTUnwrap(result).ok, true)
    }

    func testSigilTargetsBypassNameResolution() {
        // No tabs set on the facade: a name would fail, an id must not.
        XCTAssertTrue(response(for: request("run", ControlArgs(pane: "%7", text: "ls"))).ok)
        XCTAssertEqual(facade.ranCommands.first?.pane, "%7")
    }

    func testRunWithTabSigilIsBadRequest() {
        let resp = response(for: request("run", ControlArgs(pane: "@2", text: "ls")))
        XCTAssertEqual(resp.code, "bad_request")
        XCTAssertEqual(resp.error, "@2 is a tab id, but this command targets a pane")
        XCTAssertTrue(facade.ranCommands.isEmpty)
    }

    func testTitleWithPaneSigilIsBadRequest() {
        let resp = response(for: request("title", ControlArgs(tab: "%3", text: "x")))
        XCTAssertEqual(resp.code, "bad_request")
        XCTAssertEqual(resp.error, "%3 is a pane id, but this command targets a tab")
        XCTAssertTrue(facade.titled.isEmpty)
    }

    // MARK: - panel
    //
    // The lever `resize_policy` hangs off: with `hidden_only`, showing the
    // panel must make the desk's local grid win again. Without a scriptable
    // way to move the panel, the AppDelegate wiring
    // (onVisibilityChanged -> applyRemoteResizePolicy -> broker) can only be
    // exercised by a human with a hotkey, which is why it had no end-to-end
    // coverage at all.

    func testPanelStatusReportsVisibilityWithoutChangingIt() {
        facade.panelVisibleValue = true
        let resp = response(for: request("panel", ControlArgs(text: "status")))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.data?.visible, true)
        XCTAssertTrue(facade.panelSets.isEmpty, "status must not move the panel")
    }

    func testPanelShowAndHideSetVisibilityAndReportTheResult() {
        facade.panelVisibleValue = false
        let shown = response(for: request("panel", ControlArgs(text: "show")))
        XCTAssertEqual(shown.data?.visible, true)
        let hidden = response(for: request("panel", ControlArgs(text: "hide")))
        XCTAssertEqual(hidden.data?.visible, false)
        XCTAssertEqual(facade.panelSets, [true, false])
    }

    /// Show on an already-shown panel still calls through rather than
    /// short-circuiting: `setRemoteGridSuppressed` is deliberately
    /// idempotent-but-reapplying, and a router-level early-out would hide
    /// that from anyone trying to force the grid back.
    func testPanelShowIsIdempotentButStillCallsThrough() {
        facade.panelVisibleValue = true
        XCTAssertEqual(response(for: request("panel", ControlArgs(text: "show"))).data?.visible, true)
        XCTAssertEqual(facade.panelSets, [true])
    }

    func testPanelToggleFlipsFromWhereverItIs() {
        facade.panelVisibleValue = false
        XCTAssertEqual(response(for: request("panel", ControlArgs(text: "toggle"))).data?.visible, true)
        XCTAssertEqual(response(for: request("panel", ControlArgs(text: "toggle"))).data?.visible, false)
        XCTAssertEqual(facade.panelSets, [true, false])
    }

    func testPanelWithNoActionIsBadRequest() {
        let resp = response(for: request("panel"))
        XCTAssertEqual(resp.code, "bad_request")
        XCTAssertTrue(facade.panelSets.isEmpty)
    }

    func testPanelWithAnUnknownActionIsBadRequest() {
        let resp = response(for: request("panel", ControlArgs(text: "wobble")))
        XCTAssertEqual(resp.code, "bad_request")
        XCTAssertTrue(facade.panelSets.isEmpty)
    }

    /// `text` rather than `target` on purpose: `target` goes through
    /// `resolveNames`, which would try to look up a pane or tab called
    /// "show" and fail with not_found before the command ever ran.
    func testPanelActionIsNotNameResolved() {
        facade.tabs = []
        XCTAssertTrue(response(for: request("panel", ControlArgs(text: "show"))).ok)
    }
}
