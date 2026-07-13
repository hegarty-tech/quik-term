import Foundation

/// Recursive snapshot of a tab's pane tree. `ratio` is the leading
/// pane's share of the split (0-1).
public indirect enum PaneLayoutSession: Codable, Equatable {
    case leaf(cwd: String, command: String?, zoom: Int?)
    case split(sideBySide: Bool, ratio: Double,
               first: PaneLayoutSession, second: PaneLayoutSession)

    public var firstCwd: String? {
        switch self {
        case .leaf(let cwd, _, _): return cwd
        case .split(_, _, let first, _): return first.firstCwd
        }
    }

    /// Leaf commands in depth-first order — matches the pane order
    /// produced when the layout is rebuilt.
    public var leafCommands: [String?] {
        switch self {
        case .leaf(_, let command, _): return [command]
        case .split(_, _, let first, let second):
            return first.leafCommands + second.leafCommands
        }
    }

    /// Leaf working directories in depth-first order.
    public var leafCwds: [String] {
        switch self {
        case .leaf(let cwd, _, _): return [cwd]
        case .split(_, _, let first, let second):
            return first.leafCwds + second.leafCwds
        }
    }

    /// Font-zoom steps per leaf, depth-first (0 = default size).
    public var leafZooms: [Int] {
        switch self {
        case .leaf(_, _, let zoom): return [zoom ?? 0]
        case .split(_, _, let first, let second):
            return first.leafZooms + second.leafZooms
        }
    }

    public var hasCommand: Bool {
        leafCommands.contains { $0 != nil }
    }

    public var hasZoom: Bool {
        leafZooms.contains { $0 != 0 }
    }

    public func mapCwd(_ transform: (String) -> String) -> PaneLayoutSession {
        switch self {
        case .leaf(let cwd, let command, let zoom):
            return .leaf(cwd: transform(cwd), command: command, zoom: zoom)
        case .split(let sideBySide, let ratio, let first, let second):
            return .split(sideBySide: sideBySide, ratio: ratio,
                          first: first.mapCwd(transform),
                          second: second.mapCwd(transform))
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
    public init(cwd: String, color: String? = nil,
                layout: PaneLayoutSession? = nil, name: String? = nil) {
        self.cwd = cwd
        self.color = color
        self.layout = layout
        self.name = name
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

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QuikTerm/session.json")
    }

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
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: url, options: .atomic)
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
