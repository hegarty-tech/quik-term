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

    /// `rename` — a pane's or a tab's title, written by the peer.
    static let rename = "rename"

    /// `set-color` — a pane's or a tab's colour.
    static let setColor = "set-color"

    /// `set-ratio` — where one of the peer's dividers sits.
    static let setRatio = "set-ratio"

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
        case rename: return "accept a rename"
        case setColor: return "accept a colour change"
        case setRatio: return "accept a divider move"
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

/// The shape of a file transfer on the wire, shared by the sending end
/// (`PeerFileSend`, on the peer) and the receiving end (`PeerFileFetch`, on
/// this Mac).
///
/// **Piece 2 (`fs-write`) is this run backwards** and reuses every constant
/// here: the same chunk framing, the same window, the same ids, with the
/// roles of the two ends swapped.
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

    /// "32 MB", "412 KB" — for the sentences a person reads.
    static func describe(bytes: Int) -> String {
        if bytes >= 1 << 20 {
            return String(format: "%.1f MB", Double(bytes) / Double(1 << 20))
        }
        if bytes >= 1 << 10 { return "\(bytes / (1 << 10)) KB" }
        return "\(bytes) bytes"
    }
}
