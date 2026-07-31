import XCTest
import AppKit
@testable import QuikTermCore

/// QuikTerm is LSUIElement and sets no main menu, so AppKit had nowhere to
/// route cmd+X/C/V from and they did nothing anywhere in the app. This menu
/// is never displayed; it exists purely as that routing target.
final class EditMenuTests: XCTestCase {
    private func editMenu() -> NSMenu {
        let root = AppDelegate().buildEditMenu()
        return root.items.first!.submenu!
    }

    func testEditMenuCarriesTheFourClipboardItems() {
        let edit = editMenu()
        XCTAssertEqual(edit.items.map(\.title),
                       ["Cut", "Copy", "Paste", "Select All"])
        XCTAssertEqual(edit.items.map(\.keyEquivalent), ["x", "c", "v", "a"])
        XCTAssertEqual(edit.items.map { NSStringFromSelector($0.action!) },
                       ["cut:", "copy:", "paste:", "selectAll:"])
    }

    /// The safety property the whole design rests on. A nil target makes
    /// AppKit resolve the action against the first responder chain, so with
    /// a terminal focused -- GhosttySurfaceView implements none of these --
    /// every item is disabled, and a disabled item does NOT consume its key
    /// equivalent. That is what leaves cmd+x/c/v to libghostty's own
    /// bindings. A non-nil target here would silently break terminal copy.
    func testEveryItemUsesFirstResponderDispatch() {
        for item in editMenu().items {
            XCTAssertNil(item.target, "\(item.title) must dispatch to the first responder")
        }
    }

    /// The parity test walks buildMenu() demanding a palette counterpart for
    /// every item. Cut and Paste are not palette actions, so the two menus
    /// must stay apart.
    func testTheEditMenuIsNotPartOfTheStatusBarMenu() {
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        _ = delegate.tabManager.newTab(cwd: nil)
        let titles = delegate.buildMenu().items.map(\.title)
        for clipboard in ["Cut", "Copy", "Paste", "Select All"] {
            XCTAssertFalse(titles.contains(clipboard))
        }
    }
}
