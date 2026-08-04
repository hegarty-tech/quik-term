import Foundation
import QuikTermControl

/// JSON text frames on the remote WebSocket. Binary frames are terminal
/// data — a one-byte stream-id prefix followed by raw bytes, in both
/// directions — and never appear here.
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
    case hello(version: Int, leaderKey: String)
    case authed
    /// `edge` is the desktop panel's screen edge, so the client can place
    /// its tab strip the way the desktop does.
    case sessions([TabInfo], edge: String?)
    case attached(target: String, streamId: UInt8)
    case exited(streamId: UInt8)
    case palette(PalettePayload)
    case fsListing(FsListing)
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
            return .hello(version: raw.version ?? 0, leaderKey: raw.leaderKey ?? "")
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
        case "error":
            return .error(code: raw.code ?? "", message: raw.message ?? "")
        default: return nil
        }
    }

    func encoded() -> String {
        let raw: Raw
        switch self {
        case .hello(let version, let leaderKey):
            raw = Raw(type: "hello", version: version, leaderKey: leaderKey)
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
