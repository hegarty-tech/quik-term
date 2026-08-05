import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// Task 15: a mirrored tab survives a relaunch, and says what its connection
/// is doing.
///
/// **Why so much of this travels the real path.** Task 13 shipped units that
/// were individually correct and that nothing in production called, and every
/// test passed because each one poked a unit directly. So the centre of this
/// file is a genuine cycle: a real `AppDelegate` opens a real mirrored tab,
/// `snapshotSession` writes it through a real `SessionStore`, a *second*
/// `AppDelegate` loads that file and `restoreTab` rebuilds it — and only then
/// is anything asserted.
final class RemoteTabRestoreTests: XCTestCase {
    private var base: URL!
    private var peer: Peer!
    /// Every client the registry built, in order, so a test can fire pushes
    /// at the one belonging to the delegate it is driving.
    private var clients: [FakePeerConnection] = []

    override func setUp() {
        super.setUp()
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        clients = []
    }

    override func tearDown() {
        if let base { try? FileManager.default.removeItem(at: base) }
        clients = []
        super.tearDown()
    }

    // MARK: - Fixtures

    /// An `AppDelegate` with every store redirected into this test's own
    /// directory, and a peer connection layer that builds fakes instead of
    /// sockets. Two of these over the same `base` are a relaunch.
    private func makeDelegate() -> AppDelegate {
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in
            PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
        })
        delegate.contentView = PanelContentView(tabBar: TabBarView())
        delegate.panelController = PanelController(config: .default, thickness: (450, 650))
        delegate.sessionStore = SessionStore(url: base.appendingPathComponent("session.json"))
        delegate.savedTabStore = SavedTabStore(
            url: base.appendingPathComponent("saved-tabs.json"))
        // **Exactly as production wires it** (AppDelegate.swift:136), and
        // BEFORE the restore loop, which is what makes `newTab` re-enter
        // `tabsDidChange` — and therefore `peerConnections.prune()` — in the
        // middle of opening a mirror. A harness that omits this models an app
        // that cannot produce that bug, which is how review round 1 caught a
        // Critical this file had missed.
        delegate.tabManager.onChange = { [weak delegate] in delegate?.tabsDidChange() }
        BrowserTabWiringTests.redirectStores(delegate, base: base)
        // The token store is per-delegate and in-memory, so seeding it here is
        // what stands in for the Keychain surviving the relaunch.
        delegate.peerTokens.setToken(Self.token, for: Self.origin)
        delegate.peerConnections = PeerConnections(
            peers: delegate.peerStore, tokens: delegate.peerTokens,
            makeClient: { [weak self] _, _ in
                let client = FakePeerConnection()
                self?.clients.append(client)
                return client
            })
        return delegate
    }

    private static let origin = "ws://studio.example:7677/ws"
    private static let token = "s3cret-peer-token-9f2a"

    /// Adds the peer to the *shared* store, so a second delegate over the
    /// same `base` finds it exactly as a relaunch would.
    @discardableResult
    private func pairPeer(_ delegate: AppDelegate) -> Peer {
        if let peer { return peer }
        peer = delegate.peerStore.add(name: "studio", origin: Self.origin)
        return peer
    }

    private func peerTab(_ id: String, panes: [String], title: String,
                         layout: LayoutNode? = nil) -> TabInfo {
        TabInfo(id: id, position: 1, title: title, active: true,
                panes: panes.map {
                    PaneInfo(id: $0, name: nil, pwd: "/peer", busy: false,
                             focused: $0 == panes.first, width: 80, height: 24)
                },
                color: nil,
                layout: layout ?? .leaf(pane: panes[0]))
    }

    /// Lets everything `PeerConnections` hopped to main actually run. The
    /// main queue is FIFO, so a block queued after theirs runs after them.
    /// Deadline-bounded: no test here may hang.
    private func drainMain() {
        let done = expectation(description: "main queue drained")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 2)
    }

    /// The connection the registry built, as a failure rather than a crash
    /// when it built none — an index into `clients` would take the whole
    /// suite down with it the first time a mutation broke the path.
    private func client(_ index: Int) throws -> FakePeerConnection {
        try XCTUnwrap(clients.indices.contains(index) ? clients[index] : nil,
                      "the registry never built peer connection #\(index)")
    }

    private func statusText(of tab: Tab) -> String? {
        statusStrip(of: tab)?.text
    }

    private func statusStrip(of tab: Tab) -> RemoteTabHost.PeerStatusLineView? {
        tab.view.subviews
            .compactMap { $0 as? RemoteTabHost.PeerStatusLineView }
            .first
    }

    /// A real left-click at the centre of the strip, routed the way AppKit
    /// routes one: `hitTest` from the strip's superview decides who receives
    /// it, and only then is `mouseDown` delivered. A test that called
    /// `mouseDown` directly would pass even with the strip click-through.
    @discardableResult
    private func click(_ strip: RemoteTabHost.PeerStatusLineView) -> Bool {
        // `hitTest` takes a point in the *superview's* coordinates — which is
        // exactly the call AppKit makes, and the one the strip overrides to
        // stay click-through unless it is offering a retry.
        let centre = NSPoint(x: strip.frame.midX, y: strip.frame.midY)
        guard let hit = strip.hitTest(centre), hit === strip else { return false }
        guard let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1) else { return false }
        hit.mouseDown(with: event)
        return true
    }

    // MARK: - The session file format

    func testAMirroredTabRoundTripsThroughTheSessionStore() throws {
        let url = base.appendingPathComponent("round-trip.json")
        let store = SessionStore(url: url)
        var state = store.load()
        state.tabs = [TabSession(cwd: "/", name: "studio · build",
                                 peerID: "3B1F", peerTabID: "@3")]
        store.saveNow(state)
        XCTAssertEqual(SessionStore(url: url).load().tabs, state.tabs)
    }

    /// Old session files must decode unchanged — the same additive-field
    /// contract `browserURL` follows.
    ///
    /// **Divergence from the plan's sample.** Its literal omitted
    /// `horizontalThickness`/`verticalThickness`, which `SessionState`'s
    /// synthesized decoder requires (a Swift property default is not a
    /// `Codable` fallback), so it would have failed before this task as well
    /// as after — a wrong test rather than a caught bug. Both keys have been
    /// in the file since `SessionStore` was created (9e12a79), so every file
    /// a real user could have on disk carries them; this is one of those.
    func testASessionFileWithoutPeerFieldsStillDecodes() throws {
        let url = base.appendingPathComponent("old.json")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try Data(#"{"tabs":[{"cwd":"/tmp"}],"activeTabIndex":0,"horizontalThickness":450,"verticalThickness":650}"#.utf8)
            .write(to: url)
        let loaded = SessionStore(url: url).load()
        XCTAssertEqual(loaded.tabs.first?.cwd, "/tmp")
        XCTAssertNil(loaded.tabs.first?.peerID)
        XCTAssertNil(loaded.tabs.first?.peerTabID)
    }

    /// The other half of "additive": an ordinary tab must not START writing
    /// the new keys. A null `peerID` on every terminal tab would be read by
    /// `restoreTab`'s `if let` all the same, but it is also a file an older
    /// QuikTerm has to keep reading.
    func testAnOrdinaryTabWritesNoPeerKeysAtAll() throws {
        let state = SessionState(tabs: [TabSession(cwd: "/tmp")], activeTabIndex: 0)
        let raw = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        XCTAssertFalse(raw.contains("peerID"))
        XCTAssertFalse(raw.contains("peerTabID"))
    }

    /// A file written by a build that predates mirrored tabs but *does* have
    /// browser tabs: the two optional fields have to coexist, since both are
    /// absent from the same old file.
    func testAnOldBrowserTabFileStillDecodes() throws {
        let url = base.appendingPathComponent("old-browser.json")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try Data(#"{"tabs":[{"cwd":"/tmp","browserURL":"https://example.com"}],"activeTabIndex":0,"horizontalThickness":300,"verticalThickness":700}"#.utf8)
            .write(to: url)
        let loaded = SessionStore(url: url).load()
        XCTAssertEqual(loaded.tabs.first?.browserURL, "https://example.com")
        XCTAssertNil(loaded.tabs.first?.peerID)
        XCTAssertEqual(loaded.horizontalThickness, 300)
    }

    /// **The token must never reach the disk.** `peerID` names the peer; the
    /// token is re-read from the Keychain on load, which is the whole reason
    /// `KeychainPeerTokenStore` can afford `ThisDeviceOnly` accessibility.
    func testTheSessionFileNamesThePeerAndNeverItsToken() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.openMirroredTab(peer: peer, peerTabID: "@7", peerTabTitle: "build")

        let state = delegate.snapshotSession(captureCommands: true)
        XCTAssertEqual(state.tabs.count, 1)
        XCTAssertEqual(state.tabs[0].peerID, peer.id.uuidString)
        XCTAssertEqual(state.tabs[0].peerTabID, "@7")
        XCTAssertNil(state.tabs[0].layout,
                     "a mirror's panes are the peer's; a layout would restore LOCAL shells")
        XCTAssertNil(state.tabs[0].name)
        XCTAssertNil(state.tabs[0].browserURL)

        delegate.sessionStore.saveNow(state)
        let raw = try String(contentsOf: base.appendingPathComponent("session.json"),
                             encoding: .utf8)
        XCTAssertFalse(raw.contains(Self.token), "the peer token reached the session file")
        XCTAssertFalse(raw.lowercased().contains("token"))
        XCTAssertTrue(raw.contains(peer.id.uuidString))
    }

    // MARK: - The real save → relaunch → restore cycle

    func testAMirroredTabSurvivesARelaunch() throws {
        let first = makeDelegate()
        let peer = pairPeer(first)
        first.openMirroredTab(peer: peer, peerTabID: "@7", peerTabTitle: "build")
        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")], edge: nil))
        drainMain()
        XCTAssertEqual(first.tabManager.tabs[0].panes.count, 1)
        first.sessionStore.saveNow(first.snapshotSession(captureCommands: true))

        // --- relaunch ---
        let second = makeDelegate()
        let restored = SessionStore(url: base.appendingPathComponent("session.json")).load()
        XCTAssertEqual(restored.tabs.count, 1)
        for tabSession in restored.tabs { second.restoreTab(from: tabSession) }

        XCTAssertEqual(second.tabManager.tabs.count, 1)
        let tab = second.tabManager.tabs[0]
        XCTAssertTrue(tab.isMirrored, "a restored mirror must still be marked a mirror")
        XCTAssertEqual(tab.mirror?.peerTabID, "@7")
        XCTAssertEqual(tab.mirror?.peerID, peer.id.uuidString)
        XCTAssertTrue(second.peerConnections.hasConnection(peerID: peer.id.uuidString),
                      "nothing retained the peer connection; the mirror would be silent")

        // And it is really attached: the peer's push builds the panes again.
        XCTAssertEqual(clients.count, 2)
        try client(1).fire(.sessions([peerTab("@7", panes: ["%9"], title: "build")], edge: nil))
        drainMain()
        XCTAssertEqual(tab.panes.count, 1)
        XCTAssertEqual(tab.title, "studio · build")
        XCTAssertEqual(try client(1).sentAttachTargets(), ["%9"],
                       "the restored mirror attaches to the peer's CURRENT pane ids")
    }

    /// The tab bar must not flash the default colour on every relaunch — and
    /// the peer, which owns the colour, overwrites it on its first push.
    func testARestoredMirrorKeepsThePeersColourUntilItSaysOtherwise() throws {
        let first = makeDelegate()
        let peer = pairPeer(first)
        let opened = first.openMirroredTab(peer: peer, peerTabID: "@7", peerTabTitle: "build")
        opened.tab.color = .green
        first.sessionStore.saveNow(first.snapshotSession())

        let second = makeDelegate()
        for tabSession in SessionStore(url: base.appendingPathComponent("session.json"))
            .load().tabs { second.restoreTab(from: tabSession) }
        let tab = second.tabManager.tabs[0]
        XCTAssertEqual(tab.color, .green)
        XCTAssertNil(tab.customName, "a name would mask the peer's own title for good")

        var pushed = peerTab("@7", panes: ["%1"], title: "build")
        pushed.color = "red"
        try client(1).fire(.sessions([pushed], edge: nil))
        drainMain()
        XCTAssertEqual(tab.color, .red, "the peer owns the colour")
    }

    /// A restored mirror must not be relayable to this Mac's own remote
    /// clients — the marker is set at construction and a restore is a
    /// construction like any other.
    func testARestoredMirrorIsStillHiddenFromThisMacsRemotes() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")], edge: nil))
        drainMain()

        let tabs = delegate.tabManager.tabs.map { tab in
            TabInfo(id: "@1", position: 1, title: tab.title, active: true, panes: [],
                    kind: tab.isMirrored ? TabInfo.remoteKind : nil)
        }
        XCTAssertEqual(tabs[0].kind, TabInfo.remoteKind)
        XCTAssertTrue(RemoteBroker.remoteVisibleTabs(tabs).isEmpty)
    }

    /// **Restore matches by id, never by title.** Peer tab ids are not stable
    /// across the peer's own relaunch, so a peer that came back with the same
    /// tab under a new id must NOT be silently attached — that is a different
    /// shell that happens to share a name.
    func testAMissingPeerTabIsNotMatchedByTitle() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        // The peer relaunched: same title, different id.
        try client(0).fire(.sessions([peerTab("@9", panes: ["%1"], title: "build")], edge: nil))
        drainMain()

        let tab = delegate.tabManager.tabs[0]
        XCTAssertTrue(try client(0).sentAttaches().isEmpty,
                      "a title match would have attached to a different shell")
        XCTAssertEqual(delegate.tabManager.tabs.count, 1,
                       "the tab stays: an explicable dead tab beats a vanished one")
        XCTAssertEqual(statusText(of: tab), "that tab is no longer on studio")
    }

    /// And it clears itself when the peer has the tab again.
    func testTheGoneStateClearsWhenThePeerHasTheTabBack() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        try client(0).fire(.sessions([], edge: nil))
        drainMain()
        XCTAssertEqual(statusText(of: delegate.tabManager.tabs[0]),
                       "that tab is no longer on studio")

        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")], edge: nil))
        drainMain()
        XCTAssertNil(statusText(of: delegate.tabManager.tabs[0]))
    }

    /// The peer was un-paired between the save and the relaunch. There is
    /// nothing to connect to — but restoring it as a LOCAL terminal would put
    /// a shell on THIS Mac behind a tab the user believes is the peer's.
    func testAnUnpairedPeerRestoresAsAVisiblyDeadMirror() throws {
        let delegate = makeDelegate()
        let tab = delegate.restoreMirroredTab(peerID: UUID().uuidString, peerTabID: "@7")
        XCTAssertTrue(tab.isMirrored, "it must stay off this Mac's own remote wire")
        XCTAssertTrue(clients.isEmpty, "nothing to connect to, so nothing connected")
        XCTAssertEqual(
            statusText(of: tab),
            "this tab mirrored a peer that is no longer paired — pair it again to reconnect")
        XCTAssertTrue(tab.panes.allSatisfy { $0 is RemoteTabHost.PlaceholderPaneView },
                      "no local shell may run behind a tab that claims to be the peer's")
    }

    // MARK: - Who retains the PeerClient

    /// `RemoteTabController` holds its connection weakly, so if nothing in
    /// the app layer retains it every attach and every keystroke silently
    /// no-ops. This pins that the registry is that something — and that it
    /// lets go when the last mirrored tab closes, which is the other half of
    /// "no cycle".
    func testTheRegistryRetainsThePeerClientAndReleasesItWithTheLastTab() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        weak var weakClient: FakePeerConnection?
        weak var weakHost: RemoteTabHost?

        autoreleasepool {
            let opened = delegate.openMirroredTab(peer: peer, peerTabID: "@7",
                                                  peerTabTitle: "build")
            weakHost = opened.host
            weakClient = clients[0]
            clients = []            // the test's own strong reference, dropped
            XCTAssertNotNil(weakClient)
            XCTAssertTrue(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString))

            delegate.tabManager.closeTab(at: 0)
            delegate.tabsDidChange()
        }

        XCTAssertNil(weakHost, "the host outlived its tab — that is a retain cycle")
        XCTAssertNil(weakClient, "the peer socket outlived its last mirrored tab")
        XCTAssertFalse(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString))
    }

    /// **An ordering nothing else would notice being broken.**
    /// `TabManager.closeTab` detaches the mirror *before* it fires `onChange`,
    /// and it has to: `onChange` runs `tabsDidChange` → `PeerConnections.prune()`
    /// → `client.stop()` for a peer with no mirrored tab left, and a stopped
    /// client writes nothing. Swap the two lines and the peer keeps every
    /// stream — and the shell behind it — with no detach ever sent, silently.
    ///
    /// Asserted as "how many detaches had gone out by the time anything was
    /// told the tab went away", because that is the property itself. Asserting
    /// the count afterwards would pass with the lines in either order.
    func testTheMirrorIsDetachedBeforeAnythingIsToldTheTabWentAway() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.openMirroredTab(peer: peer, peerTabID: "@7", peerTabTitle: "build")
        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")], edge: nil))
        drainMain()
        XCTAssertEqual(try client(0).sentAttachTargets(), ["%1"])

        var detachesWhenNotified: Int?
        let connection = try client(0)
        delegate.tabManager.onChange = { [weak delegate] in
            detachesWhenNotified = connection.sentDetachStreams().count
            delegate?.tabsDidChange()
        }
        delegate.tabManager.closeTab(at: 0)

        XCTAssertEqual(detachesWhenNotified, 1,
                       "the detach must be written before `prune()` can stop the socket")
    }

    // MARK: - Quitting

    /// **The bug.** Quitting closed every mirror — which writes a `detach` per
    /// stream — and stopped there. `PeerSending.send` is asynchronous twice
    /// over (a hop to the client's queue, then `NWConnection.send`'s own
    /// completion), and `applicationWillTerminate` returning is the end of the
    /// process, so those frames died in that pipeline. The peer went on holding
    /// every stream and the shell behind it until its TCP connection died of a
    /// keepalive, tens of seconds later.
    ///
    /// **What is asserted, and why each half matters.** That the detach was
    /// already queued when the flush happened (a flush before the mirrors close
    /// would flush nothing), that the flush came *before* the stop (stopping
    /// cancels the socket, so a stop-then-flush loses exactly what this fixes),
    /// and that the socket was stopped at all.
    func testQuittingGetsEveryDetachOntoTheWireBeforeLettingTheSocketGo() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.openMirroredTab(peer: peer, peerTabID: "@7", peerTabTitle: "build")
        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")], edge: nil))
        drainMain()
        let attached = try client(0).sentAttachTargets()
        XCTAssertEqual(attached, ["%1"], "nothing was attached, so nothing would detach either")

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        let connection = try client(0)
        XCTAssertEqual(connection.sentDetachStreams().count, 1,
                       "quitting must detach the mirror's streams")
        XCTAssertEqual(connection.lifecycle, ["start", "flush", "stop"],
                       "flush must come after the detaches and before the socket is let go")
        XCTAssertEqual(connection.sentWhenFlushed, connection.sent.count,
                       "the detach must already have been written when the flush ran")
    }

    /// **The sibling the mirror's own fix does not reach.** A mirrored pane's
    /// socket is unlinked by `RemotePaneSession.close()`, which quitting now
    /// runs — but nothing had ever unlinked a *local* pane's, so an ordinary
    /// quit left one `qtmux-*.sock` per pane in the temp directory for good.
    /// `deinit` is no answer: AppKit tears the process down long before ARC
    /// reaches the pane tree.
    ///
    /// The shell is deliberately left running: the process exiting hangs it up,
    /// and terminating it here would fire `onExit` into an app mid-teardown.
    func testQuittingRemovesEveryLocalPanesSocketFileToo() throws {
        let delegate = makeDelegate()
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        let surface = GhosttySurfaceView(surfacelessForTesting: ())
        surface.muxSession = session
        _ = delegate.tabManager.newTab(pane: PaneContainer(surface: surface), cwd: "/tmp")
        XCTAssertTrue(FileManager.default.fileExists(atPath: session.socketPath))

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        XCTAssertFalse(FileManager.default.fileExists(atPath: session.socketPath),
                       "quitting leaked this pane's socket file")
        XCTAssertEqual(kill(session.childPID, 0), 0,
                       "the shell was not this quit's to kill")
    }

    /// The sibling this feature would otherwise have dropped: an app with a
    /// picker open (or a mirror already closed) still holds peer connections
    /// through `PeerConnections`, and quitting must let those go too — not only
    /// the ones a live mirrored tab happens to name.
    func testQuittingLetsGoOfAConnectionNoMirroredTabIsHoldingOpen() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        let browse = delegate.peerConnections.browse(peer: peer, onTabs: { _ in },
                                                    onState: { _ in })
        XCTAssertTrue(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString))

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        XCTAssertEqual(try client(0).lifecycle, ["start", "flush", "stop"])
        XCTAssertFalse(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString))
        browse.end()
    }

    /// The twin of the case above, on the OTHER branch of `tabsDidChange`:
    /// closing a mirrored tab while an ordinary one remains does not take the
    /// early return, and a prune that only ran on the empty path would leave
    /// the peer's socket open with nothing on it.
    func testClosingTheLastMirrorBesideAnOrdinaryTabAlsoDropsTheSocket() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        delegate.openMirroredTab(peer: peer, peerTabID: "@7", peerTabTitle: "build")
        XCTAssertTrue(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString))

        delegate.tabManager.closeTab(at: 1)
        delegate.tabsDidChange()
        XCTAssertEqual(delegate.tabManager.tabs.count, 1)
        XCTAssertFalse(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString))
    }

    /// Opening a mirrored tab creates a tab, and creating a tab re-enters
    /// `tabsDidChange` → `prune()` — while the connection being opened has no
    /// host on it yet. A prune that judged it by that not-yet-final count
    /// dropped the connection it was standing in the middle of building: the
    /// host was then registered on an orphaned object and `start()` ran on a
    /// stopped client, so no push, no frame and no status line ever arrived
    /// again. The dead rectangle this whole type exists to prevent, on the
    /// FIRST mirrored tab of every peer.
    func testOpeningAMirrorSurvivesThePruneItsOwnNewTabTriggers() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.openMirroredTab(peer: peer, peerTabID: "@7", peerTabTitle: "build")

        XCTAssertTrue(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString),
                      "the connection was pruned while it was being opened")
        XCTAssertFalse(try client(0).stopped, "start() ran on a stopped client")

        // And it is really wired: the push has to reach the host.
        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")], edge: nil))
        drainMain()
        XCTAssertEqual(delegate.tabManager.tabs[0].panes.count, 1,
                       "the peer's push never reached the mirror")
        XCTAssertEqual(try client(0).sentAttachTargets(), ["%1"])
    }

    /// The same re-entrancy on the SECOND mirror of a peer, where the
    /// connection being reused already has a host: `make` runs a `newTab`
    /// whose prune must not judge that connection either.
    func testOpeningASecondMirrorSurvivesTheSamePrune() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.openMirroredTab(peer: peer, peerTabID: "@7", peerTabTitle: "build")
        delegate.openMirroredTab(peer: peer, peerTabID: "@8", peerTabTitle: "logs")
        XCTAssertEqual(clients.count, 1, "one peer, one socket")
        XCTAssertTrue(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString))
        XCTAssertFalse(try client(0).stopped)
    }

    /// A mirror opened onto a connection that is already down must say so at
    /// once. `showConnectionState` is only pushed on transitions, so a second
    /// mirror would otherwise sit blank until the next one — up to 30s of a
    /// tab that looks fine and is not.
    func testAMirrorOpenedOntoADownConnectionShowsItImmediately() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.openMirroredTab(peer: peer, peerTabID: "@7", peerTabTitle: "build")
        try client(0).fire(.retrying(after: 12))
        drainMain()

        let second = delegate.openMirroredTab(peer: peer, peerTabID: "@8",
                                              peerTabTitle: "logs")
        XCTAssertEqual(statusText(of: second.tab),
                       "reconnecting to studio… (retrying in 12s)")
    }

    /// A peer whose last mirror closed and which is later mirrored again is a
    /// FRESH connection. Everything the registry remembered about the old one
    /// has to go with it, or the new one inherits two wrong answers: its first
    /// `.live` reads as a *re*connection and re-attaches a stream it just
    /// attached, and it opens showing the dead connection's last status.
    ///
    /// The panes have to exist BEFORE the `.live` here — a spurious
    /// `reattachAll` over an empty stream map sends nothing, and would make
    /// this test pass against the bug it is for.
    func testAReMirroredPeerInheritsNothingFromTheOldConnection() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.openMirroredTab(peer: peer, peerTabID: "@7", peerTabTitle: "build")
        try client(0).fire(.live)
        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")],
                                     edge: nil))
        // The old connection ends DOWN, so an inherited status is visible.
        try client(0).fire(.retrying(after: 30))
        drainMain()
        delegate.tabManager.closeTab(at: 0)
        XCTAssertFalse(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString))

        let second = delegate.openMirroredTab(peer: peer, peerTabID: "@7",
                                              peerTabTitle: "build")
        XCTAssertEqual(clients.count, 2, "a new socket, not the stopped one")
        XCTAssertNil(statusText(of: second.tab),
                     "the new mirror opened wearing the dead connection's status")

        try client(1).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")],
                                     edge: nil))
        drainMain()
        XCTAssertEqual(try client(1).sentAttachTargets(), ["%1"])
        try client(1).fire(.live)
        drainMain()
        XCTAssertEqual(try client(1).sentAttachTargets(), ["%1"],
                       "a fresh connection re-attached a stream it had just attached")
    }

    // MARK: - Two tabs on one socket

    /// Stream ids belong to the *connection*, not to a tab. Two controllers
    /// each picking "the lowest id I am not using" both pick 0, and the peer
    /// answers the second `attach` by closing the socket for BOTH tabs
    /// (`RemoteBroker.attach`). Restoring two mirrored tabs from one peer is
    /// exactly how a user reaches it.
    func testTwoMirroredTabsFromOnePeerGetDistinctStreamIds() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@8")
        XCTAssertEqual(clients.count, 1, "one peer, one socket")

        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build"),
                                   peerTab("@8", panes: ["%2"], title: "logs")], edge: nil))
        drainMain()

        let attaches = try client(0).sent.compactMap { message -> (String, UInt8)? in
            if case .attach(let target, let streamId, _, _, _) = message,
               let target { return (target, streamId) }
            return nil
        }
        XCTAssertEqual(attaches.count, 2)
        XCTAssertEqual(Set(attaches.map(\.0)), ["%1", "%2"])
        XCTAssertEqual(Set(attaches.map(\.1)).count, 2,
                       "both mirrors claimed the same stream id on one connection")
    }

    /// And a closed mirror gives its ids back, or the peer's *other* mirrored
    /// tab loses them for the life of the socket.
    func testAClosedMirrorReturnsItsStreamIdsToTheConnection() throws {
        let pool = PeerStreamPool()
        let client = RecordingPeerClient()
        let first = RemoteTabController(client: client, peerTabID: "@7",
                                        paneFactory: FakePaneFactory(), streams: pool)
        first.apply([peerTab("@7", panes: ["%1"], title: "build")])
        XCTAssertEqual(pool.allocatedForTesting, [0])
        first.close()
        XCTAssertTrue(pool.allocatedForTesting.isEmpty)

        let factory = FakePaneFactory()
        let second = RemoteTabController(client: client, peerTabID: "@8",
                                         paneFactory: factory, streams: pool)
        defer { second.close() }
        second.apply([peerTab("@8", panes: ["%2"], title: "logs")])
        XCTAssertEqual(pool.allocatedForTesting, [0])
        XCTAssertEqual(factory.created, ["%2"])
    }

    // MARK: - The status line

    /// The precedence, as a table. A refusal is terminal (`PeerClient` never
    /// retries an auth failure — the peer allows three per 300s), so it is
    /// the only line that explains why nothing will ever happen; a connection
    /// that is down outranks a missing tab, because while it is down "that
    /// tab is no longer on studio" is a claim from a possibly stale push.
    func testTheStatusLinePrecedence() {
        func line(_ state: PeerClient.State?, gone: Bool = false,
                  problem: String? = nil) -> String? {
            RemoteTabHost.statusLine(problem: problem, state: state,
                                     peerTabGone: gone, peerName: "studio")
        }
        XCTAssertNil(line(.live))
        XCTAssertNil(line(nil))
        XCTAssertEqual(line(.connecting), "connecting to studio…")
        XCTAssertEqual(line(.retrying(after: 4)), "reconnecting to studio… (retrying in 4s)")
        XCTAssertEqual(line(.refused("the peer rejected this token")),
                       "studio refused the connection — the peer rejected this token")
        XCTAssertEqual(line(.live, gone: true), "that tab is no longer on studio")
        // A connection that is down outranks the gone line...
        XCTAssertEqual(line(.retrying(after: 1), gone: true),
                       "reconnecting to studio… (retrying in 1s)")
        // ...and a refusal outranks everything a retry would say.
        XCTAssertEqual(line(.refused("no"), gone: true),
                       "studio refused the connection — no")
        // An un-paired peer is not a connection state at all.
        XCTAssertEqual(line(.retrying(after: 1), gone: true, problem: "gone for good"),
                       "gone for good")
    }

    /// The line goes **over** the panes, never instead of them: the peer
    /// replays its ring buffer on re-attach, which only works if the pane —
    /// and its scrollback — is still there.
    func testReconnectingShowsOverPreservedScrollback() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")], edge: nil))
        drainMain()
        let tab = delegate.tabManager.tabs[0]
        let pane = tab.panes[0]

        try client(0).fire(.retrying(after: 8))
        drainMain()
        XCTAssertEqual(statusText(of: tab), "reconnecting to studio… (retrying in 8s)")
        XCTAssertEqual(tab.panes.count, 1)
        XCTAssertTrue(tab.panes[0] === pane, "the pane — and its scrollback — was replaced")
        // `tab.panes` is bookkeeping; being ON SCREEN is the claim. An
        // overlay that took the tab's view over would leave the array intact
        // and show the user a blank rectangle.
        XCTAssertTrue(pane.isDescendant(of: tab.view),
                      "the pane left the view tree; its scrollback went with it")

        try client(0).fire(.live)
        drainMain()
        XCTAssertNil(statusText(of: tab), "a live connection says nothing")
        XCTAssertTrue(tab.panes[0] === pane)
        XCTAssertTrue(pane.isDescendant(of: tab.view))
    }

    // MARK: - "Retry now"

    /// The user sat out a tailscale outage and, when the network came back,
    /// had no way to say "try now" — the strip reported a 30s wait and that
    /// was that.
    ///
    /// Travelled the whole way: a real `PeerConnections` builds the client and
    /// wires the host, the state comes off the connection, and the click is
    /// routed by `hitTest` exactly as AppKit would route it. Calling
    /// `onRetryRequested` directly would pass with the strip still
    /// click-through.
    func testClickingTheReconnectStripRetriesImmediately() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        try client(0).fire(.retrying(after: 30))
        drainMain()
        let tab = delegate.tabManager.tabs[0]
        let strip = try XCTUnwrap(statusStrip(of: tab))
        XCTAssertEqual(strip.retryHint, "Retry now", "the strip has to look clickable")
        XCTAssertEqual(try client(0).retries, 0)

        XCTAssertTrue(click(strip), "the click never reached the strip")

        XCTAssertEqual(try client(0).retries, 1,
                       "the click has to reach the peer connection")
    }

    /// `.connecting` offers it too: the first attempt can sit on a dead path
    /// for a whole TCP timeout, and "try now" is just as useful there.
    func testTheConnectingStripAlsoOffersRetry() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        try client(0).fire(.connecting)
        drainMain()
        let strip = try XCTUnwrap(statusStrip(of: delegate.tabManager.tabs[0]))
        XCTAssertEqual(strip.retryHint, "Retry now")
        XCTAssertTrue(click(strip))
        XCTAssertEqual(try client(0).retries, 1)
    }

    /// **A refusal offers nothing.** The peer's `RemoteAuth` allows three
    /// failures per 300s per host, so a retry button on a bad token is a
    /// button that locks the user out of their own Mac in three clicks. The
    /// strip must stay the click-through report it was — the terminal is
    /// underneath it.
    func testARefusedStripOffersNoRetryAndStaysClickThrough() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        try client(0).fire(.refused("the peer rejected this token"))
        drainMain()
        let strip = try XCTUnwrap(statusStrip(of: delegate.tabManager.tabs[0]))
        XCTAssertNil(strip.retryHint, "a refusal must not look actionable")

        XCTAssertFalse(click(strip), "a refused strip swallowed a click")

        XCTAssertEqual(try client(0).retries, 0,
                       "a refused connection must never be retried")
    }

    /// And it stays refused across a re-render: the state is re-applied on
    /// every reshape, and an offer that came back on the second pass would be
    /// the same lockout arriving a moment later.
    func testARefusalAfterARetryingStripWithdrawsTheOffer() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        try client(0).fire(.retrying(after: 4))
        drainMain()
        XCTAssertNotNil(try XCTUnwrap(
            statusStrip(of: delegate.tabManager.tabs[0])).retryHint)

        try client(0).fire(.refused("no"))
        drainMain()

        let strip = try XCTUnwrap(statusStrip(of: delegate.tabManager.tabs[0]))
        XCTAssertNil(strip.retryHint)
        XCTAssertFalse(click(strip))
    }

    /// The rule on its own, with no window: the two states that offer a retry
    /// and the three that must not.
    func testOnlyAnInProgressConnectionOffersRetry() {
        XCTAssertTrue(RemoteTabHost.offersRetry(state: .connecting))
        XCTAssertTrue(RemoteTabHost.offersRetry(state: .retrying(after: 30)))
        XCTAssertFalse(RemoteTabHost.offersRetry(state: .refused("bad token")))
        XCTAssertFalse(RemoteTabHost.offersRetry(state: .live))
        XCTAssertFalse(RemoteTabHost.offersRetry(state: nil))
        // An un-paired peer has nothing to connect to at all.
        XCTAssertFalse(RemoteTabHost.offersRetry(problem: "no longer paired",
                                                 state: .retrying(after: 1)))
    }

    /// `Tab.setTree` removes every subview of the tab's container, and the
    /// peer reshapes for something as ordinary as a divider move.
    func testTheStatusLineSurvivesAReshape() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")], edge: nil))
        try client(0).fire(.retrying(after: 2))
        drainMain()
        let tab = delegate.tabManager.tabs[0]
        XCTAssertNotNil(statusText(of: tab))

        try client(0).fire(.sessions([peerTab("@7", panes: ["%1", "%2"], title: "build",
                                           layout: .split(sideBySide: true, ratio: 0.5,
                                                          first: .leaf(pane: "%1"),
                                                          second: .leaf(pane: "%2")))],
                                  edge: nil))
        drainMain()
        XCTAssertEqual(tab.panes.count, 2)
        XCTAssertTrue(tab.panes.allSatisfy { $0.isDescendant(of: tab.view) })
        XCTAssertEqual(statusText(of: tab), "reconnecting to studio… (retrying in 2s)")
    }

    // MARK: - Reconnecting

    /// A reconnect replays the handshake and the peer's broker starts with no
    /// streams — but its `sessions` push can be byte-identical to what the
    /// mirror already shows, in which case the differ emits nothing and the
    /// panes would sit attached to nothing forever.
    func testAReconnectionReattachesEveryStream() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        try client(0).fire(.live)
        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")], edge: nil))
        drainMain()
        XCTAssertEqual(try client(0).sentAttachTargets(), ["%1"])

        try client(0).fire(.retrying(after: 1))
        try client(0).fire(.live)
        drainMain()
        XCTAssertEqual(try client(0).sentAttachTargets(), ["%1", "%1"],
                       "the mirror never re-attached; it would render nothing forever")

        // A push identical to what it already shows must not rebuild panes.
        try client(0).fire(.sessions([peerTab("@7", panes: ["%1"], title: "build")], edge: nil))
        drainMain()
        XCTAssertEqual(delegate.tabManager.tabs[0].panes.count, 1)
    }

    /// The FIRST `.live` must not re-attach: there is nothing to re-attach,
    /// and the peer's own push is what builds the panes.
    func testTheFirstLiveDoesNotReattach() throws {
        let delegate = makeDelegate()
        let peer = pairPeer(delegate)
        delegate.restoreMirroredTab(peerID: peer.id.uuidString, peerTabID: "@7")
        try client(0).fire(.live)
        drainMain()
        XCTAssertTrue(try client(0).sentAttaches().isEmpty)
    }

    // MARK: - The controller's own gone report (Task 11's contract, restated)

    /// The brief's floor: the controller reports the disappearance once,
    /// whatever the owner does with it.
    func testAMissingPeerTabLandsInTheGoneState() throws {
        let harness = try Harness()
        var gone = 0
        harness.controller.onPeerTabGone = { gone += 1 }
        harness.controller.apply([])
        harness.controller.apply([])
        XCTAssertEqual(gone, 1)
    }
}
