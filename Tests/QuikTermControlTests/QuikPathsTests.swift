import XCTest
@testable import QuikTermControl

/// `QuikPaths` exists because `$HOME` alone does not isolate an instance:
/// `FileManager.homeDirectoryForCurrentUser` resolves through the directory
/// service and ignores it, so an instance launched with a redirected `$HOME`
/// still reads the real user's config and session and rebinds the real
/// user's `control.sock`. These tests pin the override actually taking
/// effect, and — just as important — that every path is derived from the
/// same root, since two notions of "our directory" is how that clobbering
/// happened.
final class QuikPathsTests: XCTestCase {
    private let scratch = ["QUIKTERM_HOME": "/tmp/qt-scratch-home"]

    func testHomeFallsBackToTheRealHomeWhenUnset() {
        XCTAssertEqual(QuikPaths.home(environment: [:]),
                       FileManager.default.homeDirectoryForCurrentUser)
    }

    func testHomeHonoursTheOverride() {
        XCTAssertEqual(QuikPaths.home(environment: scratch).path, "/tmp/qt-scratch-home")
    }

    func testBlankOverrideIsIgnoredRatherThanRootingAtTheFilesystemRoot() {
        // An unset-but-exported variable ("QUIKTERM_HOME=") must not silently
        // re-root everything at "/" or at the process's cwd.
        for blank in ["", "   "] {
            XCTAssertEqual(QuikPaths.home(environment: ["QUIKTERM_HOME": blank]),
                           FileManager.default.homeDirectoryForCurrentUser,
                           "blank override \(blank.debugDescription) should fall back")
        }
    }

    func testOverrideExpandsATilde() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(QuikPaths.home(environment: ["QUIKTERM_HOME": "~/scratch"]).path,
                       home + "/scratch")
    }

    func testEveryPathIsRootedAtTheOverride() {
        let paths = [
            QuikPaths.applicationSupport(environment: scratch),
            QuikPaths.configDirectory(environment: scratch),
            QuikPaths.configFile(environment: scratch),
            QuikPaths.remoteToken(environment: scratch),
            QuikPaths.remoteServeBase(environment: scratch),
            QuikPaths.sessionStore(environment: scratch),
            QuikPaths.commandStore(environment: scratch),
            QuikPaths.savedTabStore(environment: scratch),
            QuikPaths.sshSupport(environment: scratch),
            QuikPaths.rescuedPeerEdits(environment: scratch),
            QuikPaths.controlSocket(environment: scratch),
            QuikPaths.crashLog(environment: scratch),
        ]
        for url in paths {
            XCTAssertTrue(url.path.hasPrefix("/tmp/qt-scratch-home/"),
                          "\(url.path) escaped the override root")
        }
    }

    func testPathLayoutMatchesTheRealLocations() {
        let support = "/tmp/qt-scratch-home/Library/Application Support/QuikTerm"
        XCTAssertEqual(QuikPaths.configFile(environment: scratch).path,
                       "/tmp/qt-scratch-home/.config/quik-term/config.toml")
        XCTAssertEqual(QuikPaths.remoteToken(environment: scratch).path,
                       "/tmp/qt-scratch-home/.config/quik-term/remote-token")
        XCTAssertEqual(QuikPaths.sessionStore(environment: scratch).path,
                       support + "/session.json")
        XCTAssertEqual(QuikPaths.commandStore(environment: scratch).path,
                       support + "/commands.json")
        XCTAssertEqual(QuikPaths.savedTabStore(environment: scratch).path,
                       support + "/saved-tabs.json")
        XCTAssertEqual(QuikPaths.sshSupport(environment: scratch).path, support + "/ssh")
        XCTAssertEqual(QuikPaths.rescuedPeerEdits(environment: scratch).path,
                       support + "/unsaved-peer-edits")
        XCTAssertEqual(QuikPaths.controlSocket(environment: scratch).path,
                       support + "/control.sock")
        XCTAssertEqual(QuikPaths.crashLog(environment: scratch).path, support + "/crash.log")
    }

    /// The control socket is the one that bit: an instance rooted elsewhere
    /// must not `unlink()` the socket the user's instance is serving on.
    func testTwoHomesGetDifferentControlSockets() {
        let a = QuikPaths.controlSocket(environment: ["QUIKTERM_HOME": "/tmp/a"])
        let b = QuikPaths.controlSocket(environment: ["QUIKTERM_HOME": "/tmp/b"])
        XCTAssertNotEqual(a, b)
    }

    // MARK: - No override: the default must not drift
    //
    // The highest-consequence property here is the boring one. If these
    // expressions ever stop matching what they replaced, a real user's
    // config and session silently relocate — no error, just an app that has
    // forgotten everything. Each is compared against the exact expression
    // that stood in the tree before `QuikPaths` existed.

    func testApplicationSupportWithNoOverrideMatchesTheExpressionItReplaced() {
        let original = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QuikTerm", isDirectory: true)
        XCTAssertEqual(QuikPaths.applicationSupport(environment: [:]).path, original.path)
    }

    func testDefaultPathsMatchTheExpressionsTheyReplaced() {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cases: [(String, String, String)] = [
            ("session.json", QuikPaths.sessionStore(environment: [:]).path,
             appSupport.appendingPathComponent("QuikTerm/session.json").path),
            ("commands.json", QuikPaths.commandStore(environment: [:]).path,
             appSupport.appendingPathComponent("QuikTerm/commands.json").path),
            ("saved-tabs.json", QuikPaths.savedTabStore(environment: [:]).path,
             appSupport.appendingPathComponent("QuikTerm/saved-tabs.json").path),
            ("control.sock", QuikPaths.controlSocket(environment: [:]).path,
             appSupport.appendingPathComponent("QuikTerm/control.sock").path),
            ("ssh", QuikPaths.sshSupport(environment: [:]).path,
             appSupport.appendingPathComponent("QuikTerm/ssh").path),
            ("crash.log", QuikPaths.crashLog(environment: [:]).path,
             home.appendingPathComponent("Library/Application Support/QuikTerm/crash.log").path),
            ("config.toml", QuikPaths.configFile(environment: [:]).path,
             home.appendingPathComponent(".config/quik-term/config.toml").path),
            ("remote-token", QuikPaths.remoteToken(environment: [:]).path,
             home.appendingPathComponent(".config/quik-term/remote-token").path),
            ("remote-serve-base", QuikPaths.remoteServeBase(environment: [:]).path,
             home.appendingPathComponent(".config/quik-term/remote-serve-base").path),
        ]
        for (name, actual, expected) in cases {
            XCTAssertEqual(actual, expected,
                           "\(name) moved: a real user's file would silently relocate")
        }
    }

    // MARK: - Override validation

    func testALeadingSpaceIsTrimmedRatherThanMakingThePathRelative() throws {
        // Testing emptiness on a trimmed copy but resolving the untrimmed
        // original turned " /tmp/x" into a relative path, while
        // scripts/remote-e2e.py's `.strip()` read it as "/tmp/x" — the two
        // sides would have isolated different directories.
        let resolved = try QuikPaths.resolveHome(environment: ["QUIKTERM_HOME": "  /tmp/x  "])
        XCTAssertEqual(resolved.path, "/tmp/x")
    }

    func testARelativeOverrideIsRejectedRatherThanResolvedAgainstTheCwd() {
        // A Finder-launched app has cwd "/", so a relative value would put
        // the session store somewhere under the filesystem root.
        for relative in ["scratch", "./scratch", "../scratch", "tmp/qt"] {
            XCTAssertThrowsError(
                try QuikPaths.resolveHome(environment: ["QUIKTERM_HOME": relative]),
                "\(relative) should be rejected"
            ) { error in
                XCTAssertEqual(error as? QuikPaths.OverrideRejection,
                               .notAbsolute(relative))
            }
        }
    }

    func testAnAbsoluteOverrideOfReasonableLengthIsAccepted() throws {
        XCTAssertEqual(try QuikPaths.resolveHome(
            environment: ["QUIKTERM_HOME": "/tmp/qt-e2e"]).path, "/tmp/qt-e2e")
    }

    /// `sun_path` is 104 bytes and our suffix eats 50 of them, so the
    /// override itself has only ~53 to play with — less than a bare
    /// `mktemp -d` produces. Rejecting loudly beats `bind()` failing into an
    /// `NSLog` and the app running on with a dead CLI.
    func testAnOverlongOverrideIsRejectedWithTheBudgetSpelledOut() {
        let budget = QuikPaths.maxSocketPathLength - QuikPaths.controlSocketSuffixLength
        let tooLong = "/tmp/" + String(repeating: "x", count: budget)
        XCTAssertThrowsError(
            try QuikPaths.resolveHome(environment: ["QUIKTERM_HOME": tooLong])
        ) { error in
            guard case .controlSocketPathTooLong(_, let length, let limit)? =
                    error as? QuikPaths.OverrideRejection else {
                return XCTFail("expected controlSocketPathTooLong, got \(error)")
            }
            XCTAssertGreaterThan(length, limit)
            XCTAssertTrue("\(error)".contains("\(budget)"),
                          "the message must state the budget: \(error)")
        }
    }

    func testTheControlSocketBudgetIsWhatWeThinkItIs() {
        // Pins the numbers the rejection message quotes, so a change to the
        // Application Support layout cannot quietly shrink the budget.
        XCTAssertEqual(QuikPaths.maxSocketPathLength, 103)
        XCTAssertEqual(QuikPaths.controlSocketSuffixLength, 50)
        XCTAssertEqual(QuikPaths.maxSocketPathLength
                       - QuikPaths.controlSocketSuffixLength, 53)
    }

    func testAnOverrideExactlyAtTheLimitIsAccepted() throws {
        let budget = QuikPaths.maxSocketPathLength - QuikPaths.controlSocketSuffixLength
        let exact = "/" + String(repeating: "x", count: budget - 1)
        let home = try QuikPaths.resolveHome(environment: ["QUIKTERM_HOME": exact])
        XCTAssertEqual(QuikPaths.controlSocketPath(home: home).utf8.count,
                       QuikPaths.maxSocketPathLength)
    }

    func testATypicalMktempOverrideIsRejected() {
        // The value the docs used to suggest reaching for. ~57 bytes against
        // a 53-byte budget, so it fails — better here, with the budget
        // stated, than as a silent `bind()` failure much later.
        let mktemp = "/var/folders/qz/1234567890abcdefghijklmn/T/tmp.AbCdEfGhIjKl"
        XCTAssertThrowsError(
            try QuikPaths.resolveHome(environment: ["QUIKTERM_HOME": mktemp]))
    }

    func testNoOverrideIsNeverRejectedEvenThoughTheRealHomeIsUnvalidated() throws {
        // Validation applies only to an explicitly-supplied override.
        // Applying it to the real home would change behaviour for ordinary
        // users, and the whole point is that the no-override path stays
        // byte-identical to what shipped before.
        XCTAssertEqual(try QuikPaths.resolveHome(environment: [:]),
                       FileManager.default.homeDirectoryForCurrentUser)
        XCTAssertEqual(try QuikPaths.resolveHome(environment: ["QUIKTERM_HOME": ""]),
                       FileManager.default.homeDirectoryForCurrentUser)
    }

    func testDirectoryPermissionsAreOwnerOnly() {
        // 0755 in a shared namespace like /tmp would expose session.json and
        // commands.json — working directories and full command lines.
        XCTAssertEqual(QuikPaths.directoryPermissions, 0o700)
    }
}
