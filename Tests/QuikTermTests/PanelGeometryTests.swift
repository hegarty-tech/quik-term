import XCTest
@testable import QuikTermCore

final class PanelGeometryTests: XCTestCase {
    // A 1440x900 screen with 25pt menu bar and 60pt dock at bottom.
    let vf = CGRect(x: 0, y: 60, width: 1440, height: 815)

    func testTopOnscreen() {
        let f = PanelGeometry.onscreenFrame(edge: .top, visibleFrame: vf, thickness: 300)
        XCTAssertEqual(f, CGRect(x: 0, y: 875 - 300, width: 1440, height: 300))
    }

    func testTopOffscreenSitsJustAboveVisibleFrame() {
        let f = PanelGeometry.offscreenFrame(edge: .top, visibleFrame: vf, thickness: 300)
        XCTAssertEqual(f, CGRect(x: 0, y: 875, width: 1440, height: 300))
    }

    func testBottomOnscreen() {
        let f = PanelGeometry.onscreenFrame(edge: .bottom, visibleFrame: vf, thickness: 300)
        XCTAssertEqual(f, CGRect(x: 0, y: 60, width: 1440, height: 300))
    }

    func testBottomOffscreen() {
        let f = PanelGeometry.offscreenFrame(edge: .bottom, visibleFrame: vf, thickness: 300)
        XCTAssertEqual(f, CGRect(x: 0, y: 60 - 300, width: 1440, height: 300))
    }

    func testLeftOnscreenFullHeight() {
        let f = PanelGeometry.onscreenFrame(edge: .left, visibleFrame: vf, thickness: 500)
        XCTAssertEqual(f, CGRect(x: 0, y: 60, width: 500, height: 815))
    }

    func testLeftOffscreen() {
        let f = PanelGeometry.offscreenFrame(edge: .left, visibleFrame: vf, thickness: 500)
        XCTAssertEqual(f, CGRect(x: -500, y: 60, width: 500, height: 815))
    }

    func testRightOnscreen() {
        let f = PanelGeometry.onscreenFrame(edge: .right, visibleFrame: vf, thickness: 500)
        XCTAssertEqual(f, CGRect(x: 1440 - 500, y: 60, width: 500, height: 815))
    }

    func testRightOffscreen() {
        let f = PanelGeometry.offscreenFrame(edge: .right, visibleFrame: vf, thickness: 500)
        XCTAssertEqual(f, CGRect(x: 1440, y: 60, width: 500, height: 815))
    }

    func testClampThickness() {
        XCTAssertEqual(PanelGeometry.clampThickness(50, edge: .top, visibleFrame: vf), 150)
        XCTAssertEqual(PanelGeometry.clampThickness(10_000, edge: .top, visibleFrame: vf),
                       815 * 0.9, accuracy: 0.001)
        XCTAssertEqual(PanelGeometry.clampThickness(10_000, edge: .left, visibleFrame: vf),
                       1440 * 0.9, accuracy: 0.001)
        XCTAssertEqual(PanelGeometry.clampThickness(300, edge: .top, visibleFrame: vf), 300)
    }

    func testTabBarPlacementIsOppositeEdge() {
        XCTAssertEqual(TabBarPlacement.resolve(edge: .top), .bottom)
        XCTAssertEqual(TabBarPlacement.resolve(edge: .bottom), .top)
        XCTAssertEqual(TabBarPlacement.resolve(edge: .left), .right)
        XCTAssertEqual(TabBarPlacement.resolve(edge: .right), .left)
    }

    func testTabBarPlacementOrientation() {
        XCTAssertTrue(TabBarPlacement.top.isHorizontal)
        XCTAssertTrue(TabBarPlacement.bottom.isHorizontal)
        XCTAssertFalse(TabBarPlacement.left.isHorizontal)
        XCTAssertFalse(TabBarPlacement.right.isHorizontal)
    }
}
