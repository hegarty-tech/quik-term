import XCTest
import AppKit
@testable import QuikTermCore

/// `TabBarView.update` runs on every title/pwd/attention refresh — shells
/// with prompt integration re-emit both at every prompt — so an update that
/// changes nothing must not tear down and rebuild the item views.
final class TabBarUpdateTests: XCTestCase {
    private func items(_ bar: TabBarView) -> [NSView] {
        bar.subviews.first!.subviews.filter {
            String(describing: type(of: $0)) == "TabItemView"
        }
    }

    func testAnUnchangedUpdateKeepsTheSameItemViews() {
        let bar = TabBarView()
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(cwd: "/aa")
        _ = m.newTab(cwd: "/bb")
        bar.update(tabs: m.tabs, activeIndex: 0)
        let before = items(bar).map(ObjectIdentifier.init)
        XCTAssertEqual(before.count, 2, "precondition: the bar has both tabs")

        bar.update(tabs: m.tabs, activeIndex: 0)

        XCTAssertEqual(items(bar).map(ObjectIdentifier.init), before,
                       "an update that changed nothing rebuilt every tab item")
    }

    func testAChangedActiveIndexStillRebuilds() {
        let bar = TabBarView()
        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(cwd: "/aa")
        _ = m.newTab(cwd: "/bb")
        bar.update(tabs: m.tabs, activeIndex: 0)
        let before = items(bar).map(ObjectIdentifier.init)

        bar.update(tabs: m.tabs, activeIndex: 1)

        // Pins today's granularity — a rebuild — as the visible proof the
        // change was not swallowed by the unchanged-update fast path. If
        // items ever learn to restyle in place, assert on their state instead.
        XCTAssertNotEqual(items(bar).map(ObjectIdentifier.init), before,
                          "an active-index change was swallowed")
    }

    func testTheFirstUpdateWithNoTabsStillBuildsTheAddButton() {
        let bar = TabBarView()

        bar.update(tabs: [], activeIndex: 0)

        // An empty tab list matches the bar's initial (empty) snapshot, but
        // the first update must still build the "+" button.
        XCTAssertFalse(bar.subviews.first!.subviews.isEmpty,
                       "the first update built nothing — no New Tab button")
    }
}
