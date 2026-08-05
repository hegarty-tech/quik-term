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

        /// Weak for the same reason `hosts` is: the picker owns its browse,
        /// and closing the picker must be able to release the socket.
        private var browses: [WeakBrowse] = []

        init(client: PeerConnecting) { self.client = client }

        func add(_ host: RemoteTabHost) {
            hosts.append(WeakHost(host))
        }

        func add(_ browse: PeerBrowse) {
            browses.append(WeakBrowse(browse))
        }

        /// Drops a host that has closed, without waiting for ARC. See
        /// `RemoteTabHost.onClose`.
        func remove(host id: ObjectIdentifier) {
            hosts.removeAll { $0.host.map(ObjectIdentifier.init) == id }
        }

        /// Drops a browse the picker has finished with, without waiting for
        /// ARC. See `PeerBrowse.end`.
        func remove(browse id: ObjectIdentifier) {
            browses.removeAll { $0.browse.map(ObjectIdentifier.init) == id }
        }

        /// Live hosts, compacting the dead entries as it goes.
        func liveHosts() -> [RemoteTabHost] {
            hosts.removeAll { $0.host == nil }
            return hosts.compactMap { $0.host }
        }

        func liveBrowses() -> [PeerBrowse] {
            browses.removeAll { $0.browse == nil }
            return browses.compactMap { $0.browse }
        }

        /// Whether anything still needs this socket. A browse counts: the
        /// picker is looking at this peer's tab list right now, and pruning
        /// the connection under it would leave it staring at a list that can
        /// never refresh and a "New tab" that goes nowhere.
        func isInUse() -> Bool {
            !liveHosts().isEmpty || !liveBrowses().isEmpty
        }
    }

    private struct WeakHost {
        weak var host: RemoteTabHost?
        init(_ host: RemoteTabHost) { self.host = host }
    }

    private struct WeakBrowse {
        weak var browse: PeerBrowse?
        init(_ browse: PeerBrowse) { self.browse = browse }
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
            self.connections[key]?.remove(host: hostID)
            self.lock.unlock()
        }
        // The strip's "Retry now". Weak on the client for the same reason
        // every other reference here is: the connection registry owns it, and
        // a closure on a host that outlived a `prune` must not be what keeps a
        // dropped socket alive. `retryNow` is itself inert on a refused or
        // stopped client, so a late click is a no-op rather than a hazard.
        made.host.onRetryRequested = { [weak client = connection.client] in
            client?.retryNow()
        }
        lock.lock()
        connection.add(made.host)
        let state = lastState[key]
        let snapshot = lastSessions[key]
        let features = lastFeatures[key]
        lock.unlock()
        // The peer's capabilities as last greeted, inline and before anything
        // can ask about them — see `lastFeatures`.
        if let features { made.host.peerFeatures = Set(features) }
        // The state as it stands, not only the next transition: a mirror
        // opened onto a connection that is already retrying would otherwise
        // sit blank for up to 30s looking perfectly healthy. Main-thread —
        // every caller of this is (`AppDelegate.openMirroredTab`), and so is
        // everything else that draws.
        if let state { made.host.showConnectionState(state) }
        // The peer's tabs as they were last known, replayed inline, for the
        // same reason and in the same style as the state above — and it is
        // this that makes a mirror opened from the picker render at all.
        //
        // The peer sends `sessions` unbidden exactly ONCE per connection,
        // right after `authed`. A mirror that mints its own socket gets that
        // push and builds its panes from it. A mirror that joins a socket
        // something else already started — the picker's browse, or a sibling
        // mirrored tab — does not: that one push was spent, at a moment when
        // this host did not exist to receive it. `start()` below latches, so
        // there is no reconnection either, and no `.live` transition left to
        // wait on. Without this the tab sat in the strip as a dead rectangle
        // with a single `PlaceholderPaneView` and no cwd, until the peer
        // happened to broadcast a change or the app was relaunched.
        //
        // Inline rather than hopped because the host is fully built by now,
        // which is the same reason `showConnectionState` is inline here and
        // hopped in `browse`. Deterministic, and it works with the socket
        // down, which the `list` below cannot be.
        if let snapshot { made.host.apply(snapshot) }
        // After registration: `start()` can go live on the client's own queue
        // before this line returns, and the `sessions` push that follows must
        // find the host already listening.
        connection.client.start()
        // And ask, in case the snapshot above is stale or absent. Dropped
        // silently by `PeerClient.send` when the socket is not upgraded —
        // which is exactly the case where the free post-auth push is still
        // coming, so nothing is lost either way. The same defence, and the
        // same reasoning, as `AppDelegate.startPeerBrowse`'s deliberate
        // double `list`. Costs one frame per mirrored tab opened.
        //
        // **Redundant today, and kept deliberately — do not delete it as
        // dead code.** Mutation testing says so outright: remove this line
        // and nothing fails, because on a live socket `lastSessions` is
        // always current (every push is recorded before it is fanned out)
        // and on a dead one this frame is dropped anyway. It is here for the
        // two reasons that survive that:
        //
        // 1. The replay can only ever be as good as what this object
        //    *observed*. It is one lost or one skipped push away from being
        //    stale, and then a mirror renders a layout the peer no longer
        //    has with nothing to correct it until the peer next changes —
        //    which is precisely the failure being fixed here, wearing a
        //    different hat. Asking makes the mirror self-healing instead.
        // 2. `startPeerBrowse` has exactly this line for exactly this case.
        //    A browse that asks and a mirror that does not is the asymmetry
        //    that produced this bug in the first place; restoring it in the
        //    name of tidiness would be the same mistake a second time.
        connection.client.send(.list)
        return made
    }

    /// Opens a **browse** on `peer`: the same shared connection a mirror
    /// would use, held open for something that is not (yet) a mirrored tab.
    ///
    /// The picker needs this because it must `list` a peer's tabs *before*
    /// any tab exists to mirror, and `openMirror` cannot express that — it
    /// builds a host, and a host builds a tab. The alternative was for the
    /// picker to mint its own `PeerClient`, which is the ownership mistake
    /// this whole type exists to prevent: the picker's client would be the
    /// only strong reference to a *second* socket to a peer that already has
    /// one, with its own stream-id space, and it would die the moment the
    /// picker was dismissed — including in the middle of opening the very
    /// mirror the user just chose.
    ///
    /// The token is read from the Keychain by `connection(for:)`, exactly as
    /// it is for a mirror, and the connection is keyed by the same
    /// `Peer.id.uuidString` — so picking a tab afterwards reuses this socket
    /// rather than opening another.
    ///
    /// **Callbacks are parameters, not properties, on purpose.** The last
    /// known state is replayed here (a picker opened onto a peer that is
    /// already retrying should say so at once rather than after the next
    /// transition), and a property assigned by the caller *after* this
    /// returns would miss it.
    ///
    /// Both callbacks arrive on **main**, always — including the replay,
    /// which is hopped rather than delivered inline so a caller can finish
    /// wiring itself up before the first one lands. `openMirror` replays
    /// inline because its host is fully built by then; a browse's owner is
    /// still mid-assignment.
    func browse(peer: Peer,
                onTabs: @escaping ([TabInfo]) -> Void,
                onState: @escaping (PeerClient.State) -> Void) -> PeerBrowse {
        let key = peer.id.uuidString
        // The same mark `openMirror` takes, for the same reason: nothing may
        // prune this connection between building it and registering the
        // browse on it.
        lock.lock()
        opening.insert(key)
        lock.unlock()
        defer {
            lock.lock()
            opening.remove(key)
            lock.unlock()
        }

        let connection = self.connection(for: peer)
        let browse = PeerBrowse(peer: peer, client: connection.client,
                                onTabs: onTabs, onState: onState)
        // `ObjectIdentifier`, never the browse itself — the same cycle
        // `openMirror` avoids with its host.
        let browseID = ObjectIdentifier(browse)
        browse.onEnd = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.connections[key]?.remove(browse: browseID)
            self.lock.unlock()
        }
        lock.lock()
        connection.add(browse)
        let state = lastState[key]
        lock.unlock()
        if let state {
            DispatchQueue.main.async { [weak browse] in browse?.deliver(state) }
        }
        // After registration, for the same reason as in `openMirror`: the
        // `sessions` push that follows `start()` must find the browse already
        // listening.
        connection.client.start()
        return browse
    }

    /// Drops connections nothing needs any more — no mirrored tab, and no
    /// open picker. Called from `AppDelegate.tabsDidChange`, which is the one
    /// place a tab closing is observable — a peer that has gone silent would
    /// otherwise hold its socket open for the life of the app.
    ///
    /// Re-entrant from inside `openMirror`; see the invariant there for why
    /// `opening` is skipped rather than counted.
    func prune() {
        lock.lock()
        let dead = connections.filter {
            !opening.contains($0.key) && !$0.value.isInUse()
        }
        for key in dead.keys {
            connections.removeValue(forKey: key)
            // A peer mirrored again later gets a NEW socket, so its first
            // `.live` is a first connection and not a reconnection — leaving
            // these behind would re-`attach` streams that connection never
            // had, and would grow without bound.
            wasLive.remove(key)
            lastState.removeValue(forKey: key)
            lastSessions.removeValue(forKey: key)
            lastFeatures.removeValue(forKey: key)
        }
        lock.unlock()
        for connection in dead.values { connection.client.stop() }
    }

    /// How long quitting may spend getting the last frames onto the wire.
    ///
    /// Half a second is chosen against the two failures it sits between: too
    /// short and a `detach` to a peer over a slow link is lost, which is the
    /// whole point of the call; too long and quitting visibly hangs on a Mac
    /// that has gone away. macOS allows an app several seconds here, and the
    /// wait ends the instant the writes complete — so on a healthy link this
    /// costs a round of queue hops, not half a second.
    static let shutdownFlushSeconds: TimeInterval = 0.5

    /// The app is quitting: get what the mirrors just wrote onto the wire, then
    /// let every socket go.
    ///
    /// **Why `prune()` is not enough, and why `close()` on each mirror is not
    /// either.** Closing a mirror writes a `detach` per stream, and `send` is
    /// asynchronous twice over — a hop to the client's queue, then
    /// `NWConnection.send`'s own completion. `applicationWillTerminate`
    /// returning is the end of the process, so without a flush those frames die
    /// in that pipeline and the peer goes on holding the streams (and the
    /// shells behind them) until its TCP connection dies of a keepalive, tens
    /// of seconds later. The user's experience is a peer whose panes stay
    /// "attached" to a Mac that has quit.
    ///
    /// **One deadline for all of them, not one each.** Quitting is bounded by
    /// half a second in total; a user with three peers must not wait for three.
    ///
    /// Ordering is deliberate: flush every connection first, *then* stop them.
    /// Stopping cancels the socket, and a cancel racing another peer's flush
    /// would be this feature's favourite bug — one path handled, its sibling
    /// not.
    func shutdown(deadline: DispatchTime = .now() + PeerConnections.shutdownFlushSeconds) {
        lock.lock()
        let all = connections
        connections.removeAll()
        wasLive.removeAll()
        lastState.removeAll()
        lastSessions.removeAll()
        lastFeatures.removeAll()
        lock.unlock()
        for connection in all.values { connection.client.flush(until: deadline) }
        for connection in all.values { connection.client.stop() }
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
        // Wired **before** the insert, and before the lock is dropped, so no
        // observer can ever see a `connections` entry whose client has no
        // callbacks on it. Nothing can fire yet either way (a client is silent
        // until `start()`, which the callers make after registering), but the
        // half-built window is not something a reader should have to reason
        // about. `wire` only assigns closure properties — it never re-enters
        // this lock — so holding it across the call is safe.
        wire(client, key: key)
        connections[key] = connection
        lock.unlock()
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

    /// The last `sessions` each connection carried — `lastState`'s twin, and
    /// for the same reason: a mirror that joins a connection someone else
    /// started has already missed the one push the peer sends unbidden, so
    /// there is nothing left to wait for. `openMirror` replays this into the
    /// host it has just built. Cleared by `prune` with the connection it
    /// describes: a peer mirrored again later gets a NEW socket, and letting
    /// it inherit a snapshot of tabs that may since have closed would build
    /// panes for shells that are gone.
    private var lastSessions: [String: [TabInfo]] = [:]

    /// Keys whose `openMirror` is still running. See that method's invariant.
    private var opening: Set<String> = []

    /// What each connection's `hello` advertised (`RemoteFeature`).
    ///
    /// `lastSessions`'s twin, and recorded for exactly its reason: `hello` is
    /// sent **once**, before anything else, so a mirror that joins a socket
    /// the picker's browse or a sibling tab already opened was not there to
    /// hear it. Without the replay, "fetch a file from the peer" would work on
    /// the first mirrored tab of a peer and be refused as unsupported on every
    /// one after it. Cleared by `prune` with the connection it describes.
    private var lastFeatures: [String: [String]] = [:]

    private func noteFeatures(_ features: [String], key: String) {
        lock.lock(); defer { lock.unlock() }
        guard connections[key] != nil else { return }
        lastFeatures[key] = features
    }

    private func wire(_ client: PeerConnecting, key: String) {
        client.onMessage = { [weak self] message in
            // Anything a mirror may have *asked* for goes to the hosts as it
            // is (`RemoteTabHost.deliver(peerMessage:)` decides what is an
            // answer to what) — the file browser's `fs-list`, and now its
            // `fs-read`. A reply and its error are always wired together: a
            // listing routed without its `error{code:"fs"}` twin would leave a
            // browser spinning for the whole deadline every time a directory
            // could not be read, and the same is true of `fs-begin` without
            // `fs-error`.
            //
            // `hello` goes too, for its `features` list — see
            // `RemoteTabHost.peerFeatures`. It is also recorded here, because
            // a mirror opened onto a socket that greeted before it existed
            // would otherwise never learn what the peer can do.
            //
            // Main, like the pushes below and for the same reason: what
            // consumes these ends in AppKit.
            switch message {
            case .hello(_, _, let features):
                self?.noteFeatures(features, key: key)
                DispatchQueue.main.async {
                    guard let self else { return }
                    for host in self.hosts(key: key) { host.deliver(peerMessage: message) }
                }
            // `fsAck` belongs in this list for the `fs-write` direction and is
            // exactly the sibling this feature has dropped before: without it
            // the peer's acks never reach the mirror, the send window never
            // reopens, and every write-back larger than 128 KB stops dead at
            // the first window with no error anywhere.
            case .fsListing, .error, .fsBegin, .fsEnd, .fsError, .fsAck:
                DispatchQueue.main.async {
                    guard let self else { return }
                    for host in self.hosts(key: key) { host.deliver(peerMessage: message) }
                }
            default:
                break
            }
            guard case .sessions(let tabs, _) = message else { return }
            // Main: `apply` ends in AppKit. The hop preserves wire order
            // because the main queue is FIFO.
            DispatchQueue.main.async {
                guard let self else { return }
                // Recorded before the fan-out, so a mirror opened from inside
                // one of the callbacks below — which is exactly what the
                // picker does — sees this push rather than the one before it.
                self.noteSessions(tabs, key: key)
                for host in self.hosts(key: key) { host.apply(tabs) }
                // The picker, when one is open on this peer. **After** the
                // hosts: one push can both drive an existing mirror and
                // answer the picker's `list`, and the mirror's own view of
                // the peer should be up to date before the picker is allowed
                // to open another tab off the same push.
                for browse in self.browses(key: key) { browse.deliver(tabs) }
            }
        }
        client.onBinary = { [weak self] channel, data in
            guard let self else { return }
            // A binary frame is `[channel][bytes]`, and the channel byte is a
            // pane stream id for everything except the file-transfer channel
            // (see `RemoteBinaryChannel`).
            guard RemoteBinaryChannel.isPaneStream(channel) else {
                guard channel == RemoteBinaryChannel.file,
                      let chunk = RemoteFileTransfer.decodeChunk(data) else {
                    // A channel this build does not know. Dropped, never
                    // fatal: that is the additive contract, and a newer peer
                    // is allowed to invent one.
                    return
                }
                // Hopped to main, unlike terminal bytes: a fetch writes files
                // and drives the browser's status line, and all of that is
                // main-confined. The cost the terminal path avoids by staying
                // off main does not apply — a fetch is bounded by its window,
                // not by how fast a shell can print.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    for host in self.hosts(key: key) {
                        host.deliver(fileChunk: chunk.transfer, chunk.bytes)
                    }
                }
                return
            }
            // No hop, on purpose — see the type's threading note. Exactly one
            // host owns any given stream id (that is what the shared
            // `PeerStreamPool` guarantees); the others drop it.
            for host in self.hosts(key: key) { host.deliver(streamId: channel, data) }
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
                // The picker renders the same states the mirror's status line
                // does — a peer that is refusing this token must say so while
                // the user is staring at an empty tab list, not only after
                // they have picked something.
                for browse in self.browses(key: key) { browse.deliver(state) }
            }
        }
    }

    /// Records the state and answers "was this a reconnection?".
    ///
    /// Nothing is recorded for a key `prune` has already dropped. A state
    /// change is in flight the whole time it is hopping to main, so one can
    /// land *after* the connection it describes was stopped and removed — and
    /// writing it then would resurrect `lastState`/`wasLive` entries for a key
    /// with no connection, which is precisely what `prune` clears them to
    /// avoid: the peer's next mirror gets a NEW socket, and a stale `wasLive`
    /// would make its first `.live` look like a reconnection and re-`attach`
    /// streams that socket never had.
    private func noteState(_ state: PeerClient.State, key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard connections[key] != nil else { return false }
        lastState[key] = state
        guard case .live = state else { return false }
        let seen = wasLive.contains(key)
        wasLive.insert(key)
        return seen
    }

    /// Records the peer's tabs against the connection that carried them.
    ///
    /// Nothing is recorded for a key `prune` has already dropped, for exactly
    /// the reason `noteState` gives: a push is in flight the whole time it is
    /// hopping to main, so one can land after its connection was stopped and
    /// removed — and resurrecting an entry here would hand the peer's *next*,
    /// brand-new socket a snapshot of tabs from the old one.
    private func noteSessions(_ tabs: [TabInfo], key: String) {
        lock.lock(); defer { lock.unlock() }
        guard connections[key] != nil else { return }
        lastSessions[key] = tabs
    }

    private func hosts(key: String) -> [RemoteTabHost] {
        lock.lock(); defer { lock.unlock() }
        return connections[key]?.liveHosts() ?? []
    }

    /// Deliberately returns a snapshot with the lock already released: a
    /// browse's callback opens the mirror the user picked, which re-enters
    /// `openMirror` and takes this same lock.
    private func browses(key: String) -> [PeerBrowse] {
        lock.lock(); defer { lock.unlock() }
        return connections[key]?.liveBrowses() ?? []
    }
}

/// A hold on a peer's connection taken by something that is not a mirrored
/// tab — today, the tab picker. See `PeerConnections.browse`.
///
/// **Ownership mirrors a host's exactly.** The caller owns this, the
/// connection holds it weakly, and dropping it (or calling `end`) is what
/// lets `prune` collect the connection once no mirrored tab is left either.
final class PeerBrowse {
    let peer: Peer

    /// **Strong, and for the same reason `RemoteTabHost.client` is.** Every
    /// other reference to a peer client in this feature is weak (the
    /// controller's, so the push routing is not a cycle), so something has to
    /// hold it. `PeerConnections` does too, per peer — this reference is what
    /// makes a `list` sent from the picker impossible to lose to a connection
    /// that was collected between the picker opening and the user reading it.
    private let client: PeerSending

    private let onTabs: ([TabInfo]) -> Void
    private let onState: (PeerClient.State) -> Void

    /// Set by `PeerConnections.browse`. Must not capture this object, or the
    /// browse retains itself and the connection outlives the picker.
    var onEnd: (() -> Void)?

    private var ended = false

    fileprivate init(peer: Peer, client: PeerSending,
                     onTabs: @escaping ([TabInfo]) -> Void,
                     onState: @escaping (PeerClient.State) -> Void) {
        self.peer = peer
        self.client = client
        self.onTabs = onTabs
        self.onState = onState
    }

    deinit { end() }

    /// `list`, `create-tab` — the two the picker sends. Dropped after `end`,
    /// so a stale callback cannot make a peer create a tab nobody asked for.
    func send(_ message: RemoteClientMessage) {
        guard !ended else { return }
        client.send(message)
    }

    /// The picker is done with this peer. Idempotent, and called from `deinit`
    /// so a picker that is simply released still releases the socket.
    func end() {
        guard !ended else { return }
        ended = true
        onEnd?()
        onEnd = nil
    }

    fileprivate func deliver(_ tabs: [TabInfo]) {
        guard !ended else { return }
        onTabs(tabs)
    }

    fileprivate func deliver(_ state: PeerClient.State) {
        guard !ended else { return }
        onState(state)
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
