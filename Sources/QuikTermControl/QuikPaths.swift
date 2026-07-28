import Foundation

/// Every on-disk location QuikTerm owns, resolved through one overridable
/// root.
///
/// **Why this exists.** Redirecting `$HOME` does NOT isolate a QuikTerm
/// instance. `FileManager.homeDirectoryForCurrentUser` — and
/// `urls(for: .applicationSupportDirectory, …)` with it — resolve through
/// the directory service / `getpwuid`, not the environment, so a second
/// instance launched with `HOME=/tmp/scratch` still reads the *real* user's
/// `config.toml`, restores and re-runs the *real* user's saved session, and
/// (worst of all) `unlink()`s and rebinds the *real* user's
/// `control.sock`, silently cutting the `quikterm` CLI off from the
/// instance the user is actually using. That was observed, not theorised.
///
/// `QUIKTERM_HOME` is the supported way to point an instance somewhere
/// else. It is read once per call from the environment, so the launching
/// process — `scripts/remote-e2e.py`, a manual verification run — sets it
/// and every path below follows, including the ones in `QuikTermCLI`, so
/// the CLI can be aimed at the same scratch instance.
public enum QuikPaths {
    /// Environment variable that re-roots every path below.
    public static let homeOverrideKey = "QUIKTERM_HOME"

    /// The root all QuikTerm paths hang off: `$QUIKTERM_HOME` when set and
    /// non-empty, else the real home directory.
    public static func home(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        guard let override = environment[homeOverrideKey],
              !override.trimmingCharacters(in: .whitespaces).isEmpty else {
            return FileManager.default.homeDirectoryForCurrentUser
        }
        return URL(fileURLWithPath: (override as NSString).expandingTildeInPath,
                   isDirectory: true)
    }

    /// `<home>/Library/Application Support/QuikTerm` — session store,
    /// control socket, command/saved-tab stores, crash log.
    ///
    /// Deliberately built from `home()` rather than
    /// `FileManager.urls(for: .applicationSupportDirectory, …)`: that API
    /// ignores the override for exactly the reason documented above, and
    /// having two different notions of "our directory" is how the control
    /// socket got clobbered in the first place.
    public static func applicationSupport(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        home(environment: environment)
            .appendingPathComponent("Library/Application Support/QuikTerm", isDirectory: true)
    }

    /// `<home>/.config/quik-term`.
    public static func configDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        home(environment: environment)
            .appendingPathComponent(".config/quik-term", isDirectory: true)
    }

    public static func configFile(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        configDirectory(environment: environment).appendingPathComponent("config.toml")
    }

    public static func remoteToken(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        configDirectory(environment: environment).appendingPathComponent("remote-token")
    }

    public static func sessionStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment).appendingPathComponent("session.json")
    }

    /// The `quikterm` CLI's rendezvous point with a running instance. Two
    /// instances rooted at different homes get different sockets, which is
    /// the whole point.
    public static func controlSocket(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment).appendingPathComponent("control.sock")
    }

    public static func crashLog(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment).appendingPathComponent("crash.log")
    }
}
