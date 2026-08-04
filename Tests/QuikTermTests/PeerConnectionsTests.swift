import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// The registry's own bookkeeping, driven through `browse` rather than
/// `openMirror`.
///
/// `RemoteTabPickerTests` already drives this object through a whole
/// `AppDelegate`, which is what pins the retention and re-entrancy rules
/// against production wiring. This file is the opposite end: a browse needs
/// no tab, no window and no pane factory, so the state bookkeeping —
/// `lastState`, `wasLive` and their interaction with `prune` — can be
/// asserted directly.
final class PeerConnectionsTests: XCTestCase {
    /// A token store with no Keychain behind it. `PeerConnections` only ever
    /// reads through this, and an empty answer is a valid one (an unpaired
    /// peer connects and is refused, deliberately).
    private final class FakeTokenStore: PeerTokenStoring {
        var tokens: [String: String] = [:]
        func token(for origin: String) -> String? { tokens[origin] }
        func setToken(_ token: String, for origin: String) { tokens[origin] = token }
        func removeToken(for origin: String) { tokens[origin] = nil }
    }

    private var base: URL!
    private var clients: [FakePeerConnection] = []
    private var connections: PeerConnections!
    private let peer = Peer(name: "studio", origin: "ws://studio.example:7677")

    override func setUp() {
        super.setUp()
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        clients = []
        connections = PeerConnections(
            peers: PeerStore(url: base.appendingPathComponent("peers.json")),
            tokens: FakeTokenStore(),
            makeClient: { [weak self] _, _ in
                let client = FakePeerConnection()
                self?.clients.append(client)
                return client
            })
    }

    override func tearDown() {
        connections = nil
        clients = []
        if let base { try? FileManager.default.removeItem(at: base) }
        base = nil
        super.tearDown()
    }

    /// Lets everything the registry hopped to main actually run.
    /// Deadline-bounded: no test here may hang.
    private func drainMain() {
        let done = expectation(description: "main queue drained")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 2)
    }

    private func client(_ index: Int) throws -> FakePeerConnection {
        try XCTUnwrap(clients.indices.contains(index) ? clients[index] : nil,
                      "the registry never built peer connection #\(index)")
    }

    /// The callbacks must be on the client before anything can read it out of
    /// `connections` — which is also what makes every test below able to
    /// simply `fire` a state and expect it to arrive.
    func testAConnectionIsWiredBeforeItIsHandedBack() throws {
        let states = Locked<[PeerClient.State]>([])
        let browse = connections.browse(peer: peer, onTabs: { _ in },
                                        onState: { state in
                                            states.with { $0.append(state) }
                                        })
        defer { browse.end() }
        let client = try self.client(0)
        XCTAssertTrue(client.started, "the registry must start the connection it built")

        client.fire(PeerClient.State.retrying(after: 4))
        drainMain()
        XCTAssertEqual(states.value, [.retrying(after: 4)])
    }

    /// **A state change that lands after `prune` must not resurrect the key.**
    ///
    /// Every state hop goes through main, so one is in flight for as long as
    /// that takes — and `prune` can run in the middle of it (a tab closing is
    /// what calls it). Writing the late state anyway repopulates exactly the
    /// two maps `prune` had just cleared, and both are then wrong about a
    /// connection that no longer exists: `lastState` would be replayed into
    /// the *next* mirror of that peer as though it described its brand-new
    /// socket, and `wasLive` would make that socket's first `.live` look like
    /// a reconnection and re-`attach` streams it never had.
    func testAStateChangeArrivingAfterPruneIsNotRecorded() throws {
        let first = connections.browse(peer: peer, onTabs: { _ in }, onState: { _ in })
        let client = try self.client(0)
        client.fire(PeerClient.State.live)
        drainMain()

        // Nothing holds the connection any more.
        first.end()
        connections.prune()
        XCTAssertFalse(connections.hasConnection(peerID: peer.id.uuidString))
        XCTAssertTrue(client.stopped)

        // The straggler: a state change from the stopped client's queue that
        // was already on its way to main when `prune` ran.
        client.fire(PeerClient.State.live)
        drainMain()

        // A fresh browse gets a NEW socket, so there is nothing about the old
        // one worth replaying — and if the straggler had been recorded, this
        // is where the user would meet it.
        let states = Locked<[PeerClient.State]>([])
        let second = connections.browse(peer: peer, onTabs: { _ in },
                                        onState: { state in
                                            states.with { $0.append(state) }
                                        })
        defer { second.end() }
        drainMain()
        XCTAssertEqual(states.value, [],
                       "a pruned key must have no state left to replay")
        XCTAssertEqual(clients.count, 2, "the second browse must build a new client")
    }

    /// The other half of the same rule: a state recorded while the connection
    /// really is held IS replayed, so a picker opened onto a peer that is
    /// already retrying says so at once instead of after the next transition.
    func testALiveConnectionsLastStateIsReplayedToALaterBrowse() throws {
        let first = connections.browse(peer: peer, onTabs: { _ in }, onState: { _ in })
        defer { first.end() }
        try client(0).fire(PeerClient.State.retrying(after: 8))
        drainMain()

        let states = Locked<[PeerClient.State]>([])
        let second = connections.browse(peer: peer, onTabs: { _ in },
                                        onState: { state in
                                            states.with { $0.append(state) }
                                        })
        defer { second.end() }
        drainMain()
        XCTAssertEqual(states.value, [.retrying(after: 8)])
        XCTAssertEqual(clients.count, 1, "the second browse must share the socket")
    }

    private func peerTab(_ id: String, panes: [String]) -> TabInfo {
        TabInfo(id: id, position: 1, title: "build", active: true,
                panes: panes.map {
                    PaneInfo(id: $0, name: nil, pwd: "/peer", busy: false,
                             focused: $0 == panes.first, width: 80, height: 24)
                },
                color: nil, layout: .leaf(pane: panes[0]))
    }

    /// The snapshot half of the straggler rule above, and the sharper half of
    /// it.
    ///
    /// A mirror joining a live connection is handed that connection's last
    /// `sessions` inline, because the peer's one unbidden push is long spent
    /// by then. That replay is only ever safe while the snapshot describes
    /// the socket in front of it — and a push is in flight the whole time it
    /// is hopping to main, so one can land after `prune` stopped and dropped
    /// the connection it came from. Recording it then is worse than recording
    /// a stale *state*: the peer's next mirror gets a brand-new socket, and
    /// the user would watch it build panes and `attach` streams for shells
    /// that closed before that tab existed.
    func testASessionsPushArrivingAfterPruneIsNotReplayedIntoTheNextMirror() throws {
        let first = connections.browse(peer: peer, onTabs: { _ in }, onState: { _ in })
        let client = try self.client(0)
        first.end()
        connections.prune()
        XCTAssertTrue(client.stopped)

        // The straggler, already on its way to main when `prune` ran.
        client.fire(.sessions([peerTab("@7", panes: ["%1", "%2"])], edge: nil))
        drainMain()

        // Held strongly: the registry keeps hosts weakly, and a host collected
        // mid-test would make this pass for the wrong reason.
        var host: RemoteTabHost?
        _ = connections.openMirror(peer: peer) { sending, streams in
            let made = RemoteTabHost(client: sending, peerName: "studio",
                                     peerTabID: "@7", streams: streams,
                                     makePane: { _ in NSView() })
            host = made
            return (host: made, extra: 0)
        }
        drainMain()

        XCTAssertEqual(clients.count, 2, "the second mirror must build a new client")
        XCTAssertEqual(try self.client(1).sentAttachTargets(), [],
                       "a pruned key must have no snapshot left to replay")
        XCTAssertNotNil(host)
    }
}
