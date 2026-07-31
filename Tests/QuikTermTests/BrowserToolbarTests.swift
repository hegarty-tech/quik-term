import XCTest
import AppKit
@testable import QuikTermCore

/// cmd+R already reloaded the page; only the visible control was missing.
final class BrowserToolbarTests: XCTestCase {
    private func laidOutPane() -> BrowserPaneView {
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        pane.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        pane.layoutSubtreeIfNeeded()
        return pane
    }

    private func button(_ description: String, in pane: BrowserPaneView) -> NSButton? {
        pane.subviews.compactMap { $0 as? NSButton }
            .first { $0.image?.accessibilityDescription == description }
    }

    func testReloadButtonExistsAndIsWiredToReload() {
        let pane = laidOutPane()
        guard let reload = button("Reload", in: pane) else {
            return XCTFail("toolbar has no Reload button")
        }
        XCTAssertTrue(reload.target === pane)
        XCTAssertEqual(NSStringFromSelector(reload.action!), "reloadClicked")
    }

    /// Between forward and the address field, where every browser puts it.
    func testReloadSitsBetweenForwardAndTheURLField() {
        let pane = laidOutPane()
        guard let reload = button("Reload", in: pane),
              let forward = button("Forward", in: pane),
              let field = pane.subviews.compactMap({ $0 as? NSTextField }).first
        else { return XCTFail("toolbar is missing an expected control") }
        XCTAssertGreaterThanOrEqual(reload.frame.minX, forward.frame.maxX)
        XCTAssertLessThanOrEqual(reload.frame.maxX, field.frame.minX)
    }
}
