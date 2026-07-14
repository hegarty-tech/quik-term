import XCTest
@testable import QuikTermCore

/// Covers the two input-encoding helpers that keep function keys and
/// clipboard content flowing correctly into full-screen terminal apps.
final class KeyInputTests: XCTestCase {

    // MARK: ghosttyKeyText — function keys & control chars must not be text

    func testArrowKeyPUAReturnsNil() {
        // Up/Down/Left/Right arrows are U+F700–U+F703 (Private Use Area).
        for scalar: UInt32 in [0xF700, 0xF701, 0xF702, 0xF703] {
            let s = String(UnicodeScalar(scalar)!)
            XCTAssertNil(
                GhosttySurfaceView.ghosttyKeyText(s, controlStripped: s),
                "PUA function key U+\(String(scalar, radix: 16)) must not be sent as text")
        }
    }

    func testFunctionKeyRangeBoundariesReturnNil() {
        for scalar: UInt32 in [0xF700, 0xF8FF] { // inclusive range endpoints
            let s = String(UnicodeScalar(scalar)!)
            XCTAssertNil(GhosttySurfaceView.ghosttyKeyText(s, controlStripped: s))
        }
    }

    func testControlCharReturnsControlStripped() {
        // Ctrl+A arrives as U+0001; the encoder wants the un-controlled
        // characters ("a") so it can apply the control mapping itself.
        XCTAssertEqual(
            GhosttySurfaceView.ghosttyKeyText("\u{01}", controlStripped: "a"),
            "a")
    }

    func testPrintableCharPassesThrough() {
        XCTAssertEqual(GhosttySurfaceView.ghosttyKeyText("a", controlStripped: "a"), "a")
        XCTAssertEqual(GhosttySurfaceView.ghosttyKeyText(" ", controlStripped: " "), " ")
        XCTAssertEqual(GhosttySurfaceView.ghosttyKeyText("é", controlStripped: "é"), "é")
    }

    func testJustBelowPUARangePassesThrough() {
        // U+F6FF is one below the function-key range and is ordinary text.
        let s = String(UnicodeScalar(0xF6FF)!)
        XCTAssertEqual(GhosttySurfaceView.ghosttyKeyText(s, controlStripped: s), s)
    }

    func testMultiCharacterStringPassesThrough() {
        // Composed/committed IME text is real text, never a function key.
        XCTAssertEqual(GhosttySurfaceView.ghosttyKeyText("ab", controlStripped: "ab"), "ab")
    }

    func testNilCharactersReturnsNil() {
        XCTAssertNil(GhosttySurfaceView.ghosttyKeyText(nil, controlStripped: nil))
    }

    // MARK: clipboardString — robust paste content selection

    func testPlainTextPasteJoinsSingleItem() {
        let items = [GhosttyRuntime.PasteboardItem(fileURLPath: nil, string: "hello")]
        XCTAssertEqual(GhosttyRuntime.clipboardString(from: items), "hello")
    }

    func testEmptyPasteboardReturnsNil() {
        XCTAssertNil(GhosttyRuntime.clipboardString(from: []))
    }

    func testItemWithNoTextLikeContentReturnsNil() {
        let items = [GhosttyRuntime.PasteboardItem(fileURLPath: nil, string: nil)]
        XCTAssertNil(GhosttyRuntime.clipboardString(from: items))
    }

    func testFileURLPastesShellEscapedPath() {
        let items = [GhosttyRuntime.PasteboardItem(
            fileURLPath: "/tmp/my file.txt", string: nil)]
        XCTAssertEqual(GhosttyRuntime.clipboardString(from: items), "'/tmp/my file.txt'")
    }

    func testMultipleItemsJoinWithSpaces() {
        let items = [
            GhosttyRuntime.PasteboardItem(fileURLPath: "/a b", string: nil),
            GhosttyRuntime.PasteboardItem(fileURLPath: nil, string: "text"),
        ]
        XCTAssertEqual(GhosttyRuntime.clipboardString(from: items), "'/a b' text")
    }

    func testFileURLPreferredOverStringOnSameItem() {
        let items = [GhosttyRuntime.PasteboardItem(
            fileURLPath: "/path", string: "file:///path")]
        XCTAssertEqual(GhosttyRuntime.clipboardString(from: items), "'/path'")
    }

    func testShellEscapeEscapesEmbeddedSingleQuote() {
        XCTAssertEqual(GhosttyRuntime.shellEscape("it's"), "'it'\\''s'")
    }
}
