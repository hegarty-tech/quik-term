import XCTest
@testable import QuikTermCore

final class TabColorMenuTests: XCTestCase {
    func testMenuHasEveryColorPlusNoColor() {
        let menu = TabColorMenu.menu(current: nil) { _ in }
        // 8 named colors + separator + "No Color"
        XCTAssertEqual(menu.items.count, TabColor.allCases.count + 2)
        XCTAssertTrue(menu.items.contains { $0.title == "No Color" })
    }

    func testCurrentColorIsChecked() {
        let menu = TabColorMenu.menu(current: .blue) { _ in }
        let blue = menu.items.first { $0.title == "Blue" }
        XCTAssertEqual(blue?.state, .on)
        let none = menu.items.first { $0.title == "No Color" }
        XCTAssertEqual(none?.state, .off)
    }

    func testPickingMapsToColorAndClear() {
        var picked: [TabColor?] = []
        let menu = TabColorMenu.menu(current: nil) { picked.append($0) }
        let green = menu.items.first { $0.title == "Green" }!
        _ = green.target?.perform(green.action, with: green)
        let none = menu.items.first { $0.title == "No Color" }!
        _ = none.target?.perform(none.action, with: none)
        XCTAssertEqual(picked, [.green, TabColor?.none])
    }
}
