import XCTest
@testable import QuikTermCore
@testable import QuikTermControl

final class BrowserTabModelTests: XCTestCase {
    func testPaneBrowserIsNilForAPlainPane() {
        XCTAssertNil(NSView().paneBrowser)
    }

    func testPaneBrowserFindsABrowserPane() {
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        XCTAssertTrue(pane.paneBrowser === pane)
    }

    func testTabIsBrowserOnlyWithASingleBrowserPane() {
        let browser = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        XCTAssertTrue(Tab(pane: browser, cwd: nil).isBrowser)
        XCTAssertFalse(Tab(pane: NSView(), cwd: nil).isBrowser)
    }

    /// A browser pane has no terminal, and nothing may force-unwrap one.
    func testBrowserPaneHasNoSurface() {
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        XCTAssertNil(pane.paneSurface)
    }
}

final class RemoteVisibilityTests: XCTestCase {
    private func tab(_ id: String, kind: String? = nil) -> TabInfo {
        TabInfo(id: id, position: 1, title: id, active: false, panes: [], kind: kind)
    }

    func testBrowserTabsAreDroppedFromThePayload() {
        let visible = RemoteBroker.remoteVisibleTabs([
            tab("@1"),
            tab("@2", kind: TabInfo.browserKind),
            tab("@3"),
        ])
        XCTAssertEqual(visible.map(\.id), ["@1", "@3"])
    }

    /// A normal state now that cmd+shift+t exists: every open tab is a
    /// browser, so the remote is sent no tabs at all and keeps showing
    /// whatever it was showing (`activeTab()` falls back to `tabs[0] ||
    /// null`).
    func testAllBrowserTabsYieldAnEmptyPayload() {
        let visible = RemoteBroker.remoteVisibleTabs([
            tab("@1", kind: TabInfo.browserKind),
            tab("@2", kind: TabInfo.browserKind),
        ])
        XCTAssertEqual(visible.map(\.id), [])
        XCTAssertTrue(visible.isEmpty)
    }

    func testTerminalOnlyListIsUnchanged() {
        let tabs = [tab("@1"), tab("@2")]
        XCTAssertEqual(RemoteBroker.remoteVisibleTabs(tabs).map(\.id), ["@1", "@2"])
    }

    /// The client never reads `position`, so filtering deliberately leaves
    /// the desktop's numbering alone rather than renumbering. Pinned so a
    /// future "tidy the gaps" change has to argue with a test.
    func testPositionsAreNotRenumbered() {
        let visible = RemoteBroker.remoteVisibleTabs([
            TabInfo(id: "@1", position: 1, title: "a", active: false, panes: []),
            TabInfo(id: "@2", position: 2, title: "b", active: false,
                    panes: [], kind: TabInfo.browserKind),
            TabInfo(id: "@3", position: 3, title: "c", active: false, panes: []),
        ])
        XCTAssertEqual(visible.map(\.position), [1, 3])
    }
}

/// Visibility (filtering the `sessions` payload) is only half the fix: a
/// remote can still hand a target string straight to `facade.close` and
/// friends. `ControlNameResolver` accepts ids, pane ids, bare names
/// (case-insensitively) AND a `tab/pane` path form -- so a guard that
/// hand-rolls its own string comparisons is one bug away from disagreeing
/// with it. These tests exist to pin the resolver-backed guard against
/// exactly the bypasses a hand-rolled comparison would miss.
final class RemoteAddressabilityTests: XCTestCase {
    /// Terminal tab "Terminal" (pane "%1", unnamed) and browser tab "Docs"
    /// (pane "%2", named "Docs") -- shared by every test below so the path
    /// form ("Docs/Docs") and name form ("Docs") both resolve against the
    /// same world.
    private var tabs: [TabInfo] {
        [
            TabInfo(id: "@1", position: 1, title: "Terminal", active: true,
                    panes: [PaneInfo(id: "%1", name: nil, pwd: "/tmp", busy: false,
                                     focused: true, width: 80, height: 24)]),
            TabInfo(id: "@2", position: 2, title: "Docs", active: false,
                    panes: [PaneInfo(id: "%2", name: "Docs", pwd: nil, busy: false,
                                     focused: false, width: 80, height: 24)],
                    kind: TabInfo.browserKind),
        ]
    }

    /// A target that resolves to a browser tab or its pane is refused with
    /// the existing not_found, which is also what a stale palette entry
    /// returns -- so this leaks nothing about what exists.
    func testBrowserTargetsAreNotAddressable() {
        XCTAssertTrue(RemoteBroker.isRemotelyAddressable("@1", tabs: tabs))
        XCTAssertTrue(RemoteBroker.isRemotelyAddressable("%1", tabs: tabs))
        XCTAssertFalse(RemoteBroker.isRemotelyAddressable("@2", tabs: tabs))
        XCTAssertFalse(RemoteBroker.isRemotelyAddressable("%2", tabs: tabs))
        XCTAssertFalse(RemoteBroker.isRemotelyAddressable("Docs", tabs: tabs),
                       "a name must not reach a tab the remote cannot see")
    }

    func testUnknownTargetsStayAddressableSoTheFacadeAnswers() {
        // Not our job to decide an unknown target is invalid -- the facade
        // already answers not_found for those, with its own message.
        XCTAssertTrue(RemoteBroker.isRemotelyAddressable("@99", tabs: []))
    }

    /// The bypass this task exists to close: a hand-rolled `target ==
    /// tab.title` comparison refuses exact-case "Docs" but would let
    /// "docs" or "DOCS" straight through, because `ControlNameResolver`
    /// itself matches names case-insensitively.
    func testBrowserNameBypassIsRefusedRegardlessOfCase() {
        for candidate in ["Docs", "docs", "DOCS", "DoCs"] {
            XCTAssertFalse(RemoteBroker.isRemotelyAddressable(candidate, tabs: tabs),
                           "\"\(candidate)\" resolves to the browser tab's pane")
        }
    }

    /// The other bypass: `ControlNameResolver` also accepts a `tab/pane`
    /// path form (first "/" splits), which a guard built only out of
    /// `target == tab.id || target == tab.title` checks would miss
    /// entirely.
    func testBrowserTabPanePathFormIsRefused() {
        XCTAssertFalse(RemoteBroker.isRemotelyAddressable("Docs/Docs", tabs: tabs))
        XCTAssertFalse(RemoteBroker.isRemotelyAddressable("docs/DOCS", tabs: tabs),
                       "the path form matches case-insensitively too")
    }

    /// The guard must not overcorrect: an ordinary terminal tab stays
    /// addressable by name, in whatever case the resolver accepts, so
    /// normal remote use (close-by-name, run-by-name, etc.) keeps working.
    func testTerminalTabStaysAddressableByName() {
        XCTAssertTrue(RemoteBroker.isRemotelyAddressable("Terminal", tabs: tabs))
        XCTAssertTrue(RemoteBroker.isRemotelyAddressable("terminal", tabs: tabs))
    }

    // MARK: - Ambiguous resolutions fail closed only on the actual overlap

    /// Two panes named "dup", one of them the browser tab's own pane: the
    /// resolver reports `.ambiguous` (not a clean `.pane` match), so the
    /// switch in `isRemotelyAddressable` must inspect the candidate list
    /// itself rather than falling through the `.failure` catch-all that
    /// `.notFound`/`.badRequest` use.
    func testAmbiguousPaneMatchIsRefusedWhenABrowserPaneIsACandidate() {
        let tabs = [
            TabInfo(id: "@1", position: 1, title: "Term1", active: true,
                    panes: [PaneInfo(id: "%1", name: "dup", pwd: nil, busy: false,
                                     focused: true, width: 80, height: 24)]),
            TabInfo(id: "@2", position: 2, title: "Docs", active: false,
                    panes: [PaneInfo(id: "%2", name: "dup", pwd: nil, busy: false,
                                     focused: false, width: 80, height: 24)],
                    kind: TabInfo.browserKind),
        ]
        XCTAssertFalse(RemoteBroker.isRemotelyAddressable("dup", tabs: tabs),
                       "one of the ambiguous candidates is the browser tab's pane")
    }

    /// Same shape, but the collision is between two *tab titles* (so the
    /// resolver's ambiguous candidates are `kind: "tab"`, not `"pane"`) —
    /// exercises the other branch of the candidate check.
    func testAmbiguousTabMatchIsRefusedWhenABrowserTabIsACandidate() {
        let tabs = [
            TabInfo(id: "@1", position: 1, title: "Same", active: true,
                    panes: [PaneInfo(id: "%1", name: nil, pwd: nil, busy: false,
                                     focused: true, width: 80, height: 24)]),
            TabInfo(id: "@2", position: 2, title: "Same", active: false,
                    panes: [PaneInfo(id: "%2", name: "Something", pwd: nil, busy: false,
                                     focused: false, width: 80, height: 24)],
                    kind: TabInfo.browserKind),
        ]
        XCTAssertFalse(RemoteBroker.isRemotelyAddressable("Same", tabs: tabs),
                       "one of the ambiguous tab candidates is the browser tab")
    }

    /// The guard must not blanket-refuse every ambiguous resolution — that
    /// would trade the resolver's specific "is ambiguous, matches: ..."
    /// error for our generic not_found even when no browser tab is
    /// anywhere near the collision, which is a worse answer for ordinary
    /// remote use. A browser tab merely *existing* elsewhere in `tabs`
    /// must not taint an unrelated ambiguity.
    func testAmbiguousStaysAddressableWhenNoCandidateIsABrowserTab() {
        let tabs = [
            TabInfo(id: "@1", position: 1, title: "Term1", active: true,
                    panes: [PaneInfo(id: "%1", name: "dup", pwd: nil, busy: false,
                                     focused: true, width: 80, height: 24)]),
            TabInfo(id: "@2", position: 2, title: "Term2", active: false,
                    panes: [PaneInfo(id: "%2", name: "dup", pwd: nil, busy: false,
                                     focused: false, width: 80, height: 24)]),
            TabInfo(id: "@3", position: 3, title: "Docs", active: false,
                    panes: [PaneInfo(id: "%3", name: "Docs", pwd: nil, busy: false,
                                     focused: false, width: 80, height: 24)],
                    kind: TabInfo.browserKind),
        ]
        XCTAssertTrue(RemoteBroker.isRemotelyAddressable("dup", tabs: tabs),
                      "the ambiguity is between two terminal panes; the unrelated browser tab must not matter")
    }
}
