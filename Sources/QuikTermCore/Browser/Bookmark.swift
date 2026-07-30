import Foundation
import QuikTermControl

/// A bookmark for a browser tab. `url` is always token-free: a QuikTerm
/// peer token is split out into the Keychain before a bookmark is built
/// (see `PeerTokenURL` and `PeerTokenStore`), because a token left in a
/// bookmark is exactly what `Resources/remote/protocol.js` scrubs the URL
/// to prevent.
public struct Bookmark: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var url: String

    public init(id: UUID = UUID(), name: String, url: String) {
        self.id = id
        self.name = name
        self.url = url
    }
}

/// Persists bookmarks as pretty-printed JSON next to saved-tabs.json.
public final class BookmarkStore {
    private let url: URL

    public static var defaultURL: URL { QuikPaths.bookmarkStore() }

    public init(url: URL) {
        self.url = url
    }

    public func load() -> [Bookmark] {
        guard let data = try? Data(contentsOf: url),
              let marks = try? JSONDecoder().decode([Bookmark].self, from: data)
        else { return [] }
        return marks
    }

    public func save(_ bookmarks: [Bookmark]) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(bookmarks)
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("QuikTerm: bookmark save failed: \(error)")
        }
    }
}
