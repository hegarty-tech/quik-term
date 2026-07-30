import XCTest
@testable import QuikTermCore

final class TabChordTests: XCTestCase {
    /// The chord shown on a tab is exactly what cmd+N selects.
    func testTheFirstNineTabsGetTheirChord() {
        XCTAssertEqual(TabItemView.chord(for: 0), "⌘1 ")
        XCTAssertEqual(TabItemView.chord(for: 8), "⌘9 ")
    }

    /// cmd+0 is pane zoom, not tab ten, so there is nothing to advertise.
    func testTabsBeyondTheNinthGetNoChord() {
        XCTAssertNil(TabItemView.chord(for: 9))
        XCTAssertNil(TabItemView.chord(for: 42))
    }

    func testTheChordUsesTheCommandSymbolNotTheWord() {
        let chord = TabItemView.chord(for: 0)
        XCTAssertEqual(chord?.first, "\u{2318}")
        XCTAssertFalse(chord?.lowercased().contains("cmd") ?? true)
    }

    /// The chord is a drawing concern. If it ever reaches displayTitle it
    /// lands in `quikterm list`, the remote's tab strip, the palette's
    /// current-tab name and every saved tab name.
    func testDisplayTitleCarriesNoChord() {
        let m = TabManager(viewFactory: { _ in NSView() })
        let tab = m.newTab(cwd: "/tmp")
        tab.customName = "Job Costing"
        XCTAssertEqual(tab.displayTitle, "Job Costing")
        XCTAssertFalse(tab.displayTitle.contains("\u{2318}"))
    }
}
