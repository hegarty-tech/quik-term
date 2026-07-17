import XCTest
@testable import QuikTermCore

final class PaneTitleBarTests: XCTestCase {
    func testContextMenuColorPickFiresOnColor() {
        let bar = PaneTitleBar()
        var picked: [TabColor?] = []
        bar.onColor = { picked.append($0) }
        let menu = bar.makeContextMenu()   // build the menu, drop the reference to it
        let green = menu.items.first { $0.title == "Green" }!
        // If the color-menu target was only retained by a discarded menu,
        // target would be nil here and this would fire nothing.
        _ = green.target?.perform(green.action, with: green)
        XCTAssertEqual(picked, [.green])
    }

    func testContextMenuHasRename() {
        let bar = PaneTitleBar()
        XCTAssertTrue(bar.makeContextMenu().items.contains { $0.title == "Rename…" })
    }
}
