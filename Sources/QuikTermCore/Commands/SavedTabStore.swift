import Foundation
import QuikTermControl

/// A named tab snapshot: the full split layout with each pane's
/// directory, foreground command, and zoom. Opening one from the
/// palette rebuilds the tab exactly.
///
/// A browser tab is one too. Saving a layout is how a user keeps a working
/// arrangement, and "the docs page next to this project" is such an
/// arrangement -- so ⌘⇧S behaves the same whichever kind of tab is in front,
/// and `browserURL` is what lets the saved artifact say which it was.
public struct SavedTab: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var layout: PaneLayoutSession
    public var color: String?
    /// Set for a browser tab; its URL, always token-free -- a peer token is
    /// re-fetched from the keychain on load and never written here. Nil for a
    /// terminal tab, and absent in files written before browser tabs could be
    /// saved, so existing `saved-tabs.json` decodes unchanged.
    ///
    /// Exactly mirrors `TabSession.browserURL`, including the rule that
    /// browser-ness is the key's *presence*: a never-navigated browser tab
    /// saves as `""`, not nil, or it would come back as a terminal at `$HOME`.
    public var browserURL: String?

    public init(id: UUID = UUID(), name: String,
                layout: PaneLayoutSession, color: String? = nil,
                browserURL: String? = nil) {
        self.id = id
        self.name = name
        self.layout = layout
        self.color = color
        self.browserURL = browserURL
    }
}

/// Persists saved tabs as pretty-printed JSON next to commands.json.
public final class SavedTabStore {
    private let url: URL

    public static var defaultURL: URL { QuikPaths.savedTabStore() }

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
