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
    /// A second mirrored tab that has had NO `sessions` push, so its only
    /// pane is still a `PlaceholderPaneView`. See the placeholder tests.
    private var pendingHost: RemoteTabHost!
    private var peerClient: RecordingPeerClient!
    /// Every pty the local view factory forked, terminated in tearDown so a
    /// failing test cannot leave `/bin/cat` processes behind.
    private var ptys: [PtySession] = []
    /// Every cwd the local view factory was asked for, in order. The only way
    /// to see what `create-tab` decided to inherit: `TabManager.newTab` hands
    /// the value to the factory and then forgets it.
    private var factoryCwds: [String?] = []
    private let command = PaletteCommand(name: "build", command: "make all")

    /// A directory on the PEER's disk. Never exists here, which is the point:
    /// even a failure has to keep it out of the answer, since `listDirectory`
    /// puts the path it tried inside "no such directory".
    private let peerPath = "/Users/peerowner/work/acme-contract"

    override func setUpWithError() throws {
        try super.setUpWithError()
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)

        // Local panes get a real pty, because the client has to be able to
        // ATTACH a nil-target stream to one before focus moves to the mirror
        // — which is exactly how a nil-target stream comes to exist.
        manager = TabManager(viewFactory: { [weak self] cwd in
            self?.factoryCwds.append(cwd)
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
        // The peer's greeting — see `RemoteTabHost.greetPeer`. Both mirrors
        // get one: these tests are about the write GUARDS, and a peer that has
        // not said what it speaks would refuse the routed verbs for an
        // entirely different reason (`PeerCapabilityGatingTests` owns that).
        host.greetPeer()
        host.apply([TabInfo(id: "@1", position: 1, title: "build", active: true,
                            panes: [PaneInfo(id: "%p1", name: nil, pwd: "/peer",
                                             busy: false, focused: true,
                                             width: 80, height: 24)],
                            layout: .leaf(pane: "%p1"))])

        // tab 2: mirrored, but no push has landed — the pre-first-push
        // window, and the permanent state when there is no relay binary.
        // Deliberately built through the real `makeTerminalPane` fallback
        // shape: a `PlaceholderPaneView`, which has no `paneSurface` at all.
        pendingHost = RemoteTabHost.open(
            in: manager, client: peerClient, peerName: "studio",
            peerTabID: "@2", peerTabTitle: "pending",
            makePane: { _ in RemoteTabHost.PlaceholderPaneView() })
        pendingHost.greetPeer()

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
        pendingHost?.close()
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

    // MARK: - The placeholder window

    /// The gap the pane-level guard leaves open.
    ///
    /// `isMirroredPane` originally keyed on the pane's `remoteSession`, so a
    /// mirrored tab whose panes are still `PlaceholderPaneView` — before the
    /// first push, or FOREVER when there is no relay binary and no pane can
    /// ever be built — answered "not mirrored": a placeholder has no
    /// `paneSurface` at all. A `split` on a nil-target stream in that window
    /// therefore spliced a LOCAL shell into a tree the peer alone writes.
    ///
    /// Nothing leaked (`run`/`changeDirectory` fail there on "pane has no
    /// surface") and the next push wipes the stray pane, but a tab is
    /// mirrored from the instant it exists, and the guard has to say so from
    /// that instant too.
    func testSplitCannotSpliceALocalPaneIntoAMirrorThatHasNotPushedYet() {
        manager.select(index: 0)
        client.send(.attach(target: nil, streamId: 0, cols: 80, rows: 24,
                            gridPriority: false))
        manager.select(index: 2)
        XCTAssertTrue(manager.activeTab?.isMirrored == true)
        XCTAssertTrue(manager.tabs[2].panes[0] is RemoteTabHost.PlaceholderPaneView,
                      "precondition: no push has built a real pane")
        XCTAssertNil(manager.tabs[2].panes[0].paneSurface,
                     "precondition: and so the pane-level check cannot see it")
        client.textLog.removeAll()

        client.send(.split(streamId: 0, sideBySide: true))

        XCTAssertTrue(refused("split"), "expected a refusal, got: \(client.textLog)")
        XCTAssertEqual(manager.tabs[2].panes.count, 1,
                       "no local pane may be spliced into a mirrored tab")
    }

    /// The same window, for the two verbs that already failed there — but
    /// for the wrong reason ("pane has no surface"), which would have
    /// started working the moment a placeholder ever gained one.
    func testRunAndCdAreRefusedAsMirroredInThatWindowToo() {
        manager.select(index: 0)
        client.send(.attach(target: nil, streamId: 0, cols: 80, rows: 24,
                            gridPriority: false))
        manager.select(index: 2)
        client.textLog.removeAll()

        client.send(.fsCd(streamId: 0, path: "/tmp"))
        client.send(.paletteRun(kind: "command", id: command.id.uuidString,
                                streamId: nil, name: nil))

        XCTAssertTrue(refused("cd"), "expected a refusal, got: \(client.textLog)")
        XCTAssertTrue(refused("run a command"), "expected a refusal, got: \(client.textLog)")
        XCTAssertTrue(client.isOpen)
    }

    // MARK: - The CLI's own local edits (Task 14)

    /// `quikterm name-pane build` with no `--pane` resolves LIVE to whatever
    /// is focused — the same nil-target hazard as `run`, reached from this
    /// Mac's own CLI rather than from the wire. `isMirroredPane`'s note said
    /// this refusal would become a routing decision once a task sent these to
    /// the peer; this is that task.
    func testTheCLIRenamingAFocusedMirroredPaneAsksThePeer() throws {
        manager.select(index: 1)
        let pane = try XCTUnwrap(manager.tabs[1].panes[0] as? PaneContainer)

        XCTAssertNil(facade.namePane(nil, name: "build"))

        XCTAssertTrue(peerClient.sent.contains(.rename(target: "%p1", name: "build")))
        XCTAssertNil(pane.customTitle,
                     "the title changes when the peer pushes it, not before")
    }

    func testTheCLIColouringAFocusedMirroredPaneAsksThePeer() throws {
        manager.select(index: 1)
        let pane = try XCTUnwrap(manager.tabs[1].panes[0] as? PaneContainer)

        XCTAssertNil(facade.colorPane(nil, color: "green"))

        XCTAssertTrue(peerClient.sent.contains(.setColor(target: "%p1", color: "green")))
        XCTAssertNil(pane.color, "the colour changes when the peer pushes it, not before")
    }

    /// Tab-level, where a local write is worse than a flicker: `customName`
    /// WINS over `Tab.title`, and the mirror only ever writes `title`, so a
    /// local rename would mask the peer's title for good.
    func testTheCLIRenamingAMirroredTabAsksThePeer() {
        let id = facade.listTabs()[1].id

        XCTAssertNil(facade.titleTab(id, title: "deploy"))

        XCTAssertTrue(peerClient.sent.contains(.rename(target: "@1", name: "deploy")))
        XCTAssertNil(manager.tabs[1].customName,
                     "nothing may mask the peer's own title locally")
    }

    func testTheCLIColouringAMirroredTabAsksThePeer() {
        let id = facade.listTabs()[1].id

        XCTAssertNil(facade.colorTab(id, color: "teal"))

        XCTAssertTrue(peerClient.sent.contains(.setColor(target: "@1", color: "teal")))
        XCTAssertNil(manager.tabs[1].color)
    }

    /// A mirrored tab whose panes are still placeholders has nothing on the
    /// peer to name, so the message is dropped. Reporting success for a
    /// dropped write is a lie the CLI has no way to notice.
    func testTheCLIIsToldWhenAMirrorHasNoPaneToRenameYet() {
        manager.select(index: 2)

        let renamed = facade.namePane(nil, name: "build")
        let coloured = facade.colorPane(nil, color: "green")

        XCTAssertEqual(renamed?.code, .notFound)
        XCTAssertEqual(coloured?.code, .notFound)
        XCTAssertTrue(renamed?.message.contains("peer") == true,
                      "got: \(renamed?.message ?? "nil")")
        XCTAssertTrue(coloured?.message.contains("peer") == true,
                      "got: \(coloured?.message ?? "nil")")
    }

    /// `SavedTab` has no field able to mark a pane as mirrored, so a saved
    /// mirror restores as LOCAL shells where the user expected their peer's
    /// — and `customName` would mask the peer's own title for good. Refused,
    /// exactly as a browser tab already is and for the same shape of reason.
    func testTheCLICannotSaveAMirroredTab() {
        manager.select(index: 1)

        let failure = facade.saveCurrentTab(name: "build")

        XCTAssertEqual(failure?.code, .notFound)
        XCTAssertTrue(failure?.message.contains("mirroring a peer QuikTerm") == true,
                      "got: \(failure?.message ?? "nil")")
        XCTAssertNil(manager.tabs[1].customName)
    }

    func testTheCLIStillSavesAnOrdinaryTab() {
        manager.select(index: 0)
        XCTAssertNil(facade.saveCurrentTab(name: "work"))
    }

    /// And the ordinary case the routing sits in front of is untouched.
    func testTheCLIStillRenamesAndColoursOrdinaryPanesLocally() throws {
        manager.select(index: 0)
        let pane = try XCTUnwrap(manager.tabs[0].panes[0] as? PaneContainer)
        let id = facade.listTabs()[0].id

        XCTAssertNil(facade.namePane(nil, name: "local"))
        XCTAssertNil(facade.colorPane(nil, color: "blue"))
        XCTAssertNil(facade.titleTab(id, title: "work"))
        XCTAssertNil(facade.colorTab(id, color: "red"))

        XCTAssertEqual(pane.customTitle, "local")
        XCTAssertEqual(pane.color, .blue)
        XCTAssertEqual(manager.tabs[0].customName, "work")
        XCTAssertEqual(manager.tabs[0].color, .red)
        XCTAssertTrue(peerClient.sent.allSatisfy {
            if case .rename = $0 { return false }
            if case .setColor = $0 { return false }
            return true
        }, "and no peer hears about it")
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

    // MARK: - Reads with no target at all

    /// `fs-list` has no target *string* and no stream, so it was the one door
    /// `isRemotelyAddressable` could never watch and the one verb nobody
    /// thought to guard — while `fs-cd`, two lines away in the same switch,
    /// is guarded twice.
    ///
    /// A mirrored pane is a real ghostty surface being fed the peer's bytes,
    /// so its `currentPwd` is written by the PEER shell's OSC 7. With a
    /// mirrored tab focused, `{"cmd":"fs-list"}` from a client holding only
    /// THIS Mac's token answered with the peer's absolute path and a listing
    /// of it.
    func testFsListWithNoPathCannotLeakThePeersDirectory() throws {
        let pane = try XCTUnwrap(mirroredTab.panes.first)
        pane.paneSurface?.currentPwd = peerPath
        manager.select(index: 1)
        client.textLog.removeAll()

        client.send(.fsList(path: nil))

        let reply = client.textLog.joined()
        XCTAssertFalse(reply.contains("acme-contract"),
                       "the peer's directory must not appear, got: \(reply)")
        XCTAssertFalse(reply.contains(peerPath), "not even inside an error message")
        XCTAssertTrue(reply.contains(resolved(NSHomeDirectory())),
                      "it falls back to home, got: \(reply)")
    }

    /// The placeholder window, where the pane-level check cannot see anything
    /// at all — the same gap the `split` tests above record.
    func testFsListWithNoPathIsSafeBeforeTheFirstPushToo() {
        manager.select(index: 2)
        client.textLog.removeAll()

        client.send(.fsList(path: nil))

        XCTAssertTrue(client.textLog.joined().contains(resolved(NSHomeDirectory())))
    }

    /// And the fallback is a fallback, not a removal: an ordinary focused
    /// pane still lists its own working directory, which is what the file
    /// browser opens on.
    func testFsListWithNoPathStillFollowsAnOrdinaryFocusedPane() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-fslist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        manager.tabs[0].panes.first?.paneSurface?.currentPwd = directory.path
        manager.select(index: 0)
        client.textLog.removeAll()

        client.send(.fsList(path: nil))

        XCTAssertTrue(client.textLog.joined().contains(resolved(directory.path)),
                      "got: \(client.textLog)")
    }

    /// `quikterm read` with no `--pane` is `run`'s twin and was the unguarded
    /// one — reading the peer's screen AND its scrollback. It does not even
    /// need the nil-target door: a remote client attached to an ORDINARY pane
    /// can type `quikterm read --pane <mirrored id>` into that shell, so both
    /// shapes are pinned here.
    func testReadingAMirroredPaneIsRefusedWithNoTarget() {
        manager.select(index: 1)

        let result = facade.readText(pane: nil, history: nil)

        XCTAssertEqual(failureMessage(result)?.contains("mirroring a peer QuikTerm"), true,
                       "got: \(result)")
    }

    func testReadingAMirroredPaneIsRefusedWhenNamedExplicitly() {
        let paneID = facade.listTabs()[1].panes[0].id
        manager.select(index: 0)

        let result = facade.readText(pane: paneID, history: nil)

        XCTAssertEqual(failureMessage(result)?.contains("mirroring a peer QuikTerm"), true,
                       "got: \(result)")
    }

    func testReadingAnOrdinaryPaneIsNotRefusedAsMirrored() {
        manager.select(index: 0)

        let result = facade.readText(pane: nil, history: nil)

        // A surfaceless test view has no screen text to give, so this cannot
        // assert success — only that the refusal it gets is not this one.
        XCTAssertNotEqual(failureMessage(result)?.contains("mirroring a peer QuikTerm"), true,
                          "got: \(result)")
    }

    /// `muxSession` applied only the SURFACE half of `isMirroredPane`, so in
    /// the placeholder window it answered "pane has no mux session" — which
    /// reads as a spawn failure worth retrying rather than "the shell is on
    /// another machine".
    func testMuxSessionNamesTheRealReasonInThePlaceholderWindowToo() {
        manager.select(index: 2)

        let result = facade.muxSession(target: nil)

        XCTAssertEqual(failureMessage(result)?.contains("pty lives on that peer"), true,
                       "got: \(result)")
    }

    // MARK: - create-tab inheriting the peer's directory

    /// `create-tab` with no cwd falls back to the active tab's `lastCwd`, and
    /// nothing stopped a mirrored tab from having recorded the PEER's path
    /// there. The new tab is an ordinary LOCAL shell and IS remote-visible, so
    /// its `PaneInfo.pwd` would echo the peer's directory layout straight back.
    ///
    /// `lastCwd` is set by hand here because the two writers that could set it
    /// now refuse to (see `RemoteLocalEditRoutingTests`) — this pins the read
    /// side independently, which is what makes an old session file carrying
    /// the value harmless too.
    func testCreateTabNeverInheritsAMirroredTabsDirectory() {
        mirroredTab.lastCwd = peerPath
        manager.select(index: 1)
        factoryCwds.removeAll()

        client.send(.createTab(cwd: nil))

        XCTAssertEqual(factoryCwds, [nil],
                       "a local shell must not be spawned in the peer's directory")
        XCTAssertNil(manager.tabs.last?.lastCwd)
        XCTAssertFalse(client.textLog.joined().contains("acme-contract"),
                       "and it must not come back in the sessions push either")
    }

    func testCreateTabStillInheritsAnOrdinaryTabsDirectory() {
        manager.select(index: 0)
        manager.tabs[0].lastCwd = "/tmp"
        factoryCwds.removeAll()

        client.send(.createTab(cwd: nil))

        XCTAssertEqual(factoryCwds, ["/tmp"])
    }

    // MARK: - Closing a mirrored pane

    /// `AppControlFacade.close` mutated the mirrored tree directly while ⌘W
    /// routed to the peer — the unguarded twin again, and this one lost state
    /// on BOTH machines. `RemoteTabHost` still held the view in
    /// `panesByPeerID`, so the next `reshape` re-added the pane the user just
    /// closed; and the teardown ran `GhosttySurfaceView.deinit` →
    /// `remoteSession?.close()` = `detachRelay(notify: false)`, so no `detach`
    /// ever reached the peer and the stream stayed attached there, its id
    /// consumed for the life of the socket.
    func testClosingAMirroredPaneAsksThePeerAndTouchesNothingLocally() {
        let paneID = facade.listTabs()[1].panes[0].id
        manager.select(index: 1)

        XCTAssertNil(facade.close(target: paneID))

        XCTAssertEqual(peerClient.sentCloseTabTargets(), ["%p1"],
                       "close-tab with a PANE id is how the peer closes a pane")
        XCTAssertEqual(mirroredTab.panes.count, 1,
                       "the pane goes when the peer pushes it gone, not on the request")
        XCTAssertEqual(manager.tabs.count, 3, "and the tab stays")
    }

    /// The tab-level target is deliberately NOT routed: closing a mirrored tab
    /// is the user closing their VIEW, and the peer's shells are not this
    /// Mac's to end. `TabManager.closeTab` detaches instead.
    func testClosingAMirroredTabStaysLocalAndNeverClosesThePeersTab() {
        let tabID = facade.listTabs()[1].id

        XCTAssertNil(facade.close(target: tabID))

        XCTAssertTrue(peerClient.sentCloseTabTargets().isEmpty,
                      "a mirror must never close the peer's tab")
        XCTAssertEqual(manager.tabs.count, 2, "the local view is gone")
    }

    func testClosingAnOrdinaryPaneStaysLocal() {
        manager.select(index: 0)
        _ = facade.split(pane: nil, sideBySide: true, name: nil)
        XCTAssertEqual(manager.tabs[0].panes.count, 2)
        let paneID = facade.listTabs()[0].panes[1].id

        XCTAssertNil(facade.close(target: paneID))

        XCTAssertEqual(manager.tabs[0].panes.count, 1)
        XCTAssertTrue(peerClient.sentCloseTabTargets().isEmpty)
    }

    // MARK: - set-ratio's naked facade half

    /// Safe today — `set-ratio` requires a target, so the broker's
    /// addressability guard refuses a mirrored pane before this is reached —
    /// but the facade half was the last write verb still relying on a sibling
    /// staying exactly as it is. Reached here through the local CLI, which has
    /// no broker in front of it at all.
    func testSettingTheRatioOfAMirroredSplitAsksThePeer() throws {
        mirroredTab.view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        host.apply([TabInfo(id: "@1", position: 1, title: "build", active: true,
                            panes: [PaneInfo(id: "%p1", name: nil, pwd: "/peer", busy: false,
                                             focused: true, width: 80, height: 24),
                                    PaneInfo(id: "%p2", name: nil, pwd: "/peer", busy: false,
                                             focused: false, width: 80, height: 24)],
                            layout: .split(sideBySide: true, ratio: 0.5,
                                           first: .leaf(pane: "%p1"),
                                           second: .leaf(pane: "%p2")))])
        XCTAssertEqual(mirroredTab.panes.count, 2, "precondition: the peer split it")
        let split = try XCTUnwrap(mirroredTab.panes[0].superview as? PaneSplitView)
        let before = split.dividerPosition
        let paneID = facade.listTabs()[1].panes[0].id

        XCTAssertNil(facade.setSplitRatio(pane: paneID, ratio: 0.3))

        XCTAssertEqual(peerClient.sentRatios().map(\.target), ["%p1"])
        XCTAssertEqual(peerClient.sentRatios().first?.ratio ?? -1, 0.3, accuracy: 0.001)
        XCTAssertEqual(split.dividerPosition, before, accuracy: 0.5,
                       "the divider moves where the peer puts it, not on the request")
    }

    func testSettingTheRatioOfAnOrdinarySplitStaysLocal() throws {
        manager.select(index: 0)
        manager.tabs[0].view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        _ = facade.split(pane: nil, sideBySide: true, name: nil)
        let split = try XCTUnwrap(manager.tabs[0].panes[0].superview as? PaneSplitView)
        split.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        split.adjustSubviews()
        let paneID = facade.listTabs()[0].panes[0].id

        XCTAssertNil(facade.setSplitRatio(pane: paneID, ratio: 0.3))

        XCTAssertTrue(peerClient.sentRatios().isEmpty, "and tells no peer about it")
        XCTAssertEqual(Double(split.dividerPosition / split.totalExtent), 0.3, accuracy: 0.02,
                       "an ordinary divider still moves right here")
    }

    // MARK: - Helpers

    /// `AppControlFacade.canonicalize`'s answer for a path — `/var` and `/tmp`
    /// are symlinks on macOS, so a raw string comparison against the reply
    /// would be checking the wrong thing.
    private func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardized.path
    }

    private func failureMessage<T>(_ result: Result<T, ControlFailure>) -> String? {
        guard case .failure(let failure) = result else { return nil }
        return failure.message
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
