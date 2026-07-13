import Foundation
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

public struct QuikConfig: Equatable {
    public var edge: Edge = .top
    public var hotkey: String = "ctrl+`"
    public var screen: ScreenChoice = .main
    public var animationDuration: Double = 0.18
    /// macOS notification when an AI CLI finishes/awaits input.
    public var aiNotify: Bool = true
    /// Process names recognized as AI CLIs.
    public var aiCLIs: [String] = QuikConfig.defaultAICLIs

    public static let defaultAICLIs = [
        "claude", "codex", "gemini", "aider", "goose", "opencode",
        "amp", "crush", "droid", "cursor-agent", "copilot",
    ]

    public static let `default` = QuikConfig()

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/quik-term/config.toml")
    }

    /// Ghostty's config file: the macOS Application Support location
    /// when it already exists, else the XDG path
    /// (`$XDG_CONFIG_HOME`/ghostty/config, default ~/.config/…).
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
        if let b = table["ai_notify"]?.bool { c.aiNotify = b }
        if let arr = table["ai_clis"]?.array {
            c.aiCLIs = arr.compactMap(\.string)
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
        return """
        edge = "\(edge.rawValue)"
        hotkey = "\(hotkey)"
        screen = "\(screen.rawValue)"
        animation_duration = \(animationDuration)
        ai_notify = \(aiNotify)
        ai_clis = [\(clis)]
        """
    }
}
