import Foundation
import QuikTermControl

/// The sending end's view of one file: how big it is, and the next chunk.
///
/// A protocol, not a `FileHandle`, so a test can be the thing the real one is
/// — a source that answers in pieces, that can run out early, and that can
/// fail in the middle of a transfer. Every one of those is a real condition
/// (a file truncated by the program that is writing it, a volume unmounted
/// mid-fetch), and a fake that could only succeed would hide all of them.
protocol PeerFileReading: AnyObject {
    /// The size the transfer is announced with. Read once, before the first
    /// chunk: the receiver checks its own count against it, so it may not
    /// move underneath the transfer.
    var byteCount: Int { get }
    /// The next `max` bytes at most. Empty means end of file — which, before
    /// `byteCount` bytes have been read, means the file shrank and the
    /// transfer fails rather than completing short.
    func read(_ max: Int) throws -> Data
    func close()
}

/// Opens a file for `fs-read`, or says why not. `ControlFailure` for the same
/// reason `listDirectory` uses it — one failure type for every fs verb — and
/// its `message` is the whole payload of `fs-error`, so it is a sentence for a
/// person rather than a code for a machine.
typealias PeerFileOpening = (String) -> Result<PeerFileReading, ControlFailure>

/// `PeerFileReading` over the real filesystem, and the place every refusal
/// this verb can make is decided.
///
/// **No permission gate of its own, deliberately.** A holder of this Mac's
/// remote token can already type into its shells, so it can already `cat` any
/// file this user can read; `fs-read` adds convenience, not reach. What it
/// does add is a *size* limit and honest errors, both of which are here.
enum PeerDiskFile {
    static func open(path: String) -> Result<PeerFileReading, ControlFailure> {
        func fail(_ code: ControlErrorCode, _ message: String)
        -> Result<PeerFileReading, ControlFailure> {
            .failure(ControlFailure(code: code, message: message))
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return fail(.notFound, "no such file: \(path)")
        }
        guard !isDirectory.boolValue else {
            return fail(.badRequest, "\(path) is a directory")
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber else {
            return fail(.notFound, "could not read \(path)")
        }
        // Regular files only: a fifo or a device has no meaningful size and
        // would stream until something gave up.
        if let type = attributes[.type] as? FileAttributeType, type != .typeRegular {
            return fail(.badRequest, "\(path) is not a regular file")
        }
        let bytes = size.intValue
        guard bytes <= RemoteFileTransfer.maxFileBytes else {
            return fail(.badRequest,
                        "\(path) is \(RemoteFileTransfer.describe(bytes: bytes)) — the limit is "
                        + RemoteFileTransfer.describe(bytes: RemoteFileTransfer.maxFileBytes))
        }
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return fail(.badRequest, "permission denied: \(path)")
        }
        return .success(Handle(handle: handle, byteCount: bytes))
    }

    private final class Handle: PeerFileReading {
        private let handle: FileHandle
        let byteCount: Int
        private var closed = false

        init(handle: FileHandle, byteCount: Int) {
            self.handle = handle
            self.byteCount = byteCount
        }

        func read(_ max: Int) throws -> Data {
            guard !closed else { return Data() }
            return try handle.read(upToCount: max) ?? Data()
        }

        func close() {
            guard !closed else { return }
            closed = true
            try? handle.close()
        }
    }
}

/// The three things a sender says, in whichever direction it is running.
///
/// **This is the whole of what differs between `fs-read` and `fs-write`.** The
/// pump below — the window, the chunking, the short-read check — is the one
/// piece of code that keeps a transfer off the terminal's back, so there is
/// exactly one copy of it and the direction is a parameter:
///
/// | | `fs-read` (peer → this Mac) | `fs-write` (this Mac → peer) |
/// |---|---|---|
/// | `announce` | `fs-begin{path,size}` | `fs-write{path,size,expect}` |
/// | `complete` | `fs-end{identity}` | nothing — the *receiver* answers |
/// | `abort` | `fs-error{message}` | `fs-cancel` |
struct PeerFileSendSignals {
    /// "`size` bytes of this file are coming."
    let announce: (Int) -> Void
    /// "That was all of it", with the digest of everything sent.
    let complete: (PeerFileIdentity) -> Void
    /// "This end gave up", with a sentence saying why.
    let abort: (String) -> Void
}

extension PeerFileSendSignals {
    /// The peer answering an `fs-read`. Spelled once, here, so the broker and
    /// the test peer cannot word the same exchange differently.
    static func answeringRead(transfer: UInt32, path: String,
                              send: @escaping (RemoteServerMessage) -> Void)
    -> PeerFileSendSignals {
        PeerFileSendSignals(
            announce: { size in send(.fsBegin(transfer: transfer, path: path, size: size)) },
            // No `path`: the reader named the file, so echoing it back would be
            // noise. Only `fs-put` — where this end chooses the destination —
            // answers with one.
            complete: { identity in
                send(.fsEnd(transfer: transfer, identity: identity, path: nil))
            },
            abort: { message in send(.fsError(transfer: transfer, message: message)) })
    }
}

/// One transfer in progress on the sending side: announce, chunks, finish.
///
/// **Main-thread only**, like the rest of `RemoteBroker.Connection`'s
/// bookkeeping, which owns these for a read; `PeerFileWriteBack` owns one per
/// write on this Mac and is likewise main-only.
///
/// **How the terminal keeps priority.** Live pty output and these chunks share
/// one socket and one send queue, so the only thing that decides whether
/// typing stays responsive during a fetch is *how much file is allowed to sit
/// in front of it*. This never puts more than `RemoteFileTransfer.windowBytes`
/// (128 KB) on the wire without the receiver acknowledging, so a keystroke's
/// echo queues behind at most that much — never behind the file. There is no
/// timer and no sleep: the receiver's `fs-ack` is the clock, which also means
/// a transfer to a slow link slows down by itself instead of building a
/// backlog until `RemoteServer`'s 8 MB cap drops the connection.
///
/// **`fs-write` is this class with the ends swapped** — same window, same chunk
/// framing, same terminal-priority argument, running on this Mac with the peer
/// sending the acks. See `PeerFileSendSignals`.
final class PeerFileSend {
    let transfer: UInt32
    private let path: String
    private let reader: PeerFileReading
    /// Frames a chunk payload onto `RemoteBinaryChannel.file`.
    private let sendChunk: (Data) -> Void
    private let signals: PeerFileSendSignals
    /// "This transfer is over" — the owner drops it from its table. Fired
    /// exactly once, on every ending: completion, failure and cancellation.
    private let onFinished: (UInt32) -> Void

    /// Sent but not yet acknowledged. The window is over this, not over the
    /// total: a transfer that is keeping up runs continuously.
    private var inFlight = 0
    private var sent = 0
    private var finished = false
    /// Hashed as the bytes go past, in the read the sender was making anyway,
    /// so neither end ever holds a whole file to know what it was.
    private var running = RemoteFileTransfer.RunningDigest()

    init(transfer: UInt32, path: String, reader: PeerFileReading,
         sendChunk: @escaping (Data) -> Void,
         signals: PeerFileSendSignals,
         onFinished: @escaping (UInt32) -> Void) {
        self.transfer = transfer
        self.path = path
        self.reader = reader
        self.sendChunk = sendChunk
        self.signals = signals
        self.onFinished = onFinished
    }

    /// Announces the size, then fills the first window.
    func start() {
        signals.announce(reader.byteCount)
        // An empty file is complete the moment it starts: no chunk carries
        // zero bytes, and the receiver's count already matches.
        guard reader.byteCount > 0 else {
            complete()
            return
        }
        pump()
    }

    /// The receiver has taken delivery. Releases that much of the window and
    /// sends whatever now fits.
    ///
    /// A count larger than what is outstanding is clamped rather than
    /// rejected: it can only mean the two ends disagree about arithmetic, and
    /// stalling the user's transfer forever is a worse answer than sending the
    /// rest of a file they asked for.
    func acknowledged(_ bytes: Int) {
        guard !finished else { return }
        inFlight = max(0, inFlight - max(0, bytes))
        pump()
    }

    /// The receiver asked to stop, or the connection is going away. No
    /// `fs-end` and no `fs-error`: the side that cancelled already knows, and
    /// a connection that is closing has nowhere to put either.
    func cancel() {
        guard !finished else { return }
        finished = true
        reader.close()
        onFinished(transfer)
    }

    private func pump() {
        while !finished, inFlight < RemoteFileTransfer.windowBytes {
            let remaining = reader.byteCount - sent
            guard remaining > 0 else {
                complete()
                return
            }
            let want = min(RemoteFileTransfer.chunkBytes, remaining)
            let chunk: Data
            do {
                chunk = try reader.read(want)
            } catch {
                fail("could not read \(path): \(error.localizedDescription)")
                return
            }
            guard !chunk.isEmpty else {
                // Short read before the announced size: the file was truncated
                // under us. Failing is the only honest answer — the receiver
                // is checking the count, and a silent `fs-end` here would hand
                // the user a file that is missing its tail.
                fail("\(path) changed while it was being read")
                return
            }
            sent += chunk.count
            inFlight += chunk.count
            running.update(chunk)
            sendChunk(RemoteFileTransfer.encodeChunk(transfer: transfer, chunk))
        }
    }

    private func complete() {
        guard !finished else { return }
        finished = true
        reader.close()
        // The digest of what was actually sent, not of what is on disk now:
        // this is the identity of the bytes the other end is holding, which is
        // the only thing a later conflict check can honestly be about.
        signals.complete(PeerFileIdentity(size: sent, digest: running.finish()))
        onFinished(transfer)
    }

    private func fail(_ message: String) {
        guard !finished else { return }
        finished = true
        reader.close()
        signals.abort(message)
        onFinished(transfer)
    }
}
