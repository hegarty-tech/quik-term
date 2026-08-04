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
    /// Build a pane rendering `socketPath`. The style is passed here rather
    /// than as a follow-up `retitlePane` because `RemoteTabMirror` never
    /// emits a retitle for a pane it created in the same plan.
    func createPane(peerPane: String, socketPath: String,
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

    /// Panes the peer has that this mirror could not build, because all 16
    /// streams of the connection are in use. Loud on purpose: the
    /// alternative is a pane that silently renders nothing forever. Panes
    /// leave the set when a stream frees (they are then built) or when the
    /// peer drops them.
    private(set) var streamExhaustedPanes: Set<String> = []

    /// Weak: a `PeerClient` is shared by every mirrored tab from that peer
    /// and is owned by the connection layer, which routes that client's
    /// pushes back into this controller. A strong reference here would close
    /// that loop into a cycle.
    private weak var client: PeerSending?
    private weak var factory: RemoteTabPaneFactory?

    /// The local tab's shape as last reconciled. Main-thread only.
    private var current = MirrorState(paneIDs: [], layout: nil, paneStyles: [:],
                                      tabTitle: nil, tabColor: nil)
    /// The grid the peer reports for each pane, used for the initial attach.
    /// Ghostty's own winsize takes over from the first `onResize`.
    private var peerGrids: [String: (cols: UInt16, rows: UInt16)] = [:]
    /// Panes whose `RemotePaneSession` could not be created (a socket error,
    /// not the cap). Retried on the same schedule as exhausted panes.
    private var sessionFailedPanes: Set<String> = []
    private var reportedGone = false

    /// `lock` guards exactly these three, because `deliver` reads them from
    /// the client's queue and `close()` may run from any thread.
    private let lock = NSLock()
    private var streamsByPane: [String: UInt8] = [:]
    private var sessionsByStream: [UInt8: RemotePaneSession] = [:]
    private var isClosed = false

    init(client: PeerSending, peerTabID: String, paneFactory: RemoteTabPaneFactory) {
        self.client = client
        self.peerTabID = peerTabID
        self.factory = paneFactory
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
        reportedGone = false

        let desired = MirrorState(tab: tab)
        peerGrids = Dictionary(uniqueKeysWithValues: tab.panes.map {
            ($0.id, (RemoteClientMessage.clampGrid(UInt16(clamping: $0.width)),
                     RemoteClientMessage.clampGrid(UInt16(clamping: $0.height))))
        })

        for op in RemoteTabMirror.plan(current: current, desired: desired) {
            switch op {
            case .createPane(let id):
                createPane(id, style: desired.paneStyles[id] ?? PaneStyle())
            case .removePane(let id):
                removePane(id)
            case .reshape(let layout):
                factory?.reshape(layout: layout)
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
        retryUnbuiltPanes(desired: desired)

        // A pane the peer dropped while it was still unbuilt produces no
        // `removePane` op — it was never in `current` — so prune here too.
        // The set is what is missing *now*, not what once failed.
        streamExhaustedPanes.formIntersection(desired.paneIDs)
        sessionFailedPanes.formIntersection(desired.paneIDs)

        // Panes that failed to build are deliberately left OUT of `current`,
        // so the next plan sees them as newly added and tries again.
        var settled = desired
        settled.paneIDs.subtract(unbuiltPanes)
        current = settled
    }

    /// The stream carrying a mirrored pane, or nil if it has none — never
    /// built, or already detached.
    func streamID(forPeerPane pane: String) -> UInt8? {
        lock.lock(); defer { lock.unlock() }
        return streamsByPane[pane]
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
        }
    }

    // MARK: - Applying one operation

    private func createPane(_ id: String, style: PaneStyle) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard streamID(forPeerPane: id) == nil else { return }
        guard let streamId = allocateStream() else {
            streamExhaustedPanes.insert(id)
            NSLog("QuikTerm peer: no free stream for mirrored pane %@ (max %d); "
                  + "it will appear when one frees", id, RemoteBroker.maxStreams)
            return
        }
        let session: RemotePaneSession
        do {
            session = try RemotePaneSession(streamId: streamId)
        } catch {
            sessionFailedPanes.insert(id)
            NSLog("QuikTerm peer: could not open a mux socket for mirrored pane %@: %@",
                  id, String(describing: error))
            return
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
        // ends in a factory call, so it hops to main first.
        session.onRelayClosed = { [weak self] in
            DispatchQueue.main.async { self?.relayClosed(streamId: streamId) }
        }

        lock.lock()
        // `close()` can win the race between the session being built and
        // being registered; do not resurrect a closed mirror.
        guard !isClosed else {
            lock.unlock()
            session.close()
            return
        }
        streamsByPane[id] = streamId
        sessionsByStream[streamId] = session
        lock.unlock()

        streamExhaustedPanes.remove(id)
        sessionFailedPanes.remove(id)
        factory?.createPane(peerPane: id, socketPath: session.socketPath,
                            title: style.title, color: style.color)
        let grid = peerGrids[id] ?? (cols: 80, rows: 24)
        client?.send(.attach(target: id, streamId: streamId,
                             cols: grid.cols, rows: grid.rows, gridPriority: true))
    }

    private func removePane(_ id: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        if let streamId = streamID(forPeerPane: id) {
            detach(pane: id, streamId: streamId)
        }
        streamExhaustedPanes.remove(id)
        sessionFailedPanes.remove(id)
        factory?.removePane(peerPane: id)
    }

    /// The pane's local relay went away — ghostty closed the surface, or the
    /// helper died. Give the stream back and tell the peer, which is a
    /// `detach` and emphatically not a `close-tab`: the peer's shell keeps
    /// running, and the pane leaves this mirror when the peer's next push
    /// says it has. Main only.
    private func relayClosed(streamId: UInt8) {
        dispatchPrecondition(condition: .onQueue(.main))
        lock.lock()
        let pane = streamsByPane.first(where: { $0.value == streamId })?.key
        lock.unlock()
        guard let pane else { return } // already detached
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
    }

    // MARK: - Streams

    /// Lowest free id in `0..<maxStreams`. Lowest rather than next: ids are
    /// per-connection and the peer rejects anything past the cap, so a
    /// freed id has to come back into use.
    private func allocateStream() -> UInt8? {
        lock.lock(); defer { lock.unlock() }
        guard !isClosed else { return nil }
        for candidate in 0..<RemoteBroker.maxStreams
        where sessionsByStream[UInt8(candidate)] == nil {
            return UInt8(candidate)
        }
        return nil
    }

    private var unbuiltPanes: Set<String> {
        streamExhaustedPanes.union(sessionFailedPanes)
    }

    private var closedNow: Bool {
        lock.lock(); defer { lock.unlock() }
        return isClosed
    }

    /// Second pass over the panes this push could not build. Anything built
    /// here lands after the plan's `reshape`, so the tree is re-applied when
    /// it does.
    private func retryUnbuiltPanes(desired: MirrorState) {
        let retryable = unbuiltPanes.intersection(desired.paneIDs).sorted()
        guard !retryable.isEmpty else { return }
        var built = false
        for id in retryable {
            createPane(id, style: desired.paneStyles[id] ?? PaneStyle())
            if streamID(forPeerPane: id) != nil { built = true }
        }
        if built, let layout = desired.layout {
            factory?.reshape(layout: layout)
        }
    }
}
