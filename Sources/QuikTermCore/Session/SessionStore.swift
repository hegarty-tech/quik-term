import Foundation
import QuikTermControl

/// Recursive snapshot of a tab's pane tree. `ratio` is the leading
/// pane's share of the split (0-1).
public indirect enum PaneLayoutSession: Equatable {
    case leaf(cwd: String, command: String?, zoom: Int?, title: String?, color: String?)
    case split(sideBySide: Bool, ratio: Double,
               first: PaneLayoutSession, second: PaneLayoutSession)

    public var firstCwd: String? {
        switch self {
        case .leaf(let cwd, _, _, _, _): return cwd
        case .split(_, _, let first, _): return first.firstCwd
        }
    }

    /// Leaf commands in depth-first order — matches the pane order
    /// produced when the layout is rebuilt.
    public var leafCommands: [String?] {
        switch self {
        case .leaf(_, let command, _, _, _): return [command]
        case .split(_, _, let first, let second):
            return first.leafCommands + second.leafCommands
        }
    }

    /// Leaf working directories in depth-first order.
    public var leafCwds: [String] {
        switch self {
        case .leaf(let cwd, _, _, _, _): return [cwd]
        case .split(_, _, let first, let second):
            return first.leafCwds + second.leafCwds
        }
    }

    /// Font-zoom steps per leaf, depth-first (0 = default size).
    public var leafZooms: [Int] {
        switch self {
        case .leaf(_, _, let zoom, _, _): return [zoom ?? 0]
        case .split(_, _, let first, let second):
            return first.leafZooms + second.leafZooms
        }
    }

    /// Custom leaf titles in depth-first order.
    public var leafTitles: [String?] {
        switch self {
        case .leaf(_, _, _, let title, _): return [title]
        case .split(_, _, let first, let second):
            return first.leafTitles + second.leafTitles
        }
    }

    /// Custom leaf colors in depth-first order.
    public var leafColors: [String?] {
        switch self {
        case .leaf(_, _, _, _, let color): return [color]
        case .split(_, _, let first, let second):
            return first.leafColors + second.leafColors
        }
    }

    public var hasCommand: Bool {
        leafCommands.contains { $0 != nil }
    }

    public var hasZoom: Bool {
        leafZooms.contains { $0 != 0 }
    }

    public var hasTitle: Bool {
        switch self {
        case .leaf(_, _, _, let title, _): return title != nil
        case .split(_, _, let first, let second): return first.hasTitle || second.hasTitle
        }
    }

    public var hasColor: Bool {
        switch self {
        case .leaf(_, _, _, _, let color): return color != nil
        case .split(_, _, let first, let second): return first.hasColor || second.hasColor
        }
    }

    public func mapCwd(_ transform: (String) -> String) -> PaneLayoutSession {
        switch self {
        case .leaf(let cwd, let command, let zoom, let title, let color):
            return .leaf(cwd: transform(cwd), command: command, zoom: zoom,
                        title: title, color: color)
        case .split(let sideBySide, let ratio, let first, let second):
            return .split(sideBySide: sideBySide, ratio: ratio,
                          first: first.mapCwd(transform),
                          second: second.mapCwd(transform))
        }
    }
}

extension PaneLayoutSession: Codable {
    private enum Key: String, CodingKey { case leaf, split }
    private struct Leaf: Codable {
        var cwd: String; var command: String?; var zoom: Int?
        var title: String?; var color: String?
    }
    private struct Split: Codable {
        var sideBySide: Bool; var ratio: Double
        var first: PaneLayoutSession; var second: PaneLayoutSession
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        if let leaf = try c.decodeIfPresent(Leaf.self, forKey: .leaf) {
            self = .leaf(cwd: leaf.cwd, command: leaf.command, zoom: leaf.zoom,
                         title: leaf.title, color: leaf.color)
        } else {
            let s = try c.decode(Split.self, forKey: .split)
            self = .split(sideBySide: s.sideBySide, ratio: s.ratio,
                          first: s.first, second: s.second)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .leaf(let cwd, let command, let zoom, let title, let color):
            try c.encode(Leaf(cwd: cwd, command: command, zoom: zoom,
                              title: title, color: color), forKey: .leaf)
        case .split(let sideBySide, let ratio, let first, let second):
            try c.encode(Split(sideBySide: sideBySide, ratio: ratio,
                              first: first, second: second), forKey: .split)
        }
    }
}

public struct TabSession: Codable, Equatable {
    public var cwd: String
    public var color: String?
    /// Split tree; nil for a plain single-pane tab (and in old files).
    public var layout: PaneLayoutSession?
    /// User-chosen tab name (saved tabs); nil shows the directory.
    public var name: String?
    /// Set for a browser tab; its URL, always token-free -- a peer token is
    /// re-fetched from the keychain on load and never written here. Nil for a
    /// terminal tab, and absent in files written before browser tabs, so old
    /// sessions decode unchanged.
    public var browserURL: String?
    /// Set for a tab mirroring a peer QuikTerm: which peer (a `Peer.id`), and
    /// which of that peer's tabs.
    ///
    /// **Never a token.** The peer's token is re-fetched from the Keychain on
    /// load, keyed by the peer's origin — the same rule `browserURL` records
    /// above, and the reason `KeychainPeerTokenStore` uses `ThisDeviceOnly`
    /// accessibility: a token written here would leave the Keychain's
    /// protection for a plain file in `~/.config`.
    ///
    /// **`peerTabID` is matched by id alone on restore**, never by title —
    /// see `AppDelegate.restoreMirroredTab`.
    ///
    /// Nil for terminal and browser tabs, and absent in files written before
    /// mirrored tabs, so old sessions decode unchanged.
    public var peerID: String?
    public var peerTabID: String?
    public init(cwd: String, color: String? = nil,
                layout: PaneLayoutSession? = nil, name: String? = nil,
                browserURL: String? = nil,
                peerID: String? = nil, peerTabID: String? = nil) {
        self.cwd = cwd
        self.color = color
        self.layout = layout
        self.name = name
        self.browserURL = browserURL
        self.peerID = peerID
        self.peerTabID = peerTabID
    }
}

public struct SessionState: Codable, Equatable {
    public var tabs: [TabSession] = []
    public var activeTabIndex: Int = 0
    public var horizontalThickness: Double = 450
    public var verticalThickness: Double = 650

    public static let `default` = SessionState()
}

public final class SessionStore {
    private let url: URL
    private let debounceInterval: TimeInterval
    private var pendingWork: DispatchWorkItem?
    /// Bytes of the last successful write. The save heartbeat calls
    /// `saveNow` every 5s with a snapshot that is almost always identical
    /// to the previous one; matching bytes skip the atomic
    /// temp-file-and-rename entirely. Deliberate consequence: a session
    /// file deleted out from under a running app is not resurrected until
    /// the state actually changes — the heartbeat's job is crash recovery,
    /// not fighting the user for the file.
    private var lastWritten: Data?

    public static var defaultURL: URL { QuikPaths.sessionStore() }

    public init(url: URL, debounceInterval: TimeInterval = 1.0) {
        self.url = url
        self.debounceInterval = debounceInterval
    }

    public func load() -> SessionState {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(SessionState.self, from: data)
        else { return .default }
        return state
    }

    public func saveNow(_ state: SessionState) {
        pendingWork?.cancel()
        pendingWork = nil
        do {
            // `.sortedKeys` is what makes the memo comparison work at all:
            // JSONEncoder's default key order differs between encodes of
            // the same value, so identical states produced different bytes
            // and the guard below never fired.
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(state)
            guard data != lastWritten else { return }
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            // Only after the write succeeds: a failed save must stay
            // eligible for retry on the next heartbeat.
            lastWritten = data
        } catch {
            NSLog("QuikTerm: session save failed: \(error)")
        }
    }

    public func scheduleSave(_ state: SessionState) {
        pendingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow(state) }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    public static func validatedCwd(
        _ path: String?, fileManager: FileManager = .default
    ) -> String {
        guard let path, !path.isEmpty else { return NSHomeDirectory() }
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            return path
        }
        return NSHomeDirectory()
    }
}
