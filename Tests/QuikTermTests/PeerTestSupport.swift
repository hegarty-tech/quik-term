import Foundation
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// Shared doubles for the peer/mirror tests. Lives in its own file rather
/// than in `RemoteTabControllerTests` because Task 15's restore tests drive
/// the same controller through the same harness, and a `Harness` nested in
/// one test class cannot be reached from another file.

/// Stands in for `PeerClient`, recording what the controller asked the peer
/// to send instead of putting it on a socket.
///
/// A class, not a struct: `PeerSending` is `AnyObject`-constrained so the
/// controller can hold the connection weakly (a shared `PeerClient` outlives
/// no mirrored tab, and a strong reference either way round is a cycle).
/// Not `final`: `FakePeerConnection` below is this plus the callbacks, and
/// one copy of "what went out" is the point.
class RecordingPeerClient: PeerSending {
    private let lock = NSLock()
    private var _sent: [RemoteClientMessage] = []
    private var _binary: [(streamId: UInt8, data: Data)] = []

    /// Callbacks from a `RemotePaneSession` fire on that session's queue, so
    /// these recorders are genuinely touched from more than one thread.
    var sent: [RemoteClientMessage] {
        lock.lock(); defer { lock.unlock() }; return _sent
    }

    var binary: [(streamId: UInt8, data: Data)] {
        lock.lock(); defer { lock.unlock() }; return _binary
    }

    func send(_ message: RemoteClientMessage) {
        lock.lock(); _sent.append(message); lock.unlock()
    }

    func sendBinary(streamId: UInt8, _ data: Data) {
        lock.lock(); _binary.append((streamId, data)); lock.unlock()
    }

    // MARK: - What went out, by kind
    //
    // On the CLIENT rather than on `Harness`, because the routing tests
    // (`RemoteLocalEditRoutingTests`) drive a real `RemoteTabHost` inside a
    // real `AppDelegate` and have no `Harness` at all. Having had two copies
    // of these for one round was one copy too many.

    func sentAttaches() -> [RemoteClientMessage] {
        sent.filter { if case .attach = $0 { return true }; return false }
    }

    func sentAttachTargets() -> [String] {
        sent.compactMap {
            if case .attach(let target, _, _, _, _) = $0 { return target }
            return nil
        }
    }

    func sentDetachStreams() -> [UInt8] {
        sent.compactMap {
            if case .detach(let streamId) = $0 { return streamId }
            return nil
        }
    }

    func sentCloseTabTargets() -> [String] {
        sent.compactMap {
            if case .closeTab(let target) = $0 { return target }
            return nil
        }
    }

    func sentResizes() -> [(streamId: UInt8, cols: UInt16, rows: UInt16)] {
        sent.compactMap {
            if case .resize(let streamId, let cols, let rows) = $0 {
                return (streamId, cols, rows)
            }
            return nil
        }
    }

    /// A `split` names a STREAM, not a pane: the peer resolves it through
    /// that stream's attach target, so the mirror has to have built the pane
    /// before it can ask for it to be split.
    func sentSplits() -> [(streamId: UInt8, sideBySide: Bool)] {
        sent.compactMap {
            if case .split(let streamId, let sideBySide) = $0 {
                return (streamId, sideBySide)
            }
            return nil
        }
    }

    func sentRenames() -> [(target: String, name: String)] {
        sent.compactMap {
            if case .rename(let target, let name) = $0 { return (target, name) }
            return nil
        }
    }

    func sentColors() -> [(target: String, color: String?)] {
        sent.compactMap {
            if case .setColor(let target, let color) = $0 { return (target, color) }
            return nil
        }
    }

    func sentRatios() -> [(target: String, ratio: Double)] {
        sent.compactMap {
            if case .setRatio(let target, let ratio) = $0 { return (target, ratio) }
            return nil
        }
    }
}

/// A whole peer connection with no socket: everything `PeerConnections`
/// asks of a `PeerClient`, plus the ability to *fire* the three callbacks so
/// a test can hand the registry a `sessions` push, a binary frame or a state
/// change directly.
///
/// Subclassing the recorder keeps one copy of "what went out" — the routing
/// assertions and the restore assertions read the same accessors.
final class FakePeerConnection: RecordingPeerClient, PeerConnecting {
    var onMessage: ((RemoteServerMessage) -> Void)?
    var onBinary: ((UInt8, Data) -> Void)?
    var onStateChange: ((PeerClient.State) -> Void)?

    private(set) var started = false
    private(set) var stopped = false
    /// How many times the status strip (or a returning network path) asked
    /// for the reconnect to be brought forward.
    private(set) var retries = 0

    // MARK: - The scripted peer
    //
    // **Why this exists, and what it is for.** For three rounds this double
    // was a pure recorder: `start()` set a flag and nothing else, so the test
    // *was* the server — a push existed only where an author wrote `fire`.
    // That made the one production fact which separates the two ways a mirror
    // is opened structurally invisible:
    //
    //   a FRESH socket is handed a `sessions` push for free, immediately
    //   after `authed` (`RemoteBroker`); a socket that is ALREADY live is
    //   not, because that one push has already been spent.
    //
    // With no model of it, opening a mirror on a new connection and opening
    // one on a connection the picker's browse had already started looked
    // identical, and both "worked" because the author hand-fed a push to
    // each. Production disagreed: the picker's mirror rendered nothing.
    //
    // So this now behaves like the peer. Set `peerTabs` and the connection
    // serves them the way `RemoteBroker` does — **once** after the first
    // `start()`, and thereafter only when asked with `list`. Leave it nil and
    // the double is the old recorder, which is what the tests that script
    // their own pushes frame by frame still want.

    /// The tabs this peer has, or nil for "no server — this test drives the
    /// pushes itself".
    var peerTabs: [TabInfo]?

    /// True once the (modelled) socket is upgraded, which is what makes a
    /// `list` answerable. `PeerClient.send` drops a frame written before
    /// then, so an unstarted connection must swallow one here too.
    private(set) var live = false

    /// Whether the free post-auth `sessions` has been spent. **Once per
    /// connection, ever** — that is the whole point of this type.
    private(set) var deliveredPostAuthSessions = false

    /// Latches exactly as `PeerClient.start` does (`guard !self.started`):
    /// `PeerConnections` calls this for every mirror and every browse opened
    /// on a peer, and only the first one is a connection.
    func start() {
        guard !started else { return }
        started = true
        lifecycle.append("start")
        guard peerTabs != nil else { return }
        // The order the peer uses: the greeting (which is the ONLY place a
        // peer says what optional verbs it speaks — see `RemoteFeature`), then
        // the socket comes up, then `authed`, then the one unbidden
        // `sessions`. Like that push, the greeting happens **once per
        // connection, ever**, which is what makes a mirror joining a live
        // socket a different case from one that minted it.
        fire(.hello(version: RemoteBroker.protocolVersion, leaderKey: "ctrl+b",
                    features: peerFeatures))
        live = true
        fire(.live)
        deliveredPostAuthSessions = true
        fire(.sessions(peerTabs ?? [], edge: nil))
    }

    /// What this peer's `hello` advertises. Empty models a peer running an
    /// older QuikTerm, which is the case the whole feature list exists for.
    var peerFeatures: [String] = RemoteBroker.features

    func stop() { stopped = true; live = false; lifecycle.append("stop") }
    func retryNow() { retries += 1 }

    /// What the app asked of this connection's lifecycle, in the order it
    /// asked. Exists for the quit path, where the *order* is the whole
    /// property: everything a closing mirror wrote must be flushed **before**
    /// the socket is stopped, or stopping is what loses it.
    private(set) var lifecycle: [String] = []

    /// How many frames had gone out by the time `flush` was called, so a test
    /// can pin that the mirror's `detach` was already queued behind it rather
    /// than merely sent at some point.
    private(set) var sentWhenFlushed: Int?

    func flush(until deadline: DispatchTime) {
        lifecycle.append("flush")
        sentWhenFlushed = sent.count
    }

    // MARK: - The scripted peer's filesystem
    //
    // Modelled on `RemoteBroker`'s `fs-list` handling, which is the only
    // thing on the other end in production: a path it can list is answered
    // with `fs-listing`, one it cannot with `error{code:"fs"}` (never a
    // disconnect — an unreadable path is ordinary), and a socket that is not
    // up answers nothing at all, because `PeerClient.send` drops the frame
    // before it is ever written.

    /// The peer's directories, by path. Empty means "this peer has no
    /// filesystem scripted", and every `fs-list` is then an `fs` error — the
    /// same answer a real peer gives for a path that is not there.
    var fsListings: [String: FsListing] = [:]

    /// What `fs-list` with no path resolves to at the peer — its own focused
    /// pane's cwd (`AppControlFacade.defaultListingPath`).
    var fsDefaultPath = "/peer/home"

    /// Set to make every `fs-list` fail with this message, whatever the path
    /// — the peer that is up, answering, and saying no.
    var fsRefusal: String?

    /// The files this peer will serve to `fs-read`, by path. A path that is
    /// not here is answered with `fs-error`, exactly as the real peer answers
    /// one it cannot open.
    var fsFiles: [String: Data] = [:]

    /// Transfers this peer is currently sending.
    ///
    /// **Driven by the real `PeerFileSend`, not a re-implementation.** A fake
    /// sender would have been free to hand over the whole file in one frame,
    /// and the window — the one thing keeping a transfer off the terminal's
    /// back — would have gone untested at this seam. Using the production
    /// sender means this double chunks, waits for acks and can fail
    /// mid-transfer because the real one does.
    private var fileSends: [UInt32: PeerFileSend] = [:]

    /// Writes this peer is currently receiving, driven by the real
    /// `PeerFileReceive` for the same reason.
    private var fileReceives: [UInt32: PeerFileReceive] = [:]

    /// Set to make every `fs-write` fail with this message — the peer that is
    /// up, answering, and saying no (a read-only volume, a full disk).
    var fsWriteRefusal: String?

    /// Set to make every `fs-put` fail with this message — the peer that is up,
    /// answering, and refusing to take a pasted file (no room, no permission).
    var fsPutRefusal: String?

    /// Where this peer claims to put what it is handed, mirroring
    /// `PeerDiskFile.dropDirectory`. A prefix, not the real temp directory: no
    /// test may depend on the suite machine's `TMPDIR`.
    var fsPutRoot = "/peer/tmp/quikterm-dropped"

    /// What this peer has been handed, by the absolute path it put it at. The
    /// assertion behind "the bytes really did cross".
    private(set) var fsPutFiles: [String: Data] = [:]

    /// Set to make `fs-end` for a put carry **no** path — a peer that took the
    /// bytes and did not say where they went. Nothing may be typed for that.
    var fsPutAnswersWithoutPath = false

    /// Whether this peer is holding a staging write. "Cancelling actually
    /// stopped it", from the write side.
    var hasOpenWrite: Bool { !fileReceives.isEmpty }

    /// Whether a write ever *touched* `fsFiles` — the atomicity assertion's
    /// other half: an interrupted write must not have replaced anything.
    private(set) var committedWrites = 0

    /// Records, then answers as the peer would. `list`, `fs-list` and the
    /// transfer verbs are the client messages that have a reply, and a peer
    /// that is not up can send none of them.
    override func send(_ message: RemoteClientMessage) {
        super.send(message)
        guard live else { return }
        switch message {
        case .list:
            guard let tabs = peerTabs else { return }
            fire(.sessions(tabs, edge: nil))
        case .fsList(let path):
            let wanted = path ?? fsDefaultPath
            if let fsRefusal {
                fire(.error(code: "fs", message: fsRefusal))
            } else if let listing = fsListings[wanted] {
                fire(.fsListing(listing))
            } else {
                fire(.error(code: "fs", message: "no such directory \(wanted)"))
            }
        case .fsRead(let transfer, let path):
            guard let bytes = fsFiles[path] else {
                fire(.fsError(transfer: transfer, message: "no such file: \(path)"))
                return
            }
            let sending = PeerFileSend(
                transfer: transfer, path: path, reader: DataFileReader(bytes),
                sendChunk: { [weak self] payload in
                    self?.fire(streamId: RemoteBinaryChannel.file, payload)
                },
                signals: .answeringRead(transfer: transfer, path: path,
                                        send: { [weak self] in self?.fire($0) }),
                onFinished: { [weak self] id in self?.fileSends[id] = nil })
            fileSends[transfer] = sending
            sending.start()
        case .fsWrite(let transfer, let path, let size, let expect):
            startWrite(transfer: transfer, path: path, size: size, expect: expect)
        case .fsPut(let transfer, let name, let size):
            startPut(transfer: transfer, name: name, size: size)
        case .fsAck(let transfer, let bytes):
            fileSends[transfer]?.acknowledged(bytes)
        case .fsCancel(let transfer):
            fileSends.removeValue(forKey: transfer)?.cancel()
            fileReceives.removeValue(forKey: transfer)?.cancel()
        default:
            break
        }
    }

    /// The peer that holds the socket open and stops reading — it never takes
    /// the chunks, so it never acks, and the sender parks on its window. The
    /// shape a stall deadline exists for, and it cannot be produced by a state
    /// push (that is a *dropped* socket, which is a different failure).
    var holdAcks = false

    /// The client's chunks. A binary frame is `[channel][bytes]` in this
    /// direction too, and the file channel is the only non-pane one.
    override func sendBinary(streamId: UInt8, _ data: Data) {
        super.sendBinary(streamId: streamId, data)
        guard !holdAcks else { return }
        guard live, streamId == RemoteBinaryChannel.file,
              let chunk = RemoteFileTransfer.decodeChunk(data) else { return }
        fileReceives[chunk.transfer]?.deliver(chunk.bytes)
    }

    /// `RemoteBroker.Connection.startFileWrite`, modelled: every refusal it
    /// makes, in the order it makes them, so a test can produce each one.
    private func startWrite(transfer: UInt32, path: String, size: Int,
                            expect: PeerFileIdentity?) {
        guard fileSends[transfer] == nil, fileReceives[transfer] == nil else {
            fire(.fsError(transfer: transfer,
                          message: "transfer \(transfer) is already in flight"))
            return
        }
        guard let expect else {
            fire(.fsError(transfer: transfer,
                          message: "fs-write must say what it expects to be replacing "
                              + "— nothing was written"))
            return
        }
        if let fsWriteRefusal {
            fire(.fsError(transfer: transfer, message: fsWriteRefusal))
            return
        }
        guard let bytes = fsFiles[path] else {
            fire(.fsError(transfer: transfer, message: "\(path) is no longer there"))
            return
        }
        guard PeerFileIdentity(size: bytes.count,
                               digest: RemoteFileTransfer.digest(of: bytes)) == expect else {
            fire(.fsError(transfer: transfer,
                          message: "\(path) has changed since it was fetched "
                              + "— it was NOT overwritten"))
            return
        }
        let receiving = PeerFileReceive(
            transfer: transfer, path: path, size: size,
            sink: ScriptedSink(expect: expect, install: { [weak self] staged in
                guard let self else { return }
                // Re-checked at commit, exactly as `PeerDiskFile.openForWrite`
                // does, so a test that changes the file MID-transfer produces
                // the same refusal production would.
                let now = self.fsFiles[path]
                guard let now, PeerFileIdentity(
                    size: now.count, digest: RemoteFileTransfer.digest(of: now)) == expect else {
                    throw ControlFailure(code: .badRequest,
                                         message: "\(path) changed while your edit was being sent "
                                             + "— it was NOT overwritten")
                }
                self.fsFiles[path] = staged
                self.committedWrites += 1
            }),
            sendMessage: { [weak self] in self?.fire($0) },
            onFinished: { [weak self] id in self?.fileReceives[id] = nil })
        fileReceives[transfer] = receiving
        receiving.start()
    }

    /// `RemoteBroker.Connection.startFilePut`, modelled: the receiver picks the
    /// destination, refuses what the real one refuses, and answers `fs-end`
    /// carrying the path it wrote — which is the only thing the other end may
    /// type into a shell.
    private func startPut(transfer: UInt32, name: String, size: Int) {
        guard fileSends[transfer] == nil, fileReceives[transfer] == nil else {
            fire(.fsError(transfer: transfer,
                          message: "transfer \(transfer) is already in flight"))
            return
        }
        if let fsPutRefusal {
            fire(.fsError(transfer: transfer, message: fsPutRefusal))
            return
        }
        guard size <= RemoteFileTransfer.maxFileBytes else {
            fire(.fsError(transfer: transfer,
                          message: "\(name) is \(RemoteFileTransfer.describe(bytes: size)) "
                              + "— the limit is "
                              + RemoteFileTransfer.describe(bytes: RemoteFileTransfer.maxFileBytes)))
            return
        }
        // The peer's own spelling of where it went — a basename it sanitised
        // itself, under a directory of its own making.
        let landed = "\(fsPutRoot)/\(transfer)/\(PeerFileFetch.localName(for: name))"
        let receiving = PeerFileReceive(
            transfer: transfer, path: landed, size: size,
            sink: ScriptedSink(expect: PeerFileIdentity(size: size, digest: ""),
                               install: { [weak self] staged in
                                   self?.fsPutFiles[landed] = staged
                               }),
            answersWithPath: !fsPutAnswersWithoutPath,
            sendMessage: { [weak self] in self?.fire($0) },
            onFinished: { [weak self] id in self?.fileReceives[id] = nil })
        fileReceives[transfer] = receiving
        receiving.start()
    }

    /// Whether this peer still has a transfer open — the assertion behind
    /// "cancelling actually stopped it".
    var hasOpenTransfer: Bool { !fileSends.isEmpty }

    /// A directory this peer has, with `parent` derived the way
    /// `AppControlFacade.listDirectory` derives it (absent only at "/").
    func addDirectory(_ path: String, _ entries: [FsEntry]) {
        let parent = (path as NSString).deletingLastPathComponent
        fsListings[path] = FsListing(path: path,
                                     parent: parent == path ? nil : parent,
                                     entries: entries)
    }

    /// Something happened at the peer's own desk — a rename, a split, a new
    /// tab — and the peer broadcast it. Only a live socket can.
    func peerChanged(to tabs: [TabInfo]) {
        peerTabs = tabs
        guard live else { return }
        fire(.sessions(tabs, edge: nil))
    }

    /// The socket dropped and the client is parked in backoff — the tailnet
    /// went away, the peer's lid closed. The connection is **not** stopped:
    /// `PeerClient` keeps retrying, and the mirrors riding on it stay open.
    ///
    /// What this models that a bare state push cannot: `PeerClient.send`
    /// drops every frame written while the socket is not upgraded, so a
    /// mirror opened right now cannot ask the peer anything and will not be
    /// told anything either. Anything it manages to render, it renders from
    /// what the app already knew.
    func peerWentAway(retryingIn seconds: Double = 4) {
        live = false
        // A dropped socket takes this connection's transfers with it, in BOTH
        // directions — `RemoteBroker.Connection.closed` calls
        // `cancelAllTransfers`, which unlinks every staging file. Modelling
        // only the state push would leave a write that "survived" its own
        // connection, which is the one thing a real peer cannot do.
        for sending in fileSends.values { sending.cancel() }
        fileSends.removeAll()
        for receiving in fileReceives.values { receiving.cancel() }
        fileReceives.removeAll()
        fire(.retrying(after: seconds))
    }

    /// `PeerClient` fires its callbacks on its own serial queue; these fire
    /// on the caller's thread, which for these tests is main. What matters to
    /// the code under test is that `PeerConnections` does its own hop, which
    /// it does either way.
    ///
    /// A `sessions` push **is** the peer's state, so firing one moves the
    /// scripted server with it. Without that a test that pushed a new tab by
    /// hand would leave the server answering the next `list` with the tabs
    /// from before it — a peer that contradicts its own broadcast, which is
    /// not a failure any real peer can produce.
    func fire(_ message: RemoteServerMessage) {
        if case .sessions(let tabs, _) = message, peerTabs != nil { peerTabs = tabs }
        onMessage?(message)
    }
    func fire(streamId: UInt8, _ data: Data) { onBinary?(streamId, data) }
    func fire(_ state: PeerClient.State) { onStateChange?(state) }
}

extension RemoteTabHost {
    /// The greeting a live peer sends, handed straight to this host.
    ///
    /// **Every mirror in production has had one before a user can touch it** —
    /// `PeerConnections.openMirror` replays `lastFeatures` inline for a mirror
    /// that joined a socket someone else opened, and a fresh socket is greeted
    /// as its first frame. A test host built on a bare `RecordingPeerClient`
    /// has not, and every gated verb is then refused with "connecting to
    /// studio…" — correctly, per `RemoteTabHost.featureRefusal`, and
    /// confusingly if the suite did not mean to model an ungreeted peer. So
    /// the greeting is spelled once, here.
    ///
    /// Pass `features: []` for the peer running an older QuikTerm, which is
    /// the case the whole feature list exists for.
    func greetPeer(features: [String] = RemoteBroker.features) {
        deliver(peerMessage: .hello(version: RemoteBroker.protocolVersion,
                                    leaderKey: "ctrl+b", features: features))
    }
}

/// A `PeerFileReading` over bytes already in memory, for the scripted peer
/// above. Deliberately hands out at most what it is asked for, so the real
/// sender's chunking is what decides frame sizes.
final class DataFileReader: PeerFileReading {
    let byteCount: Int
    private var remaining: Data
    private(set) var closed = false

    init(_ bytes: Data) {
        byteCount = bytes.count
        remaining = bytes
    }

    func read(_ max: Int) throws -> Data {
        let take = min(max, remaining.count)
        guard take > 0 else { return Data() }
        let out = Data(remaining.prefix(take))
        remaining = Data(remaining.dropFirst(take))
        return out
    }

    func close() { closed = true }
}

/// A `PeerFileWriting` that stages in memory and installs through a closure.
///
/// **It can refuse at commit**, which is the whole point: the property under
/// test is that an interrupted or refused write leaves the destination
/// untouched, and a sink that could only succeed would assert nothing.
final class ScriptedSink: PeerFileWriting {
    private(set) var staged = Data()
    private(set) var discarded = false
    private(set) var committed = false
    private let expect: PeerFileIdentity
    private let install: (Data) throws -> Void
    /// Throw on the Nth `write` — the disk filling up half-way.
    var throwAfter: Int?

    init(expect: PeerFileIdentity, install: @escaping (Data) throws -> Void) {
        self.expect = expect
        self.install = install
    }

    struct Full: Error {}

    func write(_ bytes: Data) throws {
        if let throwAfter, staged.count >= throwAfter { throw Full() }
        staged.append(bytes)
    }

    func commit(digest: String) throws -> PeerFileIdentity {
        try install(staged)
        committed = true
        return PeerFileIdentity(size: staged.count, digest: digest)
    }

    func discard() { discarded = true }
}

/// A `FileChangeWatching` a test can fire by hand. No kqueue, no sleep, and no
/// dependence on how quickly the filesystem gets round to telling anyone.
final class FakeFileWatcher: FileChangeWatching {
    private(set) var stopped = false
    var onChange: (() -> Void)?

    /// Every watcher this factory made, so a test can assert that closing a
    /// tab stopped them rather than leaking a dispatch source per file.
    static var made: [FakeFileWatcher] = []

    static func factory() -> FileChangeWatcherMaking {
        made = []
        return { _, onChange in
            let watcher = FakeFileWatcher()
            watcher.onChange = onChange
            made.append(watcher)
            return watcher
        }
    }

    func fire() { onChange?() }
    func stop() { stopped = true }
}

/// Records what the controller asked the app layer to build, so the
/// controller's own logic — stream allocation, attach/detach, plan
/// application — is testable without ghostty, AppKit or a tab.
final class FakePaneFactory: RemoteTabPaneFactory {
    var created: [String] = []
    var createdStyles: [String: PaneStyle] = [:]
    var socketPaths: [String: String] = [:]
    /// The session each pane was handed, so a test can check the app layer
    /// receives the object itself and not just a path to its socket.
    var sessions: [String: RemotePaneSession] = [:]
    var removed: [String] = []
    var layouts: [LayoutNode] = []
    var retitledPanes: [(peerPane: String, title: String?, color: String?)] = []
    var retitledTabs: [(title: String?, color: String?)] = []

    func createPane(peerPane: String, session: RemotePaneSession,
                    title: String?, color: String?) {
        created.append(peerPane)
        createdStyles[peerPane] = PaneStyle(title: title, color: color)
        socketPaths[peerPane] = session.socketPath
        sessions[peerPane] = session
    }

    func removePane(peerPane: String) { removed.append(peerPane) }

    func reshape(layout: LayoutNode) { layouts.append(layout) }

    func retitlePane(peerPane: String, title: String?, color: String?) {
        retitledPanes.append((peerPane, title, color))
    }

    func retitleTab(title: String?, color: String?) {
        retitledTabs.append((title, color))
    }
}

/// One mirrored tab wired to doubles on both sides.
final class Harness {
    let client = RecordingPeerClient()
    let factory = FakePaneFactory()
    let controller: RemoteTabController

    init(peerTabID: String = "@1") throws {
        controller = RemoteTabController(client: client, peerTabID: peerTabID,
                                         paneFactory: factory)
    }

    /// Unlinks every pane socket even when a test fails before `close()`.
    deinit { controller.close() }

    // Forwards to the recorder, which is where these now live (one copy, see
    // `RecordingPeerClient`). Kept so the existing controller tests read as
    // they always have.
    func sentAttaches() -> [RemoteClientMessage] { client.sentAttaches() }
    func sentAttachTargets() -> [String] { client.sentAttachTargets() }
    func sentDetachStreams() -> [UInt8] { client.sentDetachStreams() }
    func sentDetachCount() -> Int { client.sentDetachStreams().count }
    func sentCloseTabTargets() -> [String] { client.sentCloseTabTargets() }
    func sentResizes() -> [(streamId: UInt8, cols: UInt16, rows: UInt16)] {
        client.sentResizes()
    }
    func sentSplits() -> [(streamId: UInt8, sideBySide: Bool)] { client.sentSplits() }
    func sentRenames() -> [(target: String, name: String)] { client.sentRenames() }
    func sentColors() -> [(target: String, color: String?)] { client.sentColors() }
    func sentRatios() -> [(target: String, ratio: Double)] { client.sentRatios() }

    /// The assertion that keeps a mirror from destroying someone else's
    /// running work: closing a view of a peer's shell must never close the
    /// shell.
    func sentCloseTabCount() -> Int { client.sentCloseTabTargets().count }

    /// Everything the factory was told to do, as one comparable value. The
    /// "one writer" rule is a statement about this: a local edit must leave
    /// it completely untouched until the peer's `sessions` push arrives.
    func factoryWork() -> [String] {
        factory.created.map { "create \($0)" }
            + factory.removed.map { "remove \($0)" }
            + factory.layouts.map { "reshape \($0)" }
            + factory.retitledPanes.map {
                "retitle \($0.peerPane) \($0.title ?? "-") \($0.color ?? "-")"
            }
            + factory.retitledTabs.map { "retitleTab \($0.title ?? "-") \($0.color ?? "-")" }
    }
}
