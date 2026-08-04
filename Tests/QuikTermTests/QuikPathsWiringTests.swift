import XCTest
@testable import QuikTermCore
import QuikTermControl
import QuikTermMuxShared

/// `QuikPaths` only isolates an instance if every call site actually goes
/// through it. Nothing asserted that before, which is exactly how
/// `RemoteTransfer`'s ssh directory kept resolving Application Support on
/// its own — under an override it would have rewritten the real user's
/// `askpass.sh` and joined their ssh ControlMaster namespace, while the
/// header comment on `QuikPaths` claimed to cover "every on-disk location
/// QuikTerm owns".
///
/// These tests pin the wiring itself. Combined with `QuikPathsTests`
/// (which proves `QuikPaths` honours `QUIKTERM_HOME`), the chain
/// call site → `QuikPaths` → override is complete, without any test having
/// to mutate the process environment.
final class QuikPathsWiringTests: XCTestCase {
    private let scratch = ["QUIKTERM_HOME": "/tmp/qt-wiring-test"]

    func testEveryStoreResolvesThroughQuikPaths() {
        let cases: [(String, URL, URL)] = [
            ("QuikConfig.defaultURL", QuikConfig.defaultURL, QuikPaths.configFile()),
            ("SessionStore.defaultURL", SessionStore.defaultURL, QuikPaths.sessionStore()),
            ("CommandStore.defaultURL", CommandStore.defaultURL, QuikPaths.commandStore()),
            ("SavedTabStore.defaultURL", SavedTabStore.defaultURL, QuikPaths.savedTabStore()),
            ("BookmarkStore.defaultURL", BookmarkStore.defaultURL, QuikPaths.bookmarkStore()),
            ("PeerStore.defaultURL", PeerStore.defaultURL, QuikPaths.peerStore()),
            ("RemoteServeBaseCache.defaultURL", RemoteServeBaseCache.defaultURL,
             QuikPaths.remoteServeBase()),
            ("RemoteTransfer.supportDir", RemoteTransfer.supportDir, QuikPaths.sshSupport()),
        ]
        for (name, actual, expected) in cases {
            XCTAssertEqual(actual, expected,
                           "\(name) does not resolve through QuikPaths, so QUIKTERM_HOME "
                           + "would silently miss it")
        }
    }

    /// Every one of these must move together when the override moves.
    /// A call site that resolves Application Support itself stays behind —
    /// which is the failure this catches.
    func testEveryStorePathFollowsAnOverride() {
        let rooted = [
            QuikPaths.configFile(environment: scratch),
            QuikPaths.sessionStore(environment: scratch),
            QuikPaths.commandStore(environment: scratch),
            QuikPaths.savedTabStore(environment: scratch),
            QuikPaths.bookmarkStore(environment: scratch),
            QuikPaths.peerStore(environment: scratch),
            QuikPaths.sshSupport(environment: scratch),
            QuikPaths.controlSocket(environment: scratch),
            QuikPaths.crashLog(environment: scratch),
            QuikPaths.remoteToken(environment: scratch),
            QuikPaths.remoteServeBase(environment: scratch),
        ]
        for url in rooted {
            XCTAssertTrue(url.path.hasPrefix("/tmp/qt-wiring-test/"),
                          "\(url.path) escaped the override")
        }
        // And each real accessor must be the same *function* of the
        // environment as the helper it is compared to above, not a
        // coincidentally-equal constant: with no override they agree, and
        // with one the helper moves.
        XCTAssertNotEqual(QuikPaths.sessionStore(environment: scratch),
                          SessionStore.defaultURL)
        XCTAssertNotEqual(QuikPaths.sshSupport(environment: scratch),
                          RemoteTransfer.supportDir)
    }

    /// `QuikPaths.maxSocketPathLength` is derived the same way
    /// `UnixSocketAddress.maxPathLength` is, but duplicated so
    /// `QuikTermControl` (which the CLI links) can stay dependency-free.
    /// Duplicated constants drift; this is where that would be caught.
    func testTheSocketBudgetAgreesWithTheRealSocketHelper() {
        XCTAssertEqual(QuikPaths.maxSocketPathLength, UnixSocketAddress.maxPathLength)
    }

    /// A home that passes validation must produce a socket path
    /// `UnixSocketAddress` will actually accept — the validation is
    /// worthless if the two disagree about the limit.
    func testAValidatedOverrideProducesABindableSocketPath() throws {
        let budget = QuikPaths.maxSocketPathLength - QuikPaths.controlSocketSuffixLength
        let exact = "/" + String(repeating: "x", count: budget - 1)
        _ = try QuikPaths.resolveHome(environment: ["QUIKTERM_HOME": exact])
        let socketPath = QuikPaths.controlSocket(environment: ["QUIKTERM_HOME": exact]).path
        XCTAssertNotNil(UnixSocketAddress.make(path: socketPath),
                        "validation accepted a path sockaddr_un rejects")
    }

    /// The converse: one byte over, and `UnixSocketAddress` refuses it too.
    /// Without the check in `QuikPaths` this is where an isolated run ends
    /// up — `bind()` fails, `AppDelegate.startControlServer` logs it, and
    /// the app runs on with a `quikterm` CLI that cannot reach it.
    func testOneByteOverTheBudgetIsAlsoRejectedBySockaddrUn() {
        let budget = QuikPaths.maxSocketPathLength - QuikPaths.controlSocketSuffixLength
        let tooLong = "/" + String(repeating: "x", count: budget)
        XCTAssertThrowsError(
            try QuikPaths.resolveHome(environment: ["QUIKTERM_HOME": tooLong]))
        let home = URL(fileURLWithPath: tooLong, isDirectory: true)
        XCTAssertNil(UnixSocketAddress.make(path: QuikPaths.controlSocketPath(home: home)))
    }

    /// Ghostty's config is another application's file that we only read, so
    /// it must keep pointing at the real user's copy no matter where we are
    /// rooted. Both branches now use the real home; before, the App Support
    /// branch did and the XDG fallback followed the override, so which
    /// Ghostty config an isolated instance read depended on which branch it
    /// happened to take.
    func testGhosttyConfigIgnoresTheOverrideOnBothBranches() {
        let realHome = FileManager.default.homeDirectoryForCurrentUser.path
        let url = QuikConfig.ghosttyConfigURL(
            environment: scratch, fileExists: { _ in false })
        XCTAssertTrue(url.path.hasPrefix(realHome),
                      "the XDG fallback followed QUIKTERM_HOME: \(url.path)")
        XCTAssertFalse(url.path.hasPrefix("/tmp/qt-wiring-test"))

        let existing = QuikConfig.ghosttyConfigURL(
            environment: scratch, fileExists: { _ in true })
        XCTAssertFalse(existing.path.hasPrefix("/tmp/qt-wiring-test"))
    }

    func testGhosttyConfigStillHonoursXdgConfigHome() {
        // XDG_CONFIG_HOME is Ghostty's own contract and is unrelated to our
        // isolation; it must keep working.
        var environment = scratch
        environment["XDG_CONFIG_HOME"] = "/tmp/xdg"
        XCTAssertEqual(
            QuikConfig.ghosttyConfigURL(environment: environment,
                                        fileExists: { _ in false }).path,
            "/tmp/xdg/ghostty/config")
    }
}
