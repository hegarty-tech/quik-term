import Foundation
import QuikTermControl
import TOMLKit

public enum Edge: String, CaseIterable, Codable {
    case top, bottom, left, right
    public var isHorizontal: Bool { self == .top || self == .bottom }
}

public enum ScreenChoice: Equatable {
    case main
    case mouse
    /// A physical display, named as macOS reports it (`NSScreen.localizedName`).
    case named(String)

    /// `main` and `mouse` are reserved words; any other non-empty string names
    /// a display. A name that is not currently attached is deliberately legal —
    /// the config has to be editable while undocked — so it resolves to the
    /// main display rather than failing to load. The cost is that a typo'd
    /// name fails quietly instead of being caught here.
    public init?(configValue: String) {
        switch configValue {
        case "main": self = .main
        case "mouse": self = .mouse
        case "": return nil
        default: self = .named(configValue)
        }
    }

    public var configValue: String {
        switch self {
        case .main: return "main"
        case .mouse: return "mouse"
        case .named(let name): return name
        }
    }
}

public enum ConfigError: Error, CustomStringConvertible {
    case invalidValue(key: String, value: String)
    public var description: String {
        switch self {
        case .invalidValue(let key, let value):
            return "invalid value \"\(value)\" for \"\(key)\""
        }
    }
}

public struct RemoteConfig: Equatable {
    /// Who owns the pty's grid while a remote client is attached.
    ///
    /// QuikTerm is a quake-style panel that spends most of its life hidden,
    /// so the default lets the remote reflow the terminals only while the
    /// user cannot see them: attaching from an iPad must not reflow the
    /// panes on the desk.
    public enum ResizePolicy: String, Equatable {
        /// Remote owns the grid while the panel is hidden; the local grid is
        /// restored the instant the panel appears.
        case hiddenOnly = "hidden_only"
        /// The local grid always wins; a remote client letterboxes itself.
        case localWins = "local_wins"
        /// The remote grid always wins while attached (pre-policy behaviour).
        case remoteWins = "remote_wins"

        /// Whether attached sessions should ignore their remote grid right
        /// now. The single place the policy is interpreted: `AppDelegate`
        /// feeds the answer to the remote server on every panel show/hide.
        public func suppressesRemoteGrid(panelVisible: Bool) -> Bool {
            switch self {
            case .hiddenOnly: return panelVisible
            case .localWins: return true
            case .remoteWins: return false
            }
        }
    }

    public var enabled: Bool = false
    public var bind: String = "127.0.0.1"
    public var port: UInt16 = 7677
    public var resizePolicy: ResizePolicy = .hiddenOnly
    /// Prefix key the browser client uses for its own chords, so it never
    /// has to swallow a keystroke the shell wants.
    public var leaderKey: String = "ctrl+b"
    /// Slide the desktop panel away when a remote client attaches.
    ///
    /// Under `hidden_only` the remote can only own a pane's grid while the
    /// panel is off-screen, so a panel left showing on an unattended desk
    /// pins every pane to the desktop's size and the browser renders into a
    /// layout that isn't its own. Hiding on attach covers the reconnect a
    /// browser refresh triggers too.
    public var hidePanelOnAttach: Bool = true
    /// The `https` port QuikTerm claims from `tailscale serve` at launch, or
    /// 0 to leave serve alone.
    ///
    /// Serve config is shared: another app claiming the same path silently
    /// replaces ours, and the only symptom is a remote URL answering with
    /// somebody else's app. Set this and QuikTerm re-claims its own port
    /// whenever it finds the mapping missing. Opt-in, because mutating
    /// Tailscale state uninvited would be presumptuous.
    public var serveHTTPSPort: UInt16 = 0
}

public struct QuikConfig: Equatable {
    public var edge: Edge = .top
    public var hotkey: String = "ctrl+`"
    public var screen: ScreenChoice = .main
    public var animationDuration: Double = 0.18
    /// Keep the panel above every other window (floating level). When
    /// false it behaves like a normal window: apps opened from the
    /// terminal can cover it, and it isn't hidden to show them.
    public var alwaysOnTop: Bool = true
    /// Show QuikTerm in the Dock and the cmd+tab app switcher (default
    /// is a menu-bar-only accessory app).
    public var showInDock: Bool = false
    /// Ask before quitting (cmd+q); false quits immediately.
    public var confirmQuit: Bool = true
    /// macOS notification when an AI CLI finishes/awaits input.
    public var aiNotify: Bool = true
    /// Process names recognized as AI CLIs.
    public var aiCLIs: [String] = QuikConfig.defaultAICLIs
    /// `[open_with]` overrides: URL scheme or file extension → app
    /// (name, bundle id, or .app path) used instead of the OS default.
    public var openWith: [String: String] = [:]
    /// Clicked http(s) links open in a QuikTerm browser tab rather than the
    /// default browser. Off by default so an update changes nothing; an
    /// explicit `[open_with]` entry for the scheme still wins.
    public var openLinksInBrowserTab: Bool = false
    /// Remote access configuration.
    public var remote = RemoteConfig()

    public static let defaultAICLIs = [
        "claude", "codex", "gemini", "aider", "goose", "opencode",
        "amp", "crush", "droid", "cursor-agent", "copilot",
    ]

    public static let `default` = QuikConfig()

    public static var defaultURL: URL { QuikPaths.configFile() }

    /// Ghostty's config file: the macOS Application Support location
    /// when it already exists, else the XDG path
    /// (`$XDG_CONFIG_HOME`/ghostty/config, default ~/.config/…).
    ///
    /// Deliberately NOT routed through `QuikPaths`: this is another
    /// application's file and we only ever read it, so it must resolve to
    /// the real user's Ghostty config regardless of `QUIKTERM_HOME`. Both
    /// branches use the real home so the two cannot disagree — the App
    /// Support branch always did, and the XDG fallback used to follow the
    /// override, which meant an isolated instance could pick a different
    /// Ghostty config depending only on which branch it took.
    public static func ghosttyConfigURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.mitchellh.ghostty/config")
        if fileExists(appSupport.path) { return appSupport }
        let base = environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config")
        return base.appendingPathComponent("ghostty/config")
    }

    public static func parse(toml: String) throws -> QuikConfig {
        let table = try TOMLTable(string: toml)
        var c = QuikConfig()
        if let s = table["edge"]?.string {
            guard let e = Edge(rawValue: s) else {
                throw ConfigError.invalidValue(key: "edge", value: s)
            }
            c.edge = e
        }
        if let s = table["hotkey"]?.string { c.hotkey = s }
        if let s = table["screen"]?.string {
            guard let sc = ScreenChoice(configValue: s) else {
                throw ConfigError.invalidValue(key: "screen", value: s)
            }
            c.screen = sc
        }
        if let d = table["animation_duration"]?.double {
            c.animationDuration = d
        } else if let i = table["animation_duration"]?.int {
            c.animationDuration = Double(i)
        }
        if let b = table["always_on_top"]?.bool { c.alwaysOnTop = b }
        if let b = table["show_in_dock"]?.bool { c.showInDock = b }
        if let b = table["confirm_quit"]?.bool { c.confirmQuit = b }
        if let b = table["ai_notify"]?.bool { c.aiNotify = b }
        if let b = table["open_links_in_browser_tab"]?.bool {
            c.openLinksInBrowserTab = b
        }
        if let arr = table["ai_clis"]?.array {
            c.aiCLIs = arr.compactMap(\.string)
        }
        if let overrides = table["open_with"]?.table {
            for key in overrides.keys {
                if let app = overrides[key]?.string {
                    c.openWith[key.lowercased()] = app
                }
            }
        }
        if let remote = table["remote"]?.table {
            if let b = remote["enabled"]?.bool { c.remote.enabled = b }
            if let s = remote["bind"]?.string { c.remote.bind = s }
            if let i = remote["port"]?.int {
                guard let p = UInt16(exactly: i), p > 0 else {
                    throw ConfigError.invalidValue(key: "remote.port", value: "\(i)")
                }
                c.remote.port = p
            }
            if let s = remote["resize_policy"]?.string {
                guard let policy = RemoteConfig.ResizePolicy(rawValue: s) else {
                    throw ConfigError.invalidValue(key: "remote.resize_policy", value: s)
                }
                c.remote.resizePolicy = policy
            }
            if let s = remote["leader_key"]?.string { c.remote.leaderKey = s }
            if let b = remote["hide_panel_on_attach"]?.bool {
                c.remote.hidePanelOnAttach = b
            }
            if let i = remote["serve_https_port"]?.int {
                guard let p = UInt16(exactly: i) else {
                    throw ConfigError.invalidValue(key: "remote.serve_https_port",
                                                   value: "\(i)")
                }
                c.remote.serveHTTPSPort = p
            }
        }
        return c
    }

    /// Missing file is not an error (defaults). A present-but-broken file
    /// returns defaults plus an error message for the menu-bar warning badge.
    public static func load(from url: URL) -> (config: QuikConfig, error: String?) {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
            return (.default, nil)
        }
        do {
            return (try parse(toml: raw), nil)
        } catch {
            return (.default, "\(error)")
        }
    }

    public func tomlString() -> String {
        let clis = aiCLIs.map { "\"\($0)\"" }.joined(separator: ", ")
        var out = """
        edge = "\(edge.rawValue)"
        hotkey = "\(hotkey)"
        screen = "\(tomlEscape(screen.configValue))"
        animation_duration = \(animationDuration)
        always_on_top = \(alwaysOnTop)
        show_in_dock = \(showInDock)
        confirm_quit = \(confirmQuit)
        ai_notify = \(aiNotify)
        open_links_in_browser_tab = \(openLinksInBrowserTab)
        ai_clis = [\(clis)]
        """
        if !openWith.isEmpty {
            out += "\n\n[open_with]"
            for key in openWith.keys.sorted() {
                out += "\n\(key) = \"\(openWith[key]!)\""
            }
        }
        if remote != RemoteConfig() {
            out += "\n\n[remote]"
            out += "\nenabled = \(remote.enabled)"
            out += "\nbind = \"\(remote.bind)\""
            out += "\nport = \(remote.port)"
            // Only when non-default: the menu's config rewrite goes through
            // here, and freezing today's defaults into the user's file would
            // pin them across an upgrade that changes them.
            let defaults = RemoteConfig()
            if remote.resizePolicy != defaults.resizePolicy {
                out += "\nresize_policy = \"\(remote.resizePolicy.rawValue)\""
            }
            if remote.serveHTTPSPort != defaults.serveHTTPSPort {
                out += "\nserve_https_port = \(remote.serveHTTPSPort)"
            }
            if remote.hidePanelOnAttach != defaults.hidePanelOnAttach {
                out += "\nhide_panel_on_attach = \(remote.hidePanelOnAttach)"
            }
            if remote.leaderKey != defaults.leaderKey {
                out += "\nleader_key = \"\(remote.leaderKey)\""
            }
        }
        return out
    }
}

/// Minimal TOML basic-string escaping, for values that originate outside our
/// control — currently display names. Order matters: backslashes first, or
/// the backslashes introduced by quote-escaping get escaped a second time.
func tomlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
}
