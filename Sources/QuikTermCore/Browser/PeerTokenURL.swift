import Foundation

/// Splitting a QuikTerm auth token out of a URL, and putting it back.
///
/// `Resources/remote/protocol.js` keeps the token in the URL fragment and
/// scrubs it on load precisely so it never reaches "the address bar, history,
/// iOS Safari's iCloud-synced open tabs, or any bookmark". Bookmarking a
/// remote QuikTerm therefore stores the bare URL and stashes the token in the
/// Keychain; navigation puts it back in memory only.
public enum PeerTokenURL {
    /// Exactly what `RemoteAuth.token()` mints: 32 random bytes rendered as
    /// lowercase hex. Deliberately exact — a looser pattern would eat
    /// ordinary anchors like `#installation`.
    static func isToken(_ fragment: String) -> Bool {
        // ASCII-only check: Unicode digits (U+0663, U+FF10, etc) must not match.
        fragment.count == 64 && fragment.allSatisfy {
            ("0"..."9").contains($0) || ("a"..."f").contains($0)
        }
    }

    /// The URL without its token, plus the token if there was one. A
    /// fragment that is not a token is left completely alone.
    public static func split(_ url: URL) -> (bare: URL, token: String?) {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let fragment = parts.fragment, isToken(fragment)
        else { return (url, nil) }
        parts.fragment = nil
        return (parts.url ?? url, fragment)
    }

    /// Reattaches a token as the fragment, for an in-memory navigation.
    public static func join(_ url: URL, token: String) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        parts.fragment = token
        return parts.url ?? url
    }

    /// Keychain account key for a peer: scheme, host and port, no path.
    public static func origin(of url: URL) -> String {
        guard let scheme = url.scheme, let host = url.host else {
            return url.absoluteString
        }
        if let port = url.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }
}
