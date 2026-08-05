import Foundation
import QuikTermControl

/// What the app layer must supply for a mirrored tab to appear on screen.
/// The controller never touches AppKit itself, which is what makes stream
/// allocation, attach/detach and plan application testable against a
/// recorder instead of a window.
///
/// Every method is called on the **main** thread.
///
/// `AnyObject` because the implementation is the tab that owns the
/// controller, so the controller holds it weakly.
protocol RemoteTabPaneFactory: AnyObject {
    /// Build a pane rendering `session.socketPath`. The style is passed here
    /// rather than as a follow-up `retitlePane` because `RemoteTabMirror`
    /// never emits a retitle for a pane it created in the same plan.
    ///
    /// The **session**, not just its path: the pane's surface has to hold it
    /// (`GhosttySurfaceView.remoteSession`), which is what makes the pane
    /// answer "mirrored" to `foregroundSource` and detach on teardown. Passing
    /// only the path let an implementation build a pane that rendered the
    /// right bytes while every other question about it answered as if it were
    /// an ordinary local pane — a bug with no failing unit anywhere, because
    /// each unit was correct and nothing connected them.
    func createPane(peerPane: String, session: RemotePaneSession,
                    title: String?, color: String?)
    /// Tear the pane's view down. Tolerate a pane that is not there: a local
    /// relay can die before the peer drops the pane it belonged to.
    func removePane(peerPane: String)
    /// Apply the peer's split tree. May name a pane that has not been built
    /// (see `streamExhaustedPanes`); tolerate that rather than trapping.
    func reshape(layout: LayoutNode)
    func retitlePane(peerPane: String, title: String?, color: String?)
    func retitleTab(title: String?, color: String?)
}

/// Owns one mirrored tab: the peer connection it speaks over, a
/// `RemotePaneSession` per mirrored pane, and the application of
/// `RemoteTabMirror` plans to the local tab.
///
/// **The peer is the only writer.** Every push replaces the local shape;
/// nothing here builds ahead of one. A local edit (Task 14) sends a message
/// and waits for the `sessions` push it causes, so there is never a second,
/// divergent version of the tree to reconcile.
///
/// **Detach, never close.** A mirrored pane's shell lives on the peer.
/// Closing this view of it must no more kill it than closing a browser tab
/// kills the server, so every teardown path here sends `detach` and none
/// sends `close-tab`.
///
/// **Threading.** `apply`, plan application and every `RemoteTabPaneFactory`
/// call are main-thread only. `RemotePaneSession` fires all three of its
/// callbacks on its own serial queue, so:
///
/// * `onRelayClosed` hops to main — it mutates the stream/session maps and
///   ends with a factory-visible teardown.
/// * `onOutbound` and `onResize` deliberately do **not** hop: they touch no
///   controller state beyond `client` (assigned once in `init`, never
///   mutated) and `PeerClient.send`/`sendBinary` are safe from any thread.
///   Bouncing every keystroke and every byte of output through main would
///   put a terminal's whole throughput on the UI thread for nothing.
///
/// `deliver` is the one entry point callable from another thread (the
/// client's queue, where binary frames arrive in wire order), so the maps it
/// reads are lock-guarded.
final class RemoteTabController {
    /// Which of the peer's tabs this mirrors. Ids, never titles: a title
    /// match could silently attach to a different shell.
    let peerTabID: String

    /// The peer said this tab is gone. Fired once per disappearance, on
    /// main. The controller does **not** tear itself down in response — the
    /// panes keep their scrollback for the "no longer on <peer>" state, and
    /// the owner decides when to `close()`.
    var onPeerTabGone: (() -> Void)?

    /// The peer has the tab again — a push naming it arrived after one that
    /// did not. Fired once per return, on main, and paired with
    /// `onPeerTabGone` so the "no longer on <peer>" state has something to
    /// clear it. Without it a peer that relaunches and gets the same tab id
    /// back would keep the dead-tab banner over a mirror that is working.
    var onPeerTabReturned: (() -> Void)?

    /// Panes the peer has that this mirror could not build, because all 16
    /// streams of the connection are in use. Loud on purpose: the
    /// alternative is a pane that silently renders nothing forever. Panes
    /// leave the set when a stream frees (they are then built) or when the
    /// peer drops them.
    var streamExhaustedPanes: Set<String> {
        Set(unbuilt.filter { $0.value == .streamCap }.keys)
    }

    /// Weak: a `PeerClient` is shared by every mirrored tab from that peer
    /// and is owned by the connection layer, which routes that client's
    /// pushes back into this controller. A strong reference here would close
    /// that loop into a cycle.
    private weak var client: PeerSending?
    private weak var factory: RemoteTabPaneFactory?

    /// The local tab's shape as last reconciled. Main-thread only.
    ///
    /// **Invariant:** `current.layout` is a tree the factory has been *told*,
    /// and `current.paneIDs` is exactly the set of panes the factory has
    /// built. So a pane missing from `paneIDs` is one the next plan will try
    /// to create again, and any push that builds a pane must re-tell the
    /// factory the tree — even when the peer's layout has not changed by a
    /// byte, because it is the local mirror, not the peer, that gained a
    /// leaf. See the reshape at the end of `apply`.
    private var current = MirrorState(paneIDs: [], layout: nil, paneStyles: [:],
                                      tabTitle: nil, tabColor: nil)
    /// The grid the peer reports for each pane, used for the initial attach.
    /// Ghostty's own winsize takes over from the first `onResize`.
    private var peerGrids: [String: (cols: UInt16, rows: UInt16)] = [:]

    /// The cwd the peer reports for each of **this tab's** panes.
    ///
    /// `peerGrids`' twin, kept for the same reason and from the same push:
    /// it is a fact about the peer that only the peer can state, and the
    /// alternative to recording it is guessing. Its consumer is the file
    /// browser — see `RemoteTabHost.peerCwd(forPane:)`, which explains why a
    /// mirror that cannot name its own directory is a bug rather than a
    /// cosmetic gap.
    ///
    /// Nil `pwd`s are dropped rather than stored: "the peer did not say"
    /// and "the peer said nothing is known" are the same fact here, and one
    /// of them read back as a path would be a lie about another machine.
    private(set) var peerPaneCwds: [String: String] = [:]

    /// Why a pane the peer has could not be built here.
    private enum UnbuiltReason {
        /// All 16 streams of the connection are in use.
        case streamCap
        /// The pane's mux socket could not be opened (EMFILE, a path too
        /// long for `sun_path`). Distinct from the cap because it is not the
        /// user's layout that caused it, and only the cap is reported out.
        case sessionFailure
    }

    /// One list of panes the peer has and this mirror does not, with the
    /// reason. One list rather than two sets: prune, retry and removal are
    /// identical for both reasons, and keeping them apart duplicated all
    /// three with nothing to show for it.
    private var unbuilt: [String: UnbuiltReason] = [:]
    private var reportedGone = false

    /// `lock` guards exactly these three, because `deliver` reads them from
    /// the client's queue and `close()` may run from any thread.
    private let lock = NSLock()
    private var streamsByPane: [String: UInt8] = [:]
    private var sessionsByStream: [UInt8: RemotePaneSession] = [:]
    private var isClosed = false

    /// The stream ids of the connection this mirror speaks over. Shared with
    /// every other mirrored tab on the same `PeerClient` — see
    /// `PeerStreamPool` for why a per-controller free list is a bug the
    /// moment a peer has two mirrored tabs.
    private let streams: PeerStreamPool

    init(client: PeerSending, peerTabID: String, paneFactory: RemoteTabPaneFactory,
         streams: PeerStreamPool = PeerStreamPool()) {
        self.client = client
        self.peerTabID = peerTabID
        self.factory = paneFactory
        self.streams = streams
    }

    deinit { close() }

    // MARK: - Reading the peer

    /// Reconciles the local tab against a `sessions` push. Main only.
    func apply(_ tabs: [TabInfo]) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !closedNow else { return }
        guard let tab = tabs.first(where: { $0.id == peerTabID }) else {
            // Pushes keep arriving for the peer's other tabs; report the
            // disappearance once rather than once per push.
            guard !reportedGone else { return }
            reportedGone = true
            onPeerTabGone?()
            return
        }
        if reportedGone {
            reportedGone = false
            onPeerTabReturned?()
        }

        let desired = MirrorState(tab: tab)
        peerGrids = Dictionary(uniqueKeysWithValues: tab.panes.map {
            ($0.id, (RemoteClientMessage.clampGrid(UInt16(clamping: $0.width)),
                     RemoteClientMessage.clampGrid(UInt16(clamping: $0.height))))
        })
        // Replaced wholesale, not merged: a pane the peer has stopped
        // reporting must not leave its last known cwd behind for the browser
        // to open on.
        peerPaneCwds = Dictionary(uniqueKeysWithValues:
            tab.panes.compactMap { pane in pane.pwd.map { (pane.id, $0) } })

        var built = false
        var reshaped = false
        for op in RemoteTabMirror.plan(current: current, desired: desired) {
            switch op {
            case .createPane(let id):
                built = createPane(id, style: desired.paneStyles[id] ?? PaneStyle()) || built
            case .removePane(let id):
                removePane(id)
            case .reshape(let layout):
                factory?.reshape(layout: layout)
                reshaped = true
            case .retitlePane(let id, let title, let color):
                factory?.retitlePane(peerPane: id, title: title, color: color)
            case .retitleTab(let title, let color):
                factory?.retitleTab(title: title, color: color)
            }
        }

        // A push that both adds and removes panes at the cap applies the
        // create (which fails) before the remove that frees the stream —
        // `RemoteTabMirror`'s ordering, and correct for its own reasons. Retry
        // here rather than leaving the pane blank until some later push that
        // may never come.
        built = retryUnbuiltPanes(desired: desired) || built

        // A pane the peer dropped while it was still unbuilt produces no
        // `removePane` op — it was never in `current` — so prune here too.
        // The list is what is missing *now*, not what once failed.
        unbuilt = unbuilt.filter { desired.paneIDs.contains($0.key) }

        // The invariant on `current.layout`: the factory has been told a tree
        // covering every pane it has built. A pane built during this push is
        // by definition absent from the tree the factory last received — and
        // the peer's layout can be byte-identical to `current.layout` (a
        // stream freed locally, nothing changed on the peer), in which case
        // `RemoteTabMirror.plan` emits no reshape at all. Without this the
        // pane renders and is never placed.
        //
        // Only builds force it. A *removal* cannot leave the factory missing
        // a leaf, so it needs no equivalent.
        if built, !reshaped, let layout = desired.layout {
            factory?.reshape(layout: layout)
        }

        // Panes that failed to build are deliberately left OUT of `current`,
        // so the next plan sees them as newly added and tries again.
        var settled = desired
        settled.paneIDs.subtract(unbuilt.keys)
        current = settled
    }

    /// The stream carrying a mirrored pane, or nil if it has none — never
    /// built, or already detached.
    func streamID(forPeerPane pane: String) -> UInt8? {
        lock.lock(); defer { lock.unlock() }
        return streamsByPane[pane]
    }

    /// The session behind a stream. Exists so a test can drive the real
    /// relay callbacks (which fire on the session's own queue) and control
    /// their interleaving with `apply`.
    func sessionForTesting(streamId: UInt8) -> RemotePaneSession? {
        lock.lock(); defer { lock.unlock() }
        return sessionsByStream[streamId]
    }

    /// Peer output for one stream. Called from the client's queue, in wire
    /// order; `RemotePaneSession.deliver` is itself thread-safe.
    func deliver(streamId: UInt8, _ data: Data) {
        lock.lock()
        let session = sessionsByStream[streamId]
        lock.unlock()
        session?.deliver(data)
    }

    /// The user closing the mirror. Detaches every stream and closes every
    /// session — and sends no `close-tab`, because the peer's shells are not
    /// this machine's to end. Idempotent, and safe from any thread (it runs
    /// from `deinit` too).
    func close() {
        lock.lock()
        guard !isClosed else { lock.unlock(); return }
        isClosed = true
        let sessions = sessionsByStream
        sessionsByStream.removeAll()
        streamsByPane.removeAll()
        lock.unlock()

        // Outside the lock: `close()` runs the session's queue synchronously.
        for streamId in sessions.keys.sorted() {
            client?.send(.detach(streamId: streamId))
            sessions[streamId]?.close()
            // The connection outlives this tab when the peer has another
            // mirrored tab open, so the ids have to go back to the pool or
            // that tab loses them for the life of the socket.
            streams.release(streamId)
        }
    }

    /// The connection came back. Re-`attach` every stream this mirror still
    /// holds, at the grid the peer last reported.
    ///
    /// **Why this is needed at all.** A reconnect replays the whole handshake
    /// and the peer's broker starts with no streams (they belong to the
    /// connection that died), but the peer's `sessions` push right after
    /// `authed` can be byte-identical to what this mirror already shows — in
    /// which case `RemoteTabMirror.plan` emits nothing and the panes sit
    /// there, attached to nothing, forever. The re-attach is what makes a
    /// dropped connection recoverable rather than merely survivable.
    ///
    /// The peer replays its ring buffer into the existing pane views, so
    /// scrollback is preserved — that is the whole reason this re-attaches
    /// instead of tearing the panes down and rebuilding them.
    ///
    /// Ids the peer no longer knows (it relaunched, and its pane ids did not
    /// survive) are answered with a `not_found` error and no stream; the
    /// `sessions` push that follows names different panes, so the ordinary
    /// reconciliation removes them — releasing the ids — and builds the new
    /// ones. Main only.
    func reattachAll() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !closedNow else { return }
        lock.lock()
        let held = streamsByPane
        lock.unlock()
        for (pane, streamId) in held.sorted(by: { $0.value < $1.value }) {
            let grid = peerGrids[pane] ?? (cols: 80, rows: 24)
            client?.send(.attach(target: pane, streamId: streamId,
                                 cols: grid.cols, rows: grid.rows, gridPriority: true))
        }
    }

    // MARK: - Writing to the peer

    /// Every method below is the same three lines: check the target is one
    /// this mirror actually speaks for, send one message, stop. **Stopping
    /// is the design.** The peer answers every one of these with a
    /// `sessions` push, and that push is the only thing that changes the
    /// local tree — so there is exactly one writer, no second version to
    /// reconcile, and no window in which the two disagree.
    ///
    /// Building the pane here as well (and letting the push "confirm" it)
    /// looks faster and is the bug: the push is a full replacement, so the
    /// optimistic pane is either duplicated or destroyed, and every
    /// divergent-tree edge case — a split the peer refused, two pushes
    /// crossing, a stream that was never free — becomes reachable. It also
    /// flickers, which is how you notice.
    ///
    /// Main-thread only: they read `current`, which `apply` owns.

    /// Local ⌘D / ⌘⇧D on a mirrored pane.
    ///
    /// `split` names a **stream**, not a pane — the peer resolves it through
    /// that stream's attach target (`RemoteBroker.handleSplit`) so the new
    /// pane lands next to what this mirror is actually showing rather than
    /// next to whatever the peer's own window happens to focus. A pane with
    /// no stream therefore cannot be split from here at all.
    func requestSplit(peerPane: String, sideBySide: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !closedNow, let streamId = streamID(forPeerPane: peerPane) else { return }
        client?.send(.split(streamId: streamId, sideBySide: sideBySide))
    }

    /// Local ⌘W on one pane of a mirrored tab.
    ///
    /// **The one place a `close-tab` is correct.** Everywhere else in this
    /// file — teardown, relay drop, the mirror closing — sends `detach`,
    /// because the shell is the peer's and closing a view of it must not end
    /// it. Here the user pointed at that pane and asked for it to go, which
    /// is a different act entirely.
    ///
    /// `.closeTab` with a **pane** id closes a pane: `AppControlFacade.close`
    /// branches on the `@` prefix. That is the protocol's shape (the browser
    /// client and the CLI use the same call), not a mistake here.
    func requestClose(peerPane: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !closedNow, knowsPane(peerPane) else { return }
        client?.send(.closeTab(target: peerPane))
    }

    /// A pane's or the tab's title. `@`-prefixed targets are tabs on this
    /// wire; the only legal tab target is the one this mirror shows.
    func requestRename(target: String, name: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !closedNow, isOwnTarget(target) else { return }
        client?.send(.rename(target: target, name: name))
    }

    /// A pane's or the tab's colour. A nil colour is "No Color" and is sent,
    /// not omitted: clearing has to reach the peer like any other change.
    func requestColor(target: String, color: String?) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !closedNow, isOwnTarget(target) else { return }
        client?.send(.setColor(target: target, color: color))
    }

    /// A divider drag, on **drag end only** — see
    /// `RemoteTabHost.dividerDragEnded`, which is the sole caller.
    ///
    /// `ratio` is the named pane's own share, which is what
    /// `AppControlFacade.setSplitRatio` expects (it takes the complement
    /// itself when the pane is the trailing child).
    func requestRatio(peerPane: String, ratio: Double) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !closedNow, knowsPane(peerPane) else { return }
        client?.send(.setRatio(target: peerPane, ratio: ratio))
    }

    /// A pane the peer has told us about and this mirror has built. The
    /// check is not ceremony: `target` reaches these methods from a view
    /// that may already be stale (a push can land between the click and the
    /// send), and pane ids are the peer's to recycle — naming one it has
    /// dropped could reach a different pane than the user pointed at.
    private func knowsPane(_ pane: String) -> Bool { current.paneIDs.contains(pane) }

    /// A target this mirror speaks for: its own tab, or one of its panes.
    /// A mirror shows exactly one of the peer's tabs, so naming another
    /// would reach across into a tab the user is not even looking at.
    private func isOwnTarget(_ target: String) -> Bool {
        target == peerTabID || knowsPane(target)
    }

    // MARK: - Applying one operation

    /// Returns true if the pane was built, which the caller needs in order
    /// to keep `current.layout`'s invariant.
    @discardableResult
    private func createPane(_ id: String, style: PaneStyle) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard streamID(forPeerPane: id) == nil else { return false }
        guard let streamId = allocateStream() else {
            unbuilt[id] = .streamCap
            NSLog("QuikTerm peer: no free stream for mirrored pane %@ (max %d); "
                  + "it will appear when one frees", id, RemoteBroker.maxStreams)
            return false
        }
        let session: RemotePaneSession
        do {
            session = try RemotePaneSession(streamId: streamId)
        } catch {
            unbuilt[id] = .sessionFailure
            // Give the id straight back: nothing on the wire ever named it,
            // and leaking one id per socket failure would walk the mirror
            // into a phantom stream cap.
            streams.release(streamId)
            NSLog("QuikTerm peer: could not open a mux socket for mirrored pane %@: %@",
                  id, String(describing: error))
            return false
        }

        // Hot paths, fired on the session's queue and left there on purpose
        // (see the type's threading note). `self` is weak so the session —
        // which this controller owns — cannot retain it back.
        session.onOutbound = { [weak self] data in
            self?.client?.sendBinary(streamId: streamId, data)
        }
        session.onResize = { [weak self] cols, rows in
            self?.client?.send(.resize(streamId: streamId, cols: cols, rows: rows))
        }
        // Also on the session's queue, but this one mutates the maps and
        // ends in a factory call, so it hops to main first — and carries the
        // session itself, not its stream id. Ids are recycled: between this
        // callback firing and its hop running, a push can free this id and
        // hand it to a different pane, and an id-only lookup would then
        // detach that healthy pane instead. Weak, so a session already gone
        // resolves to nil and the callback is simply dropped.
        session.onRelayClosed = { [weak self, weak session] in
            DispatchQueue.main.async {
                guard let self, let session else { return }
                self.relayClosed(session)
            }
        }

        lock.lock()
        // `close()` can win the race between the session being built and
        // being registered; do not resurrect a closed mirror.
        guard !isClosed else {
            lock.unlock()
            session.close()
            streams.release(streamId)
            return false
        }
        streamsByPane[id] = streamId
        sessionsByStream[streamId] = session
        lock.unlock()

        unbuilt.removeValue(forKey: id)
        factory?.createPane(peerPane: id, session: session,
                            title: style.title, color: style.color)
        let grid = peerGrids[id] ?? (cols: 80, rows: 24)
        if client == nil {
            // The connection layer (Tasks 15/16) owns the `PeerClient`; this
            // controller only borrows it. If nothing retains it, every send
            // silently no-ops and the mirror is a dead rectangle — say so
            // once, at the only moment that makes the cause obvious.
            NSLog("QuikTerm peer: mirrored pane %@ has no peer connection "
                  + "(the PeerClient was released); it will render nothing", id)
        }
        client?.send(.attach(target: id, streamId: streamId,
                             cols: grid.cols, rows: grid.rows, gridPriority: true))
        return true
    }

    private func removePane(_ id: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        if let streamId = streamID(forPeerPane: id) {
            detach(pane: id, streamId: streamId)
        }
        unbuilt.removeValue(forKey: id)
        factory?.removePane(peerPane: id)
    }

    /// The pane's local relay went away — ghostty closed the surface, or the
    /// helper died. Give the stream back and tell the peer, which is a
    /// `detach` and emphatically not a `close-tab`: the peer's shell keeps
    /// running, and the pane leaves this mirror when the peer's next push
    /// says it has. Main only.
    ///
    /// Takes the session, and checks **identity** before acting: this
    /// callback crossed a queue hop, and by now its stream id may belong to
    /// another pane entirely (see `createPane`). A stale callback is dropped
    /// silently — the pane it spoke for has already been torn down.
    private func relayClosed(_ session: RemotePaneSession) {
        dispatchPrecondition(condition: .onQueue(.main))
        let streamId = session.streamId
        lock.lock()
        let current = sessionsByStream[streamId] === session
            ? streamsByPane.first(where: { $0.value == streamId })?.key
            : nil
        lock.unlock()
        guard let pane = current else { return }
        detach(pane: pane, streamId: streamId)
    }

    /// The single teardown path for one pane: detach on the wire, close the
    /// session, free the stream. No caller sends `close-tab`.
    private func detach(pane: String, streamId: UInt8) {
        client?.send(.detach(streamId: streamId))
        lock.lock()
        streamsByPane.removeValue(forKey: pane)
        let session = sessionsByStream.removeValue(forKey: streamId)
        lock.unlock()
        session?.close()
        // After the `detach` is on the wire, never before: the peer refuses
        // an `attach` on an id it still has, so handing the id to another
        // pane first would be a protocol error that closes the connection.
        streams.release(streamId)
    }

    // MARK: - Streams

    /// A free id from the **connection's** pool, which this mirror may be
    /// sharing with the peer's other mirrored tabs. Nil at the cap, and nil
    /// for a closed mirror — with nothing taken from the pool, so a closing
    /// tab cannot strand an id its sibling tab needs.
    private func allocateStream() -> UInt8? {
        guard !closedNow else { return nil }
        return streams.allocate()
    }

    private var closedNow: Bool {
        lock.lock(); defer { lock.unlock() }
        return isClosed
    }

    /// Second pass over the panes this push could not build, whatever the
    /// reason. Returns whether anything was built; `apply` turns that into
    /// the reshape that keeps `current.layout`'s invariant.
    private func retryUnbuiltPanes(desired: MirrorState) -> Bool {
        // `sortedPaneIDs`, not `sorted()`: this is the retry that hands out
        // streams as they free, so the order is which pane comes back when.
        // See `RemoteTabMirror.sortedPaneIDs`.
        let retryable = RemoteTabMirror.sortedPaneIDs(
            unbuilt.keys.filter { desired.paneIDs.contains($0) })
        guard !retryable.isEmpty else { return false }
        var built = false
        for id in retryable {
            built = createPane(id, style: desired.paneStyles[id] ?? PaneStyle()) || built
        }
        return built
    }
}
