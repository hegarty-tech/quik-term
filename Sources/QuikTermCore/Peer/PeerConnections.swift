import AppKit
import QuikTermControl

/// One `PeerClient` per peer, and the fan-out from that client to the
/// mirrored tabs riding on it.
///
/// **This is the object that retains the client, and that is its whole
/// reason to exist.** `RemoteTabController` holds its connection *weakly* —
/// the client's pushes are routed back into the controller, so a strong
/// reference the other way is a retain cycle — which means something in the
/// app layer must keep it alive or every `attach`, every keystroke and every
/// `detach` silently no-ops and the mirror is a dead rectangle with no error
/// anywhere. `RemoteTabHost` also holds it strongly (per tab); this holds it
/// per *peer*, which is what lets two mirrored tabs from one peer share a
/// socket and — through `PeerStreamPool` — one stream-id space.
///
/// **No cycles.** The graph is: `AppDelegate` → this → `PeerClient`; this →
/// hosts **weakly** (a tab owns its host, and closing the tab is what ends
/// the mirror); every client callback captures `[weak self]`. So a closed tab
/// releases its host, `prune()` drops the connection once a peer has no live
/// hosts left, and `PeerClient.deinit` cancels the socket.
///
/// **Threading.** `PeerClient` fires its callbacks on its own serial queue in
/// wire order. `sessions` and state changes hop to main (they end in AppKit);
/// binary frames deliberately do **not** — `RemoteTabController.deliver` is
/// thread-safe by design, and bouncing a terminal's whole throughput through
/// the UI thread would be a real cost for no gain.
final class PeerConnections {
    /// Everything one peer's socket needs: the client, the stream ids of that
    /// socket, and the mirrors riding on it.
    private final class Connection {
        let client: PeerConnecting
        /// Shared by every controller on this client. See `PeerStreamPool`.
        let streams = PeerStreamPool()
        /// Weak: the tab owns its host. A strong entry here would keep a
        /// closed tab's mirror — and its peer sockets — alive forever.
        private var hosts: [WeakHost] = []

        init(client: PeerConnecting) { self.client = client }

        func add(_ host: RemoteTabHost) {
            hosts.append(WeakHost(host))
        }

        /// Drops a host that has closed, without waiting for ARC. See
        /// `RemoteTabHost.onClose`.
        func remove(_ id: ObjectIdentifier) {
            hosts.removeAll { $0.host.map(ObjectIdentifier.init) == id }
        }

        /// Live hosts, compacting the dead entries as it goes.
        func liveHosts() -> [RemoteTabHost] {
            hosts.removeAll { $0.host == nil }
            return hosts.compactMap { $0.host }
        }
    }

    private struct WeakHost {
        weak var host: RemoteTabHost?
        init(_ host: RemoteTabHost) { self.host = host }
    }

    private let peers: PeerStore
    private let tokens: PeerTokenStoring
    /// Builds the client. A seam, so a test can drive the whole registry —
    /// fan-out, retention, reconnect — without a socket.
    private let makeClient: (Peer, String) -> PeerConnecting

    private let lock = NSLock()
    /// Keyed by `Peer.id.uuidString`, which is what the session file stores.
    private var connections: [String: Connection] = [:]

    init(peers: PeerStore, tokens: PeerTokenStoring,
         makeClient: @escaping (Peer, String) -> PeerConnecting = { peer, token in
             PeerClient(origin: peer.origin, token: token)
         }) {
        self.peers = peers
        self.tokens = tokens
        self.makeClient = makeClient
    }

    /// The peer with this id, or nil when the user un-paired it since the
    /// session was written.
    func peer(id: String) -> Peer? {
        peers.load().first { $0.id.uuidString == id }
    }

    /// Opens a mirrored tab on `peer`'s connection — building and starting
    /// that connection the first time — and registers the resulting host for
    /// the peer's pushes.
    ///
    /// **One call, on purpose.** Building the host and registering it are not
    /// separable steps: a host built without this connection's
    /// `PeerStreamPool` allocates stream ids a sibling tab already holds, and
    /// the peer answers the second `attach` by closing the socket for both.
    /// A host that is never registered receives no pushes at all. So the
    /// caller hands in a factory and gets back something that is wired.
    ///
    /// The token is read from the Keychain **here**, never from the session
    /// file. A peer with no stored token still connects: the peer answers
    /// `error auth`, `PeerClient` refuses without retrying, and the status
    /// line says so — a far better failure than a silent no-op.
    /// **`make` RE-ENTERS this object, and the invariant below is why that is
    /// survivable.** Building the host builds a tab, `TabManager.newTab` fires
    /// `onChange`, and `AppDelegate.tabsDidChange` calls `prune()` — while
    /// this connection has no host on it yet. A prune that judged it by that
    /// not-yet-final count dropped the connection it was standing in the
    /// middle of building, and the host was then registered on an orphaned
    /// object with a stopped client: no push, no frame, no status line, ever.
    /// So `opening` marks the key for the whole of `make`, and `prune` leaves
    /// marked keys alone.
    ///
    /// **Invariant:** a connection whose key is in `opening` has a host on the
    /// way, and its host count is not yet a fact about it.
    func openMirror<T>(peer: Peer,
                       make: (PeerSending, PeerStreamPool) -> (host: RemoteTabHost, extra: T))
    -> (host: RemoteTabHost, extra: T) {
        let key = peer.id.uuidString
        lock.lock()
        opening.insert(key)
        lock.unlock()
        defer {
            lock.lock()
            opening.remove(key)
            lock.unlock()
        }

        let connection = self.connection(for: peer)
        let made = make(connection.client, connection.streams)
        // `ObjectIdentifier`, never the host itself: a closure the host owns
        // that captures the host is a cycle no weak reference here can undo.
        let hostID = ObjectIdentifier(made.host)
        made.host.onClose = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.connections[key]?.remove(hostID)
            self.lock.unlock()
        }
        lock.lock()
        connection.add(made.host)
        let state = lastState[key]
        lock.unlock()
        // The state as it stands, not only the next transition: a mirror
        // opened onto a connection that is already retrying would otherwise
        // sit blank for up to 30s looking perfectly healthy. Main-thread —
        // every caller of this is (`AppDelegate.openMirroredTab`), and so is
        // everything else that draws.
        if let state { made.host.showConnectionState(state) }
        // After registration: `start()` can go live on the client's own queue
        // before this line returns, and the `sessions` push that follows must
        // find the host already listening.
        connection.client.start()
        return made
    }

    /// Drops connections whose every mirrored tab has closed. Called from
    /// `AppDelegate.tabsDidChange`, which is the one place a tab closing is
    /// observable — a peer that has gone silent would otherwise hold its
    /// socket open for the life of the app.
    ///
    /// Re-entrant from inside `openMirror`; see the invariant there for why
    /// `opening` is skipped rather than counted.
    func prune() {
        lock.lock()
        let dead = connections.filter {
            !opening.contains($0.key) && $0.value.liveHosts().isEmpty
        }
        for key in dead.keys {
            connections.removeValue(forKey: key)
            // A peer mirrored again later gets a NEW socket, so its first
            // `.live` is a first connection and not a reconnection — leaving
            // these behind would re-`attach` streams that connection never
            // had, and would grow without bound.
            wasLive.remove(key)
            lastState.removeValue(forKey: key)
        }
        lock.unlock()
        for connection in dead.values { connection.client.stop() }
    }

    /// Whether a peer's socket is currently held. The retention assertion:
    /// false here with a mirrored tab open means the mirror has gone quiet.
    func hasConnection(peerID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return connections[peerID] != nil
    }

    // MARK: - Building and routing one connection

    private func connection(for peer: Peer) -> Connection {
        let key = peer.id.uuidString
        lock.lock()
        if let existing = connections[key] {
            lock.unlock()
            return existing
        }
        let client = makeClient(peer, tokens.token(for: peer.origin) ?? "")
        let connection = Connection(client: client)
        connections[key] = connection
        lock.unlock()
        wire(client, key: key)
        return connection
    }

    /// Whether this connection has already been live once, so a later `.live`
    /// is a *re*-connection and the mirrors must re-`attach`. Cleared by
    /// `prune`, since the next mirror of that peer is a new socket.
    ///
    /// Guarded by `lock`, like everything else here.
    private var wasLive: Set<String> = []

    /// The last state each connection reported, so a mirror opened onto one
    /// that is already down can show that at once rather than waiting for the
    /// next transition. Cleared by `prune` with the connection it describes.
    private var lastState: [String: PeerClient.State] = [:]

    /// Keys whose `openMirror` is still running. See that method's invariant.
    private var opening: Set<String> = []

    private func wire(_ client: PeerConnecting, key: String) {
        client.onMessage = { [weak self] message in
            guard case .sessions(let tabs, _) = message else { return }
            // Main: `apply` ends in AppKit. The hop preserves wire order
            // because the main queue is FIFO.
            DispatchQueue.main.async {
                guard let self else { return }
                for host in self.hosts(key: key) { host.apply(tabs) }
            }
        }
        client.onBinary = { [weak self] streamId, data in
            guard let self else { return }
            // No hop, on purpose — see the type's threading note. Exactly one
            // host owns any given stream id (that is what the shared
            // `PeerStreamPool` guarantees); the others drop it.
            for host in self.hosts(key: key) { host.deliver(streamId: streamId, data) }
        }
        client.onStateChange = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                let reconnected = self.noteState(state, key: key)
                for host in self.hosts(key: key) {
                    host.showConnectionState(state)
                    // Re-attach only after the *second* and later `.live`:
                    // the first one precedes every pane, and the peer's own
                    // `sessions` push builds them.
                    if reconnected { host.reattach() }
                }
            }
        }
    }

    /// Records the state and answers "was this a reconnection?".
    private func noteState(_ state: PeerClient.State, key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        lastState[key] = state
        guard case .live = state else { return false }
        let seen = wasLive.contains(key)
        wasLive.insert(key)
        return seen
    }

    private func hosts(key: String) -> [RemoteTabHost] {
        lock.lock(); defer { lock.unlock() }
        return connections[key]?.liveHosts() ?? []
    }
}

/// A `PeerSending` that goes nowhere, for a mirrored tab whose peer is no
/// longer paired.
///
/// Restoring such a tab as a **local** terminal would be the worst outcome in
/// this whole feature: the user believes they are typing on another machine
/// and every command runs here instead. Dropping the tab silently is only
/// slightly better — the work it was showing simply vanishes with no
/// explanation. So the tab is restored, marked as a mirror (which is what
/// keeps it off this Mac's own remote wire), and says why it is dead.
final class UnpairedPeerSender: PeerSending {
    func send(_ message: RemoteClientMessage) {}
    func sendBinary(streamId: UInt8, _ data: Data) {}
}
