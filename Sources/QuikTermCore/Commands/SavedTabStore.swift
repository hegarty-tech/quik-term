import Foundation

/// A named tab snapshot: the full split layout with each pane's
/// directory, foreground command, and zoom. Opening one from the
/// palette rebuilds the tab exactly.
public struct SavedTab: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var layout: PaneLayoutSession
    public var color: String?

    public init(id: UUID = UUID(), name: String,
                layout: PaneLayoutSession, color: String? = nil) {
        self.id = id
        self.name = name
        self.layout = layout
        self.color = color
    }
}

/// Persists saved tabs as pretty-printed JSON next to commands.json.
public final class SavedTabStore {
    private let url: URL

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QuikTerm/saved-tabs.json")
    }

    public init(url: URL) {
        self.url = url
    }

    public func load() -> [SavedTab] {
        guard let data = try? Data(contentsOf: url),
              let tabs = try? JSONDecoder().decode([SavedTab].self, from: data)
        else { return [] }
        return tabs
    }

    public func save(_ tabs: [SavedTab]) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(tabs)
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("QuikTerm: saved-tab save failed: \(error)")
        }
    }
}
