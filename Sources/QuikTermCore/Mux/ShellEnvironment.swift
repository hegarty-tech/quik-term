import Foundation

enum ShellEnvironment {
    /// The user's login shell from the password database.
    static func loginShell() -> String {
        if let pw = getpwuid(getuid()), let shell = pw.pointee.pw_shell {
            let path = String(cString: shell)
            if !path.isEmpty { return path }
        }
        return "/bin/zsh"
    }

    /// Launch-environment vars macOS/launchd injects into the GUI app that
    /// ghostty itself never propagates to a spawned shell. Forwarding them
    /// can break dynamic linking (`DYLD_*`) or launchd-scoped assumptions
    /// (`XPC_SERVICE_NAME`) in whatever the shell execs next.
    private static let scrubbedKeys = [
        "DYLD_INSERT_LIBRARIES", "DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH",
        "XPC_SERVICE_NAME",
    ]

    /// Environment for the app-spawned shell — replicating what ghostty
    /// would have set had it spawned the shell itself: TERM + terminfo,
    /// resources dir, shell-integration feature gate, and (zsh only, v1)
    /// shell integration via ghostty's documented ZDOTDIR redirection.
    static func build(
        base: [String: String],
        shellPath: String,
        ghosttyResources: URL?,
        terminfo: URL?,
        terminfoExists: () -> Bool = { false }
    ) -> [String: String] {
        var env = base
        for key in scrubbedKeys { env.removeValue(forKey: key) }
        // A nested QuikTerm-inside-QuikTerm launch (e.g. quikterm's own
        // CLI/relay run from within a pane) must not inherit the parent
        // pane's mux socket — every pane connects its relay to its own.
        env.removeValue(forKey: "QUIKTERM_MUX_SOCKET")

        if let terminfo, terminfoExists() {
            env["TERM"] = "xterm-ghostty"
            env["TERMINFO"] = terminfo.path
        } else {
            env["TERM"] = "xterm-256color"
            env.removeValue(forKey: "TERMINFO")
        }
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "ghostty"
        if let ghosttyResources {
            env["GHOSTTY_RESOURCES_DIR"] = ghosttyResources.path
            // Matches ghostty's own shipped default (`ghostty +show-config
            // --default` → shell-integration-features =
            // cursor,no-sudo,title,no-ssh-env,no-ssh-terminfo,path):
            // cursor/title/path on, sudo/ssh-* off. Without this var the
            // shell-integration scripts silently no-op every feature —
            // they gate on substring matches against this exact var.
            env["GHOSTTY_SHELL_FEATURES"] = "cursor,title,path"
            if (shellPath as NSString).lastPathComponent == "zsh" {
                env["GHOSTTY_ZSH_ZDOTDIR"] = base["ZDOTDIR"] ?? NSHomeDirectory()
                env["ZDOTDIR"] = ghosttyResources
                    .appendingPathComponent("shell-integration/zsh").path
            }
        }
        return env
    }
}
