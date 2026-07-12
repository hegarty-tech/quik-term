import XCTest
import AppKit
@testable import QuikTermCore

final class ShortcutTests: XCTestCase {
    private func makeDelegate() -> AppDelegate {
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        _ = delegate.tabManager.newTab(cwd: nil)
        return delegate
    }

    private func arrowEvent(flags: NSEvent.ModifierFlags,
                            keyCode: UInt16 = 123) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero,
            // Arrow keys always carry .function and .numericPad.
            modifierFlags: flags.union([.function, .numericPad]),
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{F702}", charactersIgnoringModifiers: "\u{F702}",
            isARepeat: false, keyCode: keyCode)!
    }

    func testResizeArrowMatchesDespiteFunctionFlags() {
        let delegate = makeDelegate()
        XCTAssertTrue(delegate.handleShortcut(
            arrowEvent(flags: [.command, .control])))
    }

    func testNavigateArrowMatchesDespiteFunctionFlags() {
        let delegate = makeDelegate()
        XCTAssertTrue(delegate.handleShortcut(
            arrowEvent(flags: [.command, .option])))
    }

    func testPlainArrowIsNotSwallowed() {
        let delegate = makeDelegate()
        XCTAssertFalse(delegate.handleShortcut(arrowEvent(flags: [])))
    }

    func testBareControlCharDetection() {
        XCTAssertTrue(GhosttySurfaceView.isBareControlChar("\u{08}"))
        XCTAssertTrue(GhosttySurfaceView.isBareControlChar("\u{03}"))
        XCTAssertFalse(GhosttySurfaceView.isBareControlChar("a"))
        XCTAssertFalse(GhosttySurfaceView.isBareControlChar("あ"))
        XCTAssertFalse(GhosttySurfaceView.isBareControlChar("ab"))
        XCTAssertFalse(GhosttySurfaceView.isBareControlChar(nil))
        XCTAssertFalse(GhosttySurfaceView.isBareControlChar(""))
    }
}
