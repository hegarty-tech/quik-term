import XCTest
@testable import QuikTermCore

final class ShellEnvironmentTests: XCTestCase {
    func testGhosttyTermWhenTerminfoPresent() {
        let env = ShellEnvironment.build(
            base: ["PATH": "/usr/bin", "ZDOTDIR": "/Users/me/.zsh"],
            shellPath: "/bin/zsh",
            ghosttyResources: URL(fileURLWithPath: "/res/ghostty"),
            terminfo: URL(fileURLWithPath: "/res/terminfo"),
            terminfoExists: { true })
        XCTAssertEqual(env["TERM"], "xterm-ghostty")
        XCTAssertEqual(env["TERMINFO"], "/res/terminfo")
        XCTAssertEqual(env["COLORTERM"], "truecolor")
        XCTAssertEqual(env["GHOSTTY_RESOURCES_DIR"], "/res/ghostty")
        XCTAssertEqual(env["PATH"], "/usr/bin")
        // zsh shell integration: ghostty's ZDOTDIR redirection trick.
        XCTAssertEqual(env["ZDOTDIR"], "/res/ghostty/shell-integration/zsh")
        XCTAssertEqual(env["GHOSTTY_ZSH_ZDOTDIR"], "/Users/me/.zsh")
    }

    func testFallbackTermWithoutTerminfo() {
        let env = ShellEnvironment.build(
            base: [:], shellPath: "/bin/bash",
            ghosttyResources: nil, terminfo: nil,
            terminfoExists: { false })
        XCTAssertEqual(env["TERM"], "xterm-256color")
        XCTAssertNil(env["TERMINFO"])
        XCTAssertNil(env["ZDOTDIR"]) // integration is zsh-only in v1
    }

    func testLoginShellNonEmpty() {
        XCTAssertTrue(ShellEnvironment.loginShell().hasPrefix("/"))
    }
}
