import Darwin
import Foundation
import QuikTermControl

/// Where an edit goes when there is nowhere else for it.
///
/// **Why this exists at all.** The local copy lives under the system temp
/// directory, which is fine while the editor has it open and the mirror is
/// alive, and not fine as the last resting place of work that never reached the
/// peer: the mirrored tab closing (or the app quitting) ends the only thing
/// that could ever push it, and `/var/folders` is periodically swept. So the
/// bytes are copied somewhere the user owns, and the sentence that tells them
/// the save failed names that copy.
///
/// The temp copy is deliberately **left where it is** as well as being copied:
/// the editor still has that path open, and moving a file out from under an
/// open document is its own way of losing work.
enum PeerEditRescue {
    /// Copies `url` under the rescue directory and answers where it landed, or
    /// nil if even that failed (in which case the caller still has the temp
    /// path to name).
    static func rescue(_ url: URL, peerName: String, at root: URL? = nil) -> URL? {
        let base = (root ?? QuikPaths.rescuedPeerEdits())
            .appendingPathComponent(PeerFileFetch.sanitize(peerName.isEmpty ? "peer" : peerName),
                                    isDirectory: true)
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let destination = base.appendingPathComponent("\(stamp)-\(url.lastPathComponent)")
        do {
            try FileManager.default.createDirectory(
                at: base, withIntermediateDirectories: true,
                attributes: [.posixPermissions: QuikPaths.directoryPermissions])
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    /// How long a rescued edit is kept. Thirty days, which is long past the
    /// point where a person who was going to act on "your edited copy is at …"
    /// has acted on it, and long enough that a fortnight away from the machine
    /// costs nobody anything.
    static let lifetime: TimeInterval = 30 * 24 * 60 * 60

    /// Sweeps old rescued edits, and answers what it deleted.
    ///
    /// **Why prune at all**: nothing else ever does, and every failed
    /// write-back and every mirrored tab closed over an unsaved edit leaves a
    /// copy here for good. A directory that only grows is a directory nobody
    /// ever looks in.
    ///
    /// **Two rules keep this from being a way to lose work.**
    ///
    /// 1. **Age only.** A file younger than `lifetime` is never touched,
    ///    whatever else is here. There is no count cap: "twenty is enough" is a
    ///    guess about how much work someone has in flight, and being wrong about
    ///    it deletes the twenty-first thing they were about to recover.
    /// 2. **The newest rescue for a peer always survives**, however old it is.
    ///    That is the one a person is most likely to come looking for, it costs
    ///    one file per peer to keep, and it means this sweep can never leave
    ///    somebody who went away for two months with nothing at all.
    ///
    /// Only *files* directly under each peer's directory are considered — this
    /// never recurses and never removes a directory it did not empty itself, so
    /// anything a future version puts here is left alone rather than swept up by
    /// a rule that predates it.
    @discardableResult
    static func prune(at root: URL? = nil, now: Date = Date(),
                      lifetime: TimeInterval = PeerEditRescue.lifetime) -> [URL] {
        let base = root ?? QuikPaths.rescuedPeerEdits()
        let manager = FileManager.default
        guard let peers = try? manager.contentsOfDirectory(
            at: base, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]) else { return [] }
        var deleted: [URL] = []
        for peer in peers {
            guard (try? peer.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  let files = try? manager.contentsOfDirectory(
                      at: peer, includingPropertiesForKeys: [.contentModificationDateKey],
                      options: [.skipsHiddenFiles]) else { continue }
            let dated: [(url: URL, date: Date)] = files.compactMap { url in
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey,
                                                              .contentModificationDateKey])
                guard values?.isDirectory != true else { return nil }
                // No modification date at all: treat it as new. Guessing "old"
                // about a file whose age is unknown is how a sweep deletes
                // something it should not have.
                return (url, values?.contentModificationDate ?? now)
            }
            guard let newest = dated.max(by: { $0.date < $1.date })?.url else { continue }
            for file in dated where file.url != newest
                && now.timeIntervalSince(file.date) > lifetime {
                guard (try? manager.removeItem(at: file.url)) != nil else { continue }
                deleted.append(file.url)
            }
            // The peer's own directory is deliberately left, always: rule 2
            // means it still holds that peer's newest rescue, so there is never
            // an empty one to remove.
        }
        return deleted
    }
}

/// The two temp trees a peer file transfer leaves behind, and the sweep that
/// bounds them.
///
/// **What is here.** `quikterm-dropped/<transfer>/` is where a file pasted or
/// dropped from another Mac lands on *this* one, and
/// `quikterm-peer-files/<peer>/<transfer>/` is where a file fetched *from*
/// another Mac lands for editing.
///
/// **Why they are not already bounded.** The fetch tree is swept on the normal
/// path — closing a mirrored tab ends every watch and removes its directory,
/// and quitting closes every mirror — so only a crash leaves one. The drop tree
/// has no such path at all: a *failed* put removes its own directory, and a
/// successful one is meant to stay, because its path was just typed into the
/// user's shell. Between them they grow one directory per transfer, for good,
/// on a machine that is never restarted.
///
/// **Why sweeping is safe here, which is the whole argument.** This runs
/// **once, at launch, before anything in this run can fetch or drop** — so
/// every directory it can see belongs to a process that has already exited, and
/// no live transfer, no open editor and no watch is within its reach. That is a
/// stronger guarantee than any age rule, and the age rule on top of it is for
/// the one case it does not cover: a path the user typed yesterday and is about
/// to run again after a relaunch.
///
/// The OS sweeps this directory on its own schedule too. This is a backstop for
/// the machines where that does not happen, and is deliberately more patient
/// than any of them.
enum PeerTransferTemp {
    /// A week. Long past the point where a pasted path is still being typed,
    /// and long enough that a relaunch never costs anybody anything.
    static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    static func defaultRoots() -> [URL] {
        [FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-dropped", isDirectory: true),
         FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-peer-files", isDirectory: true)]
    }

    /// Sweeps both trees and answers what it deleted.
    ///
    /// **Directories only, and never a root.** A stray file directly under a
    /// root is left exactly where it is rather than swept up by a rule that
    /// predates it — the same restraint `PeerEditRescue.prune` shows, and for
    /// the same reason.
    @discardableResult
    static func prune(at roots: [URL]? = nil, now: Date = Date(),
                      lifetime: TimeInterval = PeerTransferTemp.lifetime) -> [URL] {
        var deleted: [URL] = []
        for root in roots ?? defaultRoots() {
            for child in subdirectories(of: root) {
                sweep(child, now: now, lifetime: lifetime, deleted: &deleted)
            }
        }
        return deleted
    }

    /// Removes `directory` if it is a transfer's own directory and nothing in
    /// it has been touched for `lifetime`; otherwise recurses, and removes it
    /// if that emptied it. Answers whether it went.
    ///
    /// **A transfer's directory is one with no subdirectories in it**, which is
    /// what lets one rule serve both trees without either of them having to
    /// declare its depth — the drop tree is one level deep and the fetch tree
    /// two, and a rule that hard-coded either would silently do nothing to the
    /// other.
    @discardableResult
    private static func sweep(_ directory: URL, now: Date, lifetime: TimeInterval,
                              deleted: inout [URL]) -> Bool {
        let manager = FileManager.default
        let entries = contents(of: directory)
        let children = entries.filter { isDirectory($0) }
        guard !children.isEmpty else {
            // No modification date at all: treat it as new. Guessing "old"
            // about something whose age is unknown is how a sweep deletes what
            // it should not have — `PeerEditRescue.prune`'s rule, kept here.
            let newest = entries.compactMap { modified($0) }.max() ?? modified(directory)
            guard let newest, now.timeIntervalSince(newest) > lifetime else { return false }
            guard (try? manager.removeItem(at: directory)) != nil else { return false }
            deleted.append(directory)
            return true
        }
        var emptied = entries.count == children.count
        for child in children {
            if !sweep(child, now: now, lifetime: lifetime, deleted: &deleted) { emptied = false }
        }
        guard emptied, (try? manager.removeItem(at: directory)) != nil else { return false }
        deleted.append(directory)
        return true
    }

    private static func contents(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [])) ?? []
    }

    private static func subdirectories(of directory: URL) -> [URL] {
        contents(of: directory).filter { isDirectory($0) }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    private static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}

/// A watch on one directory, cancelled by dropping it (or by `stop()`).
///
/// A protocol with a factory, so no test has to stand up a real kqueue and no
/// test's timing depends on how quickly the filesystem gets round to telling
/// us. The production implementation is `DirectoryChangeWatcher` below; the
/// tests hand `PeerFileWriteBack` a fake and fire it by hand, which is also the
/// only way to model the events that matter (a save, an attribute-only touch,
/// the file being deleted) deterministically.
protocol FileChangeWatching: AnyObject {
    func stop()
}

/// Makes a watch on `directory` that calls back on **main** whenever anything
/// in it changes. Nil when the directory cannot be watched at all.
typealias FileChangeWatcherMaking =
    (_ directory: URL, _ onChange: @escaping () -> Void) -> FileChangeWatching?

/// Watches the **directory**, not the file.
///
/// Not a detail: almost every serious editor saves by writing a new file and
/// renaming it over the old one (that is what makes a save atomic, and it is
/// the same trick `PeerDiskFile.openForWrite` uses). A watch on the file's
/// descriptor follows the *inode*, so after the first such save it is watching
/// a deleted file forever and the user's second save is silently never pushed.
/// A watch on the containing directory sees the rename, the create and the
/// delete alike — and this feature's one-directory-per-transfer layout (kept
/// deliberately by `PeerFileFetch` for exactly this) means the directory holds
/// precisely one file, so "something in there changed" is never ambiguous.
final class DirectoryChangeWatcher: FileChangeWatching {
    private var source: DispatchSourceFileSystemObject?
    private var descriptor: Int32 = -1

    /// Nil when the directory cannot be opened — a caller that gets nil reports
    /// it rather than pretending it is watching something.
    init?(directory: URL, onChange: @escaping () -> Void) {
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        descriptor = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: .main)
        source.setEventHandler(handler: onChange)
        // The descriptor is closed by the source's own cancel handler, never by
        // `stop()` directly: closing an fd a live dispatch source still owns is
        // how a kqueue watch turns into a crash on a recycled descriptor.
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }

    deinit { stop() }

    func stop() {
        source?.cancel()
        source = nil
        descriptor = -1
    }
}

/// What the user is told about one write-back.
enum PeerWriteBackReport: Equatable {
    /// The edit is on the peer. `identity` is what now sits there.
    case saved(name: String, peer: String)
    /// It is not, and here is why — and where the bytes still are.
    ///
    /// **Every failure carries `localPath`**, because that is the promise: an
    /// edit that could not be pushed is never lost, it is somewhere the user
    /// can get at, and the sentence that tells them it failed is the same
    /// sentence that tells them where.
    case refused(name: String, peer: String, reason: String, localPath: String)
}

/// One local temp copy of a peer's file, watched for saves and pushed back.
///
/// **Main-thread only**, like `RemoteTabHost`, which owns these.
///
/// # The promises
///
/// 1. **The peer's file is never half-written.** That is `PeerFileReceive`'s and
///    `PeerDiskFile.openForWrite`'s job, at the other end; nothing here can
///    undo it.
/// 2. **The peer's file is never clobbered.** Every `fs-write` carries the
///    identity this Mac was handed (`peerIdentity`), and the peer refuses the
///    write unless that is still what is there. After a successful write the
///    expectation is refreshed from the peer's own answer, which is what stops
///    a *second* save from conflicting with the first one's result.
/// 3. **An edit is never lost silently.** Every ending that is not "it is on
///    the peer" reports a sentence naming the local path, and that local file
///    is left exactly where the editor still has it open. Nothing here deletes
///    a file the user has changed.
final class PeerFileWriteBack {
    /// The temp copy on this Mac — what the editor has open.
    let localURL: URL
    /// The file's path **on the peer**: where an edit has to go back to.
    let peerPath: String
    /// The per-transfer temp directory. Owned by this watch, and the unit that
    /// is swept up when it ends clean.
    let directory: URL
    let peerName: String

    /// What is at `peerPath` on the peer, as far as this Mac knows. Seeded from
    /// the fetch and refreshed from every successful write.
    private(set) var peerIdentity: PeerFileIdentity

    private let send: (RemoteClientMessage) -> Void
    private let sendChunk: (Data) -> Void
    /// Why the peer cannot be asked to take a write right now, or nil. The
    /// host's own gate (connection state, `hello.features`) — asked at push
    /// time rather than captured, because both answers change under us.
    private let refusal: () -> String?
    private let report: (PeerWriteBackReport) -> Void
    /// "This watch is over and the file is gone" — the owner forgets it.
    private let onEnded: (PeerFileWriteBack) -> Void
    private let makeWatcher: FileChangeWatcherMaking

    private var watcher: FileChangeWatching?
    private var settleWork: DispatchWorkItem?
    private var sending: PeerFileSend?
    private var inFlight: UInt32?
    private var inFlightBytes = 0
    private var lastProgressBytes = 0
    /// A save that landed while a push was already running. Coalesced to a
    /// single flag rather than queued: what the user wants pushed is whatever
    /// is in the file when the current one finishes, not each intermediate
    /// state they passed through.
    private var resaveWanted = false
    private var stopped = false

    /// How long the file must be quiet before it is pushed.
    ///
    /// A save is rarely one filesystem event: an editor may truncate and then
    /// write, or write a sibling and rename it over the top, and pushing on the
    /// first event would send the empty intermediate state. Waiting for quiet
    /// costs a fraction of a second and removes the whole class. Tests set this
    /// to milliseconds; nothing else writes it.
    var settleDelay: TimeInterval = 0.4

    /// How long a write may make no progress before it is called dead. A
    /// *stall* deadline, exactly like `RemoteTabHost.peerFetchStallTimeout` and
    /// for the same reason.
    var stallTimeout: TimeInterval = 20

    /// Whether the local copy differs from what is on the peer — i.e. whether
    /// there is an edit that has not landed. The one question `close()` asks.
    var hasUnpushedEdit: Bool {
        guard let local = RemoteFileTransfer.identity(ofFileAt: localURL.path) else {
            // No local file at all: the user deleted it, and there is nothing
            // to lose.
            return false
        }
        return local != peerIdentity
    }

    init(localURL: URL, peerPath: String, directory: URL, peerName: String,
         peerIdentity: PeerFileIdentity,
         send: @escaping (RemoteClientMessage) -> Void,
         sendChunk: @escaping (Data) -> Void,
         refusal: @escaping () -> String?,
         report: @escaping (PeerWriteBackReport) -> Void,
         onEnded: @escaping (PeerFileWriteBack) -> Void,
         makeWatcher: @escaping FileChangeWatcherMaking = {
             DirectoryChangeWatcher(directory: $0, onChange: $1)
         }) {
        self.localURL = localURL
        self.peerPath = peerPath
        self.directory = directory
        self.peerName = peerName
        self.peerIdentity = peerIdentity
        self.send = send
        self.sendChunk = sendChunk
        self.refusal = refusal
        self.report = report
        self.onEnded = onEnded
        self.makeWatcher = makeWatcher
    }

    deinit { stop() }

    /// Begins watching. A directory that cannot be watched is **reported**, not
    /// swallowed: the user is about to edit a file believing it will go back,
    /// and silence would be a lie.
    func start() {
        guard watcher == nil, !stopped else { return }
        watcher = makeWatcher(directory) { [weak self] in self?.somethingChanged() }
        if watcher == nil {
            report(.refused(name: localURL.lastPathComponent, peer: peerName,
                            reason: "this Mac would not report changes to the copy, so edits "
                                + "will not be sent back automatically",
                            localPath: localURL.path))
        }
    }

    /// Stops watching and abandons anything in flight. Idempotent, and it
    /// leaves the file alone — deciding what happens to the bytes is the
    /// owner's call (see `RemoteTabHost.close`), because only the owner knows
    /// whether it is tearing down or the user threw the file away.
    func stop() {
        guard !stopped else { return }
        stopped = true
        settleWork?.cancel()
        settleWork = nil
        watcher?.stop()
        watcher = nil
        if let transfer = inFlight {
            // Told even on a dead socket: a `send` that goes nowhere costs
            // nothing, and a peer that is merely slow must unlink its staging
            // file rather than keep it beside the user's document.
            send(.fsCancel(transfer: transfer))
        }
        sending?.cancel()
        sending = nil
        inFlight = nil
    }

    // MARK: - The watch

    /// The directory changed. Public so a test can be the filesystem.
    func somethingChanged() {
        guard !stopped else { return }
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settled() }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay, execute: work)
    }

    private func settled() {
        settleWork = nil
        guard !stopped else { return }
        guard let local = RemoteFileTransfer.identity(ofFileAt: localURL.path) else {
            // The user deleted the copy (or the editor moved it somewhere).
            // There are no bytes to push and none to lose, so this watch is
            // simply over — quietly, because the user did it on purpose.
            stop()
            onEnded(self)
            return
        }
        // Nothing that matters changed: an attribute touch, a save that wrote
        // the same bytes, or our own write-back's own arrival. Pushing anyway
        // would be a round trip per `touch`.
        guard local != peerIdentity else { return }
        guard inFlight == nil else {
            // A save landing on top of a push. Not a second `fs-write` — two
            // writes racing to one path is precisely the shape that ends with
            // the older one winning. Remembered, and run when this one is done.
            resaveWanted = true
            return
        }
        push()
    }

    private func push() {
        guard !stopped, inFlight == nil else { return }
        resaveWanted = false
        let name = localURL.lastPathComponent
        if let reason = refusal() {
            report(.refused(name: name, peer: peerName, reason: reason,
                            localPath: localURL.path))
            return
        }
        let reader: PeerFileReading
        switch PeerDiskFile.open(path: localURL.path) {
        case .failure(let failure):
            report(.refused(name: name, peer: peerName, reason: failure.message,
                            localPath: localURL.path))
            return
        case .success(let opened):
            reader = opened
        }
        let transfer = RemoteFileTransfer.newTransferID()
        // The expectation is snapshotted with the transfer, not read at answer
        // time: it is what THIS write claims to be replacing, and a second save
        // must not be able to move it underneath one already on the wire.
        let expect = peerIdentity
        let destination = peerPath
        inFlight = transfer
        inFlightBytes = 0
        lastProgressBytes = 0
        sending = PeerFileSend(
            transfer: transfer, path: peerPath, reader: reader,
            sendChunk: { [weak self] payload in self?.sendChunk(payload) },
            signals: PeerFileSendSignals(
                announce: { [send] size in
                    send(.fsWrite(transfer: transfer, path: destination,
                                  size: size, expect: expect))
                },
                // Nothing: all the bytes are out, but whether they *landed* is
                // the peer's to say (`fs-end` / `fs-error`). Answering the user
                // here would be claiming a save that has not happened.
                complete: { _ in },
                abort: { [weak self] message in
                    guard let self else { return }
                    self.send(.fsCancel(transfer: transfer))
                    self.finish(transfer: transfer,
                                outcome: .refused(name: name, peer: self.peerName,
                                                  reason: message,
                                                  localPath: self.localURL.path))
                }),
            onFinished: { _ in })
        sending?.start()
        scheduleStallCheck(transfer: transfer)
    }

    // MARK: - The peer's answers

    /// The peer has taken delivery of some of the write. Releases the window.
    func acknowledged(transfer: UInt32, bytes: Int) {
        guard transfer == inFlight else { return }
        inFlightBytes += bytes
        sending?.acknowledged(bytes)
    }

    /// The peer installed it. `identity` is what is at the path now, which
    /// becomes the expectation the *next* save is checked against — without
    /// this the second save from the same editor would conflict with the first
    /// one's own result.
    func completed(transfer: UInt32, identity: PeerFileIdentity?) {
        guard transfer == inFlight else { return }
        if let identity {
            peerIdentity = identity
        } else if let local = RemoteFileTransfer.identity(ofFileAt: localURL.path) {
            // An older peer's `fs-end` says nothing. The bytes it accepted are
            // the bytes we sent, so the local file is the best available
            // account of what is now there.
            peerIdentity = local
        }
        finish(transfer: transfer,
               outcome: .saved(name: localURL.lastPathComponent, peer: peerName))
    }

    /// The peer refused it — a conflict, a permission, a full disk. The local
    /// file is untouched and the watch stays up, so the user's next save
    /// retries by itself.
    func failed(transfer: UInt32, message: String) {
        guard transfer == inFlight else { return }
        finish(transfer: transfer,
               outcome: .refused(name: localURL.lastPathComponent, peer: peerName,
                                 reason: message, localPath: localURL.path))
    }

    /// The socket went away under a write. Reported at once rather than at the
    /// end of the stall deadline, exactly as a fetch is.
    func connectionUnreachable(_ reason: String) {
        guard let transfer = inFlight else { return }
        finish(transfer: transfer,
               outcome: .refused(name: localURL.lastPathComponent, peer: peerName,
                                 reason: reason, localPath: localURL.path))
    }

    /// The connection came back. An edit that failed while it was down is
    /// pushed now rather than waiting for the user to save again — they already
    /// did that, and asking them to do it twice is asking them to notice a
    /// notification they may have missed.
    func connectionReturned() {
        guard !stopped, inFlight == nil else { return }
        somethingChanged()
    }

    private func finish(transfer: UInt32, outcome: PeerWriteBackReport) {
        guard transfer == inFlight else { return }
        inFlight = nil
        sending = nil
        report(outcome)
        // Only a *successful* write chases the next save. After a failure the
        // file is still dirty, and pushing again immediately would be a retry
        // loop against a peer that has just said no; the next save (or the next
        // reconnection) is when it is worth asking again.
        if case .saved = outcome, resaveWanted { somethingChanged() }
    }

    /// Fails a write that has stopped making progress. Re-arms itself while the
    /// write is alive, so one timer covers a file of any size.
    private func scheduleStallCheck(transfer: UInt32) {
        let waited = stallTimeout
        DispatchQueue.main.asyncAfter(deadline: .now() + waited) { [weak self] in
            guard let self, self.inFlight == transfer else { return }
            guard self.inFlightBytes > self.lastProgressBytes else {
                self.send(.fsCancel(transfer: transfer))
                self.finish(transfer: transfer,
                            outcome: .refused(
                                name: self.localURL.lastPathComponent, peer: self.peerName,
                                reason: "\(self.peerName) stopped answering after "
                                    + "\(String(format: "%g", waited))s",
                                localPath: self.localURL.path))
                return
            }
            self.lastProgressBytes = self.inFlightBytes
            self.scheduleStallCheck(transfer: transfer)
        }
    }
}
