import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore
@testable import QuikTermMuxShared

/// The surface-level half of a mirrored pane: what a `GhosttySurfaceView`
/// with a `remoteSession` answers, and what it does when it goes away.
///
/// Every view here is built through the surfaceless test initialiser, so
/// there is no libghostty surface. That is exactly why `foregroundSource`
/// exists as a separate property: a test that could only observe
/// `foregroundProcessID == nil` would pass just as happily with the mirror
/// rule deleted, since a nil surface returns nil anyway.
final class RemotePaneSurfaceTests: XCTestCase {
    /// Connects a stand-in for `quikterm-relay` to a session's socket, the
    /// same way `RemoteTabControllerTests` does.
    private func connectRelay(_ path: String) -> Int32 {
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard var addr = UnixSocketAddress.make(path: path) else {
            XCTFail("socket path too long: \(path)")
            return sock
        }
        let rc = UnixSocketAddress.withSockaddr(&addr) {
            Darwin.connect(sock, $0, UnixSocketAddress.size)
        }
        XCTAssertEqual(rc, 0, "connect to \(path)")
        return sock
    }

    /// Deadline-bounded: the accept happens on the session's own queue, so
    /// there is nothing to await directly. Fails rather than hangs.
    private func waitUntilRelayConnected(_ session: RemotePaneSession) throws {
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if session.isRelayConnectedForTesting { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTFail("the session never accepted the relay")
    }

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
    /// Two halves, and both are asserted:
    ///
    /// * **Closed** — observed through the session's socket file, which
    ///   `close()` unlinks. The test holds the session strongly, so this
    ///   fails if `deinit` stops closing it; ARC alone would not clean up.
    /// * **Not terminated** — `onRelayClosed` is what a teardown that looked
    ///   like the relay dying would fire, and what `RemoteTabController`
    ///   turns into a `detach` on the wire. `close()` documents that it must
    ///   NOT fire it ("re-reporting it would produce a duplicate detach"), so
    ///   a silent callback here is the observable difference between a
    ///   deliberate close and something destructive.
    func testDroppingAMirroredPaneClosesItsSessionWithoutTerminatingAnything() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let socketPath = session.socketPath
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath),
                      "precondition: the session is listening")
        // A LIVE relay, so the assertion below is not vacuous: `detachRelay`
        // only reports anything when there was a relay to lose, so without
        // one a destructive teardown would look identical to a clean one.
        let relay = connectRelay(socketPath)
        defer { Darwin.close(relay) }
        try waitUntilRelayConnected(session)
        let reportedGone = CallbackCounter()
        session.onRelayClosed = { reportedGone.increment() }

        var view: GhosttySurfaceView? = GhosttySurfaceView(surfacelessForTesting: ())
        view?.remoteSession = session
        view = nil

        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath),
                       "the view's deinit must close (detach) its remote session")
        XCTAssertEqual(reportedGone.value, 0,
                       "closing a mirror must not report the relay gone — that becomes "
                       + "a second detach on the wire")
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

/// `RemotePaneSession` fires its callbacks on its own serial queue, so even
/// a "did this fire?" flag is genuinely touched from more than one thread.
private final class CallbackCounter {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

/// The mirrored pane's launch, as a pure function — the few lines of
/// command/environment assembly that decide whether a mirrored pane renders
/// the peer or, catastrophically, a LOCAL login shell in a tab the user
/// believes is running on another machine.
final class MirroredPaneLaunchTests: XCTestCase {
    func testAMirroredPaneRunsTheRelayAgainstTheGivenSocket() throws {
        let launch = try XCTUnwrap(AppDelegate.mirroredPaneLaunch(
            relay: URL(fileURLWithPath: "/opt/My Apps/QuikTermRelay"),
            socketPath: "/tmp/qtpeer-abc.sock"))

        XCTAssertEqual(launch.environment, ["QUIKTERM_MUX_SOCKET": "/tmp/qtpeer-abc.sock"],
                       "the relay finds its socket by this env var and no other")
        // ghostty runs the command through a shell, so a path with a space
        // must survive it.
        XCTAssertEqual(launch.command, "'/opt/My Apps/QuikTermRelay'")
    }

    /// With no relay binary there is nothing to run, and the caller must NOT
    /// fall back to a ghostty-spawned shell the way the local path does:
    /// commands typed at what looks like the peer's prompt would execute
    /// here instead.
    func testWithoutARelayBinaryThereIsNoMirroredLaunchAtAll() {
        XCTAssertNil(AppDelegate.mirroredPaneLaunch(
            relay: nil, socketPath: "/tmp/qtpeer-abc.sock"))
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
