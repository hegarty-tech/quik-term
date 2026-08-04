import XCTest
import QuikTermControl
@testable import QuikTermCore

/// AppFacade stub used only to observe `rename`'s dispatch to
/// `namePane`/`titleTab`. Mirrors `RemoteBrokerTests`' `RemoteFakeFacade`
/// shape (same method set, recording calls instead of acting) rather than
/// reusing it directly, since that fixture is private to its own file.
private final class RenameFakeFacade: AppFacade {
    var namedPanes: [(pane: String?, name: String)] = []
    var titledTabs: [(tab: String, title: String)] = []
    var coloredPanes: [(pane: String?, color: String?)] = []
    var coloredTabs: [(tab: String, color: String?)] = []
    var ratioCalls: [(pane: String, ratio: Double)] = []
    /// Extra tabs a test can seed on top of the fixed two below -- used to
    /// put a real mirrored-kind `TabInfo` in front of `isRemotelyAddressable`
    /// without disturbing every other test in this file that relies on the
    /// fixed shape.
    var extraTabs: [TabInfo] = []

    func appVersion() -> String { "test" }
    func listTabs() -> [TabInfo] {
        [TabInfo(id: "@1", position: 1, title: "t", active: true,
                 panes: [PaneInfo(id: "%1", name: nil, pwd: nil, busy: false,
                                  focused: true, width: 80, height: 24)]),
         // A browser tab, so `isRemotelyAddressable` has something real to
         // refuse — an id that simply doesn't exist stays addressable by
         // design (the facade already answers not_found for those). It also
         // carries a real pane ("%browser"): set-ratio's tab-target refusal
         // test below never reaches `isRemotelyAddressable` at all (an `@`
         // target is refused earlier, before addressability matters), so a
         // hidden *pane* is what exercises that guard genuinely for it.
         TabInfo(id: "@browser", position: 2, title: "b", active: false,
                 panes: [PaneInfo(id: "%browser", name: nil, pwd: nil, busy: false,
                                  focused: false, width: 80, height: 24)],
                 kind: TabInfo.browserKind)] + extraTabs
    }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) { ("@2", "%2") }
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        .success("%9")
    }
    func setSplitRatio(pane: String, ratio: Double) -> ControlFailure? {
        ratioCalls.append((pane: pane, ratio: ratio))
        return nil
    }
    func focus(target: String) -> ControlFailure? { nil }
    func close(target: String) -> ControlFailure? { nil }
    func namePane(_ pane: String?, name: String) -> ControlFailure? {
        namedPanes.append((pane: pane, name: name))
        return nil
    }
    func titleTab(_ tab: String, title: String) -> ControlFailure? {
        titledTabs.append((tab: tab, title: title))
        return nil
    }
    /// Mirrors `AppControlFacade.colorPane`'s validation (an unrecognised
    /// name is `notFound`), so `testUnknownColorIsRefused` exercises real
    /// rejection instead of trivially passing because this fake records
    /// everything unconditionally.
    func colorPane(_ pane: String?, color: String?) -> ControlFailure? {
        if let color, TabColor(rawValue: color) == nil {
            return ControlFailure(code: .notFound, message: "no colour \(color)")
        }
        coloredPanes.append((pane: pane, color: color))
        return nil
    }
    func colorTab(_ tab: String, color: String?) -> ControlFailure? {
        if let color, TabColor(rawValue: color) == nil {
            return ControlFailure(code: .notFound, message: "no colour \(color)")
        }
        coloredTabs.append((tab: tab, color: color))
        return nil
    }
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> { .success(false) }
    func run(pane: String?, command: String) -> ControlFailure? { nil }
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> { .success("") }
    func after(_ seconds: Double, _ work: @escaping () -> Void) { work() }
    func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }
    func paletteEntries() -> PalettePayload {
        PalettePayload(commands: [], savedTabs: [], actions: [])
    }
    func runPaletteCommand(id: String, pane: String?) -> ControlFailure? {
        .init(code: .notFound, message: "unused")
    }
    func openSavedTab(id: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
    func saveCurrentTab(name: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
    func runPaletteAction(id: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
    func listDirectory(path: String?) -> Result<FsListing, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }
    func changeDirectory(pane: String?, path: String) -> ControlFailure? {
        .init(code: .notFound, message: "unused")
    }
    func openPath(_ path: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
    func openBrowser(url: String) -> ControlFailure? { .init(code: .badRequest, message: "unused") }
    func browserURL(target: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }
    func panelVisible() -> Bool { false }
    func setPanelVisible(_ visible: Bool) {}
}

final class RemoteMutationTests: XCTestCase {
    func testRenameDecodes() {
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"name":"build","target":"%1","type":"rename"}"#),
            .rename(target: "%1", name: "build"))
    }

    func testRenameRoundTrips() {
        let message = RemoteClientMessage.rename(target: "@1", name: "work")
        XCTAssertEqual(RemoteClientMessage.decode(message.encoded()), message)
    }

    /// A missing required field is nil, which the connection turns into a
    /// protocol error — same as every other message.
    func testRenameWithoutNameIsNil() {
        XCTAssertNil(RemoteClientMessage.decode(#"{"target":"%1","type":"rename"}"#))
    }

    // MARK: - Broker dispatch

    private var tokenURL: URL!
    private var auth: RemoteAuth!

    override func setUpWithError() throws {
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tokenURL)
    }

    /// A broker and an already-authed connection over a fresh
    /// `RenameFakeFacade`, following `RemoteBrokerTests`' `authGood()` shape.
    private func authedBrokerAndClient() throws
        -> (broker: RemoteBroker, facade: RenameFakeFacade, client: FakeRenameClient) {
        let facade = RenameFakeFacade()
        let broker = RemoteBroker(facade: facade, auth: auth, main: { $0() })
        let client = FakeRenameClient()
        client.conn = broker.open(
            host: "test",
            sendText: { [weak client] text in client?.textLog.append(text) },
            sendBinary: { _, _ in },
            close: { [weak client] in client?.isOpen = false })
        client.conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        return (broker, facade, client)
    }

    func testRenamePaneReachesTheFacade() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.rename(target: "%1", name: "build").encoded())
        XCTAssertEqual(facade.namedPanes.last?.pane, "%1")
        XCTAssertEqual(facade.namedPanes.last?.name, "build")
        _ = broker
    }

    func testRenameTabReachesTitleTab() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.rename(target: "@1", name: "work").encoded())
        XCTAssertEqual(facade.titledTabs.last?.tab, "@1")
        XCTAssertEqual(facade.titledTabs.last?.title, "work")
        _ = broker
    }

    /// An unaddressable target must be refused without reaching the facade,
    /// and must NOT close the connection.
    func testRenameOfAnUnaddressableTargetIsRefused() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.rename(target: "@browser", name: "x").encoded())
        XCTAssertTrue(facade.namedPanes.isEmpty)
        XCTAssertTrue(facade.titledTabs.isEmpty)
        XCTAssertTrue(client.isOpen, "a bad target is recoverable, not a close")
        _ = broker
    }

    // MARK: - set-color

    func testSetColorRoundTrips() {
        let message = RemoteClientMessage.setColor(target: "%1", color: "teal")
        XCTAssertEqual(RemoteClientMessage.decode(message.encoded()), message)
    }

    /// A null colour clears it — that is how the desktop's colour menu
    /// offers "none", so the wire must be able to say it.
    func testSetColorAcceptsNull() {
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"target":"%1","type":"set-color"}"#),
            .setColor(target: "%1", color: nil))
    }

    func testSetColorReachesTheFacade() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.setColor(target: "%1", color: "teal").encoded())
        XCTAssertEqual(facade.coloredPanes.last?.color, "teal")
        _ = broker
    }

    /// A null colour reaching the facade for a tab exercises `colorTab`,
    /// not just `colorPane` — the two dispatch on `target`'s prefix and a
    /// test that only ever sends a `%`-target would leave `colorTab` dead
    /// code as far as this suite can tell.
    func testSetColorOnATabReachesColorTab() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.setColor(target: "@1", color: nil).encoded())
        XCTAssertEqual(facade.coloredTabs.last?.tab, "@1")
        XCTAssertNil(facade.coloredTabs.last?.color)
        _ = broker
    }

    /// An unknown colour name is a stale/bogus value, not a wire violation:
    /// not_found, connection stays open, facade untouched.
    func testUnknownColorIsRefused() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.setColor(target: "%1", color: "octarine").encoded())
        XCTAssertTrue(facade.coloredPanes.isEmpty)
        XCTAssertTrue(client.isOpen)
        _ = broker
    }

    /// Same trap as rename's refusal test: `isRemotelyAddressable` treats a
    /// merely-nonexistent target as addressable by design, so this must hit
    /// the real browser-kind `TabInfo` `listTabs()` seeds — a target that
    /// simply doesn't exist would pass this test even with the guard
    /// deleted.
    func testSetColorOnAnUnaddressableTargetIsRefused() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.setColor(target: "@browser", color: "teal").encoded())
        XCTAssertTrue(facade.coloredPanes.isEmpty)
        XCTAssertTrue(facade.coloredTabs.isEmpty)
        XCTAssertTrue(client.isOpen, "a bad target is recoverable, not a close")
        _ = broker
    }

    // MARK: - set-ratio

    func testSetRatioRoundTrips() {
        let message = RemoteClientMessage.setRatio(target: "%1", ratio: 0.4)
        XCTAssertEqual(RemoteClientMessage.decode(message.encoded()), message)
    }

    func testSetRatioReachesTheFacade() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.setRatio(target: "%1", ratio: 0.4).encoded())
        XCTAssertEqual(facade.ratioCalls.last?.pane, "%1")
        XCTAssertEqual(facade.ratioCalls.last?.ratio ?? 0, 0.4, accuracy: 0.0001)
        _ = broker
    }

    /// A tab target has no parent split by construction.
    func testSetRatioOnATabTargetIsRefused() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.setRatio(target: "@1", ratio: 0.4).encoded())
        XCTAssertTrue(facade.ratioCalls.isEmpty)
        XCTAssertTrue(client.isOpen)
        _ = broker
    }

    /// The tab-target refusal above never reaches `isRemotelyAddressable` --
    /// set-ratio refuses an `@` target in the broker before that guard even
    /// runs (see `handleSetRatio`). So, per the same trap `rename`'s and
    /// `set-color`'s refusal tests record: a genuinely hidden *pane*
    /// (belonging to the browser-kind tab `listTabs()` seeds) is what
    /// exercises the addressability guard for this message.
    func testSetRatioOnAnUnaddressablePaneIsRefused() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.setRatio(target: "%browser", ratio: 0.4).encoded())
        XCTAssertTrue(facade.ratioCalls.isEmpty)
        XCTAssertTrue(client.isOpen, "a bad target is recoverable, not a close")
        _ = broker
    }

    /// The clamp ITSELF, with no view tree anywhere near it.
    ///
    /// This is the only place the 0.05/0.95 bounds are pinned as written.
    /// `testSetSplitRatioClampsAnOutOfRangeRequest` cannot do it: once a real
    /// `PaneSplitView` is involved its `NSSplitViewDelegate` floors each side
    /// at 80 pt, which in an 800 pt container is the *tighter* limit (0.9), so
    /// that test would keep passing if these bounds drifted anywhere inside
    /// it. `TabManager.buildLayout` and `RemoteTabHost.buildTree` both call
    /// this function directly, so the bounds are a contract in their own
    /// right, not an implementation detail of the write path.
    func testRatioIsClampedAtBothEnds() {
        XCTAssertEqual(AppControlFacade.clampRatio(-1), 0.05, accuracy: 0.0001)
        XCTAssertEqual(AppControlFacade.clampRatio(0.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(AppControlFacade.clampRatio(5.0), 0.95, accuracy: 0.0001)
        XCTAssertEqual(AppControlFacade.clampRatio(9), 0.95, accuracy: 0.0001)
    }

    // MARK: - Mirrored (remote) tab visibility

    /// A mirrored tab must never reach this Mac's own remote clients. Without
    /// the filter, this machine would relay another machine's shells to
    /// anything holding THIS machine's token -- laundering the peer's
    /// credentials through a Mac its owner never authorised.
    func testMirroredTabsAreFilteredFromSessions() {
        let tabs = [
            TabInfo(id: "@1", position: 1, title: "local", active: true, panes: []),
            TabInfo(id: "@2", position: 2, title: "mirror", active: false,
                    panes: [], kind: TabInfo.remoteKind),
        ]
        XCTAssertEqual(RemoteBroker.remoteVisibleTabs(tabs).map(\.id), ["@1"])
    }

    /// The dispatch-level twin of `testRenameOfAnUnaddressableTargetIsRefused`,
    /// for a mirrored tab instead of a browser one -- proves the addressability
    /// guard treats `remoteKind` the same as `browserKind`, not just the
    /// payload filter above. Seeds a real mirrored-kind `TabInfo` into the fake
    /// facade's `listTabs()`: `isRemotelyAddressable` treats a merely
    /// nonexistent target as addressable by design, so a made-up id would pass
    /// this test even with the guard deleted.
    func testRenameOfAMirroredTargetIsRefused() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        facade.extraTabs = [
            TabInfo(id: "@mirror", position: 3, title: "m", active: false,
                    panes: [PaneInfo(id: "%mirror", name: nil, pwd: nil, busy: false,
                                     focused: false, width: 80, height: 24)],
                    kind: TabInfo.remoteKind),
        ]
        client.sendText(RemoteClientMessage.rename(target: "@mirror", name: "x").encoded())
        XCTAssertTrue(facade.namedPanes.isEmpty)
        XCTAssertTrue(facade.titledTabs.isEmpty)
        XCTAssertTrue(client.isOpen, "a bad target is recoverable, not a close")
        _ = broker
    }
}

/// Thin wrapper around a `RemoteBroker.Connection` so tests can call
/// `sendText` and check `isOpen`, mirroring the `conn`/`closeRequests` pair
/// `RemoteBrokerTests` drives directly.
private final class FakeRenameClient {
    var conn: RemoteBroker.Connection!
    var textLog: [String] = []
    var isOpen = true

    func sendText(_ text: String) {
        conn.handleText(text)
    }
}
