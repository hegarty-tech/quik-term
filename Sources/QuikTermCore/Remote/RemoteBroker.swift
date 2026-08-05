import Foundation
import QuikTermControl

/// Bridges WebSocket connections to the facade and pty sessions. Owns
/// no networking: the server (Task 14) feeds it decoded frames and gives
/// it send callbacks, which keeps every rule here unit-testable.
final class RemoteBroker {
    private let facade: AppFacade
    private let auth: RemoteAuth
    private let main: (@escaping () -> Void) -> Void
    /// How the broadcast coalescer's window is closed — injectable so a test
    /// can hold the window open and shut it by hand. See `broadcastSessions`.
    private let broadcastSchedule: (TimeInterval, @escaping () -> Void) -> Void
    /// Desktop config the client mirrors, fixed for this broker's life: the
    /// server is torn down and rebuilt on every config reload, so there is
    /// no live-update path to keep in sync.
    private let leaderKey: String
    private let edge: String
    /// `[remote] resize_policy`, needed here — not just as the boolean
    /// verdict `AppDelegate` already feeds to `setRemoteGridSuppressed` —
    /// because a grid-priority client is only exempt under `hidden_only`.
    /// Both `hidden_only` (panel visible) and `local_wins` (always) reach
    /// `PtySession` as the *same* suppression flag, so without the policy
    /// itself the exemption could not tell them apart and would silently
    /// defeat `local_wins`. Fixed for this broker's life, like `leaderKey`.
    private let resizePolicy: RemoteConfig.ResizePolicy
    private var connections: [ObjectIdentifier: Connection] = [:]

    /// Per-session bookkeeping for connections currently attached to that
    /// session, keyed by `ObjectIdentifier(session)`. Exists because
    /// `PtySession` itself knows nothing about remote connections (it just
    /// exposes sinks + a single-assignment `onExit` + a single remote grid),
    /// so anything involving "more than one connection attached to the same
    /// pane" has to be tracked here.
    private var attachments: [ObjectIdentifier: SessionAttachment] = [:]

    /// Streams per connection, and therefore also the valid stream-id range
    /// (`0..<maxStreams`). A browser showing a tab of splits needs one
    /// stream per visible pane; 16 is comfortably above any layout a person
    /// can read, and it bounds how many sinks a single socket can register.
    static let maxStreams = 16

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
        /// The session this attachment is about, so a policy change can
        /// reach it without a connection to route through. `weak`: the pane
        /// owns its session, and a broker that outlived a closed pane must
        /// not keep its pty alive.
        weak var session: PtySession?
        /// Each attached connection's most recently requested grid (set on
        /// attach, kept current on resize), so a handoff has something to
        /// re-apply.
        var grids: [ObjectIdentifier: (cols: UInt16, rows: UInt16)] = [:]
        /// Connections that currently hold at least one grid-priority stream
        /// on this session (see `attach`'s `gridPriority`). A set of
        /// connections, not a count of attaches: `attach` runs once per
        /// *stream* and one connection may hold several streams on the same
        /// pane, while `detachTracking` runs once per connection — a counter
        /// would drift. The caller recomputes "does this connection still
        /// have a priority stream here" and passes the answer, so mixed
        /// priority across one connection's streams resolves to "any".
        var priority: Set<ObjectIdentifier> = []
    }

    /// Opens a file for `fs-read`. A seam, so the broker's tests can drive a
    /// source that chunks, runs out early and fails mid-transfer without
    /// touching the disk of the machine running the suite.
    let openFile: PeerFileOpening

    /// Opens a destination for `fs-write`. A seam for the same reason and a
    /// stronger one: the properties worth asserting here are "the original
    /// survived a write that was interrupted" and "a changed file was refused",
    /// and a test needs to be able to *cause* both.
    let openFileForWrite: PeerFileOpeningForWrite

    /// Makes a destination for `fs-put` — a file pasted or dropped into a pane
    /// that mirrors this Mac. A seam so the broker's tests can drive a full
    /// exchange without leaving files in the temp directory of the machine
    /// running the suite.
    let openFileForPut: PeerFileOpeningForPut

    init(facade: AppFacade, auth: RemoteAuth,
         main: @escaping (@escaping () -> Void) -> Void
            = { DispatchQueue.main.async(execute: $0) },
         broadcastSchedule: @escaping (TimeInterval, @escaping () -> Void) -> Void
            = { delay, work in
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            },
         leaderKey: String = RemoteConfig().leaderKey,
         edge: String = QuikConfig.default.edge.rawValue,
         resizePolicy: RemoteConfig.ResizePolicy = RemoteConfig().resizePolicy,
         openFile: @escaping PeerFileOpening = { PeerDiskFile.open(path: $0) },
         openFileForWrite: @escaping PeerFileOpeningForWrite = {
             PeerDiskFile.openForWrite(path: $0, size: $1, expect: $2)
         },
         openFileForPut: @escaping PeerFileOpeningForPut = {
             PeerDiskFile.openForPut(name: $0, size: $1, transfer: $2)
         }) {
        self.facade = facade
        self.auth = auth
        self.main = main
        self.broadcastSchedule = broadcastSchedule
        self.leaderKey = leaderKey
        self.edge = edge
        self.resizePolicy = resizePolicy
        self.openFile = openFile
        self.openFileForWrite = openFileForWrite
        self.openFileForPut = openFileForPut
        RemoteBinaryChannel.assertChannelsDisjoint()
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
              sendBinary: @escaping (UInt8, Data) -> Void,
              close: @escaping () -> Void = {}) -> Connection {
        let connection = Connection(broker: self, host: host,
                                    sendText: sendText, sendBinary: sendBinary,
                                    requestClose: close)
        main { [weak self] in
            self?.connections[ObjectIdentifier(connection)] = connection
        }
        connection.send(.hello(version: Self.protocolVersion, leaderKey: leaderKey,
                               features: Self.features))
        return connection
    }

    /// The one place `sessions` is built, so every push — the post-auth
    /// one, an explicit `list`, and the broadcast — carries the same
    /// `edge`.
    fileprivate func sessionsMessage() -> RemoteServerMessage {
        .sessions(Self.remoteVisibleTabs(facade.listTabs()), edge: edge)
    }

    /// Browser tabs are local: there is no pty to stream, and mirroring
    /// whatever page is open onto whatever device happens to be attached is
    /// not something the user asked for. This is the only gate between
    /// `listTabs()` and the wire, and `ControlRouter` does not use it, so
    /// `quikterm list` still shows browser tabs locally.
    ///
    /// Mirrored (remote) tabs are hidden for a sharper reason: their pty
    /// lives on a *different* machine, reachable from here only because this
    /// Mac holds that peer's credential. Relaying it to this Mac's own
    /// remote clients would launder the peer owner's credential through a
    /// machine they never authorised -- so it is filtered exactly like a
    /// browser tab, plus this extra motive of its own.
    ///
    /// Positions are deliberately left as the desktop numbered them. The
    /// client never reads `position` (see `parseSessions` in state.js), so
    /// renumbering would be churn with no observable effect.
    static func remoteVisibleTabs(_ tabs: [TabInfo]) -> [TabInfo] {
        tabs.filter { !isHiddenFromRemotes($0.kind) }
    }

    /// The one place that decides whether a `TabInfo.kind` is hidden from
    /// this Mac's own remote clients -- browser tabs (no pty to stream) and
    /// mirrored tabs (a peer's pty, reachable only via a credential this
    /// Mac holds but was never authorised to relay onward). Every gate below
    /// -- the payload filter above and the addressability guards further
    /// down -- funnels through this so the two kinds can never drift apart.
    private static func isHiddenFromRemotes(_ kind: String?) -> Bool {
        kind == TabInfo.browserKind || kind == TabInfo.remoteKind
    }

    /// The same rule for the palette: a saved browser tab is dropped from what
    /// a remote client receives.
    ///
    /// Saved browser tabs became possible when `SavedTab` learned `browserURL`
    /// (⌘⇧S now behaves the same on every kind of tab), and a saved one carries
    /// two things a remote has no business seeing: a user-chosen *name*, and a
    /// URL that is local browsing history. Nor could the remote do anything
    /// with the row -- there is no pty behind a browser tab to attach to.
    ///
    /// At the broker, exactly like `remoteVisibleTabs` and for the same reason:
    /// `paletteEntries()` is the app's own list, and the gate belongs in the
    /// one place that knows a request came off the network. The desktop palette
    /// (`CommandPaletteView`, fed from `AppDelegate.savedTabs`) never passes
    /// through here and keeps showing everything.
    static func remoteVisiblePalette(_ payload: PalettePayload) -> PalettePayload {
        PalettePayload(commands: payload.commands,
                       savedTabs: payload.savedTabs.filter { !$0.browser },
                       actions: payload.actions)
    }

    /// Whether a client-supplied target may be acted on. Filtering the
    /// payload is not enough on its own: `facade.close` and friends take a
    /// raw target string, and a hand-rolled comparison against `tab.id` /
    /// `tab.title` / pane `name` would have to reimplement every matching
    /// rule `ControlNameResolver` already has -- case-insensitive names and
    /// the `tab/pane` path form included -- and would drift from it the
    /// next time that resolver changes. So this resolves `target` through
    /// the *same* resolver, against the full (unfiltered) tab list, and
    /// refuses only if what it resolves to -- by id, by pane id, or by
    /// name/path -- belongs to a hidden tab (browser or mirrored, see
    /// `isHiddenFromRemotes`).
    ///
    /// An *unknown* target -- including one that fails to resolve at all,
    /// e.g. ambiguous or not found -- stays addressable on purpose: the
    /// facade already answers not_found for those, with a better message
    /// than we could construct here.
    static func isRemotelyAddressable(_ target: String, tabs: [TabInfo]) -> Bool {
        switch ControlNameResolver.resolve(target: target, kind: .either, tabs: tabs) {
        case .success(.tab(let id)):
            return !belongsToHiddenTab(id: id, tabs: tabs)
        case .success(.pane(let id)):
            return !belongsToHiddenPane(id: id, tabs: tabs)
        case .failure(.ambiguous(_, let candidates)):
            // Fail closed only on the actual overlap: blanket-refusing every
            // ambiguous resolution would trade the resolver's specific "is
            // ambiguous, matches: ..." error for our generic not_found even
            // when no browser tab is anywhere near the collision -- a worse
            // answer for ordinary remote use, and not what this guard is
            // for. A browser tab existing *elsewhere* in `tabs` must not
            // taint an unrelated ambiguity, so this checks each candidate,
            // not "does a hidden tab exist at all".
            return !candidates.contains { candidate in
                candidate.kind == "tab"
                    ? belongsToHiddenTab(id: candidate.id, tabs: tabs)
                    : belongsToHiddenPane(id: candidate.id, tabs: tabs)
            }
        case .failure(.notFound), .failure(.badRequest):
            return true
        }
    }

    private static func belongsToHiddenTab(id: String, tabs: [TabInfo]) -> Bool {
        tabs.contains { isHiddenFromRemotes($0.kind) && $0.id == id }
    }

    private static func belongsToHiddenPane(id: String, tabs: [TabInfo]) -> Bool {
        tabs.contains { tab in
            isHiddenFromRemotes(tab.kind) && tab.panes.contains { $0.id == id }
        }
    }

    /// Instance convenience: resolves against the live tab list.
    func isRemotelyAddressable(_ target: String) -> Bool {
        Self.isRemotelyAddressable(target, tabs: facade.listTabs())
    }

    /// Protocol v2: stream-multiplexed binary frames, colours/layout in
    /// `sessions`, palette and filesystem APIs. The client refuses to attach
    /// against an unexpected version.
    static let protocolVersion = 2

    /// The optional verbs this build answers, sent in `hello`.
    ///
    /// **Not a version bump**, and `RemoteServerMessage.hello` explains why at
    /// length: the browser client refuses any version but its own, so bumping
    /// would break every open page for a feature browsers do not have. A
    /// feature list is also the honest shape — verbs land one at a time (piece
    /// 2 adds `fs-write` here), and a client wants to know which ones exist,
    /// not how many releases have happened.
    ///
    /// `rename`/`set-color`/`set-ratio` are here **retrospectively**. They
    /// were added to `RemoteClientMessage` as ordinary new types and briefed as
    /// additive, which they are not: an older peer's `decode` answers nil for
    /// a type it has never heard of and `Connection.handleText` closes the
    /// socket, so a mirror whose peer predated them flapped the moment the
    /// user renamed a pane, recoloured one, or dragged a divider. Advertising
    /// them turns that into a sentence — see `RemoteFeature`.
    ///
    /// `split` is here for the same reason and it is the last of them: it
    /// shipped nine hours *after* protocol v2, so a `version: 2` peer is not
    /// proof it can decode one. See `RemoteFeature.split`.
    static let features = [RemoteFeature.fsRead, RemoteFeature.fsWrite, RemoteFeature.fsPut,
                           RemoteFeature.split]
        + RemoteFeature.tabEditing

    /// Push the current tab tree to every authed connection. Main thread.
    ///
    /// Coalesced, because every caller is an *event* rather than a decision:
    /// `tabsChanged` fires per OSC 7 and per OSC title in any local shell —
    /// so once per prompt, per pane — and an equalize sends one `set-ratio`
    /// per divider. Each push costs a `listTabs()` (a sysctl per pane, to
    /// decide `busy`), a JSON encode, and a frame to every attached device,
    /// none of which the device asked for.
    ///
    /// Leading-edge (see `CoalescingTrigger`): an isolated change is as
    /// prompt as it ever was, and a storm costs two pushes per window
    /// instead of one per event. The window is short enough that the
    /// trailing push still reads as immediate on the device.
    func broadcastSessions() { sessionsCoalescer.fire() }

    /// 0.2s: long enough that a prompt's title-then-pwd pair is one push and
    /// an equalize across six dividers is two, short enough that the
    /// trailing edge lands inside the same glance at the iPad.
    private lazy var sessionsCoalescer = CoalescingTrigger(
        interval: 0.2, schedule: broadcastSchedule) { [weak self] in
            self?.pushSessions()
        }

    /// The bytes of the last *broadcast* — not of the post-auth or `list`
    /// pushes, which are answers to a request and must go out whatever they
    /// say. Deliberately never cleared on connect: a connection that arrives
    /// after this was set has already been sent the current tree directly by
    /// the auth path, so a suppressed broadcast leaves nobody stale.
    private var lastBroadcast: String?

    /// The coalescer's action. Encodes **once** for the whole fan-out rather
    /// than once per connection, and drops the push entirely when it would
    /// carry bytes every client already holds — which is the common case at
    /// a window's trailing edge, where the burst that opened it has usually
    /// settled back onto a tree nobody would see change.
    private func pushSessions() {
        let payload = sessionsMessage().encoded()
        guard payload != lastBroadcast else { return }
        lastBroadcast = payload
        for connection in connections.values where connection.isAuthenticated {
            connection.send(encoded: payload)
        }
    }

    fileprivate func forget(_ connection: Connection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
    }

    // MARK: - Resize policy

    /// Whether attached sessions currently ignore their remote grid. Main
    /// thread only, like the rest of the attachment bookkeeping. Remembered
    /// so a session attached *later* starts out in the same state — without
    /// this, attaching from the iPad while the panel is up would reflow the
    /// pane on the desk before the next visibility change fixed it.
    private var remoteGridSuppressed = false

    /// Whether a remote attach should slide the desktop panel away.
    ///
    /// Under the default `hidden_only` resize policy the remote may only own
    /// a pane's grid while the panel is off-screen, so a panel left showing
    /// on an unattended desk pins every pane to the desktop's dimensions and
    /// the remote client renders into a layout that isn't its own. Hiding on
    /// attach resolves that the moment a client arrives — including on the
    /// reconnect that follows a browser refresh, which is the case that
    /// prompted it.
    private var hidePanelOnAttach = true

    /// Sets the hide-on-attach behaviour from `[remote] hide_panel_on_attach`.
    /// Called by `AppDelegate` at server start and on config reload.
    func setHidePanelOnAttach(_ hide: Bool) {
        main { [weak self] in self?.hidePanelOnAttach = hide }
    }

    /// Applies the resize policy's current verdict to every attached
    /// session (see `PtySession.setRemoteGridSuppressed`). Called by
    /// `AppDelegate` on every panel show/hide.
    ///
    /// Takes the usual `main` hop and only then touches each session, which
    /// `queue.sync`s onto its own private queue. That ordering is what keeps
    /// the fan-out deadlock-free: main never blocks on a session queue that
    /// is itself waiting on main, and this is never reached from inside a
    /// sink callback (which runs on a session's queue) — exactly the rule
    /// `Connection.closed()` documents for `clearRemoteGrid`.
    func setRemoteGridSuppressed(_ suppressed: Bool) {
        main { [weak self] in
            guard let self else { return }
            self.remoteGridSuppressed = suppressed
            for attachment in self.attachments.values {
                guard let session = attachment.session else { continue }
                self.applySuppression(to: session)
            }
        }
    }

    /// The one place suppression is decided for a session: the app's current
    /// verdict, minus any exemption a grid-priority client has earned.
    ///
    /// Priority is honoured under `hidden_only` ONLY. That is not a
    /// nicety — `ResizePolicy.suppressesRemoteGrid` returns `true`
    /// unconditionally for `local_wins` and feeds the same
    /// `remoteGridSuppressed` flag that `hidden_only` sets while the panel is
    /// visible, so `PtySession` cannot tell the two apart. Exempting priority
    /// without checking the policy here would let any client that sends
    /// `gridPriority:"client"` reflow the panes of someone who explicitly
    /// configured "the desktop always wins" — a leaked token away.
    /// `remote_wins` never suppresses in the first place, so priority is
    /// simply irrelevant there.
    ///
    /// Main thread, like the rest of the attachment bookkeeping.
    private func applySuppression(to session: PtySession) {
        let hasPriority = attachments[ObjectIdentifier(session)]?.priority.isEmpty == false
        let exempt = hasPriority && resizePolicy == .hiddenOnly
        session.setRemoteGridSuppressed(remoteGridSuppressed && !exempt)
    }

    /// Records whether `connection` currently holds a grid-priority stream on
    /// `session` and re-applies suppression. Called on every attach and
    /// whenever a stream teardown leaves that connection's remaining streams
    /// on this pane with a different answer.
    fileprivate func setGridPriority(_ claimed: Bool, for connection: Connection,
                                     on session: PtySession) {
        guard let attachment = attachments[ObjectIdentifier(session)] else { return }
        let connectionID = ObjectIdentifier(connection)
        if claimed {
            attachment.priority.insert(connectionID)
        } else {
            attachment.priority.remove(connectionID)
        }
        applySuppression(to: session)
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
    ///
    /// `gridPriority` is "does this connection still have a priority stream
    /// on this session", the caller having already recorded the new stream —
    /// see `SessionAttachment.priority`.
    fileprivate func attach(_ connection: Connection, to session: PtySession,
                            cols: UInt16, rows: UInt16, gridPriority: Bool) {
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
        if gridPriority {
            attachment.priority.insert(connectionID)
        } else {
            attachment.priority.remove(connectionID)
        }
        attachment.session = session
        attachments[key] = attachment
        // A session that has never been attached starts unsuppressed, so a
        // pane picked up while the policy says "local wins" has to be told
        // before the caller applies the client's grid to it — and a priority
        // client has to be exempted before that same grid lands, or the pane
        // would sit at the desktop's dimensions until something nudged it.
        applySuppression(to: session)
        // Get the panel out of the way *before* the caller applies this
        // client's grid: hiding flips the policy's verdict, and doing it
        // second would apply the grid while it was still suppressed and leave
        // the pane on the desktop's dimensions until something else nudged it.
        // Checked rather than fired blindly so an already-hidden panel — the
        // common case — costs nothing and logs no spurious visibility change.
        if hidePanelOnAttach, facade.panelVisible() {
            facade.setPanelVisible(false)
        }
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
        attachment.priority.remove(connectionID)

        guard !attachment.connections.isEmpty else {
            attachments.removeValue(forKey: key)
            session.onExit = nil
            // No attachment record left, so this re-states the app's plain
            // verdict on the session: a pane must not carry a departed
            // priority client's exemption into whatever attaches next.
            applySuppression(to: session)
            return true
        }

        // Before the grid handoff: the connection that just left may have
        // been the only priority one, in which case whoever remains has to
        // be suppressed again — and that has to be true by the time their
        // grid is re-applied below.
        applySuppression(to: session)
        if wasCurrentWriter, let newWriterID = attachment.order.last,
           let grid = attachment.grids[newWriterID] {
            session.setRemoteGrid(cols: grid.cols, rows: grid.rows)
        }
        return false
    }

    /// `PtySession.onExit` fires on main already, so this runs on main too —
    /// no extra `main` hop needed.
    ///
    /// The key is passed on so each connection can work out *which of its
    /// streams* was bound to the dead session: stream ids are per
    /// connection, and one connection may have several panes open, only one
    /// of which just died.
    private func sessionExited(_ key: ObjectIdentifier) {
        guard let attachment = attachments.removeValue(forKey: key) else { return }
        for connection in attachment.connections.values {
            connection.notifyExited(session: key)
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
        private let sendBinary: (UInt8, Data) -> Void
        /// Asks the transport to close this connection after a protocol
        /// violation. The server implementation hops back onto its own queue
        /// and takes the usual close-frame-then-cancel path, so this is
        /// never a synchronous re-entry into broker lifecycle code.
        private let requestClose: () -> Void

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

        /// One attached pane. What used to be a single `attached` session +
        /// `replayGate` + `sinkID` on the connection, now one per stream id.
        /// The sink id is per stream, not per connection: two streams onto
        /// the same session must register two independent sinks, or removing
        /// one would silently kill the other's output.
        private struct Stream {
            let session: PtySession
            /// The client's original `attach` target ("%3", or nil for
            /// "focused pane at attach time"). Reused as the `pane`
            /// argument for palette/filesystem calls scoped to this
            /// stream, so `kind:"command"` and `fs-cd` land in the same
            /// pane the stream is showing.
            let target: String?
            let sinkID: UUID
            let gate: ReplayGate
            var cols: UInt16
            var rows: UInt16
            /// Whether this stream claimed the pane's grid on attach. Kept
            /// per stream, not per connection, so tearing one stream down
            /// can re-state the connection's claim from the streams that are
            /// actually left (see `detach`).
            let gridPriority: Bool
        }

        /// Main thread only, exactly like the old single `attached` field —
        /// every mutation happens inside a `broker.main` hop.
        private var streams: [UInt8: Stream] = [:]

        /// Set once this connection has committed a protocol violation and
        /// been told to close. Mirrors `WebSocketFrameDecoder.failed`: the
        /// close is asynchronous, so without this a client that pipelined
        /// several bad messages would get an error frame (and a close
        /// request) for each one.
        ///
        /// Lock-guarded for the same reason `authedStorage` is: it is
        /// written from `handleText`, which the server calls straight from
        /// its own queue, AND from `handleAuthed`/`handleBinary`, which run
        /// on main. The broker's main-thread confinement does not cover it.
        private let failLock = NSLock()
        private var failedStorage = false

        private var hasFailed: Bool {
            failLock.lock()
            defer { failLock.unlock() }
            return failedStorage
        }

        /// Test-and-set: true only for the call that actually flipped the
        /// flag, so exactly one error frame and one close request go out
        /// however many threads race here.
        private func markFailed() -> Bool {
            failLock.lock()
            defer { failLock.unlock() }
            if failedStorage { return false }
            failedStorage = true
            return true
        }

        fileprivate init(broker: RemoteBroker, host: String,
                         sendText: @escaping (String) -> Void,
                         sendBinary: @escaping (UInt8, Data) -> Void,
                         requestClose: @escaping () -> Void) {
            self.broker = broker
            self.host = host
            self.sendText = sendText
            self.sendBinary = sendBinary
            self.requestClose = requestClose
        }

        fileprivate func send(_ message: RemoteServerMessage) {
            sendText(message.encoded())
        }

        /// For a fan-out that encoded the message once for everybody —
        /// see `RemoteBroker.pushSessions`. Same frame, one encode.
        fileprivate func send(encoded text: String) {
            sendText(text)
        }

        /// The client named a stream that is a **duplicate** or **out of
        /// range** — or sent something this protocol version cannot express
        /// at all. Per the design that is unrecoverable state (the two ends
        /// disagree about what is attached where), so it is answered like a
        /// framing violation: one error frame, then close.
        ///
        /// An *unknown* stream id is deliberately NOT in that set. A failed
        /// `attach` (the pane vanished between the `sessions` push and the
        /// attach — a routine race) answers `error{code:"not_found"}` and
        /// carries no `streamId`, so the client cannot tell which of its
        /// in-flight attaches failed and goes on believing it owns that id.
        /// Closing the socket for the `detach`/`resize`/input that follows
        /// would take every *other* pane on that connection down with it,
        /// for a state the client had no way to learn. So those three drop
        /// silently and `fs-cd` answers `not_found`; only a genuine
        /// disagreement (duplicate, out of range) is fatal.
        private func protocolError(_ message: String) {
            guard markFailed() else { return }
            send(.error(code: "protocol", message: message))
            requestClose()
        }

        func handleText(_ text: String) {
            guard let broker, !hasFailed else { return }
            // A message that will not decode includes an out-of-range or
            // missing `streamId` (see `RemoteClientMessage.streamId`), which
            // the design defines as a protocol error. There is no way to
            // answer such a frame usefully — the client and server no longer
            // agree on the message set — so it closes rather than leaving
            // the client waiting for an ack that will never come.
            guard let message = RemoteClientMessage.decode(text) else {
                protocolError("unrecognized message")
                return
            }
            if case .auth(let token) = message {
                if broker.auth.verify(token, from: host) {
                    markAuthenticated()
                    send(.authed)
                    broker.main { [weak self] in
                        guard let self, let broker = self.broker else { return }
                        self.send(broker.sessionsMessage())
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
            guard let broker, !hasFailed else { return }
            let facade = broker.facade
            switch message {
            case .auth:
                break // handled above
            case .list:
                send(broker.sessionsMessage())
            case .attach(let target, let streamId, let cols, let rows, let gridPriority):
                attach(target: target, streamId: streamId, cols: cols, rows: rows,
                       gridPriority: gridPriority)
            case .detach(let streamId):
                // Unknown id: drop it, don't close. See `protocolError`.
                // Detaching something that isn't attached is idempotent.
                detach(streamId)
            case .resize(let streamId, let cols, let rows):
                // Unknown id: drop it, don't close. See `protocolError`.
                guard var stream = streams[streamId] else { return }
                stream.cols = cols
                stream.rows = rows
                streams[streamId] = stream
                stream.session.setRemoteGrid(cols: cols, rows: rows)
                broker.updateGrid(self, session: stream.session, cols: cols, rows: rows)
                // A resize applies to the pty right now, so per the
                // design's "most recent attach/resize sets the grid"
                // rule it also takes writer ownership — see makeWriter.
                broker.makeWriter(self, session: stream.session)
            case .createTab(let cwd):
                _ = facade.newTab(cwd: cwd, title: nil)
                broker.broadcastSessions()
            case .closeTab(let target):
                guard broker.isRemotelyAddressable(target) else {
                    send(.error(code: "not_found", message: "no such tab or pane"))
                    return
                }
                if let failure = facade.close(target: target) {
                    send(.error(code: failure.code.rawValue, message: failure.message))
                } else {
                    broker.broadcastSessions()
                }
            case .paletteList:
                send(.palette(RemoteBroker.remoteVisiblePalette(facade.paletteEntries())))
            case .paletteRun(let kind, let id, let streamId, let name):
                handlePaletteRun(kind: kind, id: id, streamId: streamId, name: name)
            case .fsList(let path):
                switch facade.listDirectory(path: path) {
                case .success(let listing): send(.fsListing(listing))
                case .failure(let failure): sendFsError(failure)
                }
            case .fsCd(let streamId, let path):
                guard let stream = streams[streamId] else {
                    // Unknown id: recoverable, like a stale palette entry.
                    // See `protocolError` — the client may be holding a
                    // stream id whose attach failed.
                    send(.error(code: "not_found",
                                message: "fs-cd on unknown stream \(streamId)"))
                    return
                }
                if let target = stream.target, !broker.isRemotelyAddressable(target) {
                    send(.error(code: "not_found", message: "no such tab or pane"))
                    return
                }
                if let failure = facade.changeDirectory(pane: stream.target, path: path) {
                    sendFsError(failure)
                }
            case .fsOpen(let path):
                if let failure = facade.openPath(path) {
                    sendFsError(failure)
                }
            case .fsRead(let transfer, let path):
                startFileRead(transfer: transfer, path: path)
            case .fsWrite(let transfer, let path, let size, let expect):
                startFileWrite(transfer: transfer, path: path, size: size, expect: expect)
            case .fsPut(let transfer, let name, let size):
                startFilePut(transfer: transfer, name: name, size: size)
            case .fsAck(let transfer, let bytes):
                // An unknown id is dropped, never a protocol error: an ack
                // crossing the `fs-end` (or a cancel) that ended the transfer
                // is ordinary timing, not a disagreement about the wire.
                transfers[transfer]?.acknowledged(bytes)
            case .fsCancel(let transfer):
                // Idempotent, and silent for an id that is already gone — see
                // `PeerFileSend.cancel`.
                //
                // **Both tables**, and this is not tidiness: `fs-cancel` is the
                // one verb that means the same thing in both directions, and a
                // cancel that reached only the sends would leave a half-written
                // staging file — and its open descriptor — behind for every
                // abandoned write.
                transfers.removeValue(forKey: transfer)?.cancel()
                receives.removeValue(forKey: transfer)?.cancel()
            case .split(let streamId, let sideBySide):
                handleSplit(streamId: streamId, sideBySide: sideBySide)
            case .rename(let target, let name):
                handleRename(target: target, name: name)
            case .setColor(let target, let color):
                handleSetColor(target: target, color: color)
            case .setRatio(let target, let ratio):
                handleSetRatio(target: target, ratio: ratio)
            }
        }

        /// Splits the pane a stream is showing. Mirrors the desktop's
        /// cmd+d / cmd+shift+d through the same `facade.split` the CLI
        /// uses, keyed off the stream's original `attach` target so the new
        /// pane lands next to whatever this stream is actually displaying —
        /// not necessarily the app's locally-focused pane.
        ///
        /// An unknown stream id is recoverable, exactly like `fs-cd`: the
        /// client may be holding an id whose attach failed, so this answers
        /// `error{code:"not_found"}` rather than closing. A facade failure
        /// (pane vanished between the last `sessions` push and this request)
        /// is reported the same way, from `ControlFailure.code` — which for
        /// `split` is always `not_found` in practice — and the connection
        /// stays usable either way.
        private func handleSplit(streamId: UInt8, sideBySide: Bool) {
            guard let broker else { return }
            guard let stream = streams[streamId] else {
                send(.error(code: "not_found",
                            message: "split on unknown stream \(streamId)"))
                return
            }
            if let target = stream.target, !broker.isRemotelyAddressable(target) {
                send(.error(code: "not_found", message: "no such tab or pane"))
                return
            }
            switch broker.facade.split(pane: stream.target, sideBySide: sideBySide, name: nil) {
            case .success:
                broker.broadcastSessions()
            case .failure(let failure):
                send(.error(code: failure.code.rawValue, message: failure.message))
            }
        }

        /// Renames a pane or tab on behalf of a client. `@`-prefixed targets
        /// are tabs, anything else a pane — the convention `close(target:)`
        /// already follows.
        ///
        /// The `isRemotelyAddressable` guard is not optional: `target`
        /// arrives as a raw string, so without it a client could rename a
        /// browser tab it was never shown in `sessions`. Same lesson the
        /// filter at `remoteVisibleTabs` records.
        private func handleRename(target: String, name: String) {
            guard let broker else { return }
            guard broker.isRemotelyAddressable(target) else {
                send(.error(code: "not_found", message: "no such tab or pane"))
                return
            }
            let failure = target.hasPrefix("@")
                ? broker.facade.titleTab(target, title: name)
                : broker.facade.namePane(target, name: name)
            if let failure {
                send(.error(code: failure.code.rawValue, message: failure.message))
            } else {
                broker.broadcastSessions()
            }
        }

        /// Colour validation lives in the facade (one rule for CLI, browser
        /// and peer alike), so this only guards addressability and reports.
        private func handleSetColor(target: String, color: String?) {
            guard let broker else { return }
            guard broker.isRemotelyAddressable(target) else {
                send(.error(code: "not_found", message: "no such tab or pane"))
                return
            }
            let failure = target.hasPrefix("@")
                ? broker.facade.colorTab(target, color: color)
                : broker.facade.colorPane(target, color: color)
            if let failure {
                send(.error(code: failure.code.rawValue, message: failure.message))
            } else {
                broker.broadcastSessions()
            }
        }

        /// Pane targets only — a tab has no parent split, so an `@` target
        /// is refused here rather than reaching a facade that would have to
        /// invent a meaning for it.
        private func handleSetRatio(target: String, ratio: Double) {
            guard let broker else { return }
            guard !target.hasPrefix("@") else {
                send(.error(code: "not_found", message: "set-ratio needs a pane"))
                return
            }
            guard broker.isRemotelyAddressable(target) else {
                send(.error(code: "not_found", message: "no such tab or pane"))
                return
            }
            if let failure = broker.facade.setSplitRatio(pane: target, ratio: ratio) {
                send(.error(code: failure.code.rawValue, message: failure.message))
            } else {
                broker.broadcastSessions()
            }
        }

        /// Dispatches a `palette-run` by `kind`. `command` resolves its
        /// target pane through this connection's stream table — the same
        /// target string the stream was `attach`ed with — so a palette
        /// command types into whatever pane the client currently has that
        /// stream showing, not necessarily the app's locally-focused pane.
        /// Unknown kind, or a missing required field, is answered exactly
        /// like an unknown id: `error{code:"not_found"}`. Never a protocol
        /// error/close — a stale palette entry (deleted since the client
        /// last listed) is ordinary and recoverable, not a wire violation.
        private func handlePaletteRun(kind: String, id: String?, streamId: UInt8?, name: String?) {
            guard let broker else { return }
            let facade = broker.facade
            func fail(_ failure: ControlFailure?) {
                guard let failure else { return }
                send(.error(code: failure.code.rawValue, message: failure.message))
            }
            func notFound(_ message: String) {
                send(.error(code: "not_found", message: message))
            }
            switch kind {
            case "command":
                guard let id else { return notFound("palette-run command missing id") }
                let pane = streamId.flatMap { streams[$0]?.target }
                if let pane, !broker.isRemotelyAddressable(pane) {
                    return notFound("no such tab or pane")
                }
                fail(facade.runPaletteCommand(id: id, pane: pane))
            case "saved-tab":
                guard let id else { return notFound("palette-run saved-tab missing id") }
                // Filtering the payload is not enough on its own -- the same
                // lesson `isRemotelyAddressable` records for `sessions`. The id
                // arrives as a raw string, so a client holding a stale (or
                // guessed) uuid could otherwise open a saved browser tab it was
                // never shown. `not_found` is what a stale entry already
                // returns, so this leaks nothing about what exists.
                guard RemoteBroker.remoteVisiblePalette(facade.paletteEntries())
                    .savedTabs.contains(where: { $0.id == id })
                else { return notFound("no saved tab \(id)") }
                fail(facade.openSavedTab(id: id))
            case "save-tab":
                guard let name else { return notFound("palette-run save-tab missing name") }
                fail(facade.saveCurrentTab(name: name))
            case "action":
                guard let id else { return notFound("palette-run action missing id") }
                fail(facade.runPaletteAction(id: id))
            default:
                notFound("unknown palette kind \(kind)")
            }
        }

        /// File transfers this connection is sending, keyed by the client's
        /// transfer id. Main thread only, like `streams`.
        ///
        /// Per connection, not per broker: ids are the client's to choose and
        /// are only unique within its own socket, and a connection dropping
        /// must take exactly its own transfers (and their open file handles)
        /// down with it.
        private var transfers: [UInt32: PeerFileSend] = [:]

        /// Starts an `fs-read`.
        ///
        /// **Recoverable-error discipline, exactly like `fs-list`**: a path
        /// that is missing, unreadable, a directory or over the size cap
        /// answers `fs-error` and leaves the socket usable for the next
        /// request. Nothing here closes the connection.
        ///
        /// **No addressability guard, and that is a considered answer, not an
        /// omission.** `isRemotelyAddressable` exists to stop a client acting
        /// on a *tab or pane* it was never shown — it takes a target string
        /// and resolves it against the tab list. `fs-read` names a filesystem
        /// path and no tab at all, exactly like `fs-list` and `fs-open`, so
        /// there is nothing for that guard to resolve. The reach question it
        /// would otherwise stand in for is answered at `PeerDiskFile`: a
        /// token-holder can already type into this Mac's shells, so it can
        /// already read any file this user can.
        private func startFileRead(transfer: UInt32, path: String) {
            guard let broker else { return }
            // Both tables: one client picks the ids for both directions on one
            // socket, so a read and a write can collide, and merging them would
            // route one file's chunks into the other's handle.
            guard transfers[transfer] == nil, receives[transfer] == nil else {
                // Recoverable, and deliberately not silent: merging two
                // transfers onto one id would interleave two files' bytes into
                // whichever temp file won.
                send(.fsError(transfer: transfer,
                              message: "transfer \(transfer) is already in flight"))
                return
            }
            switch broker.openFile(path) {
            case .failure(let failure):
                send(.fsError(transfer: transfer, message: failure.message))
            case .success(let reader):
                let sending = PeerFileSend(
                    transfer: transfer, path: path, reader: reader,
                    // The channel byte goes on at the transport, where every
                    // other binary frame's prefix goes on too — so a chunk is
                    // charged against the same per-connection backpressure cap
                    // as terminal output.
                    sendChunk: { [weak self] payload in
                        self?.sendBinary(RemoteBinaryChannel.file, payload)
                    },
                    signals: .answeringRead(transfer: transfer, path: path,
                                            send: { [weak self] message in self?.send(message) }),
                    onFinished: { [weak self] id in self?.transfers.removeValue(forKey: id) })
                transfers[transfer] = sending
                sending.start()
            }
        }

        /// Files this connection is **receiving** (`fs-write`), keyed by the
        /// writer's transfer id. Per connection, and separate from `transfers`
        /// above, for the same reasons — plus one of its own: a receive holds a
        /// staging file next to somebody's real document, and the connection
        /// dropping has to be what unlinks it.
        ///
        /// The two tables share an id space (the client picks ids for both
        /// directions on one socket), so `startFileRead` and `startFileWrite`
        /// each check both.
        private var receives: [UInt32: PeerFileReceive] = [:]

        /// Starts an `fs-write`: the machine at the other end has an edited
        /// copy of one of this Mac's files and wants it put back.
        ///
        /// **Every refusal is recoverable**, exactly like `fs-read`'s: a
        /// missing expectation, a changed file, a directory, an over-cap size
        /// and an unwritable directory all answer `fs-error` and leave the
        /// socket usable. Nothing here closes the connection, and nothing here
        /// touches the destination — see `PeerDiskFile.openForWrite`, which is
        /// where the conflict rule and the atomic install both live.
        ///
        /// **No addressability guard**, for the reason `startFileRead` records
        /// at length: `isRemotelyAddressable` resolves a *tab or pane* target,
        /// and this names a filesystem path and no tab.
        private func startFileWrite(transfer: UInt32, path: String, size: Int,
                                    expect: PeerFileIdentity?) {
            guard let broker else { return }
            guard transfers[transfer] == nil, receives[transfer] == nil else {
                send(.fsError(transfer: transfer,
                              message: "transfer \(transfer) is already in flight"))
                return
            }
            // The one refusal that is about the *request* rather than the file.
            // A write with no expectation is a blind overwrite, and this build
            // does not do those at any price — see `PeerDiskFile.openForWrite`.
            guard let expect else {
                send(.fsError(transfer: transfer,
                              message: "fs-write must say what it expects to be replacing "
                                  + "— nothing was written"))
                return
            }
            switch broker.openFileForWrite(path, size, expect) {
            case .failure(let failure):
                send(.fsError(transfer: transfer, message: failure.message))
            case .success(let sink):
                let receiving = PeerFileReceive(
                    transfer: transfer, path: path, size: size, sink: sink,
                    sendMessage: { [weak self] message in self?.send(message) },
                    onFinished: { [weak self] id in self?.receives.removeValue(forKey: id) })
                receives[transfer] = receiving
                receiving.start()
            }
        }

        /// Starts an `fs-put`: someone pasted or dropped a file into a pane that
        /// mirrors this Mac, and the bytes are on their way.
        ///
        /// **This end picks the destination**, which is the difference from
        /// `startFileWrite` and the reason it is a separate verb: there is no
        /// file to conflict with, nothing of the user's within reach, and the
        /// answer carries the path so the other Mac can type something that
        /// genuinely exists here. See `PeerDiskFile.openForPut`.
        ///
        /// **The same ruling on reach as `fs-read` and `fs-write`**: a
        /// token-holder can already type into this Mac's shells, so it can
        /// already write a file here; this adds a size cap and a directory of
        /// its own instead of taking anything away. **No addressability guard**,
        /// for `startFileRead`'s reason — there is no tab or pane named here,
        /// and this one does not even name a path.
        private func startFilePut(transfer: UInt32, name: String, size: Int) {
            guard let broker else { return }
            guard transfers[transfer] == nil, receives[transfer] == nil else {
                send(.fsError(transfer: transfer,
                              message: "transfer \(transfer) is already in flight"))
                return
            }
            switch broker.openFileForPut(name, size, transfer) {
            case .failure(let failure):
                send(.fsError(transfer: transfer, message: failure.message))
            case .success(let destination):
                let receiving = PeerFileReceive(
                    transfer: transfer, path: destination.path, size: size,
                    sink: destination.sink,
                    // The one exchange whose completion says where it put things
                    // — the sender has no other way to know, and it is about to
                    // type this path into a shell.
                    answersWithPath: true,
                    sendMessage: { [weak self] message in self?.send(message) },
                    onFinished: { [weak self] id in self?.receives.removeValue(forKey: id) })
                receives[transfer] = receiving
                receiving.start()
            }
        }

        /// Ends every transfer this connection is sending **or receiving**,
        /// releasing their file handles and unlinking every staging file.
        /// Called from `closed()`: a client that vanished mid-transfer must not
        /// leave a descriptor open for the life of the app, nor a
        /// `.something.quikterm-….part` beside the user's document, and there
        /// is nobody left to answer.
        private func cancelAllTransfers() {
            for sending in transfers.values { sending.cancel() }
            transfers.removeAll()
            for receiving in receives.values { receiving.cancel() }
            receives.removeAll()
        }

        /// `fs-*` failures (missing/unreadable path) are reported as
        /// `error{code:"fs"}` and never close the connection — unlike a
        /// protocol error, this is an ordinary, recoverable condition (the
        /// client asked about a path that isn't there right now), and the
        /// socket must stay usable for the next request.
        private func sendFsError(_ failure: ControlFailure) {
            send(.error(code: "fs", message: failure.message))
        }

        /// Whether any stream this connection currently holds on `session`
        /// claimed the pane's grid. The connection is the unit the broker's
        /// per-session bookkeeping is keyed by, so several views of one pane
        /// have to collapse to a single answer, and "any" is the safe one:
        /// the pane stays sized for the client that asked for it as long as
        /// that view is open.
        private func hasPriorityStream(on session: PtySession) -> Bool {
            let key = ObjectIdentifier(session)
            return streams.values.contains {
                ObjectIdentifier($0.session) == key && $0.gridPriority
            }
        }

        /// Main thread. Binds `streamId` to a pane for the life of the
        /// stream.
        private func attach(target: String?, streamId: UInt8,
                            cols: UInt16, rows: UInt16, gridPriority: Bool) {
            guard let broker else { return }
            // No implicit detach: re-using a live id would swap the session
            // out from under a stream the client still believes in, and the
            // replay for the new pane would render into the old pane's
            // terminal. The client detaches first.
            guard streams[streamId] == nil else {
                protocolError("stream \(streamId) is already attached")
                return
            }
            guard streams.count < RemoteBroker.maxStreams else {
                protocolError("too many streams (max \(RemoteBroker.maxStreams))")
                return
            }
            if let target, !broker.isRemotelyAddressable(target) {
                send(.error(code: "not_found", message: "no such tab or pane"))
                return
            }
            switch broker.facade.muxSession(target: target) {
            case .failure(let failure):
                // Not a protocol error: the client named a pane that has
                // gone away, which is ordinary and recoverable — the next
                // `sessions` push tells it the truth.
                send(.error(code: failure.code.rawValue, message: failure.message))
            case .success(let session):
                let sinkID = UUID()
                let gate = ReplayGate()
                streams[streamId] = Stream(session: session, target: target, sinkID: sinkID,
                                           gate: gate, cols: cols, rows: rows,
                                           gridPriority: gridPriority)
                // "Any stream of this connection on this pane claims it",
                // computed after the insert above so the new stream counts.
                broker.attach(self, to: session, cols: cols, rows: rows,
                              gridPriority: hasPriorityStream(on: session))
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
                // and every attach rendered a blank terminal.) Now per
                // stream: every attach re-runs this, so a second pane
                // opening on a connection that is already streaming gets
                // the same guarantee.
                send(.attached(target: target ?? "focused", streamId: streamId))
                // Size the pty to this client BEFORE replaying, so anything
                // the shell draws from here on is already laid out for the
                // width the client will render it at.
                session.setRemoteGrid(cols: cols, rows: rows)
                // The gate ensures live output can't overtake the replay
                // blob (see ReplayGate) — one gate per stream, since each
                // stream has its own replay to order against.
                let replay = session.addSink(id: sinkID) { [weak self, weak gate] data in
                    guard let self, let gate else { return }
                    gate.handle(data) { self.sendBinary(streamId, $0) }
                }
                if !replay.isEmpty { sendBinary(streamId, replay) }
                gate.markReplaySent { [weak self] in self?.sendBinary(streamId, $0) }
                // Resizing alone doesn't rescue the replay: the ring still
                // holds bytes written at the pane's old width, and their
                // padding re-wraps into blank runs on a narrower client (a
                // zsh end-of-line marker followed by a row of spaces becomes
                // several empty lines on a phone). Only a fresh draw at the
                // current size clears that, so nudge an idle shell to redraw.
                // Ignored while a program is running — see the method.
                session.writeIfForegroundIdle(Data([0x0C]))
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
        func handleBinary(streamId: UInt8, _ data: Data) {
            guard let broker else { return }
            broker.main { [weak self] in
                guard let self, !self.hasFailed else { return }
                // Defense in depth: a live stream should already imply
                // `authed` (streams are only ever created from the
                // authed-only `.attach` case), but an explicit check here
                // means a future change that populates `streams` from
                // elsewhere can't accidentally open a shell to an
                // unauthenticated socket. Re-checked at hop-execution time,
                // not call time, since the socket could have been
                // detached/closed by the time this runs.
                guard self.isAuthenticated else { return }
                // The file-transfer channel, not a pane stream: an `fs-write`'s
                // chunks. Checked before the stream lookup because
                // `RemoteBinaryChannel.file` sits far above every id a stream
                // can have, so it can never be one — and if this branch were
                // missing the frame would simply be dropped as unattached,
                // which is the correct behaviour for a build that does not
                // speak `fs-write` and a silent black hole for one that does.
                if streamId == RemoteBinaryChannel.file {
                    // An undecodable payload, or one for a transfer this
                    // connection does not have, is dropped rather than fatal —
                    // a chunk crossing the cancel that ended its transfer is
                    // ordinary timing.
                    guard let chunk = RemoteFileTransfer.decodeChunk(data) else { return }
                    self.receives[chunk.transfer]?.deliver(chunk.bytes)
                    return
                }
                guard let stream = self.streams[streamId] else {
                    // Input naming no pane has no safe destination — with
                    // several panes on one socket, guessing would type into
                    // the wrong shell — so it is dropped. Not a protocol
                    // error: see `protocolError`. The pane whose attach
                    // failed looks unresponsive; every other pane on the
                    // socket keeps working.
                    return
                }
                stream.session.write(data)
            }
        }

        /// Main thread. Tears down one stream, leaving every other stream on
        /// this connection untouched.
        private func detach(_ streamId: UInt8) {
            guard let stream = streams.removeValue(forKey: streamId) else { return }
            stream.session.removeSink(id: stream.sinkID)

            // Per-*session* bookkeeping (writer ownership, grid handoff) is
            // keyed by connection, so it must only be unwound once this
            // connection has no stream left on that session at all —
            // otherwise closing one of two views of the same pane would
            // revert it to the local grid while the other view is still
            // rendering it.
            let key = ObjectIdentifier(stream.session)
            guard !streams.values.contains(where: { ObjectIdentifier($0.session) == key })
            else {
                // Other views of this pane remain on this connection, so the
                // per-session bookkeeping stays — but the grid claim has to
                // be re-stated from the streams that are actually left, or a
                // closed priority view would keep the pane exempt forever.
                broker?.setGridPriority(hasPriorityStream(on: stream.session),
                                        for: self, on: stream.session)
                return
            }

            // detachTracking() itself hands grid ownership to any
            // remaining attacher (see SessionAttachment.order); it only
            // tells us to revert to the local grid once no one is left.
            // A nil broker means the server was torn down (config reload)
            // while this connection was still closing: its per-session
            // bookkeeping went with it and no other connection can still be
            // driving this pane, so restore the local grid rather than
            // leaving the pty stranded at a remote size.
            let shouldRestoreLocalGrid = broker?.detachTracking(self, from: stream.session) ?? true
            if shouldRestoreLocalGrid {
                stream.session.clearRemoteGrid()
            }
        }

        /// Called by `RemoteBroker.sessionExited` (already on main) for
        /// every connection still attached when the session's shell exits.
        ///
        /// Only the streams bound to *that* session are told and removed:
        /// one pane closing must not tear down the other panes this
        /// connection is showing. The broker has already dropped its
        /// attachment record for the session, so there is no tracking left
        /// to unwind here — matching the pre-multi-stream behaviour, which
        /// also skipped `detachTracking` on this path.
        fileprivate func notifyExited(session key: ObjectIdentifier) {
            // Snapshot first: the loop mutates `streams`.
            let dead = streams.filter { ObjectIdentifier($0.value.session) == key }
            for (streamId, stream) in dead {
                stream.session.removeSink(id: stream.sinkID)
                streams.removeValue(forKey: streamId)
                send(.exited(streamId: streamId))
            }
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
                // EVERY stream, not just the last one attached: a dropped
                // socket must hand all the panes it held back to the local
                // app.
                // Snapshot the ids: `detach` mutates `streams`.
                for streamId in Array(self.streams.keys) { self.detach(streamId) }
                // File handles go the same way the streams do — see
                // `cancelAllTransfers`.
                self.cancelAllTransfers()
                self.broker?.forget(self)
            }
        }
    }
}
