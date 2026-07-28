import Foundation
import QuikTermControl

/// Bridges WebSocket connections to the facade and pty sessions. Owns
/// no networking: the server (Task 14) feeds it decoded frames and gives
/// it send callbacks, which keeps every rule here unit-testable.
final class RemoteBroker {
    private let facade: AppFacade
    private let auth: RemoteAuth
    private let main: (@escaping () -> Void) -> Void
    private var connections: [ObjectIdentifier: Connection] = [:]

    /// Per-session bookkeeping for connections currently attached to that
    /// session, keyed by `ObjectIdentifier(session)`. Exists because
    /// `PtySession` itself knows nothing about remote connections (it just
    /// exposes sinks + a single-assignment `onExit` + a single remote grid),
    /// so anything involving "more than one connection attached to the same
    /// pane" has to be tracked here.
    private var attachments: [ObjectIdentifier: SessionAttachment] = [:]

    private final class SessionAttachment {
        /// Attach order, oldest first. The last element is the *current
        /// writer* — the most recently attached still-attached connection,
        /// whose grid the pty currently reflects. When the current writer
        /// detaches, ownership hands to the new last element (not to the
        /// local grid) as long as someone remains attached — otherwise an
        /// earlier attacher's still-active session gets clobbered back to
        /// the local grid the moment the writer that superseded it leaves.
        var order: [ObjectIdentifier] = []
        var connections: [ObjectIdentifier: Connection] = [:]
        /// Each attached connection's most recently requested grid (set on
        /// attach, kept current on resize), so a handoff has something to
        /// re-apply.
        var grids: [ObjectIdentifier: (cols: UInt16, rows: UInt16)] = [:]
    }

    init(facade: AppFacade, auth: RemoteAuth,
         main: @escaping (@escaping () -> Void) -> Void
            = { DispatchQueue.main.async(execute: $0) }) {
        self.facade = facade
        self.auth = auth
        self.main = main
    }

    /// Main-thread contract: the insert into `connections` is dispatched via
    /// `main` (not synchronous) so every read/write of that dictionary —
    /// this insert, `forget` (via `Connection.closed()`), and
    /// `broadcastSessions`'s iteration — is confined to `main`. Without this,
    /// a connection opening on an arbitrary networking thread could race
    /// `broadcastSessions` iterating the same dictionary while the app
    /// drives a tab change on main.
    func open(host: String,
              sendText: @escaping (String) -> Void,
              sendBinary: @escaping (Data) -> Void) -> Connection {
        let connection = Connection(broker: self, host: host,
                                    sendText: sendText, sendBinary: sendBinary)
        main { [weak self] in
            self?.connections[ObjectIdentifier(connection)] = connection
        }
        connection.send(.hello(version: 1))
        return connection
    }

    /// Push the current tab tree to every authed connection. Main thread.
    func broadcastSessions() {
        let tabs = facade.listTabs()
        for connection in connections.values where connection.isAuthenticated {
            connection.send(.sessions(tabs))
        }
    }

    fileprivate func forget(_ connection: Connection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
    }

    // MARK: - Per-session attach bookkeeping (main thread only)

    /// Records `connection` as attached to `session` with its requested
    /// grid, and — on the first attach for this session — installs one
    /// broker-owned `onExit` handler that fans out to every connection
    /// currently attached to it. `PtySession.onExit` is single-assignment,
    /// so without this a second connection attaching to an already-attached
    /// session would silently clobber the first connection's exit
    /// notification (Important finding #3): the first connection would
    /// never learn the shell exited, and later detaching would nil out the
    /// second connection's handler too.
    fileprivate func attach(_ connection: Connection, to session: PtySession,
                            cols: UInt16, rows: UInt16) {
        let key = ObjectIdentifier(session)
        let attachment = attachments[key] ?? SessionAttachment()
        let isFirstAttach = attachment.connections.isEmpty
        let connectionID = ObjectIdentifier(connection)
        // Defensive: `detach()` always runs before a new `.attach`, so
        // `connection` shouldn't already be tracked here — but drop any
        // stale order entry first so a re-attach can never end up listed
        // twice.
        attachment.order.removeAll { $0 == connectionID }
        attachment.order.append(connectionID)
        attachment.connections[connectionID] = connection
        attachment.grids[connectionID] = (cols, rows)
        attachments[key] = attachment
        if isFirstAttach {
            // Capture the key, not `session` itself — capturing `session`
            // here would create session -> onExit closure -> session, a
            // reference cycle that never deallocates.
            session.onExit = { [weak self] in self?.sessionExited(key) }
        }
    }

    /// Keeps a connection's tracked grid current across `.resize`, so a
    /// later handoff (see `detachTracking`) re-applies its latest request
    /// rather than the grid it attached with.
    fileprivate func updateGrid(_ connection: Connection, session: PtySession,
                                cols: UInt16, rows: UInt16) {
        guard let attachment = attachments[ObjectIdentifier(session)] else { return }
        attachment.grids[ObjectIdentifier(connection)] = (cols, rows)
    }

    /// Moves `connection` to the end of `session`'s attach order, making it
    /// the current writer (see `SessionAttachment.order`).
    ///
    /// A `.resize` applies its grid to the pty immediately, so it *is* the
    /// most recent writer whatever `order` says — and `order` must agree,
    /// or the pty ends up stranded at a grid nobody owns: A attaches, B
    /// attaches (B recorded writer), A resizes (pty now at A's grid), A
    /// detaches — A isn't the recorded writer, so `detachTracking` re-applies
    /// nothing, and B is left mis-sized until it happens to resize again.
    fileprivate func makeWriter(_ connection: Connection, session: PtySession) {
        guard let attachment = attachments[ObjectIdentifier(session)] else { return }
        let connectionID = ObjectIdentifier(connection)
        guard attachment.connections[connectionID] != nil else { return }
        attachment.order.removeAll { $0 == connectionID }
        attachment.order.append(connectionID)
    }

    /// Removes `connection` from `session`'s attachment tracking.
    ///
    /// - If other connections remain attached and `connection` was the
    ///   current writer (see `SessionAttachment.order`), ownership hands to
    ///   the new most-recently-attached remaining connection: its tracked
    ///   grid is re-applied to `session` here, and the caller does nothing
    ///   further.
    /// - If `connection` was not the current writer, the writer (and its
    ///   grid) is unaffected — the caller does nothing further.
    /// - Only when no connection remains attached does this return `true`,
    ///   telling the caller (`Connection.detach()`) to revert the local
    ///   grid itself.
    fileprivate func detachTracking(_ connection: Connection, from session: PtySession) -> Bool {
        let key = ObjectIdentifier(session)
        guard let attachment = attachments[key] else { return true }
        let connectionID = ObjectIdentifier(connection)
        let wasCurrentWriter = attachment.order.last == connectionID
        attachment.order.removeAll { $0 == connectionID }
        attachment.connections.removeValue(forKey: connectionID)
        attachment.grids.removeValue(forKey: connectionID)

        guard !attachment.connections.isEmpty else {
            attachments.removeValue(forKey: key)
            session.onExit = nil
            return true
        }

        if wasCurrentWriter, let newWriterID = attachment.order.last,
           let grid = attachment.grids[newWriterID] {
            session.setRemoteGrid(cols: grid.cols, rows: grid.rows)
        }
        return false
    }

    /// `PtySession.onExit` fires on main already, so this runs on main too —
    /// no extra `main` hop needed.
    private func sessionExited(_ key: ObjectIdentifier) {
        guard let attachment = attachments.removeValue(forKey: key) else { return }
        for connection in attachment.connections.values {
            connection.notifyExited()
        }
    }

    /// Buffers sink output that arrives between `PtySession.addSink`
    /// returning its ring snapshot and the connection actually sending that
    /// snapshot to the client. Without this gate, output produced in that
    /// window (delivered on the session's private queue, concurrently with
    /// the connection sending the snapshot on main) can reach the client
    /// before the replay blob and garble the initial screen (Important
    /// finding #4).
    /// Internal rather than fileprivate purely so the ordering guarantee
    /// below can be tested directly — the window it closes is too narrow to
    /// drive reliably through a real session.
    final class ReplayGate {
        private let lock = NSLock()
        private var pending = Data()
        private var replaySent = false

        /// Called from the session's private queue (the sink callback).
        ///
        /// `send` is invoked while holding `lock`. That's deliberate: with
        /// the flush in `markReplaySent` done outside the lock, a sink
        /// callback that observed `replaySent == true` in the instant
        /// between the flag being set and the buffered bytes being handed
        /// off could push live output ahead of them — reintroducing exactly
        /// the interleaving this gate exists to prevent, just one step
        /// later. Holding the lock across both makes the send order total.
        /// Safe because `send` only enqueues onto the server queue; it never
        /// blocks and never re-enters the gate.
        func handle(_ data: Data, send: (Data) -> Void) {
            lock.lock()
            defer { lock.unlock() }
            if replaySent {
                send(data)
            } else {
                pending.append(data)
            }
        }

        /// Called once, right after the initial replay blob has been sent:
        /// flips the gate open and flushes anything buffered during the
        /// gap, in arrival order, before any further live data is sent
        /// directly.
        func markReplaySent(send: (Data) -> Void) {
            lock.lock()
            defer { lock.unlock() }
            replaySent = true
            let buffered = pending
            pending = Data()
            if !buffered.isEmpty { send(buffered) }
        }
    }

    final class Connection {
        /// `weak`, not `unowned`: a connection routinely outlives its
        /// broker. `RemoteServer.ConnectionHandler.finish()` queues
        /// `closed()` onto main, and `AppDelegate.startRemoteServerIfEnabled`
        /// can synchronously drop the `RemoteServer` — the broker's only
        /// strong referent — before that closure runs, so an `unowned`
        /// dereference here was a hard crash on any config reload or
        /// `[remote]` toggle shortly after a connection failed. Having
        /// `finish()` capture the broker strongly would have patched only
        /// that one call site, and would keep the broker (and through it the
        /// facade) alive past the teardown that was meant to release it;
        /// `weak` makes "broker already gone" an ordinary local no-op on
        /// every path, including the send callbacks and any future hop.
        private weak var broker: RemoteBroker?
        private let host: String
        private let sendText: (String) -> Void
        private let sendBinary: (Data) -> Void

        /// Written on the server queue (`handleText`, which
        /// `ConnectionHandler.consume` calls directly there) and read from
        /// the main thread (`broadcastSessions`, `handleBinary`'s main hop)
        /// AND from the server queue (`RemoteServer.scheduleAuthDeadline`).
        /// The broker's main-thread confinement doesn't cover this one flag,
        /// so it carries its own lock: unsynchronized, a just-authed
        /// connection could be missed by a broadcast or drop its first input
        /// frame, and TSan flags it. Moving the write onto `broker.main`
        /// instead would be wrong — the auth deadline reads it on the server
        /// queue and would cancel a connection that had in fact authed.
        private let authLock = NSLock()
        private var authedStorage = false

        var isAuthenticated: Bool {
            authLock.lock()
            defer { authLock.unlock() }
            return authedStorage
        }

        private func markAuthenticated() {
            authLock.lock()
            authedStorage = true
            authLock.unlock()
        }

        private var attached: PtySession?
        private var replayGate: ReplayGate?
        private let sinkID = UUID()

        fileprivate init(broker: RemoteBroker, host: String,
                         sendText: @escaping (String) -> Void,
                         sendBinary: @escaping (Data) -> Void) {
            self.broker = broker
            self.host = host
            self.sendText = sendText
            self.sendBinary = sendBinary
        }

        fileprivate func send(_ message: RemoteServerMessage) {
            sendText(message.encoded())
        }

        func handleText(_ text: String) {
            guard let broker else { return }
            guard let message = RemoteClientMessage.decode(text) else {
                send(.error(code: "bad_request", message: "unrecognized message"))
                return
            }
            if case .auth(let token) = message {
                if broker.auth.verify(token, from: host) {
                    markAuthenticated()
                    send(.authed)
                    broker.main { [weak self] in
                        guard let self, let broker = self.broker else { return }
                        self.send(.sessions(broker.facade.listTabs()))
                    }
                } else {
                    send(.error(code: "auth", message: "invalid token"))
                }
                return
            }
            guard isAuthenticated else {
                send(.error(code: "unauthorized", message: "auth first"))
                return
            }
            broker.main { [weak self] in self?.handleAuthed(message) }
        }

        /// Main thread: facade calls touch AppKit state.
        private func handleAuthed(_ message: RemoteClientMessage) {
            guard let broker else { return }
            let facade = broker.facade
            switch message {
            case .auth:
                break // handled above
            case .list:
                send(.sessions(facade.listTabs()))
            case .attach(let target, let cols, let rows):
                detach()
                switch facade.muxSession(target: target) {
                case .failure(let failure):
                    send(.error(code: failure.code.rawValue, message: failure.message))
                case .success(let session):
                    attached = session
                    broker.attach(self, to: session, cols: cols, rows: rows)
                    // ORDERING INVARIANT — `attached` precedes the replay
                    // bytes; the client uses it to open its gate.
                    //
                    // A client switching panes must discard binary frames
                    // still in flight from the pane it just left, or they
                    // land on top of the freshly reset terminal. The only
                    // marker it has for "everything after this belongs to
                    // the new pane" is this ack, so the ack has to come
                    // first — sent before `addSink` is even called, so no
                    // binary frame for this session can possibly precede it.
                    // (Sending it last, as this did originally, meant the
                    // client's gate swallowed the entire scrollback replay
                    // and every attach rendered a blank terminal.)
                    send(.attached(target: target ?? "focused"))
                    // Replay first, THEN resize: the SIGWINCH-triggered
                    // redraw cleans up replay artifacts (spec). The gate
                    // ensures live output can't overtake the replay blob
                    // (see ReplayGate). Only the ack moved above; this
                    // replay/resize order is unchanged.
                    let gate = ReplayGate()
                    replayGate = gate
                    let replay = session.addSink(id: sinkID) { [weak self, weak gate] data in
                        guard let self, let gate else { return }
                        gate.handle(data) { self.sendBinary($0) }
                    }
                    if !replay.isEmpty { sendBinary(replay) }
                    gate.markReplaySent { [weak self] in self?.sendBinary($0) }
                    session.setRemoteGrid(cols: cols, rows: rows)
                }
            case .detach:
                detach()
            case .resize(let cols, let rows):
                if let session = attached {
                    session.setRemoteGrid(cols: cols, rows: rows)
                    broker.updateGrid(self, session: session, cols: cols, rows: rows)
                    // A resize applies to the pty right now, so per the
                    // design's "most recent attach/resize sets the grid"
                    // rule it also takes writer ownership — see makeWriter.
                    broker.makeWriter(self, session: session)
                }
            case .createTab(let cwd):
                _ = facade.newTab(cwd: cwd, title: nil)
                broker.broadcastSessions()
            case .closeTab(let target):
                if let failure = facade.close(target: target) {
                    send(.error(code: failure.code.rawValue, message: failure.message))
                } else {
                    broker.broadcastSessions()
                }
            }
        }

        /// Main-thread contract: takes the identical `broker.main` hop as
        /// `handleText`'s authed path. A real WebSocket client can send an
        /// `attach` text frame immediately followed by a binary input frame
        /// without waiting for the "attached" ack, and both can land in the
        /// same network read. `handleText`'s attach handling always defers
        /// its actual work (setting `attached`) to `broker.main`; without
        /// this hop here too, a `handleBinary` call arriving right behind
        /// that attach on the same thread could run before the deferred
        /// attach lands, find `attached == nil`, and silently drop the
        /// caller's input. Taking the same hop puts both on the same FIFO
        /// main queue, so the attach's deferred work is guaranteed to run
        /// first (found during Task 14: RemoteServer review).
        func handleBinary(_ data: Data) {
            guard let broker else { return }
            broker.main { [weak self] in
                guard let self else { return }
                // Defense in depth: `attached` should already imply
                // `authed` (it's only ever set from the authed-only
                // `.attach` case), but an explicit check here means a
                // future change that sets `attached` from elsewhere can't
                // accidentally open a shell to an unauthenticated socket.
                // Re-checked at hop-execution time, not call time, since
                // the socket could have been detached/closed by the time
                // this runs.
                guard self.isAuthenticated else { return }
                self.attached?.write(data)
            }
        }

        private func detach() {
            guard let session = attached else { return }
            session.removeSink(id: sinkID)
            replayGate = nil
            // detachTracking() itself hands grid ownership to any
            // remaining attacher (see SessionAttachment.order); it only
            // tells us to revert to the local grid once no one is left.
            // A nil broker means the server was torn down (config reload)
            // while this connection was still closing: its per-session
            // bookkeeping went with it and no other connection can still be
            // driving this pane, so restore the local grid rather than
            // leaving the pty stranded at a remote size.
            let shouldRestoreLocalGrid = broker?.detachTracking(self, from: session) ?? true
            if shouldRestoreLocalGrid {
                session.clearRemoteGrid()
            }
            attached = nil
        }

        /// Called by `RemoteBroker.sessionExited` (already on main) for
        /// every connection still attached when the session's shell exits.
        fileprivate func notifyExited() {
            attached?.removeSink(id: sinkID)
            replayGate = nil
            send(.exited)
            attached = nil
        }

        /// Main-thread contract: routed through `broker.main` because a
        /// real `sendBinary`/`sendText` implementation (Task 14) may call
        /// `closed()` synchronously from inside a `PtySession` sink
        /// callback — e.g. on detecting a dead socket while relaying output
        /// — which runs ON that session's private serial queue. `detach()`
        /// ultimately calls `PtySession.clearRemoteGrid()`/`setRemoteGrid()`,
        /// which do a raw `queue.sync` (not the reentrancy-safe `onQueue`
        /// that `onExit` uses): running that inline on the session's own
        /// queue would deadlock the pty (Important finding #1). Hopping to
        /// `main` first guarantees `detach()` never runs on a `PtySession`'s
        /// queue.
        func closed() {
            // Still hops (and still detaches) when the broker is already
            // gone: `detach()` has local-grid restoration to do either way,
            // and it must not run on a PtySession's own queue.
            let hop: (@escaping () -> Void) -> Void
            if let broker {
                hop = broker.main
            } else {
                hop = { DispatchQueue.main.async(execute: $0) }
            }
            hop { [weak self] in
                guard let self else { return }
                self.detach()
                self.broker?.forget(self)
            }
        }
    }
}
