import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// Filtering mirrored tabs out of `sessions` stops a remote client *naming*
/// the peer's panes. It does not stop it reaching them WITHOUT naming them:
/// `run`, `changeDirectory` and `split` all take an OPTIONAL pane, and
/// `resolvePane(nil)` resolves **live** to whatever the desktop focuses right
/// now — which can be a mirrored pane. `RemoteBroker.isRemotelyAddressable`
/// cannot help: it judges a target *string*, and there is no string.
///
/// So a client holding THIS Mac's token could type into the PEER's shell —
/// the same credential laundering the `remoteKind` filter blocks, arriving
/// through a different door.
///
/// Every test here drives the guard the way a real client reaches it: a real
/// `RemoteBroker` over a real `AppControlFacade` over a real `TabManager`
/// holding a real mirrored tab. The routing is half the finding, so a test
/// that called the facade directly would be testing half the bug.
final class RemoteMirroredWriteGuardTests: XCTestCase {
    private var tokenURL: URL!
    private var auth: RemoteAuth!
    private var manager: TabManager!
    private var facade: AppControlFacade!
    private var broker: RemoteBroker!
    private var client: GuardTestClient!
    private var host: RemoteTabHost!
    private var peerClient: RecordingPeerClient!
    /// Every pty the local view factory forked, terminated in tearDown so a
    /// failing test cannot leave `/bin/cat` processes behind.
    private var ptys: [PtySession] = []
    private let command = PaletteCommand(name: "build", command: "make all")

    override func setUpWithError() throws {
        try super.setUpWithError()
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)

        // Local panes get a real pty, because the client has to be able to
        // ATTACH a nil-target stream to one before focus moves to the mirror
        // — which is exactly how a nil-target stream comes to exist.
        manager = TabManager(viewFactory: { [weak self] _ in
            let surface = GhosttySurfaceView(surfacelessForTesting: ())
            if let pty = try? PtySession(shell: "/bin/cat", cwd: nil, environment: [:]) {
                surface.muxSession = pty
                self?.ptys.append(pty)
            }
            return PaneContainer(surface: surface)
        })
        _ = manager.newTab(cwd: "/tmp")                     // tab 0: ordinary

        peerClient = RecordingPeerClient()
        host = RemoteTabHost.open(
            in: manager, client: peerClient, peerName: "studio",
            peerTabID: "@1", peerTabTitle: "build",
            makePane: { _ in
                PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
            })                                              // tab 1: mirrored
        host.apply([TabInfo(id: "@1", position: 1, title: "build", active: true,
                            panes: [PaneInfo(id: "%p1", name: nil, pwd: "/peer",
                                             busy: false, focused: true,
                                             width: 80, height: 24)],
                            layout: .leaf(pane: "%p1"))])

        let commandStore = CommandStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/commands.json"))
        commandStore.save([command])
        facade = AppControlFacade(
            tabManager: manager, appVersion: "test",
            focusPane: { _ in }, persist: {},
            commandStore: commandStore,
            savedTabStore: SavedTabStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/saved.json")),
            openSavedTab: { _ in }, saveActiveTab: { _ in },
            reloadConfig: {}, openExternally: { _ in },
            isOwnRemoteURL: { _ in false })
        broker = RemoteBroker(facade: facade, auth: auth, main: { $0() })
        client = GuardTestClient()
        client.conn = broker.open(
            host: "test",
            sendText: { [weak client] text in client?.textLog.append(text) },
            sendBinary: { _, _ in },
            close: { [weak client] in client?.isOpen = false })
        client.conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
    }

    override func tearDown() {
        host?.close()
        ptys.forEach { $0.terminate() }
        ptys = []
        try? FileManager.default.removeItem(at: tokenURL)
        super.tearDown()
    }

    /// Attaches stream 0 with NO target while the ORDINARY tab is focused,
    /// then moves focus to the mirrored tab. This is the only way a
    /// nil-target stream can exist at all (attaching one while a mirror is
    /// focused is already refused by `muxSession`), and it is precisely the
    /// hazard: the stream's target stays nil and re-resolves on every use.
    private func attachNilTargetStreamThenFocusTheMirror() {
        manager.select(index: 0)
        client.send(.attach(target: nil, streamId: 0, cols: 80, rows: 24,
                            gridPriority: false))
        XCTAssertTrue(client.textLog.contains { $0.contains("\"attached\"") },
                      "precondition: a nil-target stream on an ordinary pane")
        manager.select(index: 1)
        XCTAssertTrue(manager.activeTab?.isMirrored == true,
                      "precondition: the focused pane is now mirrored")
        client.textLog.removeAll()
    }

    private var mirroredTab: Tab { manager.tabs[1] }

    private func refused(_ what: String) -> Bool {
        client.textLog.contains { $0.contains("mirroring a peer QuikTerm") && $0.contains(what) }
    }

    /// `fs-cd` on a nil-target stream — the file browser's "cd here" button.
    func testFsCdOnANilTargetStreamCannotCdInThePeersShell() {
        attachNilTargetStreamThenFocusTheMirror()
        client.send(.fsCd(streamId: 0, path: "/tmp"))

        XCTAssertTrue(refused("cd"),
                      "expected a refusal, got: \(client.textLog)")
        XCTAssertTrue(client.isOpen, "a refused target is recoverable, not a close")
    }

    /// `palette-run` with NO streamId — the palette's "run command" row. The
    /// pane is nil by construction here, so there is not even a stream to
    /// carry a target.
    func testPaletteRunWithoutAStreamCannotRunInThePeersShell() {
        manager.select(index: 1)
        client.textLog.removeAll()
        client.send(.paletteRun(kind: "command", id: command.id.uuidString,
                                streamId: nil, name: nil))

        XCTAssertTrue(refused("run a command"),
                      "expected a refusal, got: \(client.textLog)")
        XCTAssertTrue(client.isOpen)
    }

    /// `split` on a nil-target stream. Refused for a second reason on top of
    /// the credential one: it would splice a LOCAL shell into a tree only the
    /// peer writes.
    func testSplitOnANilTargetStreamCannotRestructureAMirroredTab() {
        attachNilTargetStreamThenFocusTheMirror()
        client.send(.split(streamId: 0, sideBySide: true))

        XCTAssertTrue(refused("split"),
                      "expected a refusal, got: \(client.textLog)")
        XCTAssertEqual(mirroredTab.panes.count, 1,
                       "no local pane may be spliced into a mirrored tab")
    }

    /// The guards must not break the ordinary case they sit in front of: the
    /// same three verbs on the same nil-target stream, with an ORDINARY pane
    /// focused, still work.
    func testTheSameVerbsStillWorkOnAnOrdinaryFocusedPane() {
        manager.select(index: 0)
        client.send(.attach(target: nil, streamId: 0, cols: 80, rows: 24,
                            gridPriority: false))
        client.textLog.removeAll()

        client.send(.fsCd(streamId: 0, path: "/tmp"))
        client.send(.paletteRun(kind: "command", id: command.id.uuidString,
                                streamId: nil, name: nil))
        XCTAssertFalse(client.textLog.contains { $0.contains("\"error\"") },
                       "ordinary panes are untouched, got: \(client.textLog)")

        client.send(.split(streamId: 0, sideBySide: true))
        XCTAssertEqual(manager.tabs[0].panes.count, 2, "an ordinary tab still splits")
    }
}

/// Thin wrapper around a `RemoteBroker.Connection`, following
/// `RemoteMutationTests`' `FakeRenameClient` shape.
private final class GuardTestClient {
    var conn: RemoteBroker.Connection!
    var textLog: [String] = []
    var isOpen = true

    func send(_ message: RemoteClientMessage) { conn.handleText(message.encoded()) }
}
