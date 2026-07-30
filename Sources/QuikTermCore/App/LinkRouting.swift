import Foundation

/// Where a link clicked in a terminal should open.
public enum LinkDestination: Equatable {
    /// A browser tab inside QuikTerm.
    case browserTab
    /// The user's `[open_with]` override, else the system default app.
    case external
}

/// Deciding where a terminal link opens, as a pure function so every branch
/// is testable without a terminal, a web view or a running app.
public enum LinkRouting {
    public static func destination(
        for url: URL,
        openInBrowserTab: Bool,
        openWith: [String: String],
        isOwnRemote: (URL) -> Bool
    ) -> LinkDestination {
        guard let scheme = url.scheme?.lowercased() else { return .external }
        // An explicit per-scheme mapping is a deliberate instruction and
        // outranks the general setting.
        if openWith[scheme] != nil { return .external }
        guard openInBrowserTab, scheme == "http" || scheme == "https" else {
            return .external
        }
        // A browser tab would only show the refusal page. The default
        // browser is where opening your own remote client actually works.
        if isOwnRemote(url) { return .external }
        return .browserTab
    }
}
