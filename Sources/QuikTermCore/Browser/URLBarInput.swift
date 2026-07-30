import Foundation

/// Turns what someone types in the URL bar into a URL. Pure, so it is
/// testable without a web view.
public enum URLBarInput {
    public static func url(from typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.contains("://") { return URL(string: text) }
        // Loopback and bare-port hosts are dev servers, and QuikTerm's own
        // remote binds plain http on 127.0.0.1:7677, so do not force TLS.
        let host = text.split(separator: "/").first.map(String.init) ?? text
        let bareHost: String
        if host.hasPrefix("["), let end = host.firstIndex(of: "]") {
            // An IPv6 literal is bracketed in a URL ("[::1]:8443"), and
            // splitting it on ":" would leave nothing recognisable: dropping
            // empty subsequences turns "::1" into ["1"].
            bareHost = String(host[host.index(after: host.startIndex)..<end])
        } else {
            bareHost = host.split(separator: ":").first.map(String.init) ?? host
        }
        let isLocal = bareHost == "localhost" || bareHost == "127.0.0.1" || bareHost == "::1"
        return URL(string: "\(isLocal ? "http" : "https")://\(text)")
    }
}
