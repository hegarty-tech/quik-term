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

    /// Environment for the app-spawned shell — replicating what ghostty
    /// would have set had it spawned the shell itself: TERM + terminfo,
    /// resources dir, and (zsh only, v1) shell integration via ghostty's
    /// documented ZDOTDIR redirection.
    static func build(
        base: [String: String],
        shellPath: String,
        ghosttyResources: URL?,
        terminfo: URL?,
        terminfoExists: () -> Bool = { false }
    ) -> [String: String] {
        var env = base
        if let terminfo, terminfoExists() {
            env["TERM"] = "xterm-ghostty"
            env["TERMINFO"] = terminfo.path
        } else {
            env["TERM"] = "xterm-256color"
            env.removeValue(forKey: "TERMINFO")
        }
        env["COLORTERM"] = "truecolor"
        if let ghosttyResources {
            env["GHOSTTY_RESOURCES_DIR"] = ghosttyResources.path
            if (shellPath as NSString).lastPathComponent == "zsh" {
                env["GHOSTTY_ZSH_ZDOTDIR"] = base["ZDOTDIR"] ?? NSHomeDirectory()
                env["ZDOTDIR"] = ghosttyResources
                    .appendingPathComponent("shell-integration/zsh").path
            }
        }
        return env
    }
}
