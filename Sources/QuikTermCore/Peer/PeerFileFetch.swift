import Foundation

/// How far a fetch has got.
struct PeerFetchProgress: Equatable {
    let received: Int
    let total: Int

    /// 0...1, or nil for a zero-byte file (where a fraction means nothing).
    var fraction: Double? {
        guard total > 0 else { return nil }
        return min(1, Double(received) / Double(total))
    }
}

/// What one `fs-read` came back as.
///
/// A plain enum rather than `Result`, exactly like `PeerListingResult` and for
/// the same reason: every failure here is a sentence to put in front of the
/// user, and cancellation is not a failure at all.
enum PeerFetchResult: Equatable {
    /// A local temp copy of the peer's file. **Writable**: the user is meant
    /// to edit it, and `PeerFileWriteBack` pushes what they save back to the
    /// peer. See `finish`.
    case file(URL)
    case failed(String)
    /// The user asked to stop. Nothing is left on disk.
    case cancelled
}

/// The receiving half of one `fs-read`: chunks in, a read-only temp file out.
///
/// **Main-thread only**, like `RemoteTabHost`, which owns it.
///
/// **Nothing partial is ever presented as complete.** Bytes land in a
/// `.part` file, and the only path that produces a `URL` is `finish()`, which
/// runs only after the byte count matches what `fs-begin` announced and only
/// after the rename. Every other ending — a cancel, a peer error, a
/// disconnection, a short file — deletes the directory and hands back a
/// reason. So a transfer that dies half-way leaves no file at all, rather than
/// a truncated one the user would open and believe.
///
/// **`fs-write` is this run backwards**: `PeerFileWriteBack` watches the file
/// this class produced and pushes edits back to `path` on the peer. The two
/// things it needs are here and deliberately kept — `path` (the peer's own
/// spelling, which is what an edit must be written back to) and the
/// one-directory-per-transfer layout (so a watcher has exactly one file to
/// watch and cannot be confused by a sibling fetch) — plus `identity`, the
/// digest of what arrived, which is what the write-back claims to be replacing.
final class PeerFileFetch {
    /// This exchange's id on the wire.
    let transfer: UInt32
    /// The file's path **on the peer**. Kept for piece 2's write-back, and for
    /// the sentences shown while the fetch is running.
    let path: String

    private let directory: URL
    private let progress: (PeerFetchProgress) -> Void
    private let completion: (PeerFetchResult) -> Void

    private var handle: FileHandle?
    private var partURL: URL?
    private(set) var received = 0
    private(set) var expected: Int?
    private var done = false
    /// Hashed as the chunks land, in the write this class was making anyway.
    private var running = RemoteFileTransfer.RunningDigest()

    /// What arrived, once it has. Nil until `finish()` has completed one.
    ///
    /// **This is what a later `fs-write` claims to be replacing** — the peer
    /// checks the file it still has against exactly this before it overwrites
    /// anything. It is computed *here*, from the bytes that actually landed,
    /// rather than trusted from the peer's own `fs-end`: what matters is the
    /// identity of the copy the user is about to edit.
    private(set) var identity: PeerFileIdentity?

    /// Where a fetched file is put: one directory per transfer, under the
    /// peer's name, under the system temp dir.
    ///
    /// The peer's name is in the path on purpose — an editor's title bar and
    /// its recent-files list are where the user will next see this file, and
    /// "studio" in the path is what tells them whose `notes.md` they are
    /// looking at. The per-transfer uuid is what stops two fetches of the same
    /// name from colliding.
    static func temporaryDirectory(peerName: String, transfer: UInt32) -> URL {
        let safePeer = peerName.isEmpty ? "peer" : sanitize(peerName)
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-peer-files", isDirectory: true)
            .appendingPathComponent(safePeer, isDirectory: true)
            .appendingPathComponent("\(transfer)", isDirectory: true)
    }

    /// A peer's display name is user-typed and can hold anything; a path
    /// component cannot hold a separator or a leading dot.
    static func sanitize(_ name: String) -> String {
        let cleaned = name.map { $0 == "/" || $0 == ":" || $0 == "\0" ? "_" : $0 }
        let joined = String(cleaned)
        return joined.hasPrefix(".") ? "_" + joined.dropFirst() : joined
    }

    /// The name a fetched file is given locally: the peer's basename, so the
    /// extension — and with it `[open_with]` and the editor's syntax
    /// highlighting — survives the trip. Never a path: a peer's `..` or
    /// absolute spelling must not be able to place a file outside `directory`.
    static func localName(for peerPath: String) -> String {
        let base = (peerPath as NSString).lastPathComponent
        if base.isEmpty || base == "." || base == ".." || base.contains("/") {
            return "file"
        }
        return base
    }

    init(transfer: UInt32, path: String, directory: URL,
         progress: @escaping (PeerFetchProgress) -> Void,
         completion: @escaping (PeerFetchResult) -> Void) {
        self.transfer = transfer
        self.path = path
        self.directory = directory
        self.progress = progress
        self.completion = completion
    }

    /// The peer answered `fs-begin`. Creates the part file.
    func begin(size: Int) {
        guard !done, expected == nil else { return }
        expected = size
        let part = directory.appendingPathComponent(
            Self.localName(for: path) + ".part")
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            // Truncates anything already there: a uuid collision is not a
            // thing to append to.
            FileManager.default.createFile(atPath: part.path, contents: nil)
            handle = try FileHandle(forWritingTo: part)
            partURL = part
        } catch {
            fail("could not write a local copy: \(error.localizedDescription)")
            return
        }
        progress(PeerFetchProgress(received: 0, total: size))
        // A zero-byte file has no chunks coming; `fs-end` still follows, and
        // that is what completes it.
    }

    /// One chunk off the wire. Answers how many bytes to acknowledge — 0 when
    /// the chunk was not taken, so a fetch that has already failed does not
    /// keep the peer sending.
    @discardableResult
    func write(_ bytes: Data) -> Int {
        guard !done, let handle, let expected else { return 0 }
        guard received + bytes.count <= expected else {
            // More than was announced: the two ends disagree about the file,
            // and a copy that is not what `fs-begin` described must not be
            // presented as one.
            fail("\(path) sent more than the \(RemoteFileTransfer.describe(bytes: expected)) "
                 + "it announced")
            return 0
        }
        do {
            try handle.write(contentsOf: bytes)
        } catch {
            fail("could not write a local copy: \(error.localizedDescription)")
            return 0
        }
        received += bytes.count
        running.update(bytes)
        progress(PeerFetchProgress(received: received, total: expected))
        return bytes.count
    }

    /// The peer says that is all of it. `announced` is the identity the peer's
    /// `fs-end` carried, or nil from a build that does not send one.
    func finish(announced: PeerFileIdentity? = nil) {
        guard !done else { return }
        guard let expected, let partURL, let handle else {
            fail("the transfer ended before it began")
            return
        }
        guard received == expected else {
            fail("only \(RemoteFileTransfer.describe(bytes: received)) of "
                 + "\(RemoteFileTransfer.describe(bytes: expected)) arrived")
            return
        }
        let arrived = PeerFileIdentity(size: received, digest: running.finish())
        // A free integrity check, and not a theoretical one: the count matching
        // says only that the right *number* of bytes arrived, and this feature
        // now hands the result to an editor and later pushes it back over a
        // file the user cares about. If the two ends disagree about what was
        // sent, the honest answer is to keep nothing.
        if let announced, announced != arrived {
            let sent = RemoteFileTransfer.describe(bytes: announced.size)
            fail("\(path) arrived differently from the \(sent) that was sent "
                 + "— nothing was kept")
            return
        }
        try? handle.close()
        self.handle = nil
        let final = directory.appendingPathComponent(Self.localName(for: path))
        do {
            try? FileManager.default.removeItem(at: final)
            try FileManager.default.moveItem(at: partURL, to: final)
            // **Writable, deliberately.** Until `fs-write` existed this was
            // chmod 0444, because a writable copy the user could edit and save
            // into a temp directory nobody looks at was a trap. The edit now
            // goes back to the peer (`PeerFileWriteBack`), so read-only would
            // be the trap instead: the editor would refuse a save this build
            // is perfectly able to deliver.
        } catch {
            fail("could not finish the local copy: \(error.localizedDescription)")
            return
        }
        done = true
        identity = arrived
        completion(.file(final))
    }

    /// The peer said no, or the connection did.
    func fail(_ reason: String) {
        guard !done else { return }
        done = true
        cleanUp()
        completion(.failed(reason))
    }

    /// The user asked to stop. The caller sends `fs-cancel`; this end simply
    /// stops existing.
    func cancel() {
        guard !done else { return }
        done = true
        cleanUp()
        completion(.cancelled)
    }

    /// Ends the fetch with no callback at all — for the owner that is tearing
    /// down and has already answered its own caller.
    func discard() {
        guard !done else { return }
        done = true
        cleanUp()
    }

    private func cleanUp() {
        try? handle?.close()
        handle = nil
        // The whole directory, not just the part file: it exists only for this
        // transfer, and leaving an empty one behind on every cancelled fetch
        // would litter the temp dir for the life of the machine.
        try? FileManager.default.removeItem(at: directory)
    }
}
