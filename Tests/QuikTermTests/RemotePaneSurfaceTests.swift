import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// The surface-level half of a mirrored pane: what a `GhosttySurfaceView`
/// with a `remoteSession` answers, and what it does when it goes away.
///
/// Every view here is built through the surfaceless test initialiser, so
/// there is no libghostty surface. That is exactly why `foregroundSource`
/// exists as a separate property: a test that could only observe
/// `foregroundProcessID == nil` would pass just as happily with the mirror
/// rule deleted, since a nil surface returns nil anyway.
final class RemotePaneSurfaceTests: XCTestCase {
    /// A mirrored pane has no local process. Falling through to
    /// `ghostty_surface_foreground_pid` would report the RELAY helper — a
    /// real pid, so nothing crashes, it is just quietly wrong:
    /// `foregroundCommand` would read "quikterm-relay", the AI-activity
    /// monitor would track the relay, and the ssh-paste heuristic (which asks
    /// whether the foreground process is `ssh`) would consult a process that
    /// is never either.
    func testAMirroredPaneReportsNoForegroundProcess() throws {
        let view = GhosttySurfaceView(surfacelessForTesting: ())
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        view.remoteSession = session

        XCTAssertEqual(view.foregroundSource, .mirror,
                       "a mirrored pane must not consult libghostty at all")
        XCTAssertNil(view.foregroundProcessID)
        XCTAssertNil(view.foregroundCommand)
    }

    /// The counterfactual that makes the test above load-bearing: with no
    /// mirror, the very same view falls through to the surface.
    func testAPaneWithoutAMirrorStillAsksTheSurface() {
        let view = GhosttySurfaceView(surfacelessForTesting: ())
        XCTAssertEqual(view.foregroundSource, .surface)
    }

    /// And a local mux pane answers from its pty, ahead of both.
    func testALocalMuxPaneAnswersFromItsPtySession() throws {
        let view = GhosttySurfaceView(surfacelessForTesting: ())
        view.muxSession = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { view.muxSession?.terminate() }
        XCTAssertEqual(view.foregroundSource, .mux)
    }

    /// Closing a mirrored pane DETACHES; it must not terminate anything. The
    /// local rule ("I closed that tab" means "that shell is gone") is
    /// inverted here: the shell is running on another machine and killing it
    /// would destroy someone else's work.
    ///
    /// Observed through the session's socket file, which `close()` unlinks.
    /// The test holds the session strongly, so this fails if `deinit` stops
    /// closing it — ARC alone would not clean up.
    func testDroppingAMirroredPaneClosesItsSessionWithoutTerminatingAnything() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let socketPath = session.socketPath
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath),
                      "precondition: the session is listening")

        var view: GhosttySurfaceView? = GhosttySurfaceView(surfacelessForTesting: ())
        view?.remoteSession = session
        view = nil

        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath),
                       "the view's deinit must close (detach) its remote session")
    }

    /// A local pane is untouched by any of this: its `deinit` still
    /// terminates its shell, which is what keeps a closed tab from leaving a
    /// shell running with no UI but full remote reachability.
    func testDroppingALocalPaneStillTerminatesItsShell() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        var view: GhosttySurfaceView? = GhosttySurfaceView(surfacelessForTesting: ())
        view?.muxSession = session
        let exited = expectation(description: "shell exited")
        session.onExit = { exited.fulfill() }
        view = nil
        wait(for: [exited], timeout: 5.0)
    }
}

/// `AppControlFacade.muxSession(target:)` — the fourth of the five
/// `muxSession` consumers. The fifth, `RemoteBroker`, reaches it through this
/// facade and never gets that far: the `remoteKind` filter refuses a mirrored
/// target before dispatch (see `RemoteTabHostTests`).
final class RemoteMuxSessionRefusalTests: XCTestCase {
    private func facade(_ manager: TabManager) -> AppControlFacade {
        AppControlFacade(
            tabManager: manager, appVersion: "test",
            focusPane: { _ in }, persist: {},
            commandStore: CommandStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/commands.json")),
            savedTabStore: SavedTabStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/saved.json")),
            openSavedTab: { _ in }, saveActiveTab: { _ in },
            reloadConfig: {}, openExternally: { _ in },
            isOwnRemoteURL: { _ in false })
    }

    func testAMirroredPaneHasNoMuxSessionAndSaysWhy() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let surface = GhosttySurfaceView(surfacelessForTesting: ())
        surface.remoteSession = session
        let manager = TabManager(viewFactory: { _ in PaneContainer(surface: surface) })
        _ = manager.newTab(cwd: nil)

        switch facade(manager).muxSession(target: nil) {
        case .success:
            XCTFail("a mirrored pane has no local pty to hand out")
        case .failure(let failure):
            XCTAssertEqual(failure.code, .notFound)
            XCTAssertTrue(failure.message.contains("peer"),
                          "the message must name the reason, got: \(failure.message)")
        }
    }

    /// The same call on an ordinary pane with no mux session gets the
    /// ordinary answer, so the mirrored message cannot be reached by accident.
    func testAPaneWithNoSessionAtAllGetsTheGenericMessage() {
        let surface = GhosttySurfaceView(surfacelessForTesting: ())
        let manager = TabManager(viewFactory: { _ in PaneContainer(surface: surface) })
        _ = manager.newTab(cwd: nil)

        switch facade(manager).muxSession(target: nil) {
        case .success:
            XCTFail("there is no session to hand out")
        case .failure(let failure):
            XCTAssertEqual(failure.message, "pane has no mux session")
        }
    }
}
