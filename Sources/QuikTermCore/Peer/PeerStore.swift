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

    /// The spelling two typed addresses must share to be the same machine.
    ///
    /// Deliberately narrow. It folds only the two differences that carry no
    /// meaning at all: a trailing slash (`https://studio:7677/` is the same
    /// endpoint as `https://studio:7677`, and a pasted "Copy Remote URL"
    /// carries one while a hand-typed address usually does not), and the case
    /// of the scheme and the authority, which DNS and RFC 3986 both say are
    /// case-insensitive.
    ///
    /// It leaves the **path** alone, because a path is case-sensitive: a peer
    /// behind a reverse proxy at `/QuikTerm/ws` is not the one at
    /// `/quikterm/ws`, and folding them would refuse a legitimate second peer
    /// as a duplicate — a worse failure than the duplicate row, because there
    /// would be no way to add the machine at all. It also leaves default
    /// ports alone (`:443` is not folded into nothing): that needs a table of
    /// scheme defaults to get right, and getting it wrong silently merges two
    /// addresses that are not the same.
    ///
    /// Pure and static so the duplicate check is unit-testable without a
    /// store, a file or AppKit.
    public static func normalizedOrigin(_ origin: String) -> String {
        var text = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let separator = text.range(of: "://") else {
            // Not an address this app would ever store — `peerAddress`
            // rejects a schemeless string before it reaches here. Folding the
            // whole thing is the least surprising answer for a caller that
            // hands one over anyway.
            return text.lowercased()
        }
        let scheme = text[..<separator.lowerBound].lowercased()
        let rest = text[separator.upperBound...]
        guard let pathStart = rest.firstIndex(of: "/") else {
            return scheme + "://" + rest.lowercased()
        }
        return scheme + "://" + rest[..<pathStart].lowercased() + rest[pathStart...]
    }

    /// The already-stored peer for this origin, if there is one. The check
    /// `add` deliberately does not do itself: a second entry for one machine
    /// is a UI question (which of the two rows is the live one?), so the
    /// answer belongs where the user can be told about it.
    public static func peer(matching origin: String, in peers: [Peer]) -> Peer? {
        let wanted = normalizedOrigin(origin)
        return peers.first { normalizedOrigin($0.origin) == wanted }
    }
}
