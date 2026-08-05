import Foundation
import QuikTermControl

/// What one paste or drop into a mirrored pane came back as.
///
/// A plain enum rather than `Result`, like `PeerFetchResult` and
/// `PeerListingResult` and for the same reason: every failure here is a sentence
/// to put in front of a person.
/// Public only because `GhosttyRuntimeDelegate` is: the surface asks the app
/// layer to do this, and that protocol is the seam between the two.
public enum PeerDropResult: Equatable {
    /// The peer's own paths, one per local path, **in the order they were
    /// given**. This is the only thing that may ever be typed into the peer's
    /// shell.
    case paths([String])
    case failed(String)
}

/// Sends one paste or drop — one file or several — to the peer, and answers
/// with the paths the peer put them at.
///
/// **Main-thread only**, like `RemoteTabHost`, which owns it.
///
/// # The one promise
///
/// **Nothing is typed for a file that did not land.** That is the bug this whole
/// piece exists to remove: a mirrored pane's shell is on another machine, and a
/// local path typed into it either does not exist there or — far worse — exists
/// and is a different file. So this class answers `.paths` only when every file
/// in the batch has been installed by the peer and the peer has said where; any
/// other ending is `.failed` with a reason, and the caller types nothing at all.
///
/// **All or nothing, deliberately.** A three-file paste where the second failed
/// could hand back two paths, and the user would get a command line that looks
/// complete and is not. Refusing the whole paste and saying why is the answer a
/// person can act on.
///
/// # One at a time
///
/// The files go up sequentially rather than together. The window that keeps a
/// transfer off the terminal's back (`PeerFileSend`) is per transfer, so three
/// in parallel would put three windows in front of the user's next keystroke.
/// One at a time keeps this feature's cost on the socket exactly what a single
/// `fs-read` already costs.
final class PeerFileDrop {
    /// The local files still to send, in the order the caller gave them.
    private let localPaths: [String]
    private let peerName: String
    private let send: (RemoteClientMessage) -> Void
    private let sendChunk: (Data) -> Void
    /// Why the peer cannot be asked right now, or nil. Asked at the start of
    /// *each* file rather than captured once: a batch takes as long as it takes,
    /// and the connection can go away in the middle of one.
    private let refusal: () -> String?
    private let completion: (PeerDropResult) -> Void

    /// The peer's paths so far, one per finished file.
    private var landed: [String] = []
    private var index = 0
    private var sending: PeerFileSend?
    private var inFlight: UInt32?
    private var inFlightBytes = 0
    private var lastProgressBytes = 0
    private var done = false

    /// How long a transfer may make no progress before it is called dead. A
    /// *stall* deadline, exactly like `RemoteTabHost.peerFetchStallTimeout` and
    /// `PeerFileWriteBack.stallTimeout`, and for their reason: a big file over a
    /// slow link is allowed to take as long as it takes, and a peer that has
    /// stopped answering must not leave a paste pending forever. Tests drive
    /// this in milliseconds; nothing else writes it.
    var stallTimeout: TimeInterval = 20

    /// Fires while a batch is running, so the caller can say something after a
    /// couple of seconds rather than looking frozen.
    var onProgress: ((_ fileIndex: Int, _ fileCount: Int) -> Void)?

    init(localPaths: [String], peerName: String,
         send: @escaping (RemoteClientMessage) -> Void,
         sendChunk: @escaping (Data) -> Void,
         refusal: @escaping () -> String?,
         completion: @escaping (PeerDropResult) -> Void) {
        self.localPaths = localPaths
        self.peerName = peerName
        self.send = send
        self.sendChunk = sendChunk
        self.refusal = refusal
        self.completion = completion
    }

    /// Everything that can be known about the batch **before a byte goes on the
    /// wire**, or nil when it can all be sent.
    ///
    /// Checked up front rather than file by file so a 400 MB video in a
    /// three-file drop is refused instantly instead of after two files have been
    /// copied to the other machine for nothing. The per-file open still guards
    /// the race (the file can vanish between here and its turn); this is about
    /// the answer the user gets.
    static func preflight(localPaths: [String]) -> String? {
        guard !localPaths.isEmpty else { return "there is nothing to copy" }
        for path in localPaths {
            if case .failure(let failure) = PeerDiskFile.open(path: path) {
                return failure.message
            }
        }
        return nil
    }

    func start() {
        guard !done, !localPaths.isEmpty else {
            finish(.failed("there is nothing to copy"))
            return
        }
        if let reason = PeerFileDrop.preflight(localPaths: localPaths) {
            finish(.failed(reason))
            return
        }
        sendNext()
    }

    private func sendNext() {
        guard !done else { return }
        guard index < localPaths.count else {
            // Belt and braces over the promise: a `.paths` that is not one path
            // per file would let a caller substitute the wrong one — or, worse,
            // leave a local path in place. It cannot happen; if it ever does,
            // it fails loudly instead of typing something.
            guard landed.count == localPaths.count else {
                finish(.failed("\(peerName) did not say where every file went"))
                return
            }
            finish(.paths(landed))
            return
        }
        if let reason = refusal() {
            finish(.failed(reason))
            return
        }
        let path = localPaths[index]
        let reader: PeerFileReading
        switch PeerDiskFile.open(path: path) {
        case .failure(let failure):
            finish(.failed(failure.message))
            return
        case .success(let opened):
            reader = opened
        }
        let transfer = RemoteFileTransfer.newTransferID()
        let name = (path as NSString).lastPathComponent
        inFlight = transfer
        inFlightBytes = 0
        lastProgressBytes = 0
        onProgress?(index, localPaths.count)
        sending = PeerFileSend(
            transfer: transfer, path: path, reader: reader,
            sendChunk: { [weak self] payload in self?.sendChunk(payload) },
            signals: PeerFileSendSignals(
                announce: { [send] size in
                    send(.fsPut(transfer: transfer, name: name, size: size))
                },
                // Nothing: the bytes are out, but whether they *landed* — and
                // where — is the peer's to say. Answering here would be claiming
                // a path that may not exist.
                complete: { _ in },
                abort: { [weak self] message in
                    guard let self else { return }
                    self.send(.fsCancel(transfer: transfer))
                    self.finish(.failed(message))
                }),
            onFinished: { _ in })
        sending?.start()
        scheduleStallCheck(transfer: transfer)
    }

    // MARK: - The peer's answers
    //
    // Each answers whether the message was this drop's, so the host can stop
    // looking rather than offering it to a fetch or a write-back as well.

    @discardableResult
    func acknowledged(transfer: UInt32, bytes: Int) -> Bool {
        guard !done, transfer == inFlight else { return false }
        inFlightBytes += bytes
        sending?.acknowledged(bytes)
        return true
    }

    /// The peer installed one file. `path` is where — and **without it there is
    /// nothing to type**, so a completion that does not say is a failure rather
    /// than a guess.
    @discardableResult
    func completed(transfer: UInt32, path: String?) -> Bool {
        guard !done, transfer == inFlight else { return false }
        inFlight = nil
        sending = nil
        guard let path, !path.isEmpty else {
            finish(.failed("\(peerName) took \(currentName()) but did not say where it put it"))
            return true
        }
        landed.append(path)
        index += 1
        sendNext()
        return true
    }

    @discardableResult
    func failed(transfer: UInt32, message: String) -> Bool {
        guard !done, transfer == inFlight else { return false }
        inFlight = nil
        sending = nil
        finish(.failed(message))
        return true
    }

    /// The socket went away under a transfer. Reported at once rather than at
    /// the end of the stall deadline, exactly as a fetch and a write-back are.
    func connectionUnreachable(_ reason: String) {
        guard !done, inFlight != nil else { return }
        finish(.failed(reason))
    }

    /// The owner is going away (the tab closed, the mirror ended). Tells the
    /// peer to stop and answers the caller — a paste left pending would hold a
    /// clipboard request open forever.
    func cancel(_ reason: String) {
        guard !done else { return }
        finish(.failed(reason))
    }

    private func currentName() -> String {
        guard index < localPaths.count else { return "the file" }
        return (localPaths[index] as NSString).lastPathComponent
    }

    private func finish(_ result: PeerDropResult) {
        guard !done else { return }
        done = true
        if let transfer = inFlight {
            // Told even on a dead socket: a `send` that goes nowhere costs
            // nothing, and a peer that is merely slow must throw away the
            // half-written file rather than leave it where a shell could find
            // it.
            send(.fsCancel(transfer: transfer))
        }
        sending?.cancel()
        sending = nil
        inFlight = nil
        completion(result)
    }

    /// Fails a transfer that has stopped making progress. Re-arms itself while
    /// the transfer is alive, so one timer covers a file of any size.
    private func scheduleStallCheck(transfer: UInt32) {
        let waited = stallTimeout
        DispatchQueue.main.asyncAfter(deadline: .now() + waited) { [weak self] in
            guard let self, !self.done, self.inFlight == transfer else { return }
            guard self.inFlightBytes > self.lastProgressBytes else {
                self.finish(.failed("\(self.peerName) stopped answering after "
                                    + "\(String(format: "%g", waited))s"))
                return
            }
            self.lastProgressBytes = self.inFlightBytes
            self.scheduleStallCheck(transfer: transfer)
        }
    }
}
