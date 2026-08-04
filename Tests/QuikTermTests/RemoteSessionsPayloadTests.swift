import XCTest
import AppKit
import QuikTermControl
@testable import QuikTermCore

/// A bare NSView that opts into `CustomTitledPane` so tests can exercise
/// pane-title plumbing without building a real ghostty surface (which
/// `PaneContainer` requires).
private final class FakeTitledView: NSView, CustomTitledPane {
    var customTitle: String?
}

final class RemoteSessionsPayloadTests: XCTestCase {
    private func makeFacade(_ tabManager: TabManager) -> AppControlFacade {
        AppControlFacade(
            tabManager: tabManager, appVersion: "test",
            focusPane: { _ in }, persist: {},
            commandStore: CommandStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/commands.json")),
            savedTabStore: SavedTabStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/saved-tabs.json")),
            openSavedTab: { _ in }, saveActiveTab: { _ in },
            reloadConfig: {}, openExternally: { _ in },
            isOwnRemoteURL: { _ in false })
    }

    // MARK: - Layout tree

    func testSinglePaneTabYieldsLeafLayout() {
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(cwd: "/tmp")
        let tab = makeFacade(m).listTabs()[0]

        guard case .leaf(let paneId)? = tab.layout else {
            return XCTFail("expected a leaf layout, got \(String(describing: tab.layout))")
        }
        XCTAssertEqual(paneId, tab.panes[0].id)
    }

    /// Side-by-side split whose second child is itself a stacked split —
    /// exercises tree shape, ratios, and that leaf ids line up with the
    /// panes `listTabs()` reports alongside the layout.
    func testNestedSplitLayoutTreeAndRatios() {
        let layout = PaneLayoutSession.split(
            sideBySide: true, ratio: 0.4,
            first: .leaf(cwd: "/a", command: nil, zoom: nil, title: nil, color: nil),
            second: .split(
                sideBySide: false, ratio: 0.5,
                first: .leaf(cwd: "/b", command: nil, zoom: nil, title: nil, color: nil),
                second: .leaf(cwd: "/c", command: nil, zoom: nil, title: nil, color: nil)))
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(layout: layout)
        let tab = makeFacade(m).listTabs()[0]
        XCTAssertEqual(tab.panes.count, 3)

        guard case .split(let outerSideBySide, let outerRatio, let first, let second)? = tab.layout
        else {
            return XCTFail("expected a split layout, got \(String(describing: tab.layout))")
        }
        XCTAssertTrue(outerSideBySide)
        XCTAssertEqual(outerRatio, 0.4, accuracy: 0.01)

        guard case .leaf(let firstId) = first else {
            return XCTFail("expected a leaf, got \(first)")
        }
        XCTAssertEqual(firstId, tab.panes[0].id)

        guard case .split(let innerSideBySide, let innerRatio, let innerFirst, let innerSecond)
            = second
        else {
            return XCTFail("expected a nested split, got \(second)")
        }
        XCTAssertFalse(innerSideBySide)
        XCTAssertEqual(innerRatio, 0.5, accuracy: 0.01)

        guard case .leaf(let secondId) = innerFirst else {
            return XCTFail("expected a leaf, got \(innerFirst)")
        }
        XCTAssertEqual(secondId, tab.panes[1].id)

        guard case .leaf(let thirdId) = innerSecond else {
            return XCTFail("expected a leaf, got \(innerSecond)")
        }
        XCTAssertEqual(thirdId, tab.panes[2].id)
    }

    // MARK: - Tab color

    func testTabColorRoundTrips() {
        let m = TabManager(viewFactory: { _ in NSView() })
        let tab = m.newTab(cwd: nil)
        tab.color = .purple
        XCTAssertEqual(makeFacade(m).listTabs()[0].color, "purple")
    }

    func testTabWithoutColorHasNilColor() {
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(cwd: nil)
        XCTAssertNil(makeFacade(m).listTabs()[0].color)
    }

    // MARK: - Custom pane title

    func testCustomPaneTitleRoundTrips() {
        let m = TabManager(viewFactory: { _ in FakeTitledView() })
        let tab = m.newTab(cwd: nil)
        (tab.panes[0] as? FakeTitledView)?.customTitle = "Build"

        let pane = makeFacade(m).listTabs()[0].panes[0]
        XCTAssertEqual(pane.title, "Build")
        XCTAssertEqual(pane.name, "Build") // pre-existing field stays in sync
    }

    /// `title` used to be nil unless the user had named the pane, which
    /// left the browser's title strip blank for every ordinary pane. It now
    /// carries the same label the desktop's `PaneTitleBar` shows — via the
    /// one shared `paneDisplayTitle` rule, so the two cannot drift — while
    /// `name` stays custom-only for the CLI.
    func testPaneWithoutCustomTitleFallsBackLikeTheDesktopTitleBar() {
        let m = TabManager(viewFactory: { _ in FakeTitledView() })
        _ = m.newTab(cwd: nil)
        let pane = makeFacade(m).listTabs()[0].panes[0]
        XCTAssertNil(pane.name)
        XCTAssertEqual(pane.title, paneDisplayTitle(customTitle: nil, cwd: pane.pwd))
        XCTAssertEqual(pane.title, "Terminal") // no surface in a unit test => no pwd
    }

    /// Every pane on the wire, named or not, agrees with the desktop rule.
    func testEveryPaneTitleMatchesTheSharedRule() {
        let m = TabManager(viewFactory: { _ in FakeTitledView() })
        let tab = m.newTab(cwd: "/tmp")
        (tab.panes[0] as? FakeTitledView)?.customTitle = "Build"
        for pane in makeFacade(m).listTabs()[0].panes {
            XCTAssertEqual(pane.title,
                           paneDisplayTitle(customTitle: pane.name, cwd: pane.pwd),
                           "pane \(pane.id)")
        }
    }

    // MARK: - paneCustomTitle helper, in isolation

    func testPaneCustomTitleReadsConformingView() {
        let view = FakeTitledView()
        view.customTitle = "Logs"
        XCTAssertEqual(paneCustomTitle(view), "Logs")
    }

    func testPaneCustomTitleIsNilForPlainView() {
        XCTAssertNil(paneCustomTitle(NSView()))
    }

    // MARK: - saveCurrentTab refuses a browser tab

    /// `SavedTab` can represent a browser tab now (owner decision 2), so this
    /// refusal is no longer about what can be stored -- it is about the
    /// remote's blindness. `saveCurrentTab` names *whatever is active on the
    /// desktop*, which the remote cannot see when that is a browser tab
    /// (`remoteVisibleTabs` filters it out), so a client asking to save "the
    /// current tab" would silently mint one out of a page it has no idea is
    /// there. ⌘⇧S on the desk is fine; this is not.
    func testSaveCurrentTabRefusesWhenActiveTabIsABrowserTab() {
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(pane: BrowserPaneView(tokens: InMemoryPeerTokenStore()), cwd: nil)
        XCTAssertTrue(m.activeTab?.isBrowser == true, "test setup: active tab must be a browser tab")

        let failure = makeFacade(m).saveCurrentTab(name: "whatever")
        XCTAssertEqual(failure?.code, .notFound)
    }

    func testSaveCurrentTabStillWorksForAnOrdinaryTab() {
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(cwd: nil)
        XCTAssertNil(makeFacade(m).saveCurrentTab(name: "whatever"))
    }

    // MARK: - split/changeDirectory refuse a browser tab via the nil-target fallback

    /// `split(pane: nil, ...)` and `changeDirectory(pane: nil, ...)` both
    /// resolve through `resolvePane(nil)`, which is "whatever's *currently*
    /// focused" — live, not fixed at some earlier attach. A remote's
    /// untargeted split/cd (see `RemoteBroker`'s nil-target streams) lands
    /// here with no string for `RemoteBroker.isRemotelyAddressable` to have
    /// checked. If the desktop user is looking at a browser tab at that
    /// moment, `TabManager.split` would happily splice a second, ordinary
    /// pane into it — and `Tab.isBrowser` (true only for a single-pane
    /// browser tab) would then read `false`, exposing the whole tab,
    /// browser pane included, to the remote on the next `sessions` push.
    /// This is what makes the invariant comment on `Tab.isBrowser` ("checked
    /// rather than assumed") actually true.
    func testSplitRefusesWhenTheResolvedPaneIsABrowserPane() {
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(pane: BrowserPaneView(tokens: InMemoryPeerTokenStore()), cwd: nil)
        XCTAssertTrue(m.activeTab?.isBrowser == true, "test setup: active tab must be a browser tab")

        let result = makeFacade(m).split(pane: nil, sideBySide: true, name: nil)
        guard case .failure(let failure) = result else {
            return XCTFail("expected a failure, got \(result)")
        }
        XCTAssertEqual(failure.code, .notFound)
        XCTAssertEqual(m.activeTab?.panes.count, 1, "no pane was spliced into the browser tab")
        XCTAssertTrue(m.activeTab?.isBrowser == true, "the tab must still read as a browser tab")
    }

    /// Positive control: an ordinary (non-browser) pane still splits, so the
    /// new guard has not broken normal use, local or remote.
    func testSplitStillWorksWhenTheResolvedPaneIsAnOrdinaryPane() {
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(cwd: nil)

        let result = makeFacade(m).split(pane: nil, sideBySide: true, name: nil)
        guard case .success = result else {
            return XCTFail("expected success, got \(result)")
        }
        XCTAssertEqual(m.activeTab?.panes.count, 2)
    }

    func testChangeDirectoryRefusesWhenTheResolvedPaneIsABrowserPane() {
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(pane: BrowserPaneView(tokens: InMemoryPeerTokenStore()), cwd: nil)

        let failure = makeFacade(m).changeDirectory(pane: nil, path: NSHomeDirectory())
        XCTAssertEqual(failure?.code, .notFound)
    }

    // MARK: - setSplitRatio

    /// Builds the same nested layout `testNestedSplitLayoutTreeAndRatios`
    /// reads, against a *real* `TabManager`/`PaneSplitView` tree (not a
    /// fake), so `setSplitRatio`'s divider arithmetic is exercised against
    /// the actual view hierarchy rather than a canned return value.
    private func makeNestedSplitFacade() -> (facade: AppControlFacade, panes: [String]) {
        let layout = PaneLayoutSession.split(
            sideBySide: true, ratio: 0.4,
            first: .leaf(cwd: "/a", command: nil, zoom: nil, title: nil, color: nil),
            second: .split(
                sideBySide: false, ratio: 0.5,
                first: .leaf(cwd: "/b", command: nil, zoom: nil, title: nil, color: nil),
                second: .leaf(cwd: "/c", command: nil, zoom: nil, title: nil, color: nil)))
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(layout: layout)
        let facade = makeFacade(m)
        let panes = facade.listTabs()[0].panes.map(\.id)
        return (facade, panes)
    }

    /// Naming the LEADING pane of a split stores its ratio directly.
    func testSetSplitRatioAppliesDirectlyToTheLeadingPane() {
        let (facade, panes) = makeNestedSplitFacade()
        XCTAssertNil(facade.setSplitRatio(pane: panes[0], ratio: 0.3))

        guard case .split(_, let outerRatio, _, _)? = facade.listTabs()[0].layout else {
            return XCTFail("expected a split layout")
        }
        XCTAssertEqual(outerRatio, 0.3, accuracy: 0.01)
    }

    /// Naming the TRAILING pane of a split stores the complement, because
    /// `LayoutNode.ratio` is always the leading child's share.
    func testSetSplitRatioOnTheTrailingPaneStoresTheComplement() {
        let (facade, panes) = makeNestedSplitFacade()
        // panes[2] is "/c", the trailing (second) leaf of the inner split.
        XCTAssertNil(facade.setSplitRatio(pane: panes[2], ratio: 0.3))

        guard case .split(_, let outerRatio, _, let second)? = facade.listTabs()[0].layout,
              case .split(_, let innerRatio, _, _) = second else {
            return XCTFail("expected a nested split layout")
        }
        XCTAssertEqual(innerRatio, 0.7, accuracy: 0.01)
        // The OUTER divider is bound and asserted rather than discarded: the
        // whole risk in "name the trailing pane, store the complement" is
        // applying it to the wrong divider, and a test that reads only the
        // inner ratio passes just as happily when the outer one moved too.
        // 0.4 is the value `makeNestedSplitFacade` built, untouched.
        XCTAssertEqual(outerRatio, 0.4, accuracy: 0.01,
                       "the divider that was not named must not have moved")
    }

    /// Matches `TabManager.buildLayout`'s own `0.05...0.95` clamp: a divider
    /// outside that range hides a pane entirely, which no wire message
    /// should be able to do.
    ///
    /// The observed share lands at 0.9, not 0.95: `PaneSplitView`'s own
    /// `NSSplitViewDelegate` (`constrainMaxCoordinate`) additionally floors
    /// each side at `minPaneSize` (80pt), and this tab's nominal 800pt
    /// container makes `(800-80)/800 == 0.9` the tighter of the two limits.
    /// `setPosition(_:ofDividerAt:)` clamps to whatever the delegate allows,
    /// same as a live user drag would -- `clampRatio`'s own 0.95 is a floor
    /// under that, not a guarantee of exactly 0.95 in every container size.
    func testSetSplitRatioClampsAnOutOfRangeRequest() {
        let (facade, panes) = makeNestedSplitFacade()
        XCTAssertNil(facade.setSplitRatio(pane: panes[0], ratio: 5.0))

        guard case .split(_, let outerRatio, _, _)? = facade.listTabs()[0].layout else {
            return XCTFail("expected a split layout")
        }
        XCTAssertEqual(outerRatio, 0.9, accuracy: 0.01)
    }

    /// A pane with no parent split (a single-pane tab) answers not_found.
    func testSetSplitRatioOnAnUnsplitPaneIsNotFound() {
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(cwd: nil)
        let facade = makeFacade(m)
        let pane = facade.listTabs()[0].panes[0].id

        let failure = facade.setSplitRatio(pane: pane, ratio: 0.4)
        XCTAssertEqual(failure?.code, .notFound)
    }

    /// An unknown pane id answers not_found, same as every other verb.
    func testSetSplitRatioOnAnUnknownPaneIsNotFound() {
        let (facade, _) = makeNestedSplitFacade()
        let failure = facade.setSplitRatio(pane: "%does-not-exist", ratio: 0.4)
        XCTAssertEqual(failure?.code, .notFound)
    }
}
