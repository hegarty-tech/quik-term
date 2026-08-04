import Foundation
import QuikTermControl

/// A known peer -- another QuikTerm instance a remote tab can connect to.
/// `origin` is the peer's address (e.g. a `ws://` or `wss://` URL); its auth
/// token is never part of this type. A token is split out into the Keychain
/// before a peer is added (see `PeerTokenURL` and `KeychainPeerTokenStore`),
/// exactly the same split `Bookmark` makes for browser tabs -- a token here
/// is exactly what `Resources/remote/protocol.js` scrubs the URL to prevent.
public struct Peer: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var origin: String

    public init(id: UUID = UUID(), name: String, origin: String) {
        self.id = id
        self.name = name
        self.origin = origin
    }
}

/// Persists known peers as pretty-printed JSON, not `config.toml`:
/// `writeConfigBack()` does not preserve comments, so writing peers there
/// would eat the user's hand-written config. Same reasoning as
/// `BookmarkStore` and `SavedTabStore`.
public final class PeerStore {
    private let url: URL

    public static var defaultURL: URL { QuikPaths.peerStore() }

    public init(url: URL) {
        self.url = url
    }

    /// A missing file (first launch) or a corrupt one both load empty --
    /// neither should take the app down on launch.
    public func load() -> [Peer] {
        guard let data = try? Data(contentsOf: url),
              let peers = try? JSONDecoder().decode([Peer].self, from: data)
        else { return [] }
        return peers
    }

    public func save(_ peers: [Peer]) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(peers)
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("QuikTerm: peer save failed: \(error)")
        }
    }

    /// Appends a new peer and persists the full list, returning the peer as
    /// stored (with its generated `id`) so a caller can key a Keychain
    /// token write off it without a second load.
    @discardableResult
    public func add(name: String, origin: String) -> Peer {
        let peer = Peer(name: name, origin: origin)
        var peers = load()
        peers.append(peer)
        save(peers)
        return peer
    }

    /// Drops the peer with the given id and persists the result. A no-op
    /// (not an error) if no peer with that id exists.
    public func remove(id: UUID) {
        var peers = load()
        peers.removeAll { $0.id == id }
        save(peers)
    }
}
