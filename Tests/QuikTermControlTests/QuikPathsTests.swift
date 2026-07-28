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
            QuikPaths.sessionStore(environment: scratch),
            QuikPaths.controlSocket(environment: scratch),
            QuikPaths.crashLog(environment: scratch),
        ]
        for url in paths {
            XCTAssertTrue(url.path.hasPrefix("/tmp/qt-scratch-home/"),
                          "\(url.path) escaped the override root")
        }
    }

    func testPathLayoutMatchesTheRealLocations() {
        XCTAssertEqual(QuikPaths.configFile(environment: scratch).path,
                       "/tmp/qt-scratch-home/.config/quik-term/config.toml")
        XCTAssertEqual(QuikPaths.remoteToken(environment: scratch).path,
                       "/tmp/qt-scratch-home/.config/quik-term/remote-token")
        XCTAssertEqual(QuikPaths.sessionStore(environment: scratch).path,
                       "/tmp/qt-scratch-home/Library/Application Support/QuikTerm/session.json")
        XCTAssertEqual(QuikPaths.controlSocket(environment: scratch).path,
                       "/tmp/qt-scratch-home/Library/Application Support/QuikTerm/control.sock")
    }

    /// The control socket is the one that bit: an instance rooted elsewhere
    /// must not `unlink()` the socket the user's instance is serving on.
    func testTwoHomesGetDifferentControlSockets() {
        let a = QuikPaths.controlSocket(environment: ["QUIKTERM_HOME": "/tmp/a"])
        let b = QuikPaths.controlSocket(environment: ["QUIKTERM_HOME": "/tmp/b"])
        XCTAssertNotEqual(a, b)
    }
}
