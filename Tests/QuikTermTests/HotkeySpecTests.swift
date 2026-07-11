import XCTest
import Carbon.HIToolbox
@testable import QuikTermCore

final class HotkeySpecTests: XCTestCase {
    func testCtrlBacktick() {
        let spec = HotkeySpec.parse("ctrl+`")
        XCTAssertEqual(spec, HotkeySpec(
            keyCode: UInt32(kVK_ANSI_Grave),
            carbonModifiers: UInt32(controlKey)))
    }

    func testCmdShiftT() {
        let spec = HotkeySpec.parse("cmd+shift+t")
        XCTAssertEqual(spec, HotkeySpec(
            keyCode: UInt32(kVK_ANSI_T),
            carbonModifiers: UInt32(cmdKey | shiftKey)))
    }

    func testAltAliasOption() {
        XCTAssertEqual(HotkeySpec.parse("alt+space"),
                       HotkeySpec.parse("option+space"))
    }

    func testCaseAndWhitespaceInsensitive() {
        XCTAssertEqual(HotkeySpec.parse(" Ctrl + ` "), HotkeySpec.parse("ctrl+`"))
    }

    func testFunctionKey() {
        XCTAssertEqual(HotkeySpec.parse("f12"),
                       HotkeySpec(keyCode: UInt32(kVK_F12), carbonModifiers: 0))
    }

    func testUnknownKeyReturnsNil() {
        XCTAssertNil(HotkeySpec.parse("ctrl+banana"))
        XCTAssertNil(HotkeySpec.parse(""))
        XCTAssertNil(HotkeySpec.parse("ctrl+"))
    }
}
