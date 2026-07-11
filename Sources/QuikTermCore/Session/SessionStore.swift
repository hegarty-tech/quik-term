import Foundation

public struct TabSession: Codable, Equatable {
    public var cwd: String
    public init(cwd: String) { self.cwd = cwd }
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
