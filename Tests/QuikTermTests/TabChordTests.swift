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

    /// The tab's extent must be wide enough to hold its full label
    /// (chord + title). If extent uses size.width alone, the tab undersizes
    /// by chordWidth and the label overflows into the close zone.
    func testTabLabelFitsInReservedSpace() {
        // Test with and without attention dot
        for attention in [false, true] {
            // Short title (should fit easily)
            let shortTab = TabItemView(index: 0, title: "A", active: true,
                                       placement: .top, color: nil, attention: attention)
            let dotPad: CGFloat = attention ? 10 : 0
            let available = shortTab.extent - TabItemView.leadPad - dotPad - TabItemView.closeZone
            XCTAssertLessThanOrEqual(shortTab.textSize.width, available,
                                     "Short title (A) should fit; attention=\(attention)")

            // Common title
            let commonTab = TabItemView(index: 0, title: "Job Costing", active: true,
                                        placement: .top, color: nil, attention: attention)
            let dotPad2: CGFloat = attention ? 10 : 0
            let available2 = commonTab.extent - TabItemView.leadPad - dotPad2 - TabItemView.closeZone
            XCTAssertLessThanOrEqual(commonTab.textSize.width, available2,
                                     "Common title (Job Costing) should fit; attention=\(attention)")

            // Long title (will be truncated)
            let longTab = TabItemView(index: 0, title: String(repeating: "X", count: 50), active: true,
                                      placement: .top, color: nil, attention: attention)
            let dotPad3: CGFloat = attention ? 10 : 0
            let available3 = longTab.extent - TabItemView.leadPad - dotPad3 - TabItemView.closeZone
            XCTAssertLessThanOrEqual(longTab.textSize.width, available3,
                                     "Long truncated title should fit; attention=\(attention)")
        }
    }
}
