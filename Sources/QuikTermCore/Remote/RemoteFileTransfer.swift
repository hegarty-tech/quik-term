import CryptoKit
import Foundation

/// Optional verbs a build may answer, advertised in `hello.features`.
///
/// The protocol's additive contract lives here. `RemoteClientMessage.decode`
/// answers nil for a type it has never heard of, and the broker treats that as
/// a protocol violation and closes the socket — so a client must never send a
/// new verb speculatively. It sends what the peer said it speaks, and says so
/// plainly when the peer said nothing.
/// **A new message TYPE is not additive; a new FIELD is.** That asymmetry is
/// the whole reason this type exists, and it is easy to get backwards:
/// `JSONDecoder` ignores a key `Raw` does not declare, so `attach.gridPriority`
/// really does degrade against an older peer — but a `type` string no `switch`
/// case matches falls to `default: return nil`, and nil is a *close*. So a
/// field may be added freely and a verb may not.
enum RemoteFeature {
    /// `fs-read` / `fs-ack` / `fs-cancel`, answered with `fs-begin`, chunks on
    /// `RemoteBinaryChannel.file`, and `fs-end`.
    static let fsRead = "fs-read"

    /// `fs-write` — the same exchange backwards: this Mac announces a size and
    /// the identity it expects to find, sends chunks on
    /// `RemoteBinaryChannel.file`, and the peer paces with `fs-ack` and answers
    /// `fs-end` / `fs-error`.
    ///
    /// **Advertised separately from `fs-read` even though they shipped one
    /// release apart**, because they are separately refusable: a build that can
    /// send a file and a build that can accept one are different facts, and the
    /// sentence the user reads about a peer that cannot take an edit must not
    /// be "cannot send files".
    static let fsWrite = "fs-write"

    /// `fs-put` — "take these bytes, put them somewhere of your own choosing,
    /// and tell me where you put them".
    ///
    /// **Why this is not `fs-write` with a flag.** `fs-write` replaces a file
    /// the writer was handed, and its whole value is the rule that it will not
    /// overwrite anything whose current contents are not what the writer said
    /// (`PeerDiskFile.openForWrite`). A pasted screenshot has no such
    /// expectation — there is nothing at the far end yet — so making `fs-write`
    /// accept one would mean punching a "create" hole through the one check
    /// standing between this protocol and somebody's document. `fs-put` cannot
    /// touch a pre-existing file at all: it only ever creates, inside a
    /// directory the receiver makes for that transfer alone.
    ///
    /// **And the receiver names the destination, not the sender.** The sender
    /// is on another machine; it does not know the peer's temp directory, and a
    /// path it guessed would be a path it could get wrong. The peer answers
    /// `fs-end` with the absolute path it wrote, which is the only thing this
    /// Mac ever types into the peer's shell.
    static let fsPut = "fs-put"

    /// `rename` — a pane's or a tab's title, written by the peer.
    static let rename = "rename"

    /// `set-color` — a pane's or a tab's colour.
    static let setColor = "set-color"

    /// `set-ratio` — where one of the peer's dividers sits.
    static let setRatio = "set-ratio"

    /// `split` — ⌘D on a mirrored pane, which the peer performs.
    ///
    /// **The last ungated verb, and it was ungated for an unconvincing
    /// reason:** it is old. It is not old enough. `split` landed nine and a
    /// half hours *after* protocol v2 did, so a peer that advertises `version:
    /// 2` may or may not know it, and a peer that does not answers
    /// `error{code:"protocol"}` and hangs up. That the window is one afternoon
    /// months ago does not change the shape of the failure, and "old enough to
    /// be safe" is precisely the judgement the feature list exists so that
    /// nobody has to make.
    ///
    /// Every other verb the mirror sends is either in v2's own commit
    /// (`fs-list`, `fs-cd`) or already listed here, which is why this is the
    /// only one.
    static let split = "split"

    /// The three verbs a mirror uses to edit the peer's own tab. Grouped
    /// because they shipped together, are gated together, and are the ones a
    /// user reaches by ordinary UI (a rename prompt, the colour menu, a
    /// divider drag) rather than by asking for anything remote — which is
    /// precisely why sending one speculatively was so confusing: the mirror
    /// flapped and nothing on screen said why.
    static let tabEditing = [rename, setColor, setRatio]

    /// What a build lacking `feature` cannot do, as the middle of the sentence
    /// the user reads. Deliberately phrased from the peer's side ("cannot
    /// accept a rename"), because the thing that is too old is the machine at
    /// the other end, not this one.
    static func describe(_ feature: String) -> String {
        switch feature {
        case fsRead: return "send files"
        case fsWrite: return "accept an edited file"
        case fsPut: return "accept a pasted or dropped file"
        case rename: return "accept a rename"
        case setColor: return "accept a colour change"
        case setRatio: return "accept a divider move"
        case split: return "split a pane"
        default: return "do that"
        }
    }

    /// The one sentence every capability refusal uses, so the file browser's
    /// status line and a mirrored tab's status strip cannot drift apart — and
    /// so "update it on that Mac" (the only thing that actually fixes this) is
    /// never the half a caller forgot.
    static func tooOld(peerName: String, feature: String) -> String {
        "\(peerName) is running an older QuikTerm that cannot \(describe(feature)) "
            + "— update it on that Mac"
    }
}

/// What the first byte of a binary frame means.
///
/// Binary frames have always been `[channel:1][bytes]`, where the channel byte
/// was a pane **stream id**. File content is not a pane stream, so it needs a
/// channel of its own, and the two must be impossible to confuse.
///
/// **Why a reserved channel byte and not base64-in-JSON.** Base64 costs 33% on
/// every byte and would push a 32 MB file to 43 MB of text — over
/// `WebSocketFrameDecoder.maxFrameSize` on its own, before any chunking
/// arithmetic. **Why not a new frame discriminator?** There isn't one to have:
/// RFC 6455 opcodes are not ours to invent, and the existing prefix byte
/// already *is* the discriminator — it simply had one meaning until now.
///
/// **Unambiguous by construction.** A pane stream id is `0..<RemoteBroker
/// .maxStreams` (16) and both ends reject anything outside that range
/// (`RemoteClientMessage.streamId`), so `file` sits far above every id this
/// protocol can ever name. `assertChannelsDisjoint` is the tripwire for the
/// day someone raises the stream cap.
///
/// **Additive in both directions.** A build that does not know this channel
/// treats the frame as naming an unattached stream and drops it — the peer
/// (`RemoteBroker.Connection.handleBinary`) and this Mac
/// (`RemoteTabController.deliver`) both already do exactly that, silently and
/// without closing. And in practice no old build ever sees one: chunks are
/// only ever sent in answer to an `fs-read`, which only a client that read
/// `hello.features` sends.
enum RemoteBinaryChannel {
    /// File-transfer chunks: `[0xF0][transfer:UInt32 big-endian][bytes]`.
    static let file: UInt8 = 0xF0

    /// Whether `channel` names a pane stream rather than a side channel.
    static func isPaneStream(_ channel: UInt8) -> Bool {
        Int(channel) < RemoteBroker.maxStreams
    }

    /// Called from both ends' initialisers-of-record. Cheap, and it fires the
    /// moment a future change makes `maxStreams` reach the reserved byte.
    static func assertChannelsDisjoint() {
        assert(RemoteBroker.maxStreams <= Int(file),
               "stream ids have grown into the file-transfer channel byte")
    }
}

/// "Which bytes were at this path" — the whole of the conflict rule.
///
/// **A digest, not an mtime.** A modification time answers "was this file
/// touched", which is not the question: an editor that writes the same bytes
/// back, or a `touch`, moves the mtime without changing anything, and a
/// filesystem with one-second resolution can hide a change that matters. The
/// digest answers the question actually being asked — *are these still the
/// bytes the user was handed* — and it costs nothing on the way out
/// (`PeerFileSend` hashes what it reads, in the pass it was already making)
/// and one bounded read on the way back in (the transfer cap is 32 MB).
///
/// `size` is carried alongside because it is free and lets a mismatch be
/// answered without hashing anything at all.
struct PeerFileIdentity: Equatable {
    let size: Int
    /// Lowercase hex SHA-256 of the file's bytes.
    let digest: String

    /// Whether a digest string is one we could have produced. Checked before a
    /// peer-supplied value is ever kept: it is only ever compared, never used
    /// as a path, but a length limit means a client cannot make us hold a
    /// megabyte of "digest" per transfer either.
    static func isWellFormedDigest(_ text: String) -> Bool {
        text.count == 64 && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}

/// The shape of a file transfer on the wire, shared by the sending end
/// (`PeerFileSend`) and the receiving ends (`PeerFileFetch` for a read,
/// `PeerFileReceive` for a write).
///
/// **`fs-write` is `fs-read` run backwards** and reuses every constant here:
/// the same chunk framing, the same window, the same ids, the same
/// `PeerFileSend`, with the roles of the two ends swapped.
enum RemoteFileTransfer {
    /// Refuse anything larger, with a reason. 32 MB is well above any file a
    /// person opens in an editor and well below the point where a fetch would
    /// occupy the socket long enough to be a nuisance — and, since the whole
    /// file is written to a temp copy, it also bounds what a fetch can spend
    /// of the user's disk.
    static let maxFileBytes = 32 << 20 // 32 MB

    /// One chunk's worth of file bytes. Two orders of magnitude below
    /// `WebSocketFrameDecoder.maxFrameSize`, so a chunk can never be the frame
    /// that trips it, and small enough that a terminal frame queued behind one
    /// waits for 32 KB rather than for a file.
    static let chunkBytes = 32 << 10 // 32 KB

    /// How many bytes the sender may have in flight before the receiver
    /// acknowledges. **This is the whole of the "do not starve the terminal"
    /// mechanism**: live terminal output shares this socket, and a sender that
    /// pushed a whole file at the wire would put megabytes in front of the
    /// user's next keystroke echo. Four chunks is enough to keep the link busy
    /// across a round trip and little enough that terminal traffic never
    /// queues behind more than 128 KB.
    static let windowBytes = 4 * chunkBytes

    /// `[transfer:UInt32 big-endian][bytes]` — the payload of a binary frame
    /// on `RemoteBinaryChannel.file`. The channel byte itself is added by the
    /// transport (`RemoteServer`'s `sendBinary`, `PeerClient.sendBinary`),
    /// which is where every other frame's prefix goes on too.
    static func encodeChunk(transfer: UInt32, _ bytes: Data) -> Data {
        var out = Data(capacity: 4 + bytes.count)
        var be = transfer.bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        out.append(bytes)
        return out
    }

    /// The inverse. Nil for a payload too short to carry an id — dropped
    /// rather than closed, like every other unaddressable binary frame.
    static func decodeChunk(_ payload: Data) -> (transfer: UInt32, bytes: Data)? {
        guard payload.count >= 4 else { return nil }
        let start = payload.startIndex
        let id = payload[start..<start + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard id > 0 else { return nil }
        // `Data(...)` re-bases the slice: callers index payloads from 0.
        return (id, Data(payload[(start + 4)...]))
    }

    /// A fresh transfer id.
    ///
    /// **Random, not a counter, and that is a decision.** Ids are unique per
    /// *connection*, and one peer socket is shared by every mirrored tab from
    /// that peer (see `PeerConnections`) — so a per-host counter would hand
    /// two tabs the same id. A shared allocator (the `PeerStreamPool` shape)
    /// would work, but it would have to be threaded through `openMirror`'s
    /// factory for a value that has no scarcity to manage: unlike the 16
    /// stream ids, transfer ids come from a 32-bit space. A duplicate is
    /// therefore vanishingly unlikely, and — because the peer refuses an id
    /// already in flight with `fs-error` rather than merging the two — it is
    /// visible and recoverable rather than corrupting if it ever happens.
    static func newTransferID() -> UInt32 {
        UInt32.random(in: 1...UInt32.max)
    }

    /// A SHA-256 accumulated over chunks, so neither end ever has to hold a
    /// whole file in memory to know what it was.
    struct RunningDigest {
        private var hasher = SHA256()
        mutating func update(_ bytes: Data) { hasher.update(data: bytes) }
        func finish() -> String {
            hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    static func digest(of bytes: Data) -> String {
        var running = RunningDigest()
        running.update(bytes)
        return running.finish()
    }

    /// What is at `path` right now, or nil if there is nothing readable there.
    ///
    /// Streamed rather than `Data(contentsOf:)`: this runs on the peer's main
    /// thread inside a write-back, and mapping a 32 MB file in to hash it is
    /// avoidable. A directory, a device or an unreadable file answers nil,
    /// which every caller reads as "that is not the file you were given".
    static func identity(ofFileAt path: String) -> PeerFileIdentity? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var running = RunningDigest()
        var size = 0
        while true {
            guard let piece = try? handle.read(upToCount: 1 << 20), !piece.isEmpty else { break }
            size += piece.count
            running.update(piece)
        }
        return PeerFileIdentity(size: size, digest: running.finish())
    }

    /// "32 MB", "412 KB" — for the sentences a person reads.
    static func describe(bytes: Int) -> String {
        if bytes >= 1 << 20 {
            return String(format: "%.1f MB", Double(bytes) / Double(1 << 20))
        }
        if bytes >= 1 << 10 { return "\(bytes / (1 << 10)) KB" }
        return "\(bytes) bytes"
    }
}
