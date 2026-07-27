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
        // Matches ghostty's own shipped default feature set.
        XCTAssertEqual(env["GHOSTTY_SHELL_FEATURES"], "cursor,title,path")
        XCTAssertEqual(env["TERM_PROGRAM"], "ghostty")
    }

    func testFallbackTermWithoutTerminfo() {
        let env = ShellEnvironment.build(
            base: [:], shellPath: "/bin/bash",
            ghosttyResources: nil, terminfo: nil,
            terminfoExists: { false })
        XCTAssertEqual(env["TERM"], "xterm-256color")
        XCTAssertNil(env["TERMINFO"])
        XCTAssertNil(env["ZDOTDIR"]) // integration is zsh-only in v1
        // No ghostty resources dir known, so no feature list to advertise —
        // but TERM_PROGRAM is a plain constant, always set.
        XCTAssertNil(env["GHOSTTY_SHELL_FEATURES"])
        XCTAssertEqual(env["TERM_PROGRAM"], "ghostty")
    }

    func testLoginShellNonEmpty() {
        XCTAssertTrue(ShellEnvironment.loginShell().hasPrefix("/"))
    }

    /// macOS/launchd-injected vars that ghostty itself never propagates to
    /// a spawned shell — leaking them can break dynamic linking or
    /// launchd-scoped assumptions in whatever the shell execs next.
    func testScrubsDangerousInheritedEnvVars() {
        let env = ShellEnvironment.build(
            base: [
                "PATH": "/usr/bin",
                "DYLD_INSERT_LIBRARIES": "/evil.dylib",
                "DYLD_LIBRARY_PATH": "/evil",
                "DYLD_FRAMEWORK_PATH": "/evil",
                "XPC_SERVICE_NAME": "com.example.parent",
                "QUIKTERM_MUX_SOCKET": "/tmp/qtmux-parent.sock",
            ],
            shellPath: "/bin/zsh",
            ghosttyResources: nil, terminfo: nil,
            terminfoExists: { false })
        XCTAssertNil(env["DYLD_INSERT_LIBRARIES"])
        XCTAssertNil(env["DYLD_LIBRARY_PATH"])
        XCTAssertNil(env["DYLD_FRAMEWORK_PATH"])
        XCTAssertNil(env["XPC_SERVICE_NAME"])
        // A nested QuikTerm-inside-QuikTerm launch must not inherit the
        // parent pane's mux socket — each pane's relay connects to its own.
        XCTAssertNil(env["QUIKTERM_MUX_SOCKET"])
        XCTAssertEqual(env["PATH"], "/usr/bin") // untouched
    }
}
