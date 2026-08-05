import Foundation
import QuikTermControl

/// JSON text frames on the remote WebSocket. Binary frames are terminal
/// data — a one-byte *channel* prefix followed by raw bytes, in both
/// directions — and never appear here. See `RemoteBinaryChannel`: channel
/// bytes `0...15` are pane streams, and the file-transfer channel is a
/// reserved byte outside that range.
enum RemoteClientMessage: Equatable {
    case auth(token: String)
    case list
    /// `gridPriority`: the client is asking to own the pane's grid even
    /// while the desktop panel is on screen — see `RemoteBroker`'s
    /// `applySuppression`. A native peer pane is a full-size desktop pane,
    /// not a phone, so it asks; a browser omits the field and doesn't.
    case attach(target: String?, streamId: UInt8, cols: UInt16, rows: UInt16,
                gridPriority: Bool)
    case detach(streamId: UInt8)
    case resize(streamId: UInt8, cols: UInt16, rows: UInt16)
    case createTab(cwd: String?)
    case closeTab(target: String)
    case paletteList
    case paletteRun(kind: String, id: String?, streamId: UInt8?, name: String?)
    case fsList(path: String?)
    case fsCd(streamId: UInt8, path: String)
    case fsOpen(path: String)
    /// Fetch a file's bytes from the machine at the other end. The answer is
    /// `fs-begin`, then chunks on `RemoteBinaryChannel.file`, then `fs-end` —
    /// or `fs-error` at any point. `transfer` is the requester's id for the
    /// whole exchange; see `RemoteFileTransfer.newTransferID`.
    case fsRead(transfer: UInt32, path: String)
    /// Push `size` bytes back to `path` on the machine at the other end — the
    /// user edited the local copy an `fs-read` produced. The chunks follow on
    /// `RemoteBinaryChannel.file`, exactly as for a read, and the peer paces
    /// them with `fs-ack` and answers `fs-end` / `fs-error`.
    ///
    /// **`expect` is the conflict rule and it is not optional in spirit**: it
    /// is what the file looked like when this Mac was handed it, and the peer
    /// refuses the write unless that is still what is there. It is optional
    /// only in the *type*, so a client that omits it is answered with a
    /// recoverable `fs-error` ("this build will not overwrite blind") instead
    /// of having its socket closed for a malformed message — see
    /// `RemoteBroker.Connection.startFileWrite`.
    case fsWrite(transfer: UInt32, path: String, size: Int, expect: PeerFileIdentity?)
    /// Hand `size` bytes to the machine at the other end and let **it** decide
    /// where they go — the user pasted or dropped a file into a mirrored pane
    /// and the path that gets typed has to be a path on that machine.
    ///
    /// `name` is a **basename only** (`report.pdf`), never a path: the receiver
    /// puts it in a directory of its own making, and the sender has no say in
    /// where. The answer is `fs-end` carrying the absolute `path` it landed at,
    /// which is the one thing that ever gets typed into the peer's shell.
    ///
    /// **Not `fs-write` with a "create" flag** — see `RemoteFeature.fsPut`: an
    /// `fs-write` is a promise about a file that already exists, and this is a
    /// verb that can only ever create.
    case fsPut(transfer: UInt32, name: String, size: Int)
    /// "I have taken delivery of `bytes` more of `transfer`." The sender's
    /// window is what keeps a large file from queueing ahead of the terminal
    /// bytes sharing this socket — see `PeerFileSend`.
    case fsAck(transfer: UInt32, bytes: Int)
    /// Stop `transfer` now. Idempotent, and unknown ids are ignored: a cancel
    /// racing the last chunk is ordinary, not an error.
    case fsCancel(transfer: UInt32)
    case split(streamId: UInt8, sideBySide: Bool)
    case rename(target: String, name: String)
    case setColor(target: String, color: String?)
    case setRatio(target: String, ratio: Double)

    /// A JSON value that is kept only if it is a string, and shrugged off
    /// otherwise. Deliberately scoped to `attach.gridPriority` and nothing
    /// else.
    ///
    /// A plain `String?` field would make `JSONDecoder` throw on
    /// `"gridPriority": true`, which takes the WHOLE `Raw` decode down;
    /// `decode` then returns nil and `handleText` answers
    /// `error{code:"protocol"}` and closes the connection. That breaks the
    /// protocol's additive contract — an unknown or mis-typed optional field
    /// must be ignorable, so a mixed-version peer pair degrades rather than
    /// dies. And `gridPriority` is exactly the field another implementation
    /// is most likely to guess as a boolean, because semantically that is
    /// what it is.
    ///
    /// NOT applied to `cols`/`rows`/`streamId`: those are required fields
    /// whose type has never moved, and rejecting the message is the right
    /// answer for them. A brand-new optional field is a different case, and
    /// this type exists so the two can differ without hand-writing
    /// `init(from:)` for all of `Raw`.
    private struct LenientJSONString: Codable, Equatable {
        let value: String?
        init(_ value: String?) { self.value = value }
        init(from decoder: Decoder) throws {
            // `try?` covers the container too: a JSON array or object under
            // this key must be shrugged off exactly like a bool, and nothing
            // here may throw for any input.
            value = try? decoder.singleValueContainer().decode(String.self)
        }
        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            if let value { try container.encode(value) } else { try container.encodeNil() }
        }
    }

    private struct Raw: Codable {
        var type: String
        var token: String?
        var target: String?
        /// Deliberately `Int`, not `UInt8`: a peer-supplied `300` or `-1`
        /// would make `JSONDecoder` throw on a `UInt8` field and take the
        /// whole message down as "malformed JSON", which is a different
        /// (and more confusing) error than "that stream id is out of
        /// range". Decoding wide and range-checking in `streamId(_:)` keeps
        /// the rejection explicit — and, since the conversion happens after
        /// the check, it can never trap.
        var streamId: Int?
        var cols: UInt16?
        var rows: UInt16?
        /// Deliberately a `String`, not a `Bool`, so a later build can add
        /// priority tiers ("client-strong", …) without another field. Only
        /// `"client"` grants priority here; anything else — a future tier
        /// this build doesn't know, or the field being absent entirely —
        /// decodes as non-priority, which is today's behaviour. That is what
        /// keeps the addition additive: an older client that never sends it
        /// keeps working against a newer peer.
        ///
        /// `LenientJSONString`, not a plain `String?`, so a *wrong-typed*
        /// value degrades instead of breaking — see that type.
        var gridPriority: LenientJSONString?
        var cwd: String?
        var kind: String?
        var id: String?
        var name: String?
        var path: String?
        var sideBySide: Bool?
        var color: String?
        var ratio: Double?
        /// A file transfer's id. Deliberately `Int`, not `UInt32`, and
        /// deliberately not reusing `id` (which is a palette entry's string):
        /// the same reasoning as `streamId` above — a peer-supplied `-1` or
        /// `1e30` must be rejected as "that is not a transfer id", not take
        /// the whole message down as malformed JSON.
        var transfer: Int?
        /// Bytes acknowledged. `Int` for the same reason, and range-checked in
        /// `byteCount(_:)`.
        var bytes: Int?
        /// How many bytes an `fs-write` is about to send.
        var size: Int?
        /// The size and SHA-256 the writer believes the peer's file still has
        /// — see `PeerFileIdentity`. Two fields rather than a nested object so
        /// this `Raw` stays the flat bag every other message uses, and so a
        /// half-present expectation (one field, not the other) decodes as *no*
        /// expectation rather than as a malformed message.
        var expectSize: Int?
        var expectDigest: String?
    }

    /// Grid dimensions arrive from an authenticated but still remote peer
    /// and go straight to `PtySession.setRemoteGrid` -> `TIOCSWINSZ`. A 0x0
    /// grid makes every curses app's layout arithmetic divide into nothing,
    /// and 65535x65535 asks the terminal for a four-gigacell screen.
    /// Clamped here, at the single decode boundary, so no message path can
    /// skip it.
    static func clampGrid(_ value: UInt16) -> UInt16 { min(max(value, 1), 1000) }

    /// The only `attach.gridPriority` value this build recognises (see
    /// `Raw.gridPriority`). "the client's own grid wins", as opposed to any
    /// tier a later build might name.
    static let gridPriorityClient = "client"

    /// Streams are per-connection and capped at `maxStreams`, so a valid id
    /// is `0...15`. Anything else — missing, negative, or past the cap — is
    /// nil here, which the caller turns into `error{code:"protocol"}` and a
    /// close.
    static func streamId(_ raw: Int?) -> UInt8? {
        guard let raw, raw >= 0, raw < RemoteBroker.maxStreams else { return nil }
        return UInt8(raw)
    }

    /// A transfer id is any 32-bit value except 0, which is reserved for "no
    /// transfer" so a field left at its zero default can never name one.
    /// Out-of-range is nil here, which the caller turns into
    /// `error{code:"protocol"}` — exactly like `streamId`, and for the same
    /// reason: the two ends no longer agree on what the message means.
    static func transferId(_ raw: Int?) -> UInt32? {
        guard let raw, raw > 0, raw <= Int(UInt32.max) else { return nil }
        return UInt32(raw)
    }

    /// A non-negative byte count that cannot overflow anything downstream.
    static func byteCount(_ raw: Int?) -> Int? {
        guard let raw, raw >= 0, raw <= RemoteFileTransfer.maxFileBytes else { return nil }
        return raw
    }

    /// The two `expect*` fields as one value, or nil when either is missing or
    /// not something we could have produced.
    ///
    /// **Nil is not a decode failure**, deliberately: an absent or unusable
    /// expectation is a message the receiver should *refuse with a reason*,
    /// not one that should close the socket. Getting that backwards would turn
    /// "I will not overwrite blind" into a dropped connection and a flapping
    /// mirror.
    static func identity(size: Int?, digest: String?) -> PeerFileIdentity? {
        guard let size = byteCount(size), let digest,
              PeerFileIdentity.isWellFormedDigest(digest) else { return nil }
        return PeerFileIdentity(size: size, digest: digest)
    }

    static func decode(_ text: String) -> RemoteClientMessage? {
        guard let raw = try? JSONDecoder()
            .decode(Raw.self, from: Data(text.utf8)) else { return nil }
        switch raw.type {
        case "auth":
            guard let token = raw.token else { return nil }
            return .auth(token: token)
        case "list": return .list
        case "attach":
            guard let streamId = streamId(raw.streamId),
                  let cols = raw.cols, let rows = raw.rows else { return nil }
            return .attach(target: raw.target, streamId: streamId,
                           cols: clampGrid(cols), rows: clampGrid(rows),
                           gridPriority: raw.gridPriority?.value == Self.gridPriorityClient)
        case "detach":
            guard let streamId = streamId(raw.streamId) else { return nil }
            return .detach(streamId: streamId)
        case "resize":
            guard let streamId = streamId(raw.streamId),
                  let cols = raw.cols, let rows = raw.rows else { return nil }
            return .resize(streamId: streamId,
                           cols: clampGrid(cols), rows: clampGrid(rows))
        case "create-tab": return .createTab(cwd: raw.cwd)
        case "close-tab":
            guard let target = raw.target else { return nil }
            return .closeTab(target: target)
        case "palette-list": return .paletteList
        case "palette-run":
            guard let kind = raw.kind else { return nil }
            // The field is optional (only `kind:"command"` needs a target
            // pane), but a *present* id still has to be in range — an
            // out-of-range one is a protocol violation, not "unspecified".
            var target: UInt8?
            if raw.streamId != nil {
                guard let streamId = streamId(raw.streamId) else { return nil }
                target = streamId
            }
            return .paletteRun(kind: kind, id: raw.id, streamId: target, name: raw.name)
        case "fs-list": return .fsList(path: raw.path)
        case "fs-cd":
            guard let streamId = streamId(raw.streamId),
                  let path = raw.path else { return nil }
            return .fsCd(streamId: streamId, path: path)
        case "fs-open":
            guard let path = raw.path else { return nil }
            return .fsOpen(path: path)
        case "fs-read":
            guard let transfer = transferId(raw.transfer),
                  let path = raw.path else { return nil }
            return .fsRead(transfer: transfer, path: path)
        case "fs-write":
            guard let transfer = transferId(raw.transfer),
                  let path = raw.path,
                  let size = byteCount(raw.size) else { return nil }
            return .fsWrite(transfer: transfer, path: path, size: size,
                            expect: identity(size: raw.expectSize,
                                             digest: raw.expectDigest))
        case "fs-put":
            guard let transfer = transferId(raw.transfer),
                  let name = raw.name,
                  let size = byteCount(raw.size) else { return nil }
            return .fsPut(transfer: transfer, name: name, size: size)
        case "fs-ack":
            guard let transfer = transferId(raw.transfer),
                  let bytes = byteCount(raw.bytes) else { return nil }
            return .fsAck(transfer: transfer, bytes: bytes)
        case "fs-cancel":
            guard let transfer = transferId(raw.transfer) else { return nil }
            return .fsCancel(transfer: transfer)
        case "split":
            guard let streamId = streamId(raw.streamId),
                  let sideBySide = raw.sideBySide else { return nil }
            return .split(streamId: streamId, sideBySide: sideBySide)
        case "rename":
            guard let target = raw.target, let name = raw.name else { return nil }
            return .rename(target: target, name: name)
        case "set-color":
            guard let target = raw.target else { return nil }
            return .setColor(target: target, color: raw.color)
        case "set-ratio":
            guard let target = raw.target, let ratio = raw.ratio else { return nil }
            return .setRatio(target: target, ratio: ratio)
        default: return nil
        }
    }

    /// The mirror of `decode`. Exists so the peer client (`Peer/PeerClient`)
    /// and the browser client speak byte-identical wire messages — one
    /// encoder means a protocol change cannot land on one and not the other.
    func encoded() -> String {
        var raw = Raw(type: "")
        switch self {
        case .auth(let token):
            raw.type = "auth"; raw.token = token
        case .list:
            raw.type = "list"
        case .attach(let target, let streamId, let cols, let rows, let gridPriority):
            raw.type = "attach"; raw.target = target
            raw.streamId = Int(streamId); raw.cols = cols; raw.rows = rows
            // Omitted, not `"none"`, when there is no claim: a non-priority
            // attach stays byte-identical to what every build before this
            // one put on the wire.
            raw.gridPriority = gridPriority ? LenientJSONString(Self.gridPriorityClient) : nil
        case .detach(let streamId):
            raw.type = "detach"; raw.streamId = Int(streamId)
        case .resize(let streamId, let cols, let rows):
            raw.type = "resize"; raw.streamId = Int(streamId)
            raw.cols = cols; raw.rows = rows
        case .createTab(let cwd):
            raw.type = "create-tab"; raw.cwd = cwd
        case .closeTab(let target):
            raw.type = "close-tab"; raw.target = target
        case .paletteList:
            raw.type = "palette-list"
        case .paletteRun(let kind, let id, let streamId, let name):
            raw.type = "palette-run"; raw.kind = kind; raw.id = id
            raw.streamId = streamId.map(Int.init); raw.name = name
        case .fsList(let path):
            raw.type = "fs-list"; raw.path = path
        case .fsCd(let streamId, let path):
            raw.type = "fs-cd"; raw.streamId = Int(streamId); raw.path = path
        case .fsOpen(let path):
            raw.type = "fs-open"; raw.path = path
        case .fsRead(let transfer, let path):
            raw.type = "fs-read"; raw.transfer = Int(transfer); raw.path = path
        case .fsWrite(let transfer, let path, let size, let expect):
            raw.type = "fs-write"; raw.transfer = Int(transfer); raw.path = path
            raw.size = size
            raw.expectSize = expect?.size; raw.expectDigest = expect?.digest
        case .fsPut(let transfer, let name, let size):
            raw.type = "fs-put"; raw.transfer = Int(transfer); raw.name = name
            raw.size = size
        case .fsAck(let transfer, let bytes):
            raw.type = "fs-ack"; raw.transfer = Int(transfer); raw.bytes = bytes
        case .fsCancel(let transfer):
            raw.type = "fs-cancel"; raw.transfer = Int(transfer)
        case .split(let streamId, let sideBySide):
            raw.type = "split"; raw.streamId = Int(streamId)
            raw.sideBySide = sideBySide
        case .rename(let target, let name):
            raw.type = "rename"; raw.target = target; raw.name = name
        case .setColor(let target, let color):
            raw.type = "set-color"; raw.target = target; raw.color = color
        case .setRatio(let target, let ratio):
            raw.type = "set-ratio"; raw.target = target; raw.ratio = ratio
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(raw) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// One palette row as the browser renders it. `color` is only set for
/// saved tabs (the `TabColor` raw value).
struct PaletteEntryInfo: Codable, Equatable {
    var id: String
    var name: String
    var detail: String
    var color: String?
    /// Whether this row is a saved *browser* tab. The mirror of `TabInfo.kind`
    /// for the palette: the producer marks the row and `RemoteBroker` filters
    /// on it, so the desktop keeps full visibility while the wire does not.
    ///
    /// Deliberately absent from `CodingKeys`, unlike `TabInfo.kind`, which the
    /// local CLI has a use for. Nothing off-machine has any use for this one,
    /// and leaving it unencodable means forgetting the filter could never turn
    /// it into a wire field.
    var browser: Bool = false

    private enum CodingKeys: String, CodingKey { case id, name, detail, color }
}

struct PalettePayload: Codable, Equatable {
    var commands: [PaletteEntryInfo]
    var savedTabs: [PaletteEntryInfo]
    var actions: [PaletteEntryInfo]
}

struct FsEntry: Codable, Equatable {
    var name: String
    var dir: Bool
}

struct FsListing: Codable, Equatable {
    var path: String
    /// Absent at the filesystem root.
    var parent: String?
    var entries: [FsEntry]
}

enum RemoteServerMessage: Equatable {
    /// `leaderKey` is the client's configured prefix key (`[remote]
    /// leader_key`), shipped in the first frame so the browser binds the
    /// same chord the desktop's config names.
    ///
    /// `features` names the optional verbs this build answers (see
    /// `RemoteFeature`). It is how a verb is added **additively**: an older
    /// peer's `decode` answers `nil` for a message type it has never heard of,
    /// and `RemoteBroker.Connection.handleText` treats that as a protocol
    /// violation and *closes the socket* — so a new verb must never be sent
    /// speculatively. The client asks only for what this list advertises, and
    /// an older peer (which sends no list at all) degrades to a visible "that
    /// Mac's QuikTerm is too old" rather than a dropped connection.
    ///
    /// Deliberately a list rather than a bumped `version`: the browser client
    /// (`Resources/remote/protocol.js`) refuses any version that is not
    /// exactly its own, so bumping it would turn every page left open across
    /// an app update into a fatal error for a feature browsers do not have.
    case hello(version: Int, leaderKey: String, features: [String])
    case authed
    /// `edge` is the desktop panel's screen edge, so the client can place
    /// its tab strip the way the desktop does.
    case sessions([TabInfo], edge: String?)
    case attached(target: String, streamId: UInt8)
    case exited(streamId: UInt8)
    case palette(PalettePayload)
    case fsListing(FsListing)
    /// A file transfer is starting: `size` bytes of `path` follow, as chunks
    /// on `RemoteBinaryChannel.file`.
    case fsBegin(transfer: UInt32, path: String, size: Int)
    /// "I have taken delivery of `bytes` more of `transfer`" — the mirror of
    /// the client message of the same name, for the `fs-write` direction.
    ///
    /// The same window, and the same reason for it: an edited file pushed back
    /// at the wire would sit in front of every mirrored pane's next keystroke
    /// echo on the same socket.
    case fsAck(transfer: UInt32, bytes: Int)
    /// `transfer` is over and it worked.
    ///
    /// For a **read** that means every byte has been sent, and `identity` is
    /// what those bytes hash to — which the receiver keeps, because it is
    /// exactly what a later `fs-write` must claim to be replacing (see
    /// `PeerFileIdentity`). For a **write** it means the bytes are installed at
    /// the path, and `identity` is what now sits there — so the next save from
    /// the same editor has a current expectation and does not conflict with
    /// its own previous one.
    ///
    /// `identity` is optional for exactly one reason: an older build's `fs-end`
    /// carries no such fields, and a missing one must decode as "it did not
    /// say" rather than take the message down.
    ///
    /// `path` is where the bytes landed, and it is present only for an
    /// **`fs-put`** — the one direction where the *receiver* chose the
    /// destination. For a read or a write the sender already named the path, so
    /// echoing it would be noise. It is what a paste into a mirrored pane types,
    /// and nothing else may be typed in its place: a `fs-end` that carries no
    /// path for a put is a put whose destination this Mac does not know, which
    /// is refused rather than guessed (see `PeerFileDrop`).
    case fsEnd(transfer: UInt32, identity: PeerFileIdentity?, path: String?)
    /// `transfer` failed, and no further bytes will arrive for it.
    ///
    /// Deliberately **not** `error{code:"fs"}`: that message carries no
    /// transfer id, and `RemoteTabHost` already consumes a `code:"fs"` error
    /// as the answer to an in-flight `fs-list` — so a failed fetch would
    /// silently fail whatever directory listing happened to be pending.
    case fsError(transfer: UInt32, message: String)
    case error(code: String, message: String)

    /// Every payload is flattened onto the message rather than nested under
    /// an envelope key, matching `attached {target, streamId}` and the rest
    /// of the protocol — the client reads `msg.entries`, not
    /// `msg.listing.entries`. Optionals are omitted by the synthesized
    /// `encodeIfPresent`, so each message carries only its own fields.
    private struct Raw: Codable {
        var type: String
        var version: Int?
        var leaderKey: String?
        var features: [String]?
        var transfer: Int?
        var size: Int?
        /// SHA-256 of what a completed transfer's bytes are, hex. See
        /// `PeerFileIdentity`.
        var digest: String?
        var bytes: Int?
        var edge: String?
        var tabs: [TabInfo]?
        var target: String?
        var streamId: UInt8?
        var commands: [PaletteEntryInfo]?
        var savedTabs: [PaletteEntryInfo]?
        var actions: [PaletteEntryInfo]?
        var path: String?
        var parent: String?
        var entries: [FsEntry]?
        var code: String?
        var message: String?
    }

    /// The mirror of `encoded()`, for the peer client. Unknown types answer
    /// nil rather than throwing: a newer peer may send a message this build
    /// has never heard of, and ignoring it is the additive-protocol
    /// contract, not an error.
    static func decode(_ text: String) -> RemoteServerMessage? {
        guard let raw = try? JSONDecoder()
            .decode(Raw.self, from: Data(text.utf8)) else { return nil }
        switch raw.type {
        case "hello":
            // A missing `features` is an older peer, not a malformed message:
            // absent means "nothing optional", which is exactly what every
            // build before this one could do.
            return .hello(version: raw.version ?? 0, leaderKey: raw.leaderKey ?? "",
                          features: raw.features ?? [])
        case "authed": return .authed
        case "sessions": return .sessions(raw.tabs ?? [], edge: raw.edge)
        case "attached":
            guard let target = raw.target, let streamId = raw.streamId else { return nil }
            return .attached(target: target, streamId: streamId)
        case "exited":
            guard let streamId = raw.streamId else { return nil }
            return .exited(streamId: streamId)
        case "palette":
            return .palette(PalettePayload(commands: raw.commands ?? [],
                                           savedTabs: raw.savedTabs ?? [],
                                           actions: raw.actions ?? []))
        case "fs-listing":
            guard let path = raw.path else { return nil }
            return .fsListing(FsListing(path: path, parent: raw.parent,
                                        entries: raw.entries ?? []))
        case "fs-begin":
            guard let transfer = RemoteClientMessage.transferId(raw.transfer),
                  let path = raw.path,
                  let size = RemoteClientMessage.byteCount(raw.size) else { return nil }
            return .fsBegin(transfer: transfer, path: path, size: size)
        case "fs-ack":
            guard let transfer = RemoteClientMessage.transferId(raw.transfer),
                  let bytes = RemoteClientMessage.byteCount(raw.bytes) else { return nil }
            return .fsAck(transfer: transfer, bytes: bytes)
        case "fs-end":
            guard let transfer = RemoteClientMessage.transferId(raw.transfer) else { return nil }
            return .fsEnd(transfer: transfer,
                          identity: RemoteClientMessage.identity(size: raw.size,
                                                                 digest: raw.digest),
                          path: raw.path)
        case "fs-error":
            guard let transfer = RemoteClientMessage.transferId(raw.transfer) else { return nil }
            return .fsError(transfer: transfer, message: raw.message ?? "")
        case "error":
            return .error(code: raw.code ?? "", message: raw.message ?? "")
        default: return nil
        }
    }

    func encoded() -> String {
        let raw: Raw
        switch self {
        case .hello(let version, let leaderKey, let features):
            // Omitted when empty, so a build with nothing optional to offer
            // stays byte-identical to every build before this one.
            raw = Raw(type: "hello", version: version, leaderKey: leaderKey,
                      features: features.isEmpty ? nil : features)
        case .authed: raw = Raw(type: "authed")
        case .sessions(let tabs, let edge):
            raw = Raw(type: "sessions", edge: edge, tabs: tabs)
        case .attached(let target, let streamId):
            raw = Raw(type: "attached", target: target, streamId: streamId)
        case .exited(let streamId): raw = Raw(type: "exited", streamId: streamId)
        case .palette(let payload):
            raw = Raw(type: "palette", commands: payload.commands,
                      savedTabs: payload.savedTabs, actions: payload.actions)
        case .fsListing(let listing):
            raw = Raw(type: "fs-listing", path: listing.path,
                      parent: listing.parent, entries: listing.entries)
        case .fsBegin(let transfer, let path, let size):
            raw = Raw(type: "fs-begin", transfer: Int(transfer), size: size, path: path)
        case .fsAck(let transfer, let bytes):
            raw = Raw(type: "fs-ack", transfer: Int(transfer), bytes: bytes)
        case .fsEnd(let transfer, let identity, let path):
            raw = Raw(type: "fs-end", transfer: Int(transfer),
                      size: identity?.size, digest: identity?.digest, path: path)
        case .fsError(let transfer, let message):
            raw = Raw(type: "fs-error", transfer: Int(transfer), message: message)
        case .error(let code, let message):
            raw = Raw(type: "error", code: code, message: message)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(raw) else {
            return #"{"code":"encode","message":"encoding failed","type":"error"}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}
