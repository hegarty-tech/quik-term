import Foundation
import QuikTermControl
import TOMLKit

public enum Edge: String, CaseIterable, Codable {
    case top, bottom, left, right
    public var isHorizontal: Bool { self == .top || self == .bottom }
}

public enum ScreenChoice: String, Equatable {
    case main, mouse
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
    public var enabled: Bool = false
    public var bind: String = "127.0.0.1"
    public var port: UInt16 = 7677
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
            guard let sc = ScreenChoice(rawValue: s) else {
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
        screen = "\(screen.rawValue)"
        animation_duration = \(animationDuration)
        always_on_top = \(alwaysOnTop)
        show_in_dock = \(showInDock)
        confirm_quit = \(confirmQuit)
        ai_notify = \(aiNotify)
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
        }
        return out
    }
}
