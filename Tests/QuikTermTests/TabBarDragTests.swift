import XCTest
import AppKit
@testable import QuikTermCore

final class TabBarDragTests: XCTestCase {
    private func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint,
                            window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    func testDragReordersTabs() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 100),
            styleMask: .borderless, backing: .buffered, defer: false)
        let bar = TabBarView()
        bar.frame = NSRect(x: 0, y: 0, width: 600, height: 30)
        window.contentView!.addSubview(bar)

        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(cwd: "/aa")
        _ = m.newTab(cwd: "/bb")
        _ = m.newTab(cwd: "/cc")
        bar.update(tabs: m.tabs, activeIndex: 0)
        bar.layoutSubtreeIfNeeded()

        var reorder: (Int, Int)?
        bar.onReorder = { reorder = ($0, $1) }

        let items = bar.subviews.first!.subviews.filter {
            String(describing: type(of: $0)) == "TabItemView"
        }
        XCTAssertEqual(items.count, 3)
        let first = items[0]
        let lastFrame = items[2].convert(items[2].bounds, to: nil)
        let firstFrame = first.convert(first.bounds, to: nil)
        XCTAssertGreaterThan(first.frame.width, 0, "items not laid out")

        // Press the first tab, drag to beyond the last tab, release.
        first.mouseDown(with: mouseEvent(
            .leftMouseDown, at: NSPoint(x: firstFrame.midX, y: firstFrame.midY),
            window: window))
        // What the real app does mid-gesture: selection refreshes the bar
        // and the panel's layout pass re-assigns placement. Neither may
        // destroy the pressed item.
        bar.update(tabs: m.tabs, activeIndex: 0)
        let samePlacement = bar.placement
        bar.placement = samePlacement
        first.mouseDragged(with: mouseEvent(
            .leftMouseDragged, at: NSPoint(x: lastFrame.maxX, y: lastFrame.midY),
            window: window))
        first.mouseUp(with: mouseEvent(
            .leftMouseUp, at: NSPoint(x: lastFrame.maxX, y: lastFrame.midY),
            window: window))

        XCTAssertNotNil(reorder, "drag did not trigger a reorder")
        XCTAssertEqual(reorder?.0, 0)
        XCTAssertEqual(reorder?.1, 2)
        XCTAssertTrue(first.superview != nil, "pressed item was destroyed mid-drag")
    }

    func testVerticalDragReordersTabs() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 600),
            styleMask: .borderless, backing: .buffered, defer: false)
        let bar = TabBarView()
        bar.frame = NSRect(x: 0, y: 0, width: 30, height: 600)
        window.contentView!.addSubview(bar)
        bar.placement = .left

        let m = TabManager(viewFactory: { _ in NSView() })
        _ = m.newTab(cwd: "/aa")
        _ = m.newTab(cwd: "/bb")
        _ = m.newTab(cwd: "/cc")
        bar.update(tabs: m.tabs, activeIndex: 0)
        bar.layoutSubtreeIfNeeded()

        var reorder: (Int, Int)?
        bar.onReorder = { reorder = ($0, $1) }

        let items = bar.subviews.first!.subviews.filter {
            String(describing: type(of: $0)) == "TabItemView"
        }
        XCTAssertEqual(items.count, 3)
        let first = items[0] // topmost
        let firstFrame = first.convert(first.bounds, to: nil)
        let lastFrame = items[2].convert(items[2].bounds, to: nil)

        first.mouseDown(with: mouseEvent(
            .leftMouseDown, at: NSPoint(x: firstFrame.midX, y: firstFrame.midY),
            window: window))
        first.mouseDragged(with: mouseEvent(
            .leftMouseDragged, at: NSPoint(x: lastFrame.midX, y: lastFrame.minY),
            window: window))
        first.mouseUp(with: mouseEvent(
            .leftMouseUp, at: NSPoint(x: lastFrame.midX, y: lastFrame.minY),
            window: window))

        XCTAssertEqual(reorder?.0, 0)
        XCTAssertEqual(reorder?.1, 2)
    }
}
