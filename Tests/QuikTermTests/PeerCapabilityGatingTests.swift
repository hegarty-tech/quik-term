import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// `rename`, `set-color` and `set-ratio` against a peer that has never heard
/// of them.
///
/// **The bug these pin.** The three verbs were added to `RemoteClientMessage`
/// as ordinary new cases and briefed as additive. They are not.
/// `RemoteClientMessage.decode` answers nil for a `type` no case matches, and
/// `RemoteBroker.Connection.handleText` turns a nil decode into
/// `protocolError` — `error{code:"protocol"}` and `requestClose()`. So a
/// mirror whose peer predated the verbs did not degrade: the peer HUNG UP, the
/// client reconnected, and the tab flapped every time the user renamed a pane,
/// picked a colour, or let go of a divider. Nothing on screen said why.
///
/// **What is asserted, and why the negative is the point.** "The message went
/// out" is true of the broken build too. Each test below pins that the verb
/// did **not** reach the wire, that nothing asked the connection to stop, and
/// that the user was told — three facts an implementation that merely sends
/// less would still fail.
final class PeerCapabilityGatingTests: XCTestCase {
    private var delegate: AppDelegate!
    private var client: RecordingPeerClient!
    private var host: RemoteTabHost!
    private var base: URL!

    override func setUp() {
        super.setUp()
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in
            PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
        })
        delegate.contentView = PanelContentView(tabBar: TabBarView())
        delegate.panelController = PanelController(config: .default, thickness: (450, 650))
        delegate.sessionStore = SessionStore(url: base.appendingPathComponent("session.json"))
        delegate.savedTabStore = SavedTabStore(
            url: base.appendingPathComponent("saved-tabs.json"))
        BrowserTabWiringTests.redirectStores(delegate, base: base)
        delegate.wireTabBar(delegate.contentView.tabBar)
        _ = delegate.tabManager.newTab(cwd: "/tmp")     // tab 0: ordinary, local

        client = RecordingPeerClient()
        host = RemoteTabHost.open(
            in: delegate.tabManager, client: client, peerName: "studio",
            peerTabID: "@1", peerTabTitle: "build",
            makePane: { [weak delegate] _ in
                let pane = PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
                delegate?.wirePaneCallbacks(pane)
                return pane
            })                                          // tab 1: mirrored
    }

    override func tearDown() {
        host?.close()
        host = nil
        client = nil
        delegate = nil
        if let base { try? FileManager.default.removeItem(at: base) }
        base = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    private var mirroredTab: Tab { delegate.tabManager.tabs[1] }

    private func peerTab(_ panes: [String], layout: LayoutNode? = nil) -> TabInfo {
        TabInfo(id: "@1", position: 1, title: "build", active: true,
                panes: panes.map {
                    PaneInfo(id: $0, name: nil, pwd: "/peer", busy: false,
                             focused: $0 == panes.first, width: 80, height: 24,
                             title: nil, color: nil)
                },
                color: nil,
                layout: layout ?? .leaf(pane: panes[0]))
    }

    /// A mirror showing `panes`, greeted by a peer advertising `features`.
    ///
    /// The greeting comes **first**, exactly as it does on the wire (`hello`
    /// is the peer's first frame, before `authed` and before the free
    /// `sessions` push), so a host that consulted the feature list before it
    /// had one would be a bug this fixture could not hide.
    private func showMirror(_ panes: [String] = ["%p1"], layout: LayoutNode? = nil,
                            features: [String]) {
        host.greetPeer(features: features)
        host.apply([peerTab(panes, layout: layout)])
        delegate.tabManager.select(index: 1)
        markWire()
    }

    private func splitLayout(_ first: String, _ second: String) -> LayoutNode {
        .split(sideBySide: true, ratio: 0.5,
               first: .leaf(pane: first), second: .leaf(pane: second))
    }

    /// The two-pane mirror a divider test needs, laid out with a real size so
    /// `totalExtent` is not zero.
    private func showSplitMirror(features: [String]) throws -> PaneSplitView {
        showMirror(["%p1", "%p2"], layout: splitLayout("%p1", "%p2"), features: features)
        let split = try XCTUnwrap(mirroredTab.panes[0].superview as? PaneSplitView)
        split.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        split.adjustSubviews()
        split.setPosition(100, ofDividerAt: 0)
        markWire()
        return split
    }

    /// What the tab's status strip is showing.
    private var statusLine: String? {
        RemoteTabHost.statusLine(refusal: host.actionRefusal, state: .live,
                                 peerTabGone: false, peerName: "studio")
    }

    /// A facade over the very tab manager the mirror lives in, so the routed
    /// CLI paths reach the same host the UI routes do.
    private func makeFacade() -> AppControlFacade {
        AppControlFacade(
            tabManager: delegate.tabManager, appVersion: "test",
            focusPane: { _ in }, persist: {},
            commandStore: CommandStore(url: base.appendingPathComponent("commands.json")),
            savedTabStore: SavedTabStore(url: base.appendingPathComponent("saved.json")),
            openSavedTab: { _ in }, saveActiveTab: { _ in },
            reloadConfig: {}, openExternally: { _ in },
            isOwnRemoteURL: { _ in false })
    }

    /// Picks a colour from a real `TabColorMenu`, the way a click does.
    private func pick(_ title: String, in menu: NSMenu) {
        guard let item = menu.items.first(where: { $0.title == title }) else {
            return XCTFail("no \(title) item in \(menu.items.map(\.title))")
        }
        _ = item.target?.perform(item.action, with: item)
    }

    /// How many frames had gone out before the action under test. Building
    /// the mirror legitimately sends `attach` per pane, so the assertion is
    /// "nothing MORE", not "nothing".
    private var wireMark = 0
    private func markWire() { wireMark = client.sent.count }

    /// The assertion that separates "refused" from "broke the connection".
    ///
    /// A refusal must leave the socket exactly as it found it: not one further
    /// frame, of any kind. `RecordingPeerClient` is the whole of what this
    /// mirror can do to its connection, so "it wrote nothing further" **is**
    /// "the connection is untouched" at this seam — and it is stronger than
    /// checking for the one verb, because it also catches a "fix" that swapped
    /// the refused verb for some other message the peer would choke on.
    private func assertConnectionUntouched(_ message: String = "",
                                           file: StaticString = #filePath,
                                           line: UInt = #line) {
        XCTAssertEqual(client.sent.count, wireMark,
                       "nothing further went to the peer \(message): "
                           + "\(client.sent.dropFirst(wireMark))",
                       file: file, line: line)
    }

    // MARK: - One per verb

    func testARenameIsNotSentToAPeerThatDidNotAdvertiseIt() throws {
        showMirror(features: [RemoteFeature.fsRead])
        let pane = try XCTUnwrap(mirroredTab.panes[0] as? PaneContainer)

        delegate.applyPaneRename(pane, name: "build")

        XCTAssertTrue(client.sentRenames().isEmpty,
                      "a rename an older peer cannot decode closes its socket")
        assertConnectionUntouched()
        XCTAssertNil(pane.customTitle, "and it was NOT written locally instead")
    }

    func testASetColorIsNotSentToAPeerThatDidNotAdvertiseIt() throws {
        showMirror(features: [RemoteFeature.fsRead])
        let pane = try XCTUnwrap(mirroredTab.panes[0] as? PaneContainer)

        pick("Green", in: pane.titleBarContextMenu())

        XCTAssertTrue(client.sentColors().isEmpty)
        assertConnectionUntouched()
        XCTAssertNil(pane.color, "and it was NOT written locally instead")
    }

    func testASetRatioIsNotSentToAPeerThatDidNotAdvertiseIt() throws {
        let split = try showSplitMirror(features: [RemoteFeature.fsRead])
        let before = split.dividerPosition

        try XCTUnwrap(split.onDividerDragEnd)(split)

        XCTAssertTrue(client.sentRatios().isEmpty)
        assertConnectionUntouched()
        XCTAssertEqual(split.dividerPosition, before, accuracy: 0.5,
                       "the divider is still the peer's to move")
    }

    /// cmd+ctrl+= is one gesture and several `set-ratio`s, so it is the shape
    /// most likely to have been gated per message — or not at all.
    func testEqualizeSendsNothingToAPeerThatDidNotAdvertiseSetRatio() throws {
        _ = try showSplitMirror(features: [RemoteFeature.fsRead])

        host.requestEqualSplits()

        XCTAssertTrue(client.sentRatios().isEmpty)
        assertConnectionUntouched()
    }

    /// **The last ungated verb, and the one this suite originally missed.**
    /// `split` was briefed as safe because it is old — and it is not old
    /// enough: it landed nine and a half hours *after* protocol v2, so a peer
    /// advertising `version: 2` is no proof it can decode one, and a peer that
    /// cannot answers `error{code:"protocol"}` and hangs up. Same failure as
    /// the three verbs above, reached by ⌘D rather than by a rename.
    func testASplitIsNotSentToAPeerThatDidNotAdvertiseIt() throws {
        showMirror(features: [RemoteFeature.fsRead])
        delegate.tabManager.activeTab?.activePane = mirroredTab.panes[0]

        delegate.splitAndFocus(sideBySide: true)

        XCTAssertTrue(client.sentSplits().isEmpty,
                      "a split an older peer cannot decode closes its socket")
        assertConnectionUntouched()
        XCTAssertEqual(mirroredTab.panes.count, 1,
                       "and it was NOT split locally instead — the peer alone writes this tree")
    }

    /// The tab's own title and colour take a different route from a pane's
    /// (`requestTabRename`/`requestTabColor`, with no "is it my pane?" guard
    /// in front of them) and are exactly the sibling a per-pane fix misses.
    func testTheTabsOwnTitleAndColourAreGatedToo() {
        showMirror(features: [RemoteFeature.fsRead])

        delegate.contentView.tabBar.onSetColor?(1, .purple)
        host.requestTabRename("elsewhere")

        XCTAssertTrue(client.sentColors().isEmpty)
        XCTAssertTrue(client.sentRenames().isEmpty)
        assertConnectionUntouched()
        XCTAssertNil(mirroredTab.color)
    }

    // MARK: - Absent means none, not everything

    /// **Requirement four.** A build older than the feature list sends `hello`
    /// with no `features` key at all. That must read as "advertises nothing",
    /// which is the opposite of the reading an empty-means-everything default
    /// would give — and it is the *only* signal such a peer emits, since it
    /// cannot say what it does not know it has.
    func testAPeerThatSendsNoFeaturesAtAllIsTreatedAsAdvertisingNone() throws {
        let greeting = try XCTUnwrap(RemoteServerMessage.decode(
            #"{"leaderKey":"ctrl+b","type":"hello","version":2}"#))
        XCTAssertEqual(greeting, .hello(version: 2, leaderKey: "ctrl+b", features: []),
                       "absent decodes as empty, not as a malformed message")

        host.deliver(peerMessage: greeting)
        host.apply([peerTab(["%p1"])])
        delegate.tabManager.select(index: 1)
        markWire()
        let pane = try XCTUnwrap(mirroredTab.panes[0] as? PaneContainer)

        delegate.applyPaneRename(pane, name: "build")
        pick("Green", in: pane.titleBarContextMenu())
        host.requestTabRename("elsewhere")

        XCTAssertEqual(host.peerFeatures, [], "greeted, and it offered nothing")
        assertConnectionUntouched("for any of the three verbs")
        for verb in RemoteFeature.tabEditing {
            XCTAssertNotNil(host.featureRefusal(verb), "\(verb) must be refused")
        }
    }

    /// The other half of "absent": a host that has **not been greeted yet**
    /// must not be told its peer is old. Nil is not empty.
    func testAnUngreetedPeerIsCalledConnectingRatherThanOld() {
        XCTAssertNil(host.peerFeatures, "precondition: no greeting has arrived")

        let reason = host.featureRefusal(RemoteFeature.rename)

        XCTAssertEqual(reason, "connecting to studio…")
        XCTAssertFalse(reason?.contains("older") ?? true,
                       "a peer we have not heard from is not a peer we can call old")
    }

    // MARK: - Visibly, and locally

    func testTheRefusalIsShownOnTheMirrorsStatusStripAndNamesTheFix() throws {
        showMirror(features: [RemoteFeature.fsRead])
        XCTAssertNil(statusLine, "precondition: a healthy mirror says nothing")
        let pane = try XCTUnwrap(mirroredTab.panes[0] as? PaneContainer)

        delegate.applyPaneRename(pane, name: "build")

        let shown = try XCTUnwrap(statusLine, "the user is told something")
        XCTAssertTrue(shown.contains("studio"), shown)
        XCTAssertTrue(shown.contains("older QuikTerm"), shown)
        XCTAssertTrue(shown.contains("update it on that Mac"),
                      "and told what actually fixes it: \(shown)")
    }

    /// Each verb says what *that* verb could not do, so a user who renamed a
    /// pane is not told about colours.
    func testEachVerbsRefusalNamesItsOwnAction() {
        showMirror(features: [])
        XCTAssertEqual(host.featureRefusal(RemoteFeature.rename),
                       "studio is running an older QuikTerm that cannot accept a rename "
                           + "— update it on that Mac")
        XCTAssertEqual(host.featureRefusal(RemoteFeature.setColor),
                       "studio is running an older QuikTerm that cannot accept a colour "
                           + "change — update it on that Mac")
        XCTAssertEqual(host.featureRefusal(RemoteFeature.setRatio),
                       "studio is running an older QuikTerm that cannot accept a divider "
                           + "move — update it on that Mac")
    }

    /// The CLI is not looking at the status strip, so it must be handed the
    /// sentence — reporting success for a message that was never sent is the
    /// silent failure this whole task is about, one layer up.
    func testTheCLIIsToldWhyRatherThanReportingSuccess() throws {
        showMirror(features: [RemoteFeature.fsRead])

        // `nil` is "the focused pane", which is the mirrored one — the same
        // resolution `quikterm name --name build` performs.
        let failure = try XCTUnwrap(makeFacade().namePane(nil, name: "build"),
                                    "a refusal, not a nil success")

        XCTAssertTrue(failure.message.contains("older QuikTerm"), failure.message)
        XCTAssertTrue(client.sentRenames().isEmpty)
        assertConnectionUntouched()
    }

    /// And the same peer, current: the CLI succeeds and the message goes out,
    /// so the refusal above is the gate answering rather than the route being
    /// broken.
    func testTheCLIStillRenamesAMirroredPaneOnACurrentPeer() {
        showMirror(features: RemoteBroker.features)

        XCTAssertNil(makeFacade().namePane(nil, name: "build"))

        XCTAssertEqual(client.sentRenames().map(\.name), ["build"])
    }

    /// A refusal is a dead end, not something in progress: no spinner, and no
    /// retry button — a retry here would ask the peer to grow a verb.
    func testARefusalIsTerminalAndOffersNoRetry() {
        XCTAssertFalse(RemoteTabHost.offersRetry(state: .live))
        showMirror(features: [])
        host.requestTabRename("x")
        XCTAssertNotNil(host.actionRefusal)
        XCTAssertFalse(RemoteTabHost.offersRetry(state: .live),
                       "nothing to retry: the peer's build is what it is")
    }

    // MARK: - And it clears

    /// The peer was updated and reconnected. The greeting is the only thing
    /// that can change the answer, so it is the only thing that clears the
    /// line — and the verb works again afterwards.
    func testAGreetingFromAnUpdatedPeerClearsTheRefusalAndTheVerbWorks() {
        showMirror(features: [])
        host.requestTabRename("first try")
        XCTAssertNotNil(host.actionRefusal, "precondition: refused")

        host.greetPeer()
        host.requestTabRename("second try")

        XCTAssertNil(host.actionRefusal)
        XCTAssertNil(statusLine)
        XCTAssertEqual(client.sentRenames().map(\.name), ["second try"])
    }

    // MARK: - The peer's half

    /// Whatever the client gates on, the peer must advertise — otherwise two
    /// current builds refuse each other, which is the same bug wearing the
    /// opposite hat.
    func testTheBrokerAdvertisesEveryVerbTheClientGatesOn() {
        for verb in RemoteFeature.tabEditing + [RemoteFeature.split] {
            XCTAssertTrue(RemoteBroker.features.contains(verb),
                          "a current peer must advertise \(verb)")
        }
        XCTAssertTrue(RemoteBroker.features.contains(RemoteFeature.fsRead),
                      "and must not have lost what piece 1 advertised")
    }

    /// Every verb the client gates on must also have a sentence of its own —
    /// the fallback ("do that") is what a forgotten entry looks like, and it
    /// reads as a shrug in the one place the user is being asked to go and
    /// update another Mac.
    func testEveryGatedVerbHasItsOwnSentence() {
        for verb in RemoteBroker.features {
            XCTAssertNotEqual(RemoteFeature.describe(verb), "do that",
                              "\(verb) has no sentence of its own")
        }
    }

    /// And the version is deliberately NOT bumped: `Resources/remote/protocol.js`
    /// requires exact equality, so a bump is a fatal error on every browser
    /// page left open across an app update — for a feature browsers do not
    /// have. The feature list exists precisely so this number can stay put.
    func testTheProtocolVersionIsUnchanged() {
        XCTAssertEqual(RemoteBroker.protocolVersion, 2)
    }

    /// The control case. Every negative above is worthless if the verbs never
    /// reach the wire at all.
    func testACurrentPeerIsStillSentAllThree() throws {
        let split = try showSplitMirror(features: RemoteBroker.features)
        let pane = try XCTUnwrap(mirroredTab.panes[0] as? PaneContainer)

        delegate.applyPaneRename(pane, name: "build")
        pick("Green", in: pane.titleBarContextMenu())
        try XCTUnwrap(split.onDividerDragEnd)(split)
        delegate.tabManager.activeTab?.activePane = pane
        delegate.splitAndFocus(sideBySide: true)

        XCTAssertEqual(client.sentRenames().map(\.target), ["%p1"])
        XCTAssertEqual(client.sentColors().map(\.color), ["green"])
        XCTAssertEqual(client.sentRatios().map(\.target), ["%p1"])
        XCTAssertEqual(client.sentSplits().map(\.sideBySide), [true])
        XCTAssertNil(host.actionRefusal)
    }
}
