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
    public var autoHide: Bool = true
    public var screen: ScreenChoice = .main
    public var animationDuration: Double = 0.18

    public static let `default` = QuikConfig()

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/quik-term/config.toml")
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
        if let b = table["auto_hide"]?.bool { c.autoHide = b }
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
        """
        edge = "\(edge.rawValue)"
        hotkey = "\(hotkey)"
        auto_hide = \(autoHide)
        screen = "\(screen.rawValue)"
        animation_duration = \(animationDuration)
        """
    }
}
