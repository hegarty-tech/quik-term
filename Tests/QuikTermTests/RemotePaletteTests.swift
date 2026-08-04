import XCTest
import AppKit
import QuikTermControl
@testable import QuikTermCore

/// AppFacade stub for the broker-dispatch half of these tests: records
/// every palette call it receives and lets the test script its return
/// value, so assertions can check both "did the right facade method run"
/// and "with the right arguments" without a real TabManager/CommandStore.
private final class PaletteFakeFacade: AppFacade {
    let session: PtySession
    init(session: PtySession) { self.session = session }

    func appVersion() -> String { "test" }
    func listTabs() -> [TabInfo] { [] }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) { ("@1", "%1") }
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .badRequest, message: "unused"))
    }
    func setSplitRatio(pane: String, ratio: Double) -> ControlFailure? { nil }
    func focus(target: String) -> ControlFailure? { nil }
    func close(target: String) -> ControlFailure? { nil }
    func namePane(_ pane: String?, name: String) -> ControlFailure? { nil }
    func titleTab(_ tab: String, title: String) -> ControlFailure? { nil }
    func colorPane(_ pane: String?, color: String?) -> ControlFailure? { nil }
    func colorTab(_ tab: String, color: String?) -> ControlFailure? { nil }
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> { .success(false) }
    func run(pane: String?, command: String) -> ControlFailure? { nil }
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> { .success("") }
    func muxSession(target: String?) -> Result<PtySession, ControlFailure> { .success(session) }

    var paletteEntriesReturn = PalettePayload(commands: [], savedTabs: [], actions: [])
    func paletteEntries() -> PalettePayload { paletteEntriesReturn }

    var runPaletteCommandCalls: [(id: String, pane: String?)] = []
    var runPaletteCommandReturn: ControlFailure?
    func runPaletteCommand(id: String, pane: String?) -> ControlFailure? {
        runPaletteCommandCalls.append((id, pane))
        return runPaletteCommandReturn
    }

    var openSavedTabCalls: [String] = []
    var openSavedTabReturn: ControlFailure?
    func openSavedTab(id: String) -> ControlFailure? {
        openSavedTabCalls.append(id)
        return openSavedTabReturn
    }

    var saveCurrentTabCalls: [String] = []
    var saveCurrentTabReturn: ControlFailure?
    func saveCurrentTab(name: String) -> ControlFailure? {
        saveCurrentTabCalls.append(name)
        return saveCurrentTabReturn
    }

    var runPaletteActionCalls: [String] = []
    var runPaletteActionReturn: ControlFailure?
    func runPaletteAction(id: String) -> ControlFailure? {
        runPaletteActionCalls.append(id)
        return runPaletteActionReturn
    }

    func listDirectory(path: String?) -> Result<FsListing, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }
    func changeDirectory(pane: String?, path: String) -> ControlFailure? { nil }
    func openPath(_ path: String) -> ControlFailure? { nil }
    // Browser verbs are the local CLI's concern; the router's own tests
    // cover them.
    func openBrowser(url: String) -> ControlFailure? {
        .init(code: .badRequest, message: "unused")
    }
    func browserURL(target: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }
    // Panel visibility is not this suite's concern; the router's own
    // tests cover the `panel` command.
    var panelVisibleValue = false
    func panelVisible() -> Bool { panelVisibleValue }
    func setPanelVisible(_ visible: Bool) { panelVisibleValue = visible }

}

final class RemotePaletteTests: XCTestCase {
    private var tokenURL: URL!
    private var auth: RemoteAuth!
    private var session: PtySession!
    private var broker: RemoteBroker!
    private var facade: PaletteFakeFacade!
    private var conn: RemoteBroker.Connection!
    private var closeRequests = 0

    private let logLock = NSLock()
    private var textLog: [String] = []

    private var texts: [String] {
        logLock.lock()
        defer { logLock.unlock() }
        return textLog
    }

    override func setUpWithError() throws {
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)
        session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        facade = PaletteFakeFacade(session: session)
        broker = RemoteBroker(facade: facade, auth: auth, main: { $0() })
        textLog = []; closeRequests = 0
        conn = broker.open(
            host: "test",
            sendText: { [logLock] text in
                logLock.lock(); self.textLog.append(text); logLock.unlock()
            },
            sendBinary: { _, _ in },
            close: { self.closeRequests += 1 })
        try authGood()
    }

    override func tearDown() {
        session.terminate()
        try? FileManager.default.removeItem(at: tokenURL)
    }

    private func authGood() throws {
        conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
    }

    // MARK: - palette-list

    func testPaletteListReturnsAllThreeGroups() {
        let payload = PalettePayload(
            commands: [PaletteEntryInfo(id: "c1", name: "Status", detail: "git status", color: nil)],
            savedTabs: [PaletteEntryInfo(id: "t1", name: "work", detail: "open saved tab — src", color: "red")],
            actions: [PaletteEntryInfo(id: "reload-config", name: "Reload Config",
                                       detail: "re-read config.toml and apply it", color: nil)])
        facade.paletteEntriesReturn = payload

        conn.handleText(#"{"type":"palette-list"}"#)

        XCTAssertEqual(texts.last, RemoteServerMessage.palette(payload).encoded())
    }

    /// The boundary consequence of owner decision 2: saved browser tabs exist
    /// now, and a saved one carries a user-chosen name and a URL that is local
    /// browsing history. Neither may reach a remote.
    func testPaletteListDropsSavedBrowserTabs() {
        facade.paletteEntriesReturn = PalettePayload(
            commands: [PaletteEntryInfo(id: "c1", name: "Status",
                                        detail: "git status", color: nil)],
            savedTabs: [
                PaletteEntryInfo(id: "t1", name: "work",
                                 detail: "open saved tab — src", color: "red"),
                PaletteEntryInfo(id: "t2", name: "private reading",
                                 detail: "open saved tab — home",
                                 color: nil, browser: true),
            ],
            actions: [])

        conn.handleText(#"{"type":"palette-list"}"#)

        let sent = texts.last!
        XCTAssertTrue(sent.contains(#""work""#), "terminal saved tabs are unaffected")
        XCTAssertFalse(sent.contains("private reading"),
                       "a saved browser tab's name must not reach the wire")
        XCTAssertFalse(sent.contains("t2"))
    }

    // MARK: - palette-run dispatch

    func testPaletteRunCommandReachesFacadeWithNoPaneWhenNoStream() {
        conn.handleText(#"{"type":"palette-run","kind":"command","id":"abc"}"#)

        XCTAssertEqual(facade.runPaletteCommandCalls.count, 1)
        XCTAssertEqual(facade.runPaletteCommandCalls.first?.id, "abc")
        XCTAssertNil(facade.runPaletteCommandCalls.first?.pane)
    }

    /// The stream's pane, not the app's locally-focused pane, is what a
    /// `kind:"command"` targets — attach stream 0 to "%7" and confirm the
    /// facade call carries that target through.
    func testPaletteRunCommandWithStreamIdTargetsThatStreamsPane() {
        conn.handleText(#"{"type":"attach","target":"%7","streamId":0,"cols":80,"rows":24}"#)

        conn.handleText(#"{"type":"palette-run","kind":"command","id":"abc","streamId":0}"#)

        XCTAssertEqual(facade.runPaletteCommandCalls.count, 1)
        XCTAssertEqual(facade.runPaletteCommandCalls.first?.pane, "%7")
    }

    func testPaletteRunSavedTabReachesFacade() {
        facade.paletteEntriesReturn = PalettePayload(
            commands: [],
            savedTabs: [PaletteEntryInfo(id: "tab-1", name: "work",
                                         detail: "open saved tab — src", color: nil)],
            actions: [])

        conn.handleText(#"{"type":"palette-run","kind":"saved-tab","id":"tab-1"}"#)

        XCTAssertEqual(facade.openSavedTabCalls, ["tab-1"])
    }

    /// Filtering the payload is not enough on its own -- the same lesson
    /// `isRemotelyAddressable` records for `sessions`. The id arrives as a raw
    /// string, so a client holding a stale or guessed uuid must not be able to
    /// open a saved browser tab it was never shown.
    func testPaletteRunSavedTabRefusesASavedBrowserTab() {
        facade.paletteEntriesReturn = PalettePayload(
            commands: [],
            savedTabs: [PaletteEntryInfo(id: "tab-1", name: "private reading",
                                         detail: "open saved tab — home",
                                         color: nil, browser: true)],
            actions: [])

        conn.handleText(#"{"type":"palette-run","kind":"saved-tab","id":"tab-1"}"#)

        XCTAssertEqual(facade.openSavedTabCalls, [],
                       "the facade must not be reached at all")
        XCTAssertTrue(texts.last!.contains(#""code":"not_found""#))
        XCTAssertEqual(closeRequests, 0)
    }

    func testPaletteRunSaveTabReachesFacadeWithName() {
        conn.handleText(#"{"type":"palette-run","kind":"save-tab","name":"my new tab"}"#)

        XCTAssertEqual(facade.saveCurrentTabCalls, ["my new tab"])
    }

    func testPaletteRunActionReachesFacade() {
        conn.handleText(#"{"type":"palette-run","kind":"action","id":"reload-config"}"#)

        XCTAssertEqual(facade.runPaletteActionCalls, ["reload-config"])
    }

    // MARK: - Errors

    func testPaletteRunUnknownIdIsNotFoundAndDoesNotClose() {
        facade.runPaletteCommandReturn = ControlFailure(code: .notFound, message: "no command xyz")

        conn.handleText(#"{"type":"palette-run","kind":"command","id":"xyz"}"#)

        XCTAssertTrue(texts.last!.contains(#""code":"not_found""#))
        XCTAssertEqual(closeRequests, 0)
    }

    func testPaletteRunUnknownKindIsNotFoundAndDoesNotClose() {
        conn.handleText(#"{"type":"palette-run","kind":"bogus","id":"xyz"}"#)

        XCTAssertTrue(texts.last!.contains(#""code":"not_found""#))
        XCTAssertEqual(closeRequests, 0)
        // The connection is still usable afterward.
        conn.handleText(#"{"type":"list"}"#)
        XCTAssertTrue(texts.last!.contains(#""type":"sessions""#))
    }
}

// MARK: - Destructive actions are excluded (real AppControlFacade)

final class RemotePaletteEntriesDestructiveActionsTests: XCTestCase {
    private func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
            .appendingPathComponent(name)
    }

    /// `paletteEntries()` must expose only Reload Config among actions —
    /// no Quit, no Hide Panel, no Edit Config. A browser client that can
    /// reach those would be able to kill the desktop app or edit files it
    /// has no business touching.
    func testDestructiveAndDesktopOnlyActionsAreAbsent() {
        let commandsURL = temporaryURL("commands.json")
        let savedTabsURL = temporaryURL("saved-tabs.json")
        defer {
            try? FileManager.default.removeItem(at: commandsURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: savedTabsURL.deletingLastPathComponent())
        }
        let facade = AppControlFacade(
            tabManager: TabManager(viewFactory: { _ in NSView() }),
            appVersion: "test",
            focusPane: { _ in }, persist: {},
            commandStore: CommandStore(url: commandsURL),
            savedTabStore: SavedTabStore(url: savedTabsURL),
            openSavedTab: { _ in }, saveActiveTab: { _ in },
            reloadConfig: {}, openExternally: { _ in },
            isOwnRemoteURL: { _ in false })

        let actions = facade.paletteEntries().actions

        XCTAssertEqual(actions.map(\.id), ["reload-config"])
        XCTAssertEqual(actions.map(\.name), ["Reload Config"])
        for forbidden in ["quit", "hide", "edit-config", "edit config", "edit ghostty config"] {
            XCTAssertFalse(
                actions.contains { $0.id.lowercased().contains(forbidden)
                    || $0.name.lowercased().contains(forbidden) },
                "found forbidden action for '\(forbidden)': \(actions)")
        }
    }
}
