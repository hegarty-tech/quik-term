import GhosttyKit
import XCTest

@testable import QuikTermCore

/// QuikTerm layers its own default keybinds under the user's regular
/// Ghostty config. These build a bare libghostty config the same way
/// `GhosttyRuntime.init` does (minus the user's files, so the result is
/// deterministic on any machine) and ask libghostty what's bound.
final class GhosttyDefaultsTests: XCTestCase {

    /// libghostty's globals (allocator, keymap) must exist before any
    /// other CAPI call — key translation segfaults without them.
    private static let ghosttyReady: Bool =
        ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS

    override func setUpWithError() throws {
        try XCTSkipUnless(Self.ghosttyReady, "ghostty_init failed")
    }

    private func makeConfig() throws -> ghostty_config_t {
        let config = try XCTUnwrap(ghostty_config_new())
        GhosttyRuntime.loadQuikTermDefaults(into: config)
        ghostty_config_finalize(config)
        return config
    }

    private func key(_ codepoint: UInt32, keycode: UInt32,
                     mods: ghostty_input_mods_e) -> ghostty_input_key_s {
        var key = ghostty_input_key_s()
        key.action = GHOSTTY_ACTION_PRESS
        key.mods = mods
        key.keycode = keycode
        key.unshifted_codepoint = codepoint
        return key
    }

    func testCmdXIsABinding() throws {
        let config = try makeConfig()
        defer { ghostty_config_free(config) }
        // cmd+x — QuikTerm's copy alias (terminals have nothing to cut).
        XCTAssertTrue(ghostty_config_key_is_binding(
            config, key(UInt32(UnicodeScalar("x").value), keycode: 7,
                        mods: GHOSTTY_MODS_SUPER)))
    }

    func testUnrelatedKeyIsNotABinding() throws {
        let config = try makeConfig()
        defer { ghostty_config_free(config) }
        // Negative control so the positive assertion means something:
        // cmd+y is bound by neither ghostty defaults nor QuikTerm.
        XCTAssertFalse(ghostty_config_key_is_binding(
            config, key(UInt32(UnicodeScalar("y").value), keycode: 16,
                        mods: GHOSTTY_MODS_SUPER)))
    }

    func testCmdXComesFromQuikTermNotGhostty() throws {
        // A config without QuikTerm's defaults must NOT bind cmd+x —
        // otherwise the positive test above proves nothing.
        let config = try XCTUnwrap(ghostty_config_new())
        defer { ghostty_config_free(config) }
        ghostty_config_finalize(config)
        XCTAssertFalse(ghostty_config_key_is_binding(
            config, key(UInt32(UnicodeScalar("x").value), keycode: 7,
                        mods: GHOSTTY_MODS_SUPER)))
    }
}
