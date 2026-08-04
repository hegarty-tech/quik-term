import Foundation

/// Wire protocol for the control socket: one JSON request line in, one
/// JSON response line out. AppKit-free so the CLI links only this target.
public enum ControlErrorCode: String, Codable {
    case badRequest = "bad_request"
    case notFound = "not_found"
    case paneBusy = "pane_busy"
    case waitTimeout = "wait_timeout"
    case ambiguous = "ambiguous"
}

public struct ControlArgs: Codable, Equatable {
    public var pane: String?
    public var tab: String?
    public var target: String?
    public var text: String?
    public var title: String?
    public var cwd: String?
    public var direction: String?
    public var name: String?
    public var wait: Bool?
    public var timeout: Double?
    public var history: Int?

    public init(pane: String? = nil, tab: String? = nil, target: String? = nil,
                text: String? = nil, title: String? = nil, cwd: String? = nil,
                direction: String? = nil, name: String? = nil, wait: Bool? = nil,
                timeout: Double? = nil, history: Int? = nil) {
        self.pane = pane; self.tab = tab; self.target = target
        self.text = text; self.title = title; self.cwd = cwd
        self.direction = direction; self.name = name; self.wait = wait
        self.timeout = timeout; self.history = history
    }
}

public struct ControlRequest: Codable, Equatable {
    public var v: Int
    public var cmd: String
    public var args: ControlArgs?

    public init(v: Int = 1, cmd: String, args: ControlArgs? = nil) {
        self.v = v; self.cmd = cmd; self.args = args
    }
}

public struct PaneInfo: Codable, Equatable {
    public var id: String
    public var name: String?
    public var pwd: String?
    public var busy: Bool
    public var focused: Bool
    public var width: Int
    public var height: Int
    /// This pane's own accent (a `TabColor` raw value), as the desktop's
    /// title strip draws it. Panes are coloured independently of their tab,
    /// so a remote client that accented every pane with the tab's colour
    /// showed one colour where the desktop showed two.
    public var color: String?
    /// The label the desktop's pane title strip shows: the user's custom
    /// title when set, else the cwd's basename, else "Terminal" (see
    /// `paneDisplayTitle`). Distinct from `name`, which stays nil unless
    /// the pane was explicitly named. Additive/optional.
    public var title: String?

    public init(id: String, name: String?, pwd: String?, busy: Bool,
                focused: Bool, width: Int, height: Int, title: String? = nil,
                color: String? = nil) {
        self.id = id; self.name = name; self.pwd = pwd; self.busy = busy
        self.focused = focused; self.width = width; self.height = height
        self.title = title; self.color = color
    }
}

public struct TabInfo: Codable, Equatable {
    public var id: String
    public var position: Int
    public var title: String
    public var active: Bool
    public var panes: [PaneInfo]
    /// Tab accent color name (see `TabColor`); additive/optional.
    public var color: String?
    /// The tab's live split-pane tree; nil (or a single `.leaf`) for an
    /// unsplit tab. Additive/optional.
    public var layout: LayoutNode?
    /// `"browser"` for a local browser tab, `"remote"` for a tab mirroring a
    /// peer QuikTerm, nil for an ordinary terminal tab. Additive/optional.
    /// `RemoteBroker` filters both kinds out of the payload entirely, so a
    /// remote client never sees this set; it exists for the local CLI
    /// (`quikterm list`) and for those filters to key on.
    public var kind: String?

    public static let browserKind = "browser"

    /// `"remote"` for a tab mirroring a peer QuikTerm. Filtered out of the
    /// remote payload for the same reason as `browserKind`, plus one of its
    /// own: relaying it would hand another machine's shells to anything
    /// holding this machine's token.
    public static let remoteKind = "remote"

    public init(id: String, position: Int, title: String, active: Bool, panes: [PaneInfo],
                color: String? = nil, layout: LayoutNode? = nil, kind: String? = nil) {
        self.id = id; self.position = position; self.title = title
        self.active = active; self.panes = panes
        self.color = color; self.layout = layout; self.kind = kind
    }
}

/// Recursive snapshot of a tab's live split-pane tree, for browser clients
/// to mirror the desktop layout. `ratio` is the leading (first) pane's
/// share of the split (0-1). Encoded with an explicit single-key container
/// (`{"leaf":{"pane":"%3"}}` / `{"split":{...}}`) rather than Swift's
/// default enum encoding, since the JS client parses this by hand.
public indirect enum LayoutNode: Equatable {
    case leaf(pane: String)
    case split(sideBySide: Bool, ratio: Double, first: LayoutNode, second: LayoutNode)
}

extension LayoutNode: Codable {
    private enum Key: String, CodingKey { case leaf, split }
    private struct Leaf: Codable { var pane: String }
    private struct Split: Codable {
        var sideBySide: Bool; var ratio: Double
        var first: LayoutNode; var second: LayoutNode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        if let leaf = try c.decodeIfPresent(Leaf.self, forKey: .leaf) {
            self = .leaf(pane: leaf.pane)
        } else {
            let s = try c.decode(Split.self, forKey: .split)
            self = .split(sideBySide: s.sideBySide, ratio: s.ratio,
                          first: s.first, second: s.second)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .leaf(let pane):
            try c.encode(Leaf(pane: pane), forKey: .leaf)
        case .split(let sideBySide, let ratio, let first, let second):
            try c.encode(Split(sideBySide: sideBySide, ratio: ratio,
                               first: first, second: second), forKey: .split)
        }
    }
}

/// One match for an ambiguous name — enough for a caller to retry by id.
public struct CandidateInfo: Codable, Equatable {
    public var id: String
    public var kind: String        // "pane" | "tab"
    public var tab: String?        // containing tab title; nil for tabs
    public var name: String

    public init(id: String, kind: String, tab: String?, name: String) {
        self.id = id; self.kind = kind; self.tab = tab; self.name = name
    }
}

public struct ControlData: Codable, Equatable {
    public var version: String?
    public var tabs: [TabInfo]?
    public var tab: String?
    public var pane: String?
    public var text: String?
    public var candidates: [CandidateInfo]?
    /// Whether the slide-out panel is on screen, after a `panel` command.
    /// Additive/optional.
    public var visible: Bool?
    /// A browser tab's current address, for `quikterm browser --url`.
    /// Additive/optional.
    public var url: String?

    public init(version: String? = nil, tabs: [TabInfo]? = nil,
                tab: String? = nil, pane: String? = nil, text: String? = nil,
                candidates: [CandidateInfo]? = nil, visible: Bool? = nil,
                url: String? = nil) {
        self.version = version; self.tabs = tabs; self.tab = tab
        self.pane = pane; self.text = text; self.candidates = candidates
        self.visible = visible; self.url = url
    }
}

public struct ControlResponse: Codable, Equatable {
    public var ok: Bool
    public var code: String?
    public var error: String?
    public var data: ControlData?

    public init(ok: Bool, code: String? = nil, error: String? = nil, data: ControlData? = nil) {
        self.ok = ok; self.code = code; self.error = error; self.data = data
    }

    public static func failure(_ code: ControlErrorCode, _ message: String) -> ControlResponse {
        ControlResponse(ok: false, code: code.rawValue, error: message)
    }
}

public enum ControlCodec {
    /// nil on malformed JSON or a missing/invalid `v` — callers answer
    /// with bad_request.
    public static func decodeRequest(_ line: String) -> ControlRequest? {
        try? JSONDecoder().decode(ControlRequest.self, from: Data(line.utf8))
    }

    /// Sorted keys so tests (and agents diffing output) see stable lines.
    public static func encode(_ response: ControlResponse) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(response) else {
            return #"{"error":"encoding failed","ok":false}"#
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Wire form of a request (CLI side).
    public static func encodeRequestLine(_ request: ControlRequest) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(request) else { return #"{"cmd":"ping","v":1}"# }
        return String(decoding: data, as: UTF8.self)
    }
}
