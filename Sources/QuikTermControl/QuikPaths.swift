import Darwin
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
///
/// **This type must stay exhaustive.** Its whole value is that there is one
/// answer to "where do our files live"; a second, independent
/// `urls(for: .applicationSupportDirectory, …)` somewhere in the tree is a
/// path the override silently misses, which is precisely the
/// false-confidence failure this exists to prevent. `RemoteTransfer`'s ssh
/// directory was exactly that and is now `sshSupport()`. If you add a file,
/// add it here.
///
/// The one deliberate exception is `QuikConfig.ghosttyConfigURL`: another
/// application's file, which we only ever read, and which must keep
/// resolving to the real user's Ghostty config no matter where we are
/// rooted.
public enum QuikPaths {
    /// Environment variable that re-roots every path below.
    public static let homeOverrideKey = "QUIKTERM_HOME"

    /// Why a `QUIKTERM_HOME` value was rejected.
    ///
    /// Rejection is deliberately loud (see `home(environment:)`). The
    /// tempting alternative — log and fall back to the real home — is the
    /// worst possible behaviour here: an instance that was *asked* to stay
    /// out of the user's files would quietly go and use them instead,
    /// recreating the exact accident this type was written for.
    public enum OverrideRejection: Error, Equatable, CustomStringConvertible {
        /// Not absolute after tilde expansion. A relative value would
        /// resolve against the working directory, which for a
        /// Finder-launched app is `/`.
        case notAbsolute(String)
        /// The resulting control socket path cannot fit in `sun_path`.
        case controlSocketPathTooLong(path: String, length: Int, limit: Int)

        public var description: String {
            switch self {
            case .notAbsolute(let value):
                return "\(homeOverrideKey)=\(value) is not an absolute path "
                    + "(it would resolve against the working directory, which "
                    + "is \"/\" for a Finder-launched app)"
            case .controlSocketPathTooLong(let path, let length, let limit):
                return "\(homeOverrideKey) is too long: the control socket "
                    + "path would be \(length) bytes (limit \(limit)) — \(path). "
                    + "Budget for the override itself is "
                    + "\(limit - controlSocketSuffixLength) bytes."
            }
        }
    }

    /// Bytes available for a `sockaddr_un` path, NUL excluded.
    ///
    /// Derived exactly as `QuikTermMuxShared.UnixSocketAddress.maxPathLength`
    /// is, rather than hard-coded, so the two cannot drift. It is duplicated
    /// rather than imported because `QuikTermControl` is the module the CLI
    /// links and it deliberately depends on nothing;
    /// `QuikPathsWiringTests.testTheSocketBudgetAgreesWithTheRealSocketHelper`
    /// asserts the two agree.
    public static let maxSocketPathLength =
        MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    /// Length of everything `controlSocket` appends to the home — i.e. how
    /// much of the 103-byte budget is spent before the override contributes
    /// a single character. Currently 50, leaving ~53 for the override, which
    /// a bare `mktemp -d` (~57) already exceeds. Hence the check.
    public static let controlSocketSuffixLength =
        "/Library/Application Support/QuikTerm/control.sock".utf8.count

    /// Validates and resolves the override without trapping — the testable
    /// core of `home(environment:)`.
    ///
    /// Returns the real home (never rejected) when no usable override is
    /// set. Only an explicitly-provided override is validated: applying
    /// these rules to the real home would change behaviour for every
    /// ordinary user, and the point of this commit is that the no-override
    /// path stays byte-identical.
    public static func resolveHome(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> URL {
        guard let raw = environment[homeOverrideKey] else {
            return FileManager.default.homeDirectoryForCurrentUser
        }
        // Trim ONCE and use the trimmed value. Testing emptiness on a
        // trimmed copy and then resolving the untrimmed original made
        // `QUIKTERM_HOME=" /tmp/x"` a *relative* path, while
        // scripts/remote-e2e.py's `.strip()` read it as `/tmp/x` — the two
        // would have disagreed about which directory they were isolating.
        let override = raw.trimmingCharacters(in: .whitespaces)
        guard !override.isEmpty else {
            return FileManager.default.homeDirectoryForCurrentUser
        }

        let expanded = (override as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw OverrideRejection.notAbsolute(override)
        }

        let home = URL(fileURLWithPath: expanded, isDirectory: true)
        let socketPath = controlSocketPath(home: home)
        let length = socketPath.utf8.count
        guard length <= maxSocketPathLength else {
            throw OverrideRejection.controlSocketPathTooLong(
                path: socketPath, length: length, limit: maxSocketPathLength)
        }
        return home
    }

    /// The root all QuikTerm paths hang off: `$QUIKTERM_HOME` when set and
    /// usable, else the real home directory.
    ///
    /// An unusable override is fatal, on purpose. `bind()` on an
    /// over-long socket path fails, `AppDelegate.startControlServer`
    /// swallows that into an `NSLog`, and the app carries on with a dead
    /// `quikterm` CLI — a baffling failure in exactly the situation
    /// (an isolated instance) where isolation is supposed to make debugging
    /// easier. Better to refuse to start with the budget spelled out.
    public static func home(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        do {
            return try resolveHome(environment: environment)
        } catch {
            fatalError("QuikTerm cannot start: \(error)")
        }
    }

    /// `<home>/Library/Application Support/QuikTerm` — session store,
    /// control socket, command/saved-tab stores, ssh support, crash log.
    ///
    /// Deliberately built from `home()` rather than
    /// `FileManager.urls(for: .applicationSupportDirectory, …)`: that API
    /// ignores the override for exactly the reason documented above, and
    /// having two different notions of "our directory" is how the control
    /// socket got clobbered in the first place.
    public static func applicationSupport(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(home: home(environment: environment))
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

    /// The last `tailscale serve` base seen to front our remote port.
    ///
    /// Beside `remote-token` rather than in `session.json`: it is remote-server
    /// state, not window state, and it must be readable *before* the session is
    /// restored (see `AppDelegate.seedOwnRemoteServeBase`). A cache, not
    /// config — deleted freely, rewritten whenever detection disagrees.
    public static func remoteServeBase(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        configDirectory(environment: environment)
            .appendingPathComponent("remote-serve-base")
    }

    public static func sessionStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment).appendingPathComponent("session.json")
    }

    public static func commandStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment).appendingPathComponent("commands.json")
    }

    public static func savedTabStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment).appendingPathComponent("saved-tabs.json")
    }

    public static func bookmarkStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment).appendingPathComponent("bookmarks.json")
    }

    /// Known peers -- name and origin only. A peer's auth token is never
    /// written here; it lives in the Keychain (`KeychainPeerTokenStore`),
    /// same split as `bookmarkStore()`.
    public static func peerStore(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment).appendingPathComponent("peers.json")
    }

    /// QuikTerm-private home for ssh ControlMaster sockets and the askpass
    /// helper (`RemoteTransfer`). Rooted here so a scratch instance neither
    /// rewrites the real user's `askpass.sh` nor joins their ControlMaster
    /// namespace, where it would inherit — and could tear down — their
    /// already-authenticated connections.
    public static func sshSupport(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment)
            .appendingPathComponent("ssh", isDirectory: true)
    }

    /// The `quikterm` CLI's rendezvous point with a running instance. Two
    /// instances rooted at different homes get different sockets, which is
    /// the whole point.
    public static func controlSocket(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        URL(fileURLWithPath: controlSocketPath(home: home(environment: environment)))
    }

    /// Edits to a *peer's* file that could not be pushed back to it.
    ///
    /// The temp copy an `fs-read` produces is where the user's editor works,
    /// and the mirrored tab is what pushes their saves back. When that tab
    /// closes (or the app quits, or the peer refuses) with an edit still
    /// unsent, the bytes are copied here — somewhere the user owns and nothing
    /// sweeps — and the message telling them the save failed names the copy.
    /// See `PeerEditRescue`.
    public static func rescuedPeerEdits(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment)
            .appendingPathComponent("unsaved-peer-edits", isDirectory: true)
    }

    public static func crashLog(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        applicationSupport(environment: environment).appendingPathComponent("crash.log")
    }

    /// POSIX mode for the Application Support chain.
    ///
    /// Under the real home `~/Library` already shields it, but a scratch
    /// instance rooted somewhere like `/tmp` lands in a shared namespace
    /// where 0755 would expose `session.json` and `commands.json` — the
    /// user's working directories and full command lines — to every account
    /// on the machine. The control socket needs 0700 regardless, since
    /// connecting to it drives the app.
    public static let directoryPermissions = 0o700

    // MARK: - Home-relative helpers
    //
    // Split out so validation can build the socket path for a *candidate*
    // home without recursing back through `home()`, which would trap on the
    // very value being validated. Public so a caller can check a candidate
    // home against the budget before committing to it.

    public static func applicationSupport(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/QuikTerm", isDirectory: true)
    }

    public static func controlSocketPath(home: URL) -> String {
        applicationSupport(home: home).appendingPathComponent("control.sock").path
    }
}
