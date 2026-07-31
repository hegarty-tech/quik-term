import XCTest
import AppKit
@testable import QuikTermCore

/// cmd+X/C/V/A are dispatched from the global key monitor via
/// `NSApp.sendAction(_:to:from:)` with a nil target, so they resolve against
/// whatever is first responder — the field editor, a WKWebView, or nobody at
/// all when a terminal has focus, in which case sendAction returns false and
/// the event falls through to libghostty's own bindings untouched.
///
/// These cover the pure mapping half. The dispatch half is a manual gate:
/// copy/paste in a terminal pane, in the browser, in the URL bar and in the
/// command palette. An end-to-end key test needs a key window and a live
/// responder chain, which is not reliable under `swift test`.
final class ClipboardShortcutTests: XCTestCase {
    private func selectorName(for chars: String) -> String? {
        AppDelegate.clipboardAction(for: chars).map(NSStringFromSelector)
    }

    func testTheFourClipboardKeysMapToTheirSelectors() {
        XCTAssertEqual(selectorName(for: "x"), "cut:")
        XCTAssertEqual(selectorName(for: "c"), "copy:")
        XCTAssertEqual(selectorName(for: "v"), "paste:")
        XCTAssertEqual(selectorName(for: "a"), "selectAll:")
    }

    /// Everything else must map to nil, or this branch would swallow keys the
    /// rest of handleShortcut and libghostty are entitled to. "k", "r" and "t"
    /// are live QuikTerm chords; "" is what an event with no characters gives.
    func testOtherCharactersMapToNothing() {
        for chars in ["k", "r", "t", "", "b", "z", "1", "cv"] {
            XCTAssertNil(AppDelegate.clipboardAction(for: chars),
                         "cmd+\(chars) must not be treated as a clipboard key")
        }
    }
}
