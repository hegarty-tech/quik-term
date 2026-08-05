import AppKit
import XCTest
@testable import QuikTermCore

/// Shells with prompt integration re-emit the same OSC title and OSC 7 pwd
/// at every prompt. `surfaceTitleChanged`/`surfacePwdChanged` must treat a
/// value that did not change as a no-op — not re-run the tab-bar rebuild,
/// the session snapshot and the remote `sessions` fan-out per Enter press.
///
/// The browser-tab title path (`newBrowserTab`'s `onTitleChange`) has had
/// exactly this guard from the start; these pin the terminal siblings.
final class PromptEventCoalescingTests: XCTestCase {
    private var delegate: AppDelegate!
    private var sessionURL: URL!

    override func setUp() {
        super.setUp()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        sessionURL = base.appendingPathComponent("session.json")
        delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in
            PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
        })
        delegate.contentView = PanelContentView(tabBar: TabBarView())
        // `persistSession` reads panel thickness.
        delegate.panelController = PanelController(config: .default, thickness: (450, 650))
        // A short debounce so "a save was scheduled" becomes an observable
        // file within one pump — the only window the final `SessionStore`
        // leaves onto `persistSession`.
        delegate.sessionStore = SessionStore(url: sessionURL, debounceInterval: 0.05)
        delegate.savedTabStore = SavedTabStore(
            url: base.appendingPathComponent("saved-tabs.json"))
        BrowserTabWiringTests.redirectStores(delegate, base: base)
        delegate.wireTabBar(delegate.contentView.tabBar)
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        delegate.tabManager.select(index: 0)
    }

    override func tearDown() {
        delegate = nil
        super.tearDown()
    }

    private var tab: Tab { delegate.tabManager.tabs[0] }

    private func itemViews() -> [ObjectIdentifier] {
        delegate.contentView.tabBar.subviews.first!.subviews
            .filter { String(describing: type(of: $0)) == "TabItemView" }
            .map(ObjectIdentifier.init)
    }

    /// Pumps the main run loop until `condition` holds or the deadline
    /// passes — the debounced save fires on main, so a blocked test would
    /// wait on work it is itself preventing.
    private func waitPumpingMain(_ timeout: TimeInterval = 3,
                                 until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    /// Pumps the main run loop for a fixed spell — for asserting that
    /// something does NOT happen, where there is no condition to wait on.
    private func pump(for seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    private var sessionFileExists: Bool {
        FileManager.default.fileExists(atPath: sessionURL.path)
    }

    func testARepeatedIdenticalPwdSchedulesNoSave() throws {
        let surface = try XCTUnwrap(tab.panes[0].paneSurface)
        tab.activePane = tab.panes[0]
        delegate.surfacePwdChanged(surface, pwd: "/usr/local")
        waitPumpingMain { self.sessionFileExists }
        XCTAssertTrue(sessionFileExists, "precondition: a real pwd change persists")
        try FileManager.default.removeItem(at: sessionURL)

        delegate.surfacePwdChanged(surface, pwd: "/usr/local")

        // Generous against the 0.05s debounce: if a save was scheduled at
        // all, it lands well inside this window and springs the trap.
        pump(for: 0.3)
        XCTAssertFalse(sessionFileExists,
                       "an unchanged pwd re-ran the whole persist pipeline")

        // And the guard must not over-block: a real change still lands.
        delegate.surfacePwdChanged(surface, pwd: "/opt")
        XCTAssertEqual(tab.lastCwd, "/opt")
        waitPumpingMain { self.sessionFileExists }
        XCTAssertTrue(sessionFileExists, "a changed pwd no longer persists")
    }

    func testARepeatedIdenticalTitleLeavesTheTabBarAlone() throws {
        let surface = try XCTUnwrap(tab.panes[0].paneSurface)
        tab.activePane = tab.panes[0]
        delegate.surfaceTitleChanged(surface, title: "bill@laptop: ~")
        let before = itemViews()
        XCTAssertFalse(before.isEmpty, "precondition: the bar has an item")

        delegate.surfaceTitleChanged(surface, title: "bill@laptop: ~")

        XCTAssertEqual(itemViews(), before,
                       "an unchanged title rebuilt the tab bar")

        // And the guard must not over-block: a real change still lands.
        delegate.surfaceTitleChanged(surface, title: "vim")
        XCTAssertEqual(tab.title, "vim")
    }
}
