import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// `RemoteTabHost` is where a mirror plan becomes AppKit: pane views, a split
/// tree, a tab title — and the `remoteKind` marker that keeps another
/// machine's shells off this Mac's own remote wire.
final class RemoteTabHostTests: XCTestCase {
    private var client: RecordingPeerClient!
    private var manager: TabManager!
    private var host: RemoteTabHost!
    /// Socket paths handed to the pane factory, keyed by creation order —
    /// proof that the pane really is built from the session's socket.
    private var socketPaths: [String] = []

    override func setUp() {
        super.setUp()
        client = RecordingPeerClient()
        manager = TabManager(viewFactory: { _ in NSView() })
        socketPaths = []
        host = RemoteTabHost.open(
            in: manager, client: client, peerName: "studio",
            peerTabID: "@1", peerTabTitle: "build",
            makePane: { [weak self] socketPath in
                self?.socketPaths.append(socketPath)
                return PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
            })
    }

    override func tearDown() {
        host?.close()
        host = nil
        manager = nil
        client = nil
        super.tearDown()
    }

    private func tab(_ panes: [String], layout: LayoutNode? = nil,
                     title: String = "build", color: String? = nil) -> TabInfo {
        TabInfo(id: "@1", position: 1, title: title, active: true,
                panes: panes.map {
                    PaneInfo(id: $0, name: nil, pwd: "/tmp", busy: false,
                             focused: $0 == panes.first, width: 80, height: 24)
                },
                color: color,
                layout: layout ?? .leaf(pane: panes[0]))
    }

    private var liveTab: Tab { manager.tabs[0] }

    // MARK: - The security marker (Task 12's inert filter, made live)

    /// The end-to-end version of Task 12's filter test, which could only use
    /// a hand-built `TabInfo`. Nothing set `kind` before this task, so the
    /// filter — a real security boundary — did nothing on real data: this Mac
    /// would have relayed ANOTHER machine's shells to anything holding this
    /// Mac's token, laundering a credential the peer's owner never granted
    /// here.
    func testAMirroredTabIsMarkedRemoteAndHiddenFromThisMacsRemotes() {
        host.apply([tab(["%1"])])
        _ = manager.newTab(cwd: "/tmp")   // an ordinary local tab alongside it

        let facade = makeFacade()
        let all = facade.listTabs()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[0].kind, TabInfo.remoteKind)
        XCTAssertNil(all[1].kind, "an ordinary terminal tab is unmarked")

        let visible = RemoteBroker.remoteVisibleTabs(all)
        XCTAssertEqual(visible.map(\.id), [all[1].id],
                       "the mirrored tab must not reach a remote client")
    }

    /// The same tab is still fully visible to the LOCAL CLI: `quikterm list`
    /// goes through `ControlRouter`, which calls `listTabs()` directly and
    /// never through the broker's filter. Hiding it there would be a
    /// regression, not extra safety — it is this user's own tab, on their own
    /// machine.
    func testTheLocalListStillShowsAMirroredTab() {
        host.apply([tab(["%1"])])
        let router = ControlRouter(facade: makeFacade(), scheduler: ManualScheduler())
        var listed: [TabInfo] = []
        let done = expectation(description: "list")
        router.handle(line: #"{"v":1,"cmd":"list"}"#) { response in
            listed = response.data?.tabs ?? []
            done.fulfill()
        }
        wait(for: [done], timeout: 2.0)
        XCTAssertEqual(listed.map(\.kind), [TabInfo.remoteKind])
    }

    /// The moment the marker matters most: a mirrored tab exists from the
    /// instant the user picks a peer tab, which is strictly BEFORE the peer
    /// has answered with any pane at all. A marker derived from the panes
    /// would read "ordinary terminal tab" for that whole window.
    func testATabWithNoPeerPanesYetIsAlreadyHidden() {
        XCTAssertTrue(liveTab.isMirrored)
        XCTAssertEqual(makeFacade().listTabs().first?.kind, TabInfo.remoteKind)
        XCTAssertTrue(RemoteBroker.remoteVisibleTabs(makeFacade().listTabs()).isEmpty)
    }

    /// **The signature of a mirror that was never fed**, pinned here because
    /// it was misread once and cost an investigation.
    ///
    /// A blank mirrored tab was reported as showing "one of the peer's two
    /// panes, and that pane had no cwd" — which sounds like a layout fault
    /// downstream of `apply`, panes built and then half-placed. It is not.
    /// A mirror that has received nothing has no peer pane at all: what
    /// `quikterm list` reports is the `PlaceholderPaneView` the tab was born
    /// with, and a placeholder has no `paneSurface`, so it has no cwd and can
    /// never print a byte. One pane, no cwd, is what *zero* mirrored panes
    /// looks like from the outside.
    ///
    /// The corollary that settles it: no pane means no `RemotePaneSession`,
    /// so a tab in this state owns no `qtpeer-*.sock` at all — any that are
    /// lying around belong to something else.
    func testAMirrorWithNoPushShowsOnePlaceholderPaneWithNoCwd() throws {
        XCTAssertEqual(liveTab.panes.count, 1)
        XCTAssertTrue(liveTab.panes[0] is RemoteTabHost.PlaceholderPaneView)
        XCTAssertTrue(socketPaths.isEmpty, "no peer pane means no peer socket")
        XCTAssertNil(host.controller.streamID(forPeerPane: "%1"))

        let listed = try XCTUnwrap(makeFacade().listTabs().first)
        XCTAssertEqual(listed.panes.count, 1)
        XCTAssertNil(listed.panes[0].pwd, "the placeholder has no cwd — nothing renders")
    }

    // MARK: - Building the tab

    func testAPeerPaneBecomesAPaneBuiltFromItsSocket() throws {
        host.apply([tab(["%1"])])

        XCTAssertEqual(liveTab.panes.count, 1)
        XCTAssertEqual(socketPaths.count, 1)
        let socketPath = try XCTUnwrap(socketPaths.first)
        XCTAssertEqual(host.controller.streamID(forPeerPane: "%1"), 0)
        XCTAssertEqual(host.controller.sessionForTesting(streamId: 0)?.socketPath,
                       socketPath,
                       "the pane must render the session's own socket")
        XCTAssertFalse(liveTab.panes[0] is RemoteTabHost.PlaceholderPaneView,
                       "the placeholder is replaced by the peer's first push")
        XCTAssertTrue(liveTab.view.subviews.first === liveTab.panes[0])
    }

    /// The pane the factory actually built must *be* a mirror — not merely a
    /// surface rendering the peer's bytes.
    ///
    /// This is deliberately asserted on the BUILT surface, reached through
    /// the real path (`controller.apply` → `host.createPane` → the pane
    /// factory), rather than on a hand-constructed view. The bug this pins
    /// had every unit correct and nothing connecting them: `foregroundSource`
    /// knew the mirror rule, `deinit` knew to detach, and `remoteSession` was
    /// assigned nowhere in `Sources/`, so a real mirrored pane reported the
    /// RELAY HELPER as its foreground process and never detached. A test
    /// against a view whose `remoteSession` the test itself set could not
    /// have caught it.
    func testTheBuiltPaneIsActuallyAMirror() throws {
        host.apply([tab(["%1"])])

        let surface = try XCTUnwrap(liveTab.panes[0].paneSurface)
        let session = try XCTUnwrap(host.controller.sessionForTesting(streamId: 0))
        XCTAssertTrue(surface.remoteSession === session,
                      "the pane's surface must hold the session, not just its path")
        XCTAssertEqual(surface.foregroundSource, .mirror,
                       "otherwise it falls through to libghostty and names the relay helper")
        XCTAssertNil(surface.foregroundProcessID)
        XCTAssertNil(surface.foregroundCommand)
        XCTAssertNil(surface.muxSession, "a mirror has no local pty")
    }

    func testASplitPushBuildsBothPanesUnderASplitView() {
        host.apply([tab(["%1", "%2"],
                        layout: .split(sideBySide: true, ratio: 0.5,
                                       first: .leaf(pane: "%1"),
                                       second: .leaf(pane: "%2")))])

        XCTAssertEqual(liveTab.panes.count, 2)
        let root = liveTab.view.subviews.first as? PaneSplitView
        XCTAssertNotNil(root)
        XCTAssertEqual(root?.arrangedSubviews.count, 2)
        XCTAssertTrue(root?.arrangedSubviews[0] === liveTab.panes[0])
        XCTAssertTrue(root?.arrangedSubviews[1] === liveTab.panes[1])
    }

    /// `reshape` can name a pane the 16-stream cap turned away, so the
    /// factory must tolerate an unknown leaf rather than trapping. The known
    /// side still renders — dropping the whole push, or force-unwrapping,
    /// would lose a tab the user can see no reason for.
    func testALeafNamingAnUnbuiltPaneCollapsesToTheKnownSide() {
        host.apply([tab(["%1"])])
        host.reshape(layout: .split(sideBySide: false, ratio: 0.5,
                                    first: .leaf(pane: "%1"),
                                    second: .leaf(pane: "%99")))

        XCTAssertEqual(liveTab.panes.count, 1)
        XCTAssertTrue(liveTab.view.subviews.first === liveTab.panes[0])
    }

    /// And a tree with nothing known in it at all leaves the tab alone
    /// instead of blanking it.
    func testATreeOfOnlyUnknownPanesLeavesTheTabUntouched() {
        host.apply([tab(["%1"])])
        let pane = liveTab.panes[0]
        host.reshape(layout: .split(sideBySide: true, ratio: 0.5,
                                    first: .leaf(pane: "%98"),
                                    second: .leaf(pane: "%99")))

        XCTAssertEqual(liveTab.panes.count, 1)
        XCTAssertTrue(liveTab.panes[0] === pane)
    }

    /// A pane the peer dropped leaves the tab even when the push that
    /// dropped it describes no tree (nothing left to describe).
    func testAPaneThePeerDroppedLeavesTheTab() {
        host.apply([tab(["%1", "%2"],
                        layout: .split(sideBySide: true, ratio: 0.5,
                                       first: .leaf(pane: "%1"),
                                       second: .leaf(pane: "%2")))])
        let survivor = liveTab.panes[1]
        host.apply([tab(["%2"], layout: .leaf(pane: "%2"))])

        XCTAssertEqual(liveTab.panes.count, 1)
        XCTAssertTrue(liveTab.panes[0] === survivor)
    }

    /// The case the reshape above does NOT cover: a tab that lost its last
    /// pane gets no `reshape` at all — there is no tree left to describe — so
    /// removal has to drop the view itself, or a detached pane stays on
    /// screen rendering a stream nobody is feeding.
    func testTheLastPaneLeavingIsRemovedWithNoReshapeToHelp() {
        host.apply([tab(["%1"])])
        let pane = liveTab.panes[0]
        var empty = tab(["%1"])
        empty.panes = []
        empty.layout = nil
        host.apply([empty])

        XCTAssertTrue(liveTab.panes.isEmpty)
        XCTAssertNil(pane.superview, "the detached pane must leave the view tree")
    }

    /// A pane the peer reports but omits from its layout is built, holds a
    /// stream and renders nowhere. It must NOT be detached for that: the peer
    /// is the sole writer, it still says the pane exists, and the next push
    /// can place it — detaching would fight the writer and throw away the
    /// pane's scrollback over a condition that may last one push.
    func testAPaneMissingFromThePeersLayoutKeepsItsStreamForALaterPush() {
        host.apply([tab(["%1", "%2"], layout: .leaf(pane: "%1"))])

        XCTAssertEqual(liveTab.panes.count, 1, "only the laid-out pane is on screen")
        XCTAssertEqual(host.controller.streamID(forPeerPane: "%2"), 1,
                       "the unplaced pane keeps its stream")
        XCTAssertTrue(client.sent.allSatisfy {
            if case .detach = $0 { return false }
            return true
        }, "an unplaced pane must not be detached")

        // The next push places it, with no rebuild — same stream, same view.
        host.apply([tab(["%1", "%2"],
                        layout: .split(sideBySide: true, ratio: 0.5,
                                       first: .leaf(pane: "%1"),
                                       second: .leaf(pane: "%2")))])
        XCTAssertEqual(liveTab.panes.count, 2)
        XCTAssertEqual(host.controller.streamID(forPeerPane: "%2"), 1)
        XCTAssertEqual(socketPaths.count, 2, "the pane was not rebuilt")
    }

    /// A reshape must not steal focus back to the first pane: the peer
    /// re-sends the whole tree for something as ordinary as a divider move.
    func testAReshapeKeepsTheFocusedPane() {
        host.apply([tab(["%1", "%2"],
                        layout: .split(sideBySide: true, ratio: 0.5,
                                       first: .leaf(pane: "%1"),
                                       second: .leaf(pane: "%2")))])
        let second = liveTab.panes[1]
        liveTab.activePane = second
        host.apply([tab(["%1", "%2"],
                        layout: .split(sideBySide: true, ratio: 0.3,
                                       first: .leaf(pane: "%1"),
                                       second: .leaf(pane: "%2")))])

        XCTAssertTrue(liveTab.activePane === second)
    }

    // MARK: - Titles

    func testTheTabIsTitledWithThePeerAndThePeersTitle() {
        XCTAssertEqual(liveTab.title, "studio · build")
        XCTAssertEqual(liveTab.displayTitle, "studio · build",
                       "a mirrored tab has no cwd to fall back on")

        host.apply([tab(["%1"], title: "deploy", color: "teal")])
        XCTAssertEqual(liveTab.title, "studio · deploy")
        XCTAssertEqual(liveTab.color, .teal)
    }

    /// A mirrored tab's title is the peer's: `applyTabTitle` writes
    /// `Tab.title`. But `displayTitle` prefers `customName`, so a custom name
    /// already sitting on the tab when it becomes a mirror outranks every
    /// title the peer will ever send — permanently, with no UI to clear it.
    ///
    /// The `onChange` hook is how a name gets onto the tab inside that
    /// window: `newTab` notifies while the tab exists and is not yet a
    /// mirror, which is the same window `AppDelegate.restoreTab` and
    /// `AppControlFacade`'s rename paths each carry their own comment about.
    /// One-shot, because `openTab` notifies again on its way out and a hook
    /// that fired twice would be re-stamping the name after the code under
    /// test had cleared it.
    func testAMirroredTabIsStrippedOfAnyCustomNameSoThePeersTitleWins() {
        let manager = TabManager(viewFactory: { _ in NSView() })
        var stamped = false
        manager.onChange = { [weak manager] in
            guard !stamped else { return }
            stamped = true
            manager?.tabs.last?.customName = "a name from an old session file"
        }
        let opened = RemoteTabHost.openTab(
            in: manager, client: RecordingPeerClient(), peerName: "studio",
            peerTabID: "@1", peerTabTitle: "build", makePane: { _ in NSView() })
        defer { opened.host.close() }

        XCTAssertTrue(stamped, "the test's own precondition: a name was set")
        XCTAssertNil(opened.tab.customName)
        XCTAssertEqual(opened.tab.displayTitle, "studio · build")

        opened.host.retitleTab(title: "deploy", color: nil)
        XCTAssertEqual(opened.tab.displayTitle, "studio · deploy",
                       "every later title the peer sends must still win")
    }

    func testAPeerPaneTitleReachesThePaneStrip() {
        var info = tab(["%1"])
        info.panes[0].title = "logs"
        info.panes[0].color = "purple"
        host.apply([info])

        let container = liveTab.panes[0] as? PaneContainer
        XCTAssertEqual(container?.customTitle, "logs")
        XCTAssertEqual(container?.color, .purple)
    }

    // MARK: - Teardown and ownership

    /// Closing the tab detaches every stream and sends NO `close-tab`: the
    /// shells behind a mirror are running on someone else's machine, and
    /// ending them is not this Mac's call.
    func testClosingTheTabDetachesAndNeverClosesThePeersShells() {
        host.apply([tab(["%1", "%2"],
                        layout: .split(sideBySide: true, ratio: 0.5,
                                       first: .leaf(pane: "%1"),
                                       second: .leaf(pane: "%2")))])
        manager.closeTab(at: 0)

        let detached: [UInt8] = client.sent.compactMap {
            if case .detach(let streamId) = $0 { return streamId }
            return nil
        }
        XCTAssertEqual(detached.sorted(), [0, 1])
        XCTAssertTrue(client.sent.allSatisfy {
            if case .closeTab = $0 { return false }
            return true
        }, "a mirror must never close the peer's tab")
    }

    /// The controller holds the peer connection WEAKLY, so something in the
    /// app layer has to keep it alive; without it every send silently no-ops
    /// and the mirror is a dead rectangle with no error anywhere.
    func testTheHostKeepsThePeerConnectionAlive() {
        weak var weakClient: RecordingPeerClient?
        var host: RemoteTabHost?
        autoreleasepool {
            let client = RecordingPeerClient()
            weakClient = client
            host = RemoteTabHost(client: client, peerName: "studio", peerTabID: "@1",
                                 makePane: { _ in NSView() })
        }
        XCTAssertNotNil(weakClient, "the host must retain the peer connection")
        host?.close()
        host = nil
        XCTAssertNil(weakClient, "and release it when the last mirror goes")
    }

    // MARK: - Helpers

    private func makeFacade() -> AppControlFacade {
        AppControlFacade(
            tabManager: manager, appVersion: "test",
            focusPane: { _ in }, persist: {},
            commandStore: CommandStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/commands.json")),
            savedTabStore: SavedTabStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/saved.json")),
            openSavedTab: { _ in }, saveActiveTab: { _ in },
            reloadConfig: {}, openExternally: { _ in },
            isOwnRemoteURL: { _ in false })
    }
}
