import Foundation

/// A user-defined command runnable from the command palette
/// (cmd+shift+p). `command` is sent to the focused pane's shell.
public struct PaletteCommand: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var command: String

    public init(id: UUID = UUID(), name: String, command: String) {
        self.id = id
        self.name = name
        self.command = command
    }
}

/// Persists palette commands as pretty-printed JSON so the file is also
/// hand-editable (path documented in README).
public final class CommandStore {
    private let url: URL

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QuikTerm/commands.json")
    }

    public init(url: URL) {
        self.url = url
    }

    public func load() -> [PaletteCommand] {
        guard let data = try? Data(contentsOf: url),
              let commands = try? JSONDecoder().decode([PaletteCommand].self, from: data)
        else { return [] }
        return commands
    }

    public func save(_ commands: [PaletteCommand]) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(commands)
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("QuikTerm: command save failed: \(error)")
        }
    }
}

/// A `{name}` / `{name:default}` placeholder found in a command template.
public struct CommandParameter: Equatable {
    public let name: String
    public let defaultValue: String

    public init(name: String, defaultValue: String = "") {
        self.name = name
        self.defaultValue = defaultValue
    }
}

/// Command templating: `{name}` marks a parameter the palette prompts
/// for before running; `{name:default}` pre-fills the prompt. Names are
/// single words (letters, digits, _ , -) so shell expansions (`${HOME}`)
/// and braced scripts (`awk '{print $1}'`) pass through untouched.
public enum CommandTemplate {
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?<!\$)\{([A-Za-z0-9_-]+)(?::([^{}]*))?\}"#)

    /// Unique parameters in first-appearance order.
    public static func parameters(in template: String) -> [CommandParameter] {
        let range = NSRange(template.startIndex..., in: template)
        var seen = Set<String>()
        var params: [CommandParameter] = []
        for match in pattern.matches(in: template, range: range) {
            guard let nameRange = Range(match.range(at: 1), in: template)
            else { continue }
            let name = String(template[nameRange])
            guard seen.insert(name).inserted else { continue }
            let defaultValue = Range(match.range(at: 2), in: template)
                .map { String(template[$0]) } ?? ""
            params.append(CommandParameter(name: name, defaultValue: defaultValue))
        }
        return params
    }

    /// Replaces every placeholder with its value (falling back to the
    /// placeholder's own default when a name is missing from `values`).
    public static func fill(_ template: String, values: [String: String]) -> String {
        let range = NSRange(template.startIndex..., in: template)
        var result = ""
        var last = template.startIndex
        for match in pattern.matches(in: template, range: range) {
            guard let full = Range(match.range, in: template),
                  let nameRange = Range(match.range(at: 1), in: template)
            else { continue }
            result += template[last..<full.lowerBound]
            let name = String(template[nameRange])
            let defaultValue = Range(match.range(at: 2), in: template)
                .map { String(template[$0]) } ?? ""
            result += values[name] ?? defaultValue
            last = full.upperBound
        }
        result += template[last...]
        return result
    }
}

/// Case-insensitive token filter: every whitespace-separated query token
/// must appear somewhere in the haystack.
public enum CommandFilter {
    public static func matches(query: String, haystack: String) -> Bool {
        let tokens = query.lowercased().split(separator: " ")
        guard !tokens.isEmpty else { return true }
        let hay = haystack.lowercased()
        return tokens.allSatisfy { hay.contains($0) }
    }

    public static func matches(query: String, _ item: PaletteCommand) -> Bool {
        matches(query: query, haystack: item.name + " " + item.command)
    }

    public static func apply(query: String, to commands: [PaletteCommand]) -> [PaletteCommand] {
        commands.filter { matches(query: query, $0) }
    }
}
