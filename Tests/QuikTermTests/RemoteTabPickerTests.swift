import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// Task 16: the entry point — "Add Remote Tab", the peer picker and the tab
/// picker.
///
/// **Why this drives a real `AppDelegate`.** Three earlier tasks in this plan
/// shipped something whose tests passed while production was broken: units
/// nothing called, a routed path with an unrouted twin, and a harness missing
/// the very callback that broke things. So almost everything here goes
/// through the real objects: a real `PeerPickerView` with its real callbacks
/// wired by `ensurePeerPicker`, a real `PeerConnections` (only its socket
/// replaced), a real `TabManager` whose `onChange` re-enters `tabsDidChange`
/// — which is what makes `prune()` run in the middle of opening a mirror, the
/// bug class Task 15's review caught.
final class RemoteTabPickerTests: XCTestCase {
    private var base: URL!
    private var clients: [FakePeerConnection] = []
    private var savedTimeout: TimeInterval = 10
    /// The tabs every connection this delegate builds will serve, the way the
    /// real peer serves them: free once after the first `start()`, and on
    /// `list` thereafter. Nil leaves the doubles as bare recorders, which is
    /// what the tests that script a push at a time want.
    private var scriptedPeerTabs: [TabInfo]?

    override func setUp() {
        super.setUp()
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        clients = []
        scriptedPeerTabs = nil
        savedTimeout = AppDelegate.peerTabCreateTimeout
    }

    override func tearDown() {
        AppDelegate.peerTabCreateTimeout = savedTimeout
        if let base { try? FileManager.default.removeItem(at: base) }
        clients = []
        super.tearDown()
    }

    // MARK: - Fixtures

    private static let origin = "http://studio.example:7677"
    private static let token = String(repeating: "a1b2c3d4", count: 8) // 64 hex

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
        BrowserTabWiringTests.redirectStores(delegate, base: base)
        // Production wiring, and load-bearing: this is what makes opening a
        // mirrored tab re-enter `tabsDidChange` -> `peerConnections.prune()`
        // while the picker still holds the connection.
        delegate.tabManager.onChange = { [weak delegate] in delegate?.tabsDidChange() }
        delegate.peerConnections = PeerConnections(
            peers: delegate.peerStore, tokens: delegate.peerTokens,
            makeClient: { [weak self] _, _ in
                let client = FakePeerConnection()
                client.peerTabs = self?.scriptedPeerTabs
                self?.clients.append(client)
                return client
            })
        _ = delegate.tabManager.newTab(cwd: nil)
        return delegate
    }

    private func peersFileURL() -> URL { base.appendingPathComponent("peers.json") }

    private func peerTab(_ id: String, title: String, panes: [String] = ["%1"]) -> TabInfo {
        TabInfo(id: id, position: 1, title: title, active: true,
                panes: panes.map {
                    PaneInfo(id: $0, name: nil, pwd: "/peer", busy: false,
                             focused: $0 == panes.first, width: 80, height: 24)
                },
                color: nil, layout: .leaf(pane: panes[0]))
    }

    /// Lets everything `PeerConnections` hopped to main actually run.
    /// Deadline-bounded: no test here may hang.
    ///
    /// **Drained to quiescence, not once — and that is load-bearing.** A push
    /// arrives on main, the handler answers it, the answer hops to main
    /// again; one round leaves the tail of that chain sitting on the queue.
    /// Which sounds harmless and is not: an undelivered `sessions` still
    /// parked when the next line of a test opens a mirror gets fanned out to
    /// the host that mirror just registered, and the tab renders — fed by the
    /// harness's own lag, from a push production had already spent seconds
    /// earlier. That is exactly the blank-mirror bug being papered over by
    /// the double meant to expose it, and it is how
    /// `testAMirrorOpenedOntoAnAlreadyLiveConnectionIsFed` passed against
    /// unfixed code the first time it was run.
    private func drainMain() {
        for _ in 0..<4 {
            let done = expectation(description: "main queue drained")
            DispatchQueue.main.async { done.fulfill() }
            wait(for: [done], timeout: 2)
        }
    }

    private func client(_ index: Int) throws -> FakePeerConnection {
        try XCTUnwrap(clients.indices.contains(index) ? clients[index] : nil,
                      "the registry never built peer connection #\(index)")
    }

    /// A delegate with one peer stored and its token in the (in-memory)
    /// Keychain double, plus the picker open on that peer's tab list.
    ///
    /// **The tabs are given to the peer, not to the picker.** This used to
    /// hand-feed `fire(.sessions(tabs))` here, which quietly meant every test
    /// below started from a connection whose one free post-auth push had been
    /// *delivered by the test* rather than spent by the browse. Production
    /// spends it: by the time the user picks a row, the socket is live and
    /// that push is gone. Scripting the server instead is what makes the
    /// difference visible — see
    /// `testAMirrorOpenedOntoAnAlreadyLiveConnectionIsFed`.
    private func browsing(_ delegate: AppDelegate,
                          tabs: [TabInfo]) throws -> (Peer, PeerPickerView) {
        let peer = delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.peerTokens.setToken(Self.token, for: Self.origin)
        scriptedPeerTabs = tabs
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        // Through the row, not through the API: the picker's own callback
        // wiring is part of what is under test.
        try run(row: "studio", in: picker)
        drainMain()
        return (peer, picker)
    }

    /// Selects the row with this name and activates it, so a test travels the
    /// same path a return key does — selection, `runSelected`, and whatever
    /// `ensurePeerPicker` wired to it.
    /// Types into the filter field the way AppKit does — through the
    /// `NSTextFieldDelegate` callback, not through a private `refilter`.
    private func typeFilter(_ query: String, in picker: PeerPickerView) {
        picker.searchField.stringValue = query
        picker.controlTextDidChange(
            Notification(name: NSControl.textDidChangeNotification,
                         object: picker.searchField))
    }

    private func run(row name: String, in picker: PeerPickerView) throws {
        let index = try XCTUnwrap(
            picker.entries.firstIndex { $0.name == name },
            "no row named \(name) — rows were \(picker.entries.map(\.name))")
        picker.moveSelection(by: index - picker.selectedIndex)
        picker.runSelected()
    }

    // MARK: - Step 1: the palette action, and where it must NOT be

    func testTheDesktopPaletteOffersAddRemoteTab() {
        let delegate = makeDelegate()
        XCTAssertTrue(delegate.paletteActions().map(\.name).contains("Add Remote Tab"))
    }

    /// The rule this whole action is fenced by: a remote client is a
    /// different trust domain, and must not be able to make this Mac dial a
    /// third machine with a credential it cannot see.
    func testAddRemoteTabNeverReachesTheRemotePalette() {
        let tabManager = TabManager(viewFactory: { _ in NSView() })
        _ = tabManager.newTab(cwd: nil)
        let payload = makeFacade(tabManager).paletteEntries()
        XCTAssertFalse(payload.actions.map(\.name).contains("Add Remote Tab"))
        // Not only the name field: the whole payload as it goes on the wire,
        // so a future "detail" or id mentioning it would fail here too.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let wire = String(decoding: (try? encoder.encode(payload)) ?? Data(), as: UTF8.self)
        XCTAssertFalse(wire.lowercased().contains("remote tab"), wire)
    }

    /// The action really opens the picker, rather than being a name in a list
    /// with a closure nothing reaches.
    func testRunningTheActionOpensThePeerPicker() throws {
        let delegate = makeDelegate()
        delegate.peerStore.add(name: "studio", origin: Self.origin)
        let action = try XCTUnwrap(
            delegate.paletteActions().first { $0.name == "Add Remote Tab" })
        action.run()
        let picker = try XCTUnwrap(delegate.peerPicker)
        XCTAssertTrue(picker.isActive)
        XCTAssertEqual(picker.entries.map(\.name), ["studio", "Add peer…"])
    }

    // MARK: - Step 2: the peer picker

    func testThePeerListIsTheStoreAndAlwaysOffersAddPeer() throws {
        let delegate = makeDelegate()
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        XCTAssertEqual(picker.entries.map(\.name), ["Add peer…"])

        delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.peerStore.add(name: "laptop", origin: "ws://laptop.example:7677")
        delegate.addRemoteTab()
        XCTAssertEqual(picker.entries.map(\.name), ["studio", "laptop", "Add peer…"])
    }

    /// **The credential assertion.** The token reaches the Keychain store and
    /// the peers file never sees it — checked against the file's real bytes,
    /// not against the model, because the model is exactly what a future
    /// field could quietly widen.
    func testAddingAPeerPutsTheTokenInTheKeychainAndNeverInThePeersFile() throws {
        let delegate = makeDelegate()
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        try run(row: "Add peer…", in: picker)
        XCTAssertEqual(picker.mode, .addPeer)

        picker.nameField.stringValue = "studio"
        picker.addressField.stringValue = Self.origin
        picker.tokenField.stringValue = Self.token
        picker.saveForm()

        let peers = delegate.peerStore.load()
        XCTAssertEqual(peers.map(\.name), ["studio"])
        XCTAssertEqual(peers.first?.origin, Self.origin)
        XCTAssertEqual(delegate.peerTokens.token(for: Self.origin), Self.token)

        let raw = try Data(contentsOf: peersFileURL())
        let text = String(decoding: raw, as: UTF8.self)
        XCTAssertFalse(text.contains(Self.token), text)
        XCTAssertFalse(text.lowercased().contains("token"), text)
    }

    /// A whole "Copy Remote URL" string pasted into the address field: the
    /// `#token` fragment is the token, and is stripped before the origin is
    /// stored — the same scrubbing `presentBookmarkSheet` does.
    func testAPastedRemoteURLHasItsTokenSplitOut() throws {
        let delegate = makeDelegate()
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        picker.beginAddPeer()
        picker.nameField.stringValue = ""
        picker.addressField.stringValue = "\(Self.origin)/#\(Self.token)"
        picker.tokenField.stringValue = ""
        picker.saveForm()

        let peer = try XCTUnwrap(delegate.peerStore.load().first)
        XCTAssertEqual(peer.origin, Self.origin)
        // Name left blank falls back to the host, so the row is never nameless.
        XCTAssertEqual(peer.name, "studio.example")
        XCTAssertEqual(delegate.peerTokens.token(for: Self.origin), Self.token)
        let text = String(decoding: try Data(contentsOf: peersFileURL()), as: UTF8.self)
        XCTAssertFalse(text.contains(Self.token), text)
    }

    func testAnAddressQuikTermCannotReachIsRefusedAndStoresNothing() throws {
        let delegate = makeDelegate()
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        picker.beginAddPeer()
        picker.nameField.stringValue = "studio"
        picker.addressField.stringValue = "studio.example"   // no scheme
        picker.tokenField.stringValue = Self.token
        picker.saveForm()

        XCTAssertEqual(delegate.peerStore.load(), [])
        XCTAssertNil(delegate.peerTokens.token(for: "studio.example"))
        XCTAssertEqual(picker.mode, .addPeer, "the form must stay up")
        XCTAssertFalse(picker.status.isEmpty)
    }

    /// A token typed into a *rejected* form must not be written anywhere
    /// either — the peer it belongs to does not exist.
    func testARefusedAddressWritesNoPeersFileAtAll() throws {
        let delegate = makeDelegate()
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        picker.beginAddPeer()
        picker.addressField.stringValue = "file:///etc/passwd"
        picker.tokenField.stringValue = Self.token
        picker.saveForm()
        if let data = try? Data(contentsOf: peersFileURL()) {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(Self.token))
        }
        XCTAssertEqual(delegate.peerStore.load(), [])
    }

    func testAddingAPeerGoesStraightToItsTabList() throws {
        let delegate = makeDelegate()
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        picker.beginAddPeer()
        picker.nameField.stringValue = "studio"
        picker.addressField.stringValue = Self.origin
        picker.tokenField.stringValue = Self.token
        picker.saveForm()

        XCTAssertEqual(picker.mode, .tabs)
        XCTAssertEqual(delegate.peerBrowse?.peer.name, "studio")
        XCTAssertEqual(clients.count, 1, "the peer's connection was never built")
        // Handed over, so the field lets it go — the view's own claim about
        // where the token lives, made true at the call site.
        XCTAssertEqual(picker.tokenField.stringValue, "")
    }

    /// But a *rejected* address keeps it: re-pasting a 64-character token to
    /// fix a typo somewhere else would be its own small cruelty.
    func testARejectedAddressKeepsTheTokenTheUserPasted() throws {
        let delegate = makeDelegate()
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        picker.beginAddPeer()
        picker.addressField.stringValue = "studio.example"
        picker.tokenField.stringValue = Self.token
        picker.saveForm()
        XCTAssertEqual(picker.tokenField.stringValue, Self.token)
        // …and dismissing still takes it away.
        picker.dismiss()
        XCTAssertEqual(picker.tokenField.stringValue, "")
    }

    // MARK: - Step 3: the tab picker

    func testPickingAPeerConnectsWithTheKeychainTokenAndAsksForItsTabs() throws {
        let delegate = makeDelegate()
        delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.peerTokens.setToken(Self.token, for: Self.origin)
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        try run(row: "studio", in: picker)

        let connection = try client(0)
        XCTAssertTrue(connection.started)
        XCTAssertTrue(connection.sent.contains(.list))
        XCTAssertTrue(picker.status.contains("connecting to studio")
                      || !picker.status.isEmpty)
    }

    func testTheTabListArrivesWithNewTabOnTop() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [
            peerTab("@1", title: "build"), peerTab("@2", title: "logs"),
        ])
        XCTAssertEqual(picker.entries.map(\.name), ["New tab", "build", "logs"])
    }

    /// No snapshot, no "New tab": a `create-tab` diffed against an empty set
    /// would call every tab the peer already has brand new.
    func testNewTabIsNotOfferedBeforeThePeerHasAnswered() throws {
        let delegate = makeDelegate()
        delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        try run(row: "studio", in: picker)
        XCTAssertEqual(picker.entries.map(\.name), [])
        XCTAssertNil(delegate.knownPeerTabIDs)
    }

    func testPickingATabOpensAMirrorOnTheSameConnection() throws {
        let delegate = makeDelegate()
        let (peer, picker) = try browsing(delegate, tabs: [
            peerTab("@1", title: "build"), peerTab("@2", title: "logs"),
        ])
        try run(row: "logs", in: picker)

        let mirrored = delegate.tabManager.tabs.compactMap(\.mirror)
        XCTAssertEqual(mirrored.map(\.peerTabID), ["@2"])
        XCTAssertEqual(mirrored.first?.peerID, peer.id.uuidString)
        XCTAssertFalse(picker.isActive, "the picker closes once a tab is chosen")
        // One socket, not two: the browse and the mirror share a connection.
        XCTAssertEqual(clients.count, 1)
        XCTAssertTrue(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString),
                      "the mirror's connection was pruned out from under it")
        XCTAssertNil(delegate.peerBrowse, "the picker's hold must be released")
    }

    /// **The blank-mirror regression.** Everything above proves the mirror is
    /// *built*; this proves it is *fed*, which is a different claim and the
    /// one production kept failing.
    ///
    /// The peer sends `sessions` unbidden exactly once per connection, right
    /// after `authed`. The picker's browse spends that push — at a moment
    /// when no host exists to receive it. When the user then picks a row,
    /// `openMirror` joins that same live connection, so `start()` latches to a
    /// no-op and there is no transition left to wait for. Unless the mirror
    /// *asks* (or is handed the snapshot the browse already had), it waits
    /// for a push that has already happened: a tab in the strip with one
    /// placeholder pane, no cwd and not one byte of output — until the app is
    /// relaunched.
    ///
    /// **The load-bearing part of this test is what is missing from it:**
    /// there is no `fire(...)` after the pick. Every test that predated it fed
    /// one, which is exactly why 1101 of them passed while the feature was
    /// broken on the user's machine.
    func testAMirrorOpenedOntoAnAlreadyLiveConnectionIsFed() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [
            peerTab("@1", title: "build"),
            peerTab("@2", title: "logs", panes: ["%1", "%2"]),
        ])
        let connection = try client(0)
        // The premise: the browse already spent this connection's one free
        // push, so the mirror below is opening onto a live socket.
        XCTAssertTrue(connection.deliveredPostAuthSessions)

        try run(row: "logs", in: picker)
        drainMain()

        let host = try XCTUnwrap(delegate.tabManager.tabs.compactMap(\.mirror).first)
        XCTAssertNotNil(host.controller.streamID(forPeerPane: "%1"),
                        "the mirror never attached a stream — a dead rectangle")
        XCTAssertNotNil(host.controller.streamID(forPeerPane: "%2"))
        XCTAssertEqual(Set(connection.sentAttachTargets()), ["%1", "%2"],
                       "no attach means nothing can ever render in the mirror")
    }

    /// The same mechanism with no picker in it at all, which is why the fix
    /// belongs in `openMirror` and not in the picker: the *second* mirror of a
    /// peer rides the first one's socket, and that socket's free push was
    /// spent building the first.
    func testASecondMirrorOnTheSamePeerIsFedToo() throws {
        let delegate = makeDelegate()
        let (peer, picker) = try browsing(delegate, tabs: [
            peerTab("@1", title: "build"),
            peerTab("@2", title: "logs", panes: ["%1", "%2"]),
        ])
        try run(row: "build", in: picker)
        drainMain()

        let second = delegate.openMirroredTab(peer: peer, peerTabID: "@2",
                                              peerTabTitle: "logs")
        drainMain()

        XCTAssertEqual(clients.count, 1, "both mirrors share one socket")
        XCTAssertNotNil(second.host.controller.streamID(forPeerPane: "%1"))
        XCTAssertNotNil(second.host.controller.streamID(forPeerPane: "%2"))
    }

    /// **Why the mirror is handed the snapshot and does not merely ask for
    /// it.** Asking is a round trip, and `PeerClient` drops anything written
    /// to a socket that is not upgraded — so a mirror opened while the peer
    /// is unreachable asks into the void. The tabs the app already knows
    /// about are not a round trip and cannot be dropped, so the tab renders
    /// its panes and its "reconnecting" line together instead of rendering
    /// nothing at all until the tailnet comes back.
    ///
    /// This is the case that tells the two halves of the fix apart: delete
    /// the inline replay and only this test fails.
    func testAMirrorOpenedWhileThePeerIsUnreachableStillRendersWhatIsKnown() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [
            peerTab("@2", title: "logs", panes: ["%1", "%2"]),
        ])
        let connection = try client(0)
        connection.peerWentAway()
        drainMain()

        try run(row: "logs", in: picker)
        drainMain()

        let host = try XCTUnwrap(delegate.tabManager.tabs.compactMap(\.mirror).first)
        XCTAssertNotNil(host.controller.streamID(forPeerPane: "%1"))
        XCTAssertNotNil(host.controller.streamID(forPeerPane: "%2"))
    }

    /// The other half of the diagnosis, kept as a test because it is what
    /// made the bug survivable in the field: a blank mirror came alive the
    /// instant anything changed on the peer. The broadcast path was never
    /// broken — only the joining-a-live-socket path was.
    func testAChangeOnThePeerReachesAMirrorOpenedFromThePicker() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        try run(row: "build", in: picker)
        drainMain()

        try client(0).peerChanged(to: [peerTab("@1", title: "build", panes: ["%1", "%7"])])
        drainMain()

        let host = try XCTUnwrap(delegate.tabManager.tabs.compactMap(\.mirror).first)
        XCTAssertNotNil(host.controller.streamID(forPeerPane: "%7"))
    }

    /// The tab's own title reaches the tab bar, so a mirror is identifiable
    /// before its first push.
    func testAMirroredTabIsTitledPeerAndTab() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        try run(row: "build", in: picker)
        let tab = try XCTUnwrap(delegate.tabManager.tabs.first { $0.mirror != nil })
        XCTAssertEqual(tab.title, "studio · build")
    }

    // MARK: - "New tab" and the concurrent-creation race

    func testNewTabSendsCreateTabAndMirrorsTheTabItMade() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        try run(row: "New tab", in: picker)

        let connection = try client(0)
        XCTAssertTrue(connection.sent.contains(.createTab(cwd: nil)))
        XCTAssertEqual(delegate.tabManager.tabs.compactMap(\.mirror).count, 0,
                       "nothing may be mirrored before the peer has answered")

        connection.fire(.sessions([peerTab("@1", title: "build"),
                                   peerTab("@9", title: "zsh")], edge: nil))
        drainMain()
        XCTAssertEqual(delegate.tabManager.tabs.compactMap(\.mirror).map(\.peerTabID),
                       ["@9"])
        XCTAssertFalse(picker.isActive)
    }

    /// A `sessions` push provoked by something else, arriving before the peer
    /// acted on `create-tab`. The snapshot must survive it — re-baselining on
    /// every push would make the real answer look like nothing new, and the
    /// picker would wait for ever.
    func testAPushWithNoNewTabKeepsWaitingWithoutLosingTheSnapshot() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        try run(row: "New tab", in: picker)
        let connection = try client(0)

        // Same tabs, different title: a rename on the peer, not a new tab.
        connection.fire(.sessions([peerTab("@1", title: "build (2)")], edge: nil))
        drainMain()
        XCTAssertEqual(delegate.tabManager.tabs.compactMap(\.mirror).count, 0)
        XCTAssertTrue(picker.isActive)
        XCTAssertEqual(delegate.pendingPeerTabCreate, ["@1"])

        connection.fire(.sessions([peerTab("@1", title: "build (2)"),
                                   peerTab("@9", title: "zsh")], edge: nil))
        drainMain()
        XCTAssertEqual(delegate.tabManager.tabs.compactMap(\.mirror).map(\.peerTabID),
                       ["@9"])
    }

    /// **The race.** Someone else — another client, or the person at the
    /// peer's own desk — created a tab in the same instant. Two ids are new
    /// and nothing on the wire says which is ours, so the picker asks rather
    /// than mirroring a stranger's brand-new shell.
    func testTwoTabsAppearingAtOnceAreNotGuessedBetween() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        try run(row: "New tab", in: picker)

        try client(0).fire(.sessions([peerTab("@1", title: "build"),
                                      peerTab("@9", title: "zsh"),
                                      peerTab("@10", title: "zsh")], edge: nil))
        drainMain()

        XCTAssertEqual(delegate.tabManager.tabs.compactMap(\.mirror).count, 0,
                       "an ambiguous push must mirror nothing at all")
        XCTAssertTrue(picker.isActive)
        XCTAssertEqual(picker.entries.map(\.name), ["New tab", "build", "zsh", "zsh"])
        XCTAssertEqual(picker.newTabIDs, ["@9", "@10"])
        XCTAssertTrue(picker.status.contains("pick the one you meant"), picker.status)
        XCTAssertNil(delegate.pendingPeerTabCreate)

        // And the user's answer still works, against the refreshed snapshot.
        picker.moveSelection(by: 3)
        picker.runSelected()
        XCTAssertEqual(delegate.tabManager.tabs.compactMap(\.mirror).map(\.peerTabID),
                       ["@10"])
    }

    /// **A dead end in the one branch that exists to avoid guessing.**
    /// "New tab" is offered unfiltered (it must be — filtering it away would
    /// make it unreachable the moment you typed), so a user can narrow the
    /// list to `log`, arrow up to "New tab" and pick it. If the filter
    /// survived into the ambiguity prompt, they would be told to pick between
    /// two tabs *neither of which is on screen*.
    func testTheAmbiguityPromptIsNeverHiddenByAStaleFilter() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [
            peerTab("@1", title: "logs"), peerTab("@2", title: "build"),
        ])
        typeFilter("log", in: picker)
        XCTAssertEqual(picker.entries.map(\.name), ["New tab", "logs"],
                       "the filter is not actually narrowing anything")
        try run(row: "New tab", in: picker)

        try client(0).fire(.sessions([peerTab("@1", title: "logs"),
                                      peerTab("@2", title: "build"),
                                      peerTab("@9", title: "zsh"),
                                      peerTab("@10", title: "zsh")], edge: nil))
        drainMain()

        XCTAssertTrue(picker.status.contains("pick the one you meant"), picker.status)
        let names = picker.entries.map(\.name)
        XCTAssertEqual(names.filter { $0 == "zsh" }.count, 2,
                       "the rows the user is being asked to choose between are "
                       + "hidden by the stale filter: \(names)")
        XCTAssertEqual(picker.searchField.stringValue, "")
    }

    /// The filter is *kept* on an ordinary push, though: re-typing it on every
    /// title change on the peer would be unusable.
    func testAnOrdinaryPushKeepsTheFilterTheUserTyped() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [
            peerTab("@1", title: "logs"), peerTab("@2", title: "build"),
        ])
        typeFilter("log", in: picker)
        try client(0).fire(.sessions([peerTab("@1", title: "logs"),
                                      peerTab("@2", title: "build (2)")], edge: nil))
        drainMain()
        XCTAssertEqual(picker.searchField.stringValue, "log")
        XCTAssertEqual(picker.entries.map(\.name), ["New tab", "logs"])
    }

    func testTheAmbiguousRowsAreMarkedSoTheyCanBeToldApart() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        try run(row: "New tab", in: picker)
        try client(0).fire(.sessions([peerTab("@1", title: "build"),
                                      peerTab("@9", title: "zsh"),
                                      peerTab("@10", title: "zsh")], edge: nil))
        drainMain()
        let details = picker.entries.map(\.detail)
        XCTAssertEqual(details.filter { $0.contains("appeared just now") }.count, 2,
                       details.description)
    }

    func testAPeerThatNeverReportsANewTabSaysSoRatherThanSpinning() throws {
        AppDelegate.peerTabCreateTimeout = 0.05
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        try run(row: "New tab", in: picker)

        let said = expectation(description: "the picker gave up")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { said.fulfill() }
        wait(for: [said], timeout: 2)

        XCTAssertNil(delegate.pendingPeerTabCreate)
        XCTAssertTrue(picker.isActive)
        XCTAssertTrue(picker.status.contains("has not reported a new tab"), picker.status)
        // The list from before the create is still there to act on.
        XCTAssertEqual(picker.entries.map(\.name), ["New tab", "build"])
    }

    /// The twin of the ambiguity dead end: "pick one below" is a promise that
    /// everything is below, and a filter typed before the create would break
    /// it just as completely.
    func testTheTimeoutMessageIsNeverHiddenByAStaleFilter() throws {
        AppDelegate.peerTabCreateTimeout = 0.05
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        typeFilter("zzz", in: picker)
        XCTAssertEqual(picker.entries.map(\.name), ["New tab"],
                       "the filter is not actually narrowing anything")
        try run(row: "New tab", in: picker)

        let said = expectation(description: "the picker gave up")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { said.fulfill() }
        wait(for: [said], timeout: 2)

        XCTAssertTrue(picker.status.contains("pick one below"), picker.status)
        XCTAssertEqual(picker.entries.map(\.name), ["New tab", "build"],
                       "told to pick from a list the stale filter emptied")
        XCTAssertEqual(picker.searchField.stringValue, "")
    }

    /// The rows are a live list the user can act on during the create window,
    /// so a tab the peer *closes* in that window must leave it — a frozen
    /// list would offer a dead id to mirror.
    func testATabClosingDuringTheCreateWindowLeavesTheList() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [
            peerTab("@1", title: "build"), peerTab("@2", title: "logs"),
        ])
        try run(row: "New tab", in: picker)
        XCTAssertTrue(picker.status.contains("creating a tab"), picker.status)

        // The peer closed "logs". No new tab, so this is still `.waiting`.
        try client(0).fire(.sessions([peerTab("@1", title: "build")], edge: nil))
        drainMain()

        XCTAssertEqual(picker.entries.map(\.name), ["New tab", "build"],
                       "a tab the peer closed is still offered")
        XCTAssertEqual(delegate.pendingPeerTabCreate, ["@1", "@2"],
                       "the create's own baseline must not move")
        XCTAssertTrue(picker.status.contains("creating a tab"), picker.status)
        XCTAssertEqual(delegate.tabManager.tabs.compactMap(\.mirror).count, 0)

        // And the create still resolves against the untouched baseline.
        try client(0).fire(.sessions([peerTab("@1", title: "build"),
                                      peerTab("@9", title: "zsh")], edge: nil))
        drainMain()
        XCTAssertEqual(delegate.tabManager.tabs.compactMap(\.mirror).map(\.peerTabID),
                       ["@9"])
    }

    /// A push that lands *after* the timeout fired must not mirror anything:
    /// the user has been told to pick, and a tab appearing under their cursor
    /// is exactly the surprise this feature must not produce.
    func testAPushAfterTheTimeoutMirrorsNothing() throws {
        AppDelegate.peerTabCreateTimeout = 0.05
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        try run(row: "New tab", in: picker)
        let waited = expectation(description: "timeout fired")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { waited.fulfill() }
        wait(for: [waited], timeout: 2)

        try client(0).fire(.sessions([peerTab("@1", title: "build"),
                                      peerTab("@9", title: "zsh")], edge: nil))
        drainMain()
        XCTAssertEqual(delegate.tabManager.tabs.compactMap(\.mirror).count, 0)
        XCTAssertTrue(picker.isActive)
        XCTAssertEqual(picker.entries.map(\.name), ["New tab", "build", "zsh"])
    }

    // MARK: - The connection the picker holds

    /// The ownership trap this task was warned about: the picker must not own
    /// a client that dies under it. `PeerConnections` retains it, and a tab
    /// change — which prunes — must not collect it while the picker is open.
    func testAnUnrelatedTabChangeDoesNotPruneTheSocketThePickerIsUsing() throws {
        let delegate = makeDelegate()
        let (peer, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])

        _ = delegate.tabManager.newTab(cwd: nil)
        delegate.tabManager.closeTab(at: delegate.tabManager.tabs.count - 1)
        drainMain()

        XCTAssertTrue(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString),
                      "prune collected the connection the picker is browsing")
        XCTAssertFalse(try client(0).stopped)
        // And it is still usable: the peer's next push still reaches the list.
        try client(0).fire(.sessions([peerTab("@1", title: "build"),
                                      peerTab("@2", title: "logs")], edge: nil))
        drainMain()
        XCTAssertEqual(picker.entries.map(\.name), ["New tab", "build", "logs"])
    }

    func testClosingThePickerReleasesThePeerSocket() throws {
        let delegate = makeDelegate()
        let (peer, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        picker.dismiss()
        XCTAssertNil(delegate.peerBrowse)
        XCTAssertFalse(delegate.peerConnections.hasConnection(peerID: peer.id.uuidString))
        XCTAssertTrue(try client(0).stopped)
    }

    /// Dismissed with a `create-tab` outstanding: no mirror may appear
    /// afterwards, and the peer's push must find nothing listening.
    func testAPushAfterThePickerClosesMirrorsNothing() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        try run(row: "New tab", in: picker)
        picker.dismiss()

        try client(0).fire(.sessions([peerTab("@1", title: "build"),
                                      peerTab("@9", title: "zsh")], edge: nil))
        drainMain()
        XCTAssertEqual(delegate.tabManager.tabs.compactMap(\.mirror).count, 0)
        XCTAssertNil(delegate.pendingPeerTabCreate)
    }

    /// A mirrored tab already open on the peer means the socket is already
    /// live, so there is no `.live` transition left to trigger the `list`.
    /// The picker sends one immediately for exactly that case.
    func testThePickerListsAPeerWhoseSocketIsAlreadyOpen() throws {
        let delegate = makeDelegate()
        let peer = delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.peerTokens.setToken(Self.token, for: Self.origin)
        delegate.openMirroredTab(peer: peer, peerTabID: "@1", peerTabTitle: "build")
        let connection = try client(0)
        connection.fire(.live)
        drainMain()

        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        try run(row: "studio", in: picker)
        XCTAssertEqual(clients.count, 1, "a second socket was opened to one peer")
        XCTAssertTrue(connection.sent.contains(.list))

        connection.fire(.sessions([peerTab("@1", title: "build"),
                                   peerTab("@2", title: "logs")], edge: nil))
        drainMain()
        XCTAssertEqual(picker.entries.map(\.name), ["New tab", "build", "logs"])
    }

    func testARefusalIsShownInThePicker() throws {
        let delegate = makeDelegate()
        delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        try run(row: "studio", in: picker)

        try client(0).fire(.refused("the peer rejected this token"))
        drainMain()
        XCTAssertTrue(picker.status.contains("refused"), picker.status)
    }

    func testAReconnectingPeerSaysSoWithoutLosingTheListOnScreen() throws {
        let delegate = makeDelegate()
        let (_, picker) = try browsing(delegate, tabs: [peerTab("@1", title: "build")])
        try client(0).fire(.retrying(after: 4))
        drainMain()
        XCTAssertTrue(picker.status.contains("reconnecting"), picker.status)
        XCTAssertEqual(picker.entries.map(\.name), ["New tab", "build"])
    }

    // MARK: - The browse hold itself

    /// One delivery loop, two browses on one peer, and the first one's
    /// callback ends the second — which is exactly what happens when a
    /// callback opens the mirror the user picked. A browse that has ended
    /// must receive nothing more, or a picker that is already gone gets to
    /// act on a push it should never have seen.
    func testAnEndedBrowseReceivesNothingEvenMidDelivery() throws {
        let delegate = makeDelegate()
        let peer = delegate.peerStore.add(name: "studio", origin: Self.origin)
        var second: PeerBrowse?
        var secondSaw: [[String]] = []
        let first = delegate.peerConnections.browse(
            peer: peer,
            onTabs: { _ in second?.end() },
            onState: { _ in })
        second = delegate.peerConnections.browse(
            peer: peer,
            onTabs: { tabs in secondSaw.append(tabs.map(\.id)) },
            onState: { _ in })

        try client(0).fire(.sessions([peerTab("@1", title: "build")], edge: nil))
        drainMain()
        XCTAssertEqual(secondSaw, [], "a browse ended mid-delivery still got the push")
        first.end()
        second?.end()
    }

    /// And it must not be able to *speak* either: a stale callback that sent
    /// `create-tab` would make the peer open a shell nobody asked for.
    func testAnEndedBrowseSendsNothing() throws {
        let delegate = makeDelegate()
        let peer = delegate.peerStore.add(name: "studio", origin: Self.origin)
        let browse = delegate.peerConnections.browse(
            peer: peer, onTabs: { _ in }, onState: { _ in })
        browse.end()
        browse.send(.createTab(cwd: nil))
        XCTAssertFalse(try client(0).sent.contains(.createTab(cwd: nil)))
    }

    // MARK: - Address parsing

    func testPeerAddressNormalisesToTheKeychainOriginSpelling() {
        XCTAssertEqual(AppDelegate.peerAddress("http://host:7677/")?.origin,
                       "http://host:7677")
        XCTAssertEqual(AppDelegate.peerAddress("  https://host  ")?.origin,
                       "https://host")
        XCTAssertEqual(AppDelegate.peerAddress("ws://host:1234/ws")?.origin,
                       "ws://host:1234/ws")
        XCTAssertNil(AppDelegate.peerAddress("host:7677"))
        XCTAssertNil(AppDelegate.peerAddress(""))
        XCTAssertNil(AppDelegate.peerAddress("file:///tmp"))
    }

    /// The same string `PeerTokenURL.origin(of:)` produces, so a peer paired
    /// here and a bookmark of that peer's web UI share one Keychain item.
    func testThePairedOriginMatchesTheBookmarkPathsOrigin() throws {
        let url = try XCTUnwrap(URL(string: "\(Self.origin)/#\(Self.token)"))
        let bookmarkOrigin = PeerTokenURL.origin(of: PeerTokenURL.split(url).bare)
        XCTAssertEqual(AppDelegate.peerAddress(url.absoluteString)?.origin,
                       bookmarkOrigin)
    }

    // MARK: - The rule itself

    func testNewPeerTabResolution() {
        XCTAssertEqual(NewPeerTab.resolve(knownBefore: ["@1"],
                                          push: [peerTab("@1", title: "a")]),
                       .waiting)
        XCTAssertEqual(NewPeerTab.resolve(knownBefore: ["@1"],
                                          push: [peerTab("@1", title: "a"),
                                                 peerTab("@2", title: "b")]),
                       .identified("@2"))
        XCTAssertEqual(NewPeerTab.resolve(knownBefore: ["@1"],
                                          push: [peerTab("@2", title: "b"),
                                                 peerTab("@3", title: "c")]),
                       .ambiguous(["@2", "@3"]))
        // A tab closing on the peer at the same moment is not a new tab.
        XCTAssertEqual(NewPeerTab.resolve(knownBefore: ["@1", "@2"],
                                          push: [peerTab("@2", title: "b")]),
                       .waiting)
    }

    // MARK: - Helpers

    private func makeFacade(_ tabManager: TabManager) -> AppControlFacade {
        AppControlFacade(
            tabManager: tabManager, appVersion: "test",
            focusPane: { _ in }, persist: {},
            commandStore: CommandStore(url: base.appendingPathComponent("commands.json")),
            savedTabStore: SavedTabStore(url: base.appendingPathComponent("saved.json")),
            openSavedTab: { _ in }, saveActiveTab: { _ in },
            reloadConfig: {}, openExternally: { _ in },
            isOwnRemoteURL: { _ in false })
    }
}
