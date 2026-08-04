import Darwin
import Foundation
import QuikTermControl

/// The receiving end of an `fs-write` on the machine that owns the file: where
/// the bytes go, and how they get installed.
///
/// A protocol, not a `FileHandle`, for the same reason `PeerFileReading` is
/// one — and for a sharper one here. **Every failure this seam can produce is a
/// way to destroy the user's file**: a write that throws half-way, a commit
/// that cannot rename, a connection that dies between the two. A test must be
/// able to produce each of them, and a fake that could only succeed would leave
/// the one property that matters — the original survives — asserted nowhere.
protocol PeerFileWriting: AnyObject {
    /// Appends to the staging file. Never touches the destination.
    func write(_ bytes: Data) throws
    /// Installs what has been staged **atomically**, adopting the
    /// destination's mode, and answers what now sits at the path.
    func commit(digest: String) throws -> PeerFileIdentity
    /// Throws the staging file away. The destination is untouched. Idempotent.
    func discard()
}

/// Opens a destination for `fs-write`, or says why not. `ControlFailure` for
/// the same reason `PeerFileOpening` uses it, and its `message` is the whole
/// payload of `fs-error` — a sentence for a person.
///
/// The `expect` is the identity the writer believes the file still has; see
/// `PeerDiskFile.openForWrite` for why it is not optional.
typealias PeerFileOpeningForWrite =
    (_ path: String, _ size: Int, _ expect: PeerFileIdentity) -> Result<PeerFileWriting, ControlFailure>

extension PeerDiskFile {
    /// Where every refusal `fs-write` can make is decided, and where the
    /// **atomicity** and **conflict** rules live.
    ///
    /// **No permission gate of its own, and that is the same ruling `fs-read`
    /// records, applied to the other direction.** A holder of this Mac's remote
    /// token can already type into its shells, so it can already
    /// `cat > any/file` this user can write; `fs-write` adds convenience, not
    /// reach. What it adds beyond that is *less* danger than a shell has: a
    /// size cap, an atomic install, and — the one thing a shell redirect does
    /// not do — a refusal to overwrite anything whose current contents are not
    /// what the writer said it was replacing.
    ///
    /// **`expect` is not optional.** A blind write is the one shape of this
    /// request that can silently destroy work, and there is no caller that
    /// needs it: the only thing that ever sends `fs-write` is a mirror pushing
    /// back a copy an `fs-read` gave it, and that copy came with an identity.
    /// A request that arrives without one is refused by the broker before it
    /// reaches here.
    static func openForWrite(path: String, size: Int, expect: PeerFileIdentity)
    -> Result<PeerFileWriting, ControlFailure> {
        func fail(_ code: ControlErrorCode, _ message: String)
        -> Result<PeerFileWriting, ControlFailure> {
            .failure(ControlFailure(code: code, message: message))
        }
        guard size <= RemoteFileTransfer.maxFileBytes else {
            return fail(.badRequest,
                        "\(path) is \(RemoteFileTransfer.describe(bytes: size)) — the limit is "
                        + RemoteFileTransfer.describe(bytes: RemoteFileTransfer.maxFileBytes))
        }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        guard !(exists && isDirectory.boolValue) else {
            return fail(.badRequest, "\(path) is a directory")
        }
        // THE CONFLICT RULE. Whatever is at the path now must be exactly what
        // the writer was handed. Anything else — someone edited it, a build
        // rewrote it, it was deleted, it was replaced by a directory — and this
        // write is refused outright. The alternative (overwriting and hoping)
        // is the one outcome that is worse than the feature not existing.
        guard let current = RemoteFileTransfer.identity(ofFileAt: path) else {
            return fail(.notFound,
                        "\(path) is no longer there — nothing was written, and your edit "
                        + "is still on the Mac you made it on")
        }
        guard current == expect else {
            return fail(.badRequest,
                        "\(path) has changed since it was fetched "
                        + "(\(RemoteFileTransfer.describe(bytes: current.size)) now, "
                        + "\(RemoteFileTransfer.describe(bytes: expect.size)) then) "
                        + "— it was NOT overwritten, and your edit is still on the Mac "
                        + "you made it on")
        }
        // The mode is read from the destination and put back on at commit: a
        // shell script that comes back without its execute bit is a real
        // papercut, and the file we are replacing is the only honest source
        // for what that bit should be.
        let mode = (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions]
        let permissions = (mode as? NSNumber).map { mode_t($0.uint16Value) } ?? 0o644
        // Staged **beside** the destination, never in a temp dir: `rename(2)`
        // is only atomic within one filesystem, and a temp dir on another
        // volume would silently degrade the install into a copy — which is
        // exactly the truncating, interruptible write this whole design exists
        // to avoid.
        let directory = (path as NSString).deletingLastPathComponent
        let staging = (directory as NSString).appendingPathComponent(
            ".\((path as NSString).lastPathComponent).quikterm-\(UUID().uuidString).part")
        guard FileManager.default.createFile(
            atPath: staging, contents: nil,
            attributes: [.posixPermissions: NSNumber(value: UInt16(0o600))]),
              let handle = FileHandle(forWritingAtPath: staging) else {
            return fail(.badRequest, "cannot write in \(directory) — permission denied")
        }
        return .success(Staged(path: path, staging: staging, expect: expect,
                               permissions: permissions, handle: handle))
    }

    /// A staging file beside the destination, installed with one `rename(2)`.
    private final class Staged: PeerFileWriting {
        private let path: String
        private let staging: String
        private let expect: PeerFileIdentity
        private let permissions: mode_t
        private let handle: FileHandle
        private var written = 0
        private var done = false

        init(path: String, staging: String, expect: PeerFileIdentity,
             permissions: mode_t, handle: FileHandle) {
            self.path = path
            self.staging = staging
            self.expect = expect
            self.permissions = permissions
            self.handle = handle
        }

        deinit { discard() }

        func write(_ bytes: Data) throws {
            guard !done else { return }
            try handle.write(contentsOf: bytes)
            written += bytes.count
        }

        func commit(digest: String) throws -> PeerFileIdentity {
            guard !done else {
                throw ControlFailure(code: .badRequest, message: "\(path) was already written")
            }
            // Flushed to the disk BEFORE the rename. A rename can otherwise be
            // committed by the filesystem ahead of the data behind it, which on
            // a power loss leaves the destination pointing at a file whose tail
            // never made it — the truncation this design is here to prevent,
            // arriving by the back door.
            try handle.synchronize()
            try handle.close()
            // Checked again, at the last possible moment: the transfer takes as
            // long as it takes, and the file may have been edited at this desk
            // while it ran. Cheap, and it closes the only window the check at
            // `openForWrite` leaves open.
            guard let current = RemoteFileTransfer.identity(ofFileAt: path), current == expect else {
                done = true
                unlink(staging)
                throw ControlFailure(
                    code: .badRequest,
                    message: "\(path) changed while your edit was being sent — it was NOT "
                        + "overwritten, and your edit is still on the Mac you made it on")
            }
            // The destination's own mode, put back on the bytes replacing it.
            chmod(staging, permissions)
            // **The atomic install.** `rename(2)`, not `FileManager.moveItem`
            // (which refuses an existing destination) and not
            // `replaceItemAt` (which is several syscalls and may leave a
            // backup): one call, and every observer sees either all of the old
            // file or all of the new one. There is no instant at which the
            // user's file is half a file.
            guard rename(staging, path) == 0 else {
                let reason = String(cString: strerror(errno))
                done = true
                unlink(staging)
                throw ControlFailure(code: .badRequest,
                                     message: "could not replace \(path): \(reason)")
            }
            done = true
            return PeerFileIdentity(size: written, digest: digest)
        }

        func discard() {
            guard !done else { return }
            done = true
            try? handle.close()
            // The destination is not touched by this, and that is the point: an
            // interrupted `fs-write` leaves the user's real file exactly as it
            // was, with nothing but a dotfile to sweep up.
            unlink(staging)
        }
    }
}

/// One `fs-write` in progress on the machine that owns the file.
///
/// **Main-thread only**, like the rest of `RemoteBroker.Connection`'s
/// bookkeeping, which owns these.
///
/// The mirror image of `PeerFileFetch`, and it keeps the same promise from the
/// other side: **nothing partial is ever installed**. Bytes go to a staging
/// file beside the destination, and the only path that renames it into place is
/// the one where the count matches what `fs-write` announced. Every other
/// ending — a cancel, a dropped connection, a disk error, an over-long
/// transfer, a file that changed underneath — unlinks the staging file and
/// leaves the destination untouched.
final class PeerFileReceive {
    let transfer: UInt32
    private let path: String
    private let expected: Int
    private let sink: PeerFileWriting
    private let sendMessage: (RemoteServerMessage) -> Void
    /// Fired exactly once, on every ending, so the owner drops it from its
    /// table and releases the staging handle with it.
    private let onFinished: (UInt32) -> Void

    private(set) var received = 0
    private var running = RemoteFileTransfer.RunningDigest()
    private var finished = false

    init(transfer: UInt32, path: String, size: Int, sink: PeerFileWriting,
         sendMessage: @escaping (RemoteServerMessage) -> Void,
         onFinished: @escaping (UInt32) -> Void) {
        self.transfer = transfer
        self.path = path
        self.expected = size
        self.sink = sink
        self.sendMessage = sendMessage
        self.onFinished = onFinished
    }

    /// A zero-byte file is a real file, and it has no chunks coming — so it is
    /// complete the moment it starts. Every other size simply waits: the
    /// sender fills its own first window without being asked.
    func start() {
        if expected == 0 { commit() }
    }

    /// One chunk off the wire.
    func deliver(_ bytes: Data) {
        guard !finished else { return }
        guard received + bytes.count <= expected else {
            fail("\(path) sent more than the "
                 + "\(RemoteFileTransfer.describe(bytes: expected)) it announced")
            return
        }
        do {
            try sink.write(bytes)
        } catch {
            fail("could not stage \(path): \(error.localizedDescription)")
            return
        }
        received += bytes.count
        running.update(bytes)
        // Acknowledged before the completion check, and always: the sender's
        // window is released by this ack, and a final chunk that exactly filled
        // that window leaves the sender parked until it arrives.
        sendMessage(.fsAck(transfer: transfer, bytes: bytes.count))
        if received == expected { commit() }
    }

    /// The writer gave up, or the connection did. No `fs-error`: the side that
    /// cancelled already knows, and a connection that is closing has nowhere to
    /// put one. Exactly `PeerFileSend.cancel`'s reasoning, from the other end.
    func cancel() {
        guard !finished else { return }
        finished = true
        sink.discard()
        onFinished(transfer)
    }

    private func commit() {
        guard !finished else { return }
        do {
            let identity = try sink.commit(digest: running.finish())
            finished = true
            sendMessage(.fsEnd(transfer: transfer, identity: identity))
            onFinished(transfer)
        } catch let failure as ControlFailure {
            fail(failure.message)
        } catch {
            fail("could not replace \(path): \(error.localizedDescription)")
        }
    }

    private func fail(_ message: String) {
        guard !finished else { return }
        finished = true
        sink.discard()
        sendMessage(.fsError(transfer: transfer, message: message))
        onFinished(transfer)
    }
}
