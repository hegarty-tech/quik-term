import AppKit
import XCTest
import QuikTermControl
import QuikTermMuxShared
@testable import QuikTermCore

/// Task 14: the local UI driving the peer.
///
/// **Why these tests travel the real route.** Task 13 shipped a set of
/// perfectly correct guards that nothing in production ever called, and every
/// test passed because each one poked the unit directly. So each test here
/// starts where the user does — a key event handed to `AppDelegate`'s
/// shortcut handler, the pane strip's own context menu, the tab bar's colour
/// callback, the divider callback the host itself installed — and ends at the
/// bytes the peer would receive.
///
/// **And why they assert a negative.** "A split message was sent" is true of
/// an optimistic implementation too. The rule is that the peer's `sessions`
/// push is the ONLY writer of the local tree, so every test below also pins
/// that the local tab did not change: no pane appeared, none vanished, no
/// title or colour moved. That is the assertion an optimistic implementation
/// fails.
final class RemoteLocalEditRoutingTests: XCTestCase {
    private var delegate: AppDelegate!
    private var client: RecordingPeerClient!
    private var host: RemoteTabHost!
    /// Every cwd the pane factory was asked for, in order.
    private var factoryCwds: [String?] = []

    override func setUp() {
        super.setUp()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { [weak self] cwd in
            // Recorded because it is the only way to see what a new tab
            // inherited: `TabManager.newTab` hands the value to the factory
            // and then forgets it.
            self?.factoryCwds.append(cwd)
            return PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
        })
        delegate.contentView = PanelContentView(tabBar: TabBarView())
        // `persistSession` reads panel thickness, so the LOCAL control cases
        // (an ordinary pane's rename, an ordinary tab's colour) need one.
        delegate.panelController = PanelController(config: .default, thickness: (450, 650))
        delegate.sessionStore = SessionStore(url: base.appendingPathComponent("session.json"))
        delegate.savedTabStore = SavedTabStore(
            url: base.appendingPathComponent("saved-tabs.json"))
        BrowserTabWiringTests.redirectStores(delegate, base: base)
        delegate.wireTabBar(delegate.contentView.tabBar)

        _ = delegate.tabManager.newTab(cwd: "/tmp")     // tab 0: ordinary, local

        client = RecordingPeerClient()
        // The mirrored tab is built exactly as `AppDelegate.openMirroredTab`
        // builds it — same `RemoteTabHost.open`, and a pane factory that runs
        // the same `wirePaneCallbacks` that `makeTerminalPane` runs. Building
        // a real pane needs a live libghostty runtime, which no unit test
        // has; the wiring it would apply is this one call.
        host = RemoteTabHost.open(
            in: delegate.tabManager, client: client, peerName: "studio",
            peerTabID: "@1", peerTabTitle: "build",
            makePane: { [weak delegate] _ in
                let pane = PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
                delegate?.wirePaneCallbacks(pane)
                return pane
            })                                          // tab 1: mirrored
        // The peer's greeting, which every mirror in production has had
        // before a user can touch it. Without it `rename`/`set-color`/
        // `set-ratio` are refused rather than sent — deliberately, since a
        // peer that has not said what it speaks may not speak them at all.
        // `PeerCapabilityGatingTests` is where the ungreeted and older-peer
        // cases are pinned; here the peer is current, as it is in the
        // situation these tests describe.
        host.greetPeer()
    }

    override func tearDown() {
        host?.close()
        host = nil
        client = nil
        delegate = nil
        factoryCwds = []
        super.tearDown()
    }

    // MARK: - Fixtures

    private func peerTab(_ panes: [String], layout: LayoutNode? = nil,
                         title: String = "build", color: String? = nil,
                         styles: [String: PaneStyle] = [:]) -> TabInfo {
        TabInfo(id: "@1", position: 1, title: title, active: true,
                panes: panes.map {
                    PaneInfo(id: $0, name: nil, pwd: "/peer", busy: false,
                             focused: $0 == panes.first, width: 80, height: 24,
                             title: styles[$0]?.title, color: styles[$0]?.color)
                },
                color: color,
                layout: layout ?? .leaf(pane: panes[0]))
    }

    private func splitLayout(_ first: String, _ second: String) -> LayoutNode {
        .split(sideBySide: true, ratio: 0.5,
               first: .leaf(pane: first), second: .leaf(pane: second))
    }

    private var mirroredTab: Tab { delegate.tabManager.tabs[1] }
    private var ordinaryTab: Tab { delegate.tabManager.tabs[0] }

    /// Focuses the mirrored tab after giving it `panes` from the peer.
    private func showMirror(_ panes: [String], layout: LayoutNode? = nil,
                            styles: [String: PaneStyle] = [:]) {
        host.apply([peerTab(panes, layout: layout, styles: styles)])
        delegate.tabManager.select(index: 1)
        XCTAssertTrue(delegate.tabManager.activeTab?.isMirrored == true,
                      "precondition: the mirrored tab is focused")
        client.sent.forEach { _ in }
    }

    private func key(_ chars: String, _ flags: NSEvent.ModifierFlags,
                     keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: keyCode)!
    }

    /// The right-arrow chord, which `AppDelegate.arrowDirection` reads by
    /// key code (123-126), not by character.
    private func rightArrow(_ flags: NSEvent.ModifierFlags) -> NSEvent {
        key("\u{F703}", flags, keyCode: 124)
    }

    // The wire accessors live on `RecordingPeerClient` (PeerTestSupport), so
    // this suite and the controller's share one copy.
    private func sentSplits() -> [(streamId: UInt8, sideBySide: Bool)] {
        client.sentSplits()
    }
    private func sentCloseTabs() -> [String] { client.sentCloseTabTargets() }
    private func sentRenames() -> [(target: String, name: String)] { client.sentRenames() }
    private func sentColors() -> [(target: String, color: String?)] { client.sentColors() }
    private func sentRatios() -> [(target: String, ratio: Double)] { client.sentRatios() }

    // MARK: - cmd+d / cmd+shift+d

    /// The real chord, on a real mirrored tab, all the way to the wire — and
    /// NOT one pane more on screen when it returns.
    func testCmdDOnAMirroredTabAsksThePeerAndBuildsNothingLocally() throws {
        showMirror(["%p1"])
        let stream = try XCTUnwrap(host.controller.streamID(forPeerPane: "%p1"))

        XCTAssertTrue(delegate.handleShortcut(key("d", .command)), "cmd+d is claimed")

        XCTAssertEqual(sentSplits().map(\.streamId), [stream])
        XCTAssertEqual(sentSplits().map(\.sideBySide), [true])
        XCTAssertEqual(mirroredTab.panes.count, 1,
                       "the pane appears when the peer pushes it, not on the keystroke")
    }

    func testCmdShiftDOnAMirroredTabAsksThePeerForAStackedSplit() {
        showMirror(["%p1"])

        XCTAssertTrue(delegate.handleShortcut(key("d", [.command, .shift])))

        XCTAssertEqual(sentSplits().map(\.sideBySide), [false])
        XCTAssertEqual(mirroredTab.panes.count, 1)
    }

    /// The peer's push is what builds the pane — proof that the local tab is
    /// not merely frozen, but genuinely driven from the other end.
    func testTheSplitAppearsWhenThePeerPushesIt() {
        showMirror(["%p1"])
        _ = delegate.handleShortcut(key("d", .command))
        XCTAssertEqual(mirroredTab.panes.count, 1)

        host.apply([peerTab(["%p1", "%p2"], layout: splitLayout("%p1", "%p2"))])

        XCTAssertEqual(mirroredTab.panes.count, 2)
    }

    /// The new route must be a route, not a weakening: an ordinary tab still
    /// splits locally and sends nothing to anyone.
    func testCmdDStillSplitsAnOrdinaryTabLocally() {
        delegate.tabManager.select(index: 0)

        XCTAssertTrue(delegate.handleShortcut(key("d", .command)))

        XCTAssertEqual(ordinaryTab.panes.count, 2, "an ordinary tab still splits here")
        XCTAssertTrue(sentSplits().isEmpty, "and tells no peer about it")
    }

    /// The pre-first-push window: a mirrored tab whose only pane is the
    /// placeholder. There is no peer pane to name, so nothing goes out — and
    /// emphatically nothing is spliced in locally either.
    func testCmdDBeforeTheFirstPushSplitsNothingAnywhere() {
        delegate.tabManager.select(index: 1)
        XCTAssertTrue(mirroredTab.panes[0] is RemoteTabHost.PlaceholderPaneView,
                      "precondition: no push has arrived yet")

        XCTAssertTrue(delegate.handleShortcut(key("d", .command)))

        XCTAssertTrue(sentSplits().isEmpty)
        XCTAssertEqual(mirroredTab.panes.count, 1,
                       "no local pane may be spliced into a mirrored tab")
    }

    // MARK: - cmd+w

    func testCmdWOnASplitMirroredTabAsksThePeerToCloseThatPane() {
        showMirror(["%p1", "%p2"], layout: splitLayout("%p1", "%p2"))
        mirroredTab.activePane = mirroredTab.panes[1]

        XCTAssertTrue(delegate.handleShortcut(key("w", .command)))

        XCTAssertEqual(sentCloseTabs(), ["%p2"],
                       "close-tab with a PANE id closes a pane")
        XCTAssertEqual(mirroredTab.panes.count, 2,
                       "the pane goes when the peer pushes it gone, not on the keystroke")
        XCTAssertEqual(delegate.tabManager.tabs.count, 2, "and the tab stays")
    }

    /// The detach-vs-close line. Closing the LAST pane of a mirror is not a
    /// pane close at all: it is the user closing their view of the peer's
    /// tab, and the peer's shell must keep running.
    func testCmdWOnTheLastMirroredPaneDetachesAndNeverCloses() {
        showMirror(["%p1"])

        XCTAssertTrue(delegate.handleShortcut(key("w", .command)))

        XCTAssertTrue(sentCloseTabs().isEmpty,
                      "a mirror must never close the peer's tab")
        XCTAssertTrue(client.sent.contains { if case .detach = $0 { return true }; return false },
                      "it detaches instead")
        XCTAssertEqual(delegate.tabManager.tabs.count, 1, "the local tab is gone")
    }

    func testCmdWStillClosesAnOrdinaryPaneLocally() {
        delegate.tabManager.select(index: 0)
        _ = delegate.handleShortcut(key("d", .command))
        XCTAssertEqual(ordinaryTab.panes.count, 2)

        XCTAssertTrue(delegate.handleShortcut(key("w", .command)))

        XCTAssertEqual(ordinaryTab.panes.count, 1)
        XCTAssertTrue(sentCloseTabs().isEmpty)
    }

    // MARK: - The surface asking to close itself

    /// The third door onto `closePane`, alongside ⌘W and
    /// `AppControlFacade.close`: ghostty asking for a surface to go away
    /// (the shell exited, or its own close binding fired). Left local, it
    /// mutated a tree the peer alone writes — `RemoteTabHost` still held the
    /// view, so the next `reshape` re-added the pane — and the teardown ran
    /// `remoteSession?.close()`, which detaches WITHOUT notifying, stranding
    /// the stream and its id on the peer for the life of the socket.
    func testASurfaceCloseRequestOnAMirroredPaneAsksThePeer() throws {
        showMirror(["%p1", "%p2"], layout: splitLayout("%p1", "%p2"))
        let surface = try XCTUnwrap(mirroredTab.panes[1].paneSurface)

        delegate.surfaceCloseRequested(surface, processAlive: false)

        XCTAssertEqual(sentCloseTabs(), ["%p2"])
        XCTAssertEqual(mirroredTab.panes.count, 2,
                       "the pane goes when the peer pushes it gone, not on the request")
    }

    /// The one-pane mirror, which the two-pane case above cannot pin. The
    /// guard has to `return` before `TabManager.closePane` is reached at all:
    /// with a single pane that call falls through to `closeTab(at:)`, which
    /// runs `mirror.close()` and tears the user's whole view of the peer's
    /// tab down on what may be nothing more than a close binding aimed at one
    /// pane. Correct by construction today; untested until now.
    func testASurfaceCloseRequestOnTheONLYMirroredPaneAsksThePeerAndKeepsTheTab() throws {
        showMirror(["%p1"])
        let surface = try XCTUnwrap(mirroredTab.panes[0].paneSurface)

        delegate.surfaceCloseRequested(surface, processAlive: false)

        XCTAssertEqual(sentCloseTabs(), ["%p1"])
        XCTAssertEqual(delegate.tabManager.tabs.count, 2,
                       "the local mirror is not torn down behind the user's back")
        XCTAssertEqual(mirroredTab.panes.count, 1,
                       "the pane goes when the peer pushes it gone, not on the request")
        XCTAssertTrue(client.sentDetachStreams().isEmpty,
                      "and nothing detached, because nothing closed the mirror")
    }

    /// **The invariant that matters most in the whole feature.** A mirrored
    /// pane's local process is `quikterm-relay`, not a shell, and it can die
    /// entirely on its own — `RemotePaneSession`'s 4 MB pending-write cap, an
    /// unrecoverable write, a crashed helper. Ghostty then fires the very
    /// same `close_surface` callback the user's close binding fires, so
    /// routing that unconditionally to the peer turns a local helper falling
    /// over into a `close-tab` that destroys someone else's running work on
    /// another machine, silently.
    ///
    /// Travels the real path: a relay connects to the pane's mux socket and
    /// then goes away, which is what drives `detachRelay(notify: true)` →
    /// `RemoteTabController.relayClosed` → `detach`.
    func testARelayDyingOnItsOwnDetachesAndNeverAsksThePeerToClose() throws {
        showMirror(["%p1", "%p2"], layout: splitLayout("%p1", "%p2"))
        let surface = try XCTUnwrap(mirroredTab.panes[1].paneSurface)
        let stream = try XCTUnwrap(host.controller.streamID(forPeerPane: "%p2"))
        let session = try XCTUnwrap(host.controller.sessionForTesting(streamId: stream))

        let sock = connectRelay(session.socketPath)
        waitPumpingMain { session.isRelayConnectedForTesting }
        Darwin.close(sock) // the helper died; nobody asked for this
        waitPumpingMain { host.controller.streamID(forPeerPane: "%p2") == nil }
        XCTAssertNil(host.controller.streamID(forPeerPane: "%p2"),
                     "precondition: the relay's death already detached the stream")

        // Ghostty notices its child is gone and asks for the surface to close.
        delegate.surfaceCloseRequested(surface, processAlive: false)

        XCTAssertTrue(sentCloseTabs().isEmpty,
                      "a dead local relay must never kill the peer's shell")
        XCTAssertEqual(client.sentDetachStreams(), [stream],
                       "the detach the relay's death already sent, and nothing more")
    }

    /// The other half of the same guard: user intent still reaches the peer.
    /// A pane whose relay is alive is one the user pointed at, so ghostty's
    /// close binding on it is a `close-tab` exactly as ⌘W is.
    func testASurfaceCloseRequestOnAPaneWithALiveRelayStillAsksThePeer() throws {
        showMirror(["%p1", "%p2"], layout: splitLayout("%p1", "%p2"))
        let surface = try XCTUnwrap(mirroredTab.panes[1].paneSurface)
        let stream = try XCTUnwrap(host.controller.streamID(forPeerPane: "%p2"))
        let session = try XCTUnwrap(host.controller.sessionForTesting(streamId: stream))

        let sock = connectRelay(session.socketPath)
        defer { Darwin.close(sock) }
        waitPumpingMain { session.isRelayConnectedForTesting }
        XCTAssertTrue(session.isRelayConnectedForTesting, "precondition: the relay is alive")

        delegate.surfaceCloseRequested(surface, processAlive: true)

        XCTAssertEqual(sentCloseTabs(), ["%p2"])
        XCTAssertTrue(client.sentDetachStreams().isEmpty,
                      "asked, not taken: the pane goes when the peer says so")
    }

    /// Connects to a pane's mux socket the way `quikterm-relay` would.
    private func connectRelay(_ path: String) -> Int32 {
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard var addr = UnixSocketAddress.make(path: path) else {
            XCTFail("socket path too long: \(path)")
            return sock
        }
        let rc = UnixSocketAddress.withSockaddr(&addr) {
            Darwin.connect(sock, $0, UnixSocketAddress.size)
        }
        XCTAssertEqual(rc, 0, "connect to \(path)")
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        return sock
    }

    /// Spins the main run loop until `condition` holds or the deadline
    /// passes. Pumping rather than sleeping is load-bearing: the session's
    /// callbacks fire on its own queue and hop to main, so a test that
    /// blocked main would time out on work it was itself preventing. Always
    /// deadline-bounded — no wait here may hang the suite.
    private func waitPumpingMain(_ timeout: TimeInterval = 3,
                                 until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    func testASurfaceCloseRequestOnAnOrdinaryPaneStaysLocal() throws {
        delegate.tabManager.select(index: 0)
        _ = delegate.handleShortcut(key("d", .command))
        XCTAssertEqual(ordinaryTab.panes.count, 2)
        let surface = try XCTUnwrap(ordinaryTab.panes[1].paneSurface)

        delegate.surfaceCloseRequested(surface, processAlive: false)

        XCTAssertEqual(ordinaryTab.panes.count, 1)
        XCTAssertTrue(sentCloseTabs().isEmpty)
    }

    // MARK: - lastCwd is the peer's, and must not be adopted

    /// A mirrored pane is a real ghostty surface being fed the peer's bytes,
    /// so its OSC 7 names a directory on the PEER's disk.
    ///
    /// `Tab.displayTitle` already *claimed* a mirrored tab's `lastCwd` is nil;
    /// nothing enforced it, and both writers happily recorded the peer's path.
    /// That is not cosmetic: `AppControlFacade.newTab` falls back to
    /// `activeTab?.lastCwd`, reachable from a remote `create-tab` with no cwd,
    /// so this Mac would spawn a LOCAL shell in the peer's directory — in a
    /// tab that IS remote-visible, echoing the peer's layout back to a client
    /// holding only THIS Mac's token. `snapshotSession` persists it too.
    func testAMirroredTabNeverRecordsThePeersDirectoryFromOSC7() throws {
        showMirror(["%p1"])
        let surface = try XCTUnwrap(mirroredTab.panes[0].paneSurface)
        mirroredTab.activePane = mirroredTab.panes[0]

        delegate.surfacePwdChanged(surface, pwd: "/Users/peerowner/work/acme-contract")

        XCTAssertNil(mirroredTab.lastCwd,
                     "a mirrored tab's lastCwd is nil — enforced, not assumed")
    }

    /// The second writer. Same path, reached when focus lands on the pane
    /// rather than when the shell reports a directory change.
    func testAMirroredTabNeverRecordsThePeersDirectoryOnFocus() throws {
        showMirror(["%p1"])
        let surface = try XCTUnwrap(mirroredTab.panes[0].paneSurface)
        surface.currentPwd = "/Users/peerowner/work/acme-contract"

        delegate.paneDidFocus(surface)

        XCTAssertNil(mirroredTab.lastCwd)
    }

    /// And an ordinary tab still records its own, or the tab bar would stop
    /// showing directory names at all.
    func testAnOrdinaryTabStillRecordsItsOwnDirectory() throws {
        delegate.tabManager.select(index: 0)
        let surface = try XCTUnwrap(ordinaryTab.panes[0].paneSurface)
        ordinaryTab.activePane = ordinaryTab.panes[0]

        delegate.surfacePwdChanged(surface, pwd: "/usr/local")

        XCTAssertEqual(ordinaryTab.lastCwd, "/usr/local")
    }

    // MARK: - title is the peer's, and must not be overwritten by its shell

    /// The peer label, clobbered by the peer's own shell.
    ///
    /// `RemoteTabHost` writes "<peer> · <the peer's tab title>" into
    /// `Tab.title`, and `Tab.displayTitle` returns it verbatim for a mirrored
    /// tab — that string is the ONLY thing marking the tab as another
    /// machine's. But a mirrored pane is a real ghostty surface being fed the
    /// peer's bytes, so the peer's shell emits OSC 0/2 straight into
    /// `surfaceTitleChanged`, which wrote `Tab.title` with no mirror guard at
    /// all. One `cd` on the peer and the tab read "~/work", indistinguishable
    /// from a local tab.
    ///
    /// The same class of defect as the two `lastCwd` writers above — a guarded
    /// verb whose sibling entry point was left open — on the very field their
    /// invariant is stated in terms of.
    func testAMirroredTabsPeerLabelSurvivesThePeersShellTitle() throws {
        showMirror(["%p1"])
        let surface = try XCTUnwrap(mirroredTab.panes[0].paneSurface)
        mirroredTab.activePane = mirroredTab.panes[0]
        XCTAssertEqual(mirroredTab.displayTitle, "studio · build",
                       "precondition: the peer label is what the tab bar shows")

        delegate.surfaceTitleChanged(surface, title: "~/work")

        XCTAssertEqual(mirroredTab.title, "studio · build",
                       "a mirrored tab's title is the peer's, not its shell's")
        XCTAssertEqual(mirroredTab.displayTitle, "studio · build",
                       "so the tab bar still says which machine this is")
    }

    /// And the peer stays the sole writer: a push after the shell title
    /// arrived still lands, so the guard drops the write rather than freezing
    /// the field.
    func testThePeerCanStillRetitleAMirroredTabAfterItsShellSpoke() throws {
        showMirror(["%p1"])
        let surface = try XCTUnwrap(mirroredTab.panes[0].paneSurface)
        mirroredTab.activePane = mirroredTab.panes[0]
        delegate.surfaceTitleChanged(surface, title: "~/work")

        host.apply([peerTab(["%p1"], title: "deploy")])

        XCTAssertEqual(mirroredTab.displayTitle, "studio · deploy")
    }

    /// An ordinary tab still takes its shell's title, or `displayTitle`'s
    /// "user@host: ~/work" salvage — the fallback for shells with no OSC 7 —
    /// would have nothing to salvage from.
    func testAnOrdinaryTabStillTakesItsShellTitle() throws {
        delegate.tabManager.select(index: 0)
        let surface = try XCTUnwrap(ordinaryTab.panes[0].paneSurface)
        ordinaryTab.activePane = ordinaryTab.panes[0]

        delegate.surfaceTitleChanged(surface, title: "bill@laptop: ~/src")

        XCTAssertEqual(ordinaryTab.title, "bill@laptop: ~/src")
    }

    // MARK: - a file clicked in a mirrored pane belongs to the peer

    /// cmd+click on a bare word resolves it to a path via the pane's cwd —
    /// `currentPwd` on a mirrored pane, real and peer-reported (see the
    /// `lastCwd` tests above for why that's a *different*, unguarded field).
    /// This Mac's opener must not act on a path it only knows because the
    /// PEER's shell printed it: `/Users/me/notes.md` can exist on both
    /// machines, and this Mac showing its own copy while the user believes
    /// they opened the peer's is exactly the silent-wrong-machine failure
    /// `ensureFileBrowser`'s own `onOpenFile` guard exists to prevent.
    func testAMirroredPanesClickedFileIsRefusedRatherThanOpenedHere() throws {
        showMirror(["%p1"])
        var opened: [URL] = []
        delegate.openExternallyOverride = { opened.append($0) }
        let container = try XCTUnwrap(mirroredTab.panes[0] as? PaneContainer)

        container.surface.onOpenFile?(URL(fileURLWithPath: "/tmp/whatever.txt"))

        XCTAssertTrue(opened.isEmpty,
                      "a mirrored pane's clicked file must not open on this Mac")
    }

    /// The guard is scoped to mirrored panes only — an ordinary pane's
    /// cmd+click still opens exactly as before.
    ///
    /// `wirePaneCallbacks` is called here explicitly: this fixture's ordinary
    /// tab (unlike the mirrored one built in `setUp`) comes from the bare
    /// `viewFactory` closure `TabManager` was given, which — like
    /// `TabManager`'s real callers — does not wire pane callbacks itself;
    /// `AppDelegate.makeTerminalPane` does that in production.
    func testAnOrdinaryPanesClickedFileStillOpensHere() throws {
        delegate.tabManager.select(index: 0)
        var opened: [URL] = []
        delegate.openExternallyOverride = { opened.append($0) }
        let container = try XCTUnwrap(ordinaryTab.panes[0] as? PaneContainer)
        delegate.wirePaneCallbacks(container)
        let url = URL(fileURLWithPath: "/tmp/whatever.txt")

        container.surface.onOpenFile?(url)

        XCTAssertEqual(opened, [url])
    }

    /// The other door to the same file: a `file:` URL ghostty's own link
    /// detection (or an OSC 8 hyperlink) found in a mirrored pane's output.
    /// Same peer-vs-this-Mac risk as the cmd+click case, so the same refusal.
    func testAFileURLClickedInAMirroredPaneIsRefusedRatherThanOpenedHere() throws {
        showMirror(["%p1"])
        var opened: [URL] = []
        delegate.openExternallyOverride = { opened.append($0) }
        let surface = try XCTUnwrap(mirroredTab.panes[0].paneSurface)

        delegate.surfaceOpenURL(surface, url: "file:///tmp/whatever.txt")

        XCTAssertTrue(opened.isEmpty,
                      "a mirrored pane's file: link must not open on this Mac")
    }

    /// `http`/`https` are machine-independent — the peer's link and this
    /// Mac's link mean the same page either way — so those still open from a
    /// mirrored pane exactly as they do from a local one. Only `file:` is
    /// refused.
    func testAnHTTPLinkClickedInAMirroredPaneStillOpensHere() throws {
        showMirror(["%p1"])
        var opened: [URL] = []
        delegate.openExternallyOverride = { opened.append($0) }
        let surface = try XCTUnwrap(mirroredTab.panes[0].paneSurface)

        delegate.surfaceOpenURL(surface, url: "https://example.com")

        XCTAssertEqual(opened, [URL(string: "https://example.com")],
                       "http(s) is machine-independent and must not be refused")
    }

    // MARK: - a new tab must never inherit the peer's directory

    /// `AppControlFacade.newTab` was belted against this (`inheritableCwd`)
    /// because a remote `create-tab` could reach it. The four LOCAL doors —
    /// ⌘T, the tab bar's +, ghostty's own new-tab binding, and the split path
    /// — each went on reading `activeTab?.lastCwd` raw, and were safe only
    /// because the `lastCwd` writers happen to leave a mirror's nil.
    ///
    /// So `lastCwd` is forced here, which is precisely the condition a belt
    /// is for: the test asserts the door is shut, not that the invariant
    /// upstream of it currently holds.
    func testNewTabChordsNeverInheritAMirroredTabsDirectory() throws {
        showMirror(["%p1"])
        mirroredTab.lastCwd = "/Users/peerowner/work/acme-contract"
        factoryCwds.removeAll()

        _ = delegate.handleShortcut(key("t", .command))
        delegate.newTabRequested()                       // ghostty's own binding
        delegate.contentView.tabBar.onNewTab?()          // the bar's +

        XCTAssertEqual(factoryCwds.count, 3, "all three doors opened a tab")
        XCTAssertTrue(factoryCwds.allSatisfy { $0 == nil },
                      "a local shell was started in the peer's directory: \(factoryCwds)")
    }

    /// And an ordinary tab still hands its directory on, or ⌘T would stop
    /// opening where you were.
    func testANewTabStillInheritsAnOrdinaryTabsDirectory() {
        delegate.tabManager.select(index: 0)
        ordinaryTab.lastCwd = "/usr/local"
        factoryCwds.removeAll()

        _ = delegate.handleShortcut(key("t", .command))

        XCTAssertEqual(factoryCwds, ["/usr/local"])
    }

    // MARK: - Rename

    /// The pane strip's own "Rename…" item is wired for a mirrored pane
    /// (`wirePaneCallbacks` is what `makeTerminalPane` applies), and the
    /// rename it produces goes to the peer instead of to the pane.
    ///
    /// The prompt itself is a modal `NSAlert`, which no unit test can drive,
    /// so the route is travelled to `applyPaneRename` — the first line after
    /// the modal returns — and the wiring above it is asserted separately.
    func testAMirroredPaneRenameGoesToThePeerAndNotToThePane() throws {
        showMirror(["%p1"])
        let pane = try XCTUnwrap(mirroredTab.panes[0] as? PaneContainer)
        XCTAssertNotNil(pane.onRenameRequested, "the strip's Rename… reaches the app")

        delegate.applyPaneRename(pane, name: "build")

        XCTAssertEqual(sentRenames().map(\.target), ["%p1"])
        XCTAssertEqual(sentRenames().map(\.name), ["build"])
        XCTAssertNil(pane.customTitle,
                     "the title changes when the peer pushes it, not before")
    }

    /// Blank means "back to the working directory". It still has to reach the
    /// peer — silently doing nothing would leave the old title in place.
    func testClearingAMirroredPaneTitleStillReachesThePeer() throws {
        showMirror(["%p1"], styles: ["%p1": PaneStyle(title: "old", color: nil)])
        let pane = try XCTUnwrap(mirroredTab.panes[0] as? PaneContainer)

        delegate.applyPaneRename(pane, name: nil)

        XCTAssertEqual(sentRenames().map(\.name), [""])
        XCTAssertEqual(pane.customTitle, "old", "still the peer's title until it says otherwise")
    }

    func testAnOrdinaryPaneRenameStaysLocal() throws {
        delegate.tabManager.select(index: 0)
        let pane = try XCTUnwrap(ordinaryTab.panes[0] as? PaneContainer)

        delegate.applyPaneRename(pane, name: "local")

        XCTAssertEqual(pane.customTitle, "local")
        XCTAssertTrue(sentRenames().isEmpty)
    }

    // MARK: - Colour

    /// Driven through the pane strip's real context menu, because that is the
    /// only way a pane colour is ever picked — and because the strip used to
    /// set `container.color` itself before telling anyone, which is exactly
    /// the optimistic write this task forbids.
    func testAMirroredPaneColourGoesToThePeerAndNotToThePane() throws {
        showMirror(["%p1"])
        let pane = try XCTUnwrap(mirroredTab.panes[0] as? PaneContainer)

        pick("Green", in: pane.titleBarContextMenu())

        XCTAssertEqual(sentColors().map(\.target), ["%p1"])
        XCTAssertEqual(sentColors().map(\.color), ["green"])
        XCTAssertNil(pane.color, "the colour changes when the peer pushes it, not before")
    }

    func testClearingAMirroredPaneColourReachesThePeer() throws {
        showMirror(["%p1"], styles: ["%p1": PaneStyle(title: nil, color: "red")])
        let pane = try XCTUnwrap(mirroredTab.panes[0] as? PaneContainer)
        XCTAssertEqual(pane.color, .red, "precondition: the peer coloured it")

        pick("No Color", in: pane.titleBarContextMenu())

        XCTAssertTrue(client.sent.contains(.setColor(target: "%p1", color: nil)))
        XCTAssertEqual(pane.color, .red, "still the peer's colour until it says otherwise")
    }

    func testAnOrdinaryPaneColourStaysLocal() throws {
        delegate.tabManager.select(index: 0)
        let pane = try XCTUnwrap(ordinaryTab.panes[0] as? PaneContainer)

        pick("Blue", in: pane.titleBarContextMenu())

        XCTAssertEqual(pane.color, .blue)
        XCTAssertTrue(sentColors().isEmpty)
    }

    /// The tab bar's colour picker, on a mirrored tab: the tab's colour is
    /// the peer's too.
    func testAMirroredTabColourGoesToThePeerAndNotToTheTab() {
        showMirror(["%p1"])

        delegate.contentView.tabBar.onSetColor?(1, .purple)

        XCTAssertEqual(sentColors().map(\.target), ["@1"])
        XCTAssertEqual(sentColors().map(\.color), ["purple"])
        XCTAssertNil(mirroredTab.color)
    }

    func testAnOrdinaryTabColourStaysLocal() {
        delegate.contentView.tabBar.onSetColor?(0, .orange)

        XCTAssertEqual(ordinaryTab.color, .orange)
        XCTAssertTrue(sentColors().isEmpty)
    }

    // MARK: - Divider drags

    /// The divider callback is installed by the host on the tree the host
    /// itself built, so this fires the same closure a finished drag fires.
    func testADividerDragEndAsksThePeerForTheRatio() throws {
        showMirror(["%p1", "%p2"], layout: splitLayout("%p1", "%p2"))
        let split = try XCTUnwrap(mirroredTab.panes[0].superview as? PaneSplitView)
        split.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        split.adjustSubviews()
        split.setPosition(100, ofDividerAt: 0)
        let expected = Double(split.dividerPosition / split.totalExtent)
        XCTAssertNotEqual(expected, 0.5, accuracy: 0.001,
                          "precondition: the divider actually moved")
        XCTAssertTrue(sentRatios().isEmpty, "nothing goes out during the drag")

        let onDragEnd = try XCTUnwrap(split.onDividerDragEnd,
                                      "the host wires every split it builds")
        onDragEnd(split)

        XCTAssertEqual(sentRatios().map(\.target), ["%p1"])
        XCTAssertEqual(sentRatios().first?.ratio ?? -1, expected, accuracy: 0.001)
        XCTAssertEqual(split.dividerPosition, 100, accuracy: 0.5,
                       "the divider is not moved again locally")
    }

    /// `set-ratio` names a pane and the peer reads it as that pane's own
    /// share, so a divider whose LEADING child is a nested split has to be
    /// expressed from the trailing side — as the complement.
    func testADividerWhoseLeadingChildIsASplitIsSentFromTheTrailingSide() throws {
        let nested = LayoutNode.split(
            sideBySide: false, ratio: 0.5,
            first: .split(sideBySide: true, ratio: 0.5,
                          first: .leaf(pane: "%p1"), second: .leaf(pane: "%p2")),
            second: .leaf(pane: "%p3"))
        showMirror(["%p1", "%p2", "%p3"], layout: nested)
        let outer = try XCTUnwrap(mirroredTab.panes[2].superview as? PaneSplitView)
        outer.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
        outer.adjustSubviews()
        outer.setPosition(300, ofDividerAt: 0)

        try XCTUnwrap(outer.onDividerDragEnd)(outer)

        XCTAssertEqual(sentRatios().map(\.target), ["%p3"],
                       "named from the side that is a pane")
        XCTAssertEqual(sentRatios().first?.ratio ?? -1, 0.25, accuracy: 0.01,
                       "the trailing pane's own share")
    }

    /// An ordinary tab's splits have no peer to tell, and wiring them anyway
    /// would be a retain cycle waiting to happen.
    func testAnOrdinaryTabsDividerTellsNobody() {
        delegate.tabManager.select(index: 0)
        _ = delegate.handleShortcut(key("d", .command))
        let split = ordinaryTab.panes[0].superview as? PaneSplitView
        XCTAssertNil(split?.onDividerDragEnd)
    }

    // MARK: - Divider KEYBOARD shortcuts

    /// cmd+ctrl+arrow moved the divider by calling `setPosition` straight on
    /// the mirrored `PaneSplitView` — no message, so the local tree silently
    /// diverged from the peer until some unrelated push repainted it. The
    /// same divider, the same rule as a drag: name it on the wire and wait.
    func testCmdCtrlArrowOnAMirroredTabAsksThePeerAndDoesNotMoveTheDivider() throws {
        sizeMirror()
        showMirror(["%p1", "%p2"], layout: splitLayout("%p1", "%p2"))
        let split = try XCTUnwrap(mirroredTab.panes[0].superview as? PaneSplitView)
        split.setPosition(split.totalExtent / 2, ofDividerAt: 0)
        mirroredTab.activePane = mirroredTab.panes[0]
        let extent = split.totalExtent
        let before = split.dividerPosition
        XCTAssertGreaterThan(extent, 0, "precondition: the split has a size")

        XCTAssertTrue(delegate.handleShortcut(rightArrow([.command, .control])))

        XCTAssertEqual(sentRatios().map(\.target), ["%p1"])
        XCTAssertEqual(sentRatios().first?.ratio ?? -1,
                       Double((before + AppDelegate.dividerKeyStep) / extent),
                       accuracy: 0.001)
        XCTAssertEqual(split.dividerPosition, before, accuracy: 0.5,
                       "the divider moves where the peer puts it, not on the keystroke")
    }

    /// cmd+ctrl+= walks the whole tree, so it becomes one `set-ratio` per
    /// divider this protocol can name — the same addressability rule a drag
    /// obeys, applied to every split at once instead of one.
    func testCmdCtrlEqualsOnAMirroredTabAsksThePeerForEveryNameableDivider() throws {
        sizeMirror()
        let nested = LayoutNode.split(
            sideBySide: true, ratio: 0.7,
            first: .leaf(pane: "%p1"),
            second: .split(sideBySide: false, ratio: 0.3,
                           first: .leaf(pane: "%p2"), second: .leaf(pane: "%p3")))
        showMirror(["%p1", "%p2", "%p3"], layout: nested)
        let outer = try XCTUnwrap(mirroredTab.panes[0].superview as? PaneSplitView)
        let inner = try XCTUnwrap(mirroredTab.panes[1].superview as? PaneSplitView)
        let before = (outer.dividerPosition, inner.dividerPosition)
        XCTAssertNotEqual(before.0 / outer.totalExtent, 0.5, accuracy: 0.01,
                          "precondition: the dividers are not already equal")

        XCTAssertTrue(delegate.handleShortcut(key("=", [.command, .control])))

        XCTAssertEqual(sentRatios().map(\.target), ["%p1", "%p2"])
        XCTAssertEqual(Set(sentRatios().map { $0.ratio }), [0.5])
        XCTAssertEqual(outer.dividerPosition, before.0, accuracy: 0.5,
                       "no divider moves on the keystroke")
        XCTAssertEqual(inner.dividerPosition, before.1, accuracy: 0.5)
    }

    func testDividerShortcutsStillMoveAnOrdinaryTabsSplitsLocally() throws {
        delegate.tabManager.select(index: 0)
        _ = delegate.handleShortcut(key("d", .command))
        let split = try XCTUnwrap(ordinaryTab.panes[0].superview as? PaneSplitView)
        split.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        split.adjustSubviews()
        split.setPosition(200, ofDividerAt: 0)

        XCTAssertTrue(delegate.handleShortcut(rightArrow([.command, .control])))
        XCTAssertEqual(split.dividerPosition, 200 + AppDelegate.dividerKeyStep, accuracy: 0.5)

        XCTAssertTrue(delegate.handleShortcut(key("=", [.command, .control])))
        XCTAssertEqual(split.dividerPosition, 200, accuracy: 0.5)
        XCTAssertTrue(sentRatios().isEmpty, "and tells no peer about it")
    }

    // MARK: - cmd+shift+s

    /// `customName` WINS over `Tab.title`, and the mirror only ever writes
    /// `title` — so saving a mirrored tab masked the peer's own title for
    /// good, with no way back short of clearing it by hand. And the snapshot
    /// records mirrored panes as local cwd leaves, which `SavedTab` has no
    /// field able to mark, so restoring one hands the user LOCAL shells where
    /// they expected their peer's.
    ///
    /// Refused, following `AppControlFacade.saveCurrentTab`'s existing
    /// browser precedent, and refused at the KEYBOARD too — the CLI already
    /// refuses, and the two paths diverging is the whole finding.
    func testCmdShiftSOnAMirroredTabOpensNoFormAndMasksNothing() {
        showMirror(["%p1"])

        XCTAssertTrue(delegate.handleShortcut(key("s", [.command, .shift])),
                      "the chord is still claimed")

        XCTAssertNil(delegate.commandPalette,
                     "no save form for a tab the saved format cannot represent")
        XCTAssertNil(mirroredTab.customName,
                     "nothing may mask the peer's own title locally")
        XCTAssertTrue(delegate.savedTabs.isEmpty)
    }

    /// The write itself, which the palette's form and the facade both reach.
    func testSavingAMirroredTabIsRefusedAtTheWriteToo() {
        showMirror(["%p1"])

        delegate.saveActiveTab(named: "build")

        XCTAssertNil(mirroredTab.customName)
        XCTAssertTrue(delegate.savedTabs.isEmpty,
                      "a mirror cannot be stored as local cwd leaves")
    }

    func testCmdShiftSStillOpensTheFormOnAnOrdinaryTab() {
        delegate.tabManager.select(index: 0)

        XCTAssertTrue(delegate.handleShortcut(key("s", [.command, .shift])))

        XCTAssertNotNil(delegate.commandPalette, "the ordinary case is untouched")
    }

    func testSavingAnOrdinaryTabStillWorks() {
        delegate.tabManager.select(index: 0)

        delegate.saveActiveTab(named: "work")

        XCTAssertEqual(ordinaryTab.customName, "work")
        XCTAssertEqual(delegate.savedTabs.map(\.name), ["work"])
    }

    // MARK: - A paste or a drop into a mirrored pane

    /// **The door, wired to something.** `GhosttySurfaceView` cannot reach a
    /// transport by itself — the mirror belongs to the tab — so it asks the app
    /// layer, and this is the hop that has to exist. A delegate method that
    /// resolved to nothing would leave every paste refusing with a sentence and
    /// no test anywhere the wiser.
    func testPastingIntoAMirroredPaneReachesThatTabsPeer() throws {
        showMirror(["%p1"])
        let surface = try XCTUnwrap(mirroredTab.panes.first?.paneSurface)
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-paste-\(UUID().uuidString).png")
        try Data("a screenshot\n".utf8).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }

        delegate.surfaceSendFilesToPeer(surface, paths: [file.path]) { _ in }

        let puts = client.sent.compactMap { message -> String? in
            if case .fsPut(_, let name, _) = message { return name }
            return nil
        }
        XCTAssertEqual(puts, [file.lastPathComponent],
                       "the bytes go to the peer this tab mirrors")
    }

    /// An ordinary pane has no peer, and the answer is a **refusal** — never a
    /// quiet fall-through to the local path, which is the whole bug.
    func testPastingIntoAnOrdinaryPaneIsRefusedRatherThanSentAnywhere() throws {
        delegate.tabManager.select(index: 0)
        let surface = try XCTUnwrap(ordinaryTab.panes.first?.paneSurface)
        var results: [PeerDropResult] = []

        delegate.surfaceSendFilesToPeer(surface, paths: ["/tmp/whatever.png"]) {
            results.append($0)
        }

        guard case .failed(let reason) = results.first else {
            return XCTFail("a pane with no peer must be refused, got \(results)")
        }
        XCTAssertTrue(reason.contains("no longer mirroring"), reason)
        XCTAssertTrue(client.sent.allSatisfy { if case .fsPut = $0 { return false }; return true })
    }

    /// The name in the sentences a user reads comes from the tab's own mirror.
    func testTheSurfaceCanNameThePeerItBelongsTo() throws {
        showMirror(["%p1"])

        XCTAssertEqual(
            delegate.surfacePeerName(try XCTUnwrap(mirroredTab.panes.first?.paneSurface)),
            "studio")
        XCTAssertNil(
            delegate.surfacePeerName(try XCTUnwrap(ordinaryTab.panes.first?.paneSurface)))
    }

    // MARK: - Helpers

    /// Gives the mirrored tab's view a real size BEFORE the push that builds
    /// its tree: `Tab.setTree` frames the root at `view.bounds`, so without
    /// this every split has zero extent and no ratio can be computed at all.
    private func sizeMirror() {
        mirroredTab.view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    /// Picks a colour from a real `TabColorMenu`, the way a click does.
    private func pick(_ title: String, in menu: NSMenu) {
        guard let item = menu.items.first(where: { $0.title == title }) else {
            return XCTFail("no \(title) item in \(menu.items.map(\.title))")
        }
        _ = item.target?.perform(item.action, with: item)
    }
}
