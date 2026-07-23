import Foundation

/// Parse failure: the message is the full usage/error text to print.
public struct CLIParseError: Error, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

public struct CLIInvocation: Equatable {
    public var request: ControlRequest
    public var json: Bool
}

/// argv → ControlRequest. Positional pane/tab arguments are recognized
/// by their sigil (%/@) so `run "make test"` and `run %2 "make test"`
/// both parse without ambiguity.
public enum CLICommand {
    public static let usage = """
    usage: quikterm <command> [args] [--json]
      list
      new-tab [--title T] [--cwd D]
      split [%pane] right|down [--name N]
      focus <@tab|%pane>
      close <@tab|%pane>
      name [%pane] <text>
      title <@tab> <text>
      run [%pane] <command> [--wait] [--timeout SECS]
      read [%pane] [--history N]
      ping
    """

    public static func parse(_ argv: [String]) -> Result<CLIInvocation, CLIParseError> {
        var words = argv
        let json = words.removeAll(flag: "--json")
        guard !words.isEmpty else { return .failure(CLIParseError(usage)) }
        let cmd = words.removeFirst()
        var args = ControlArgs()

        func fail(_ msg: String) -> Result<CLIInvocation, CLIParseError> {
            .failure(CLIParseError("\(msg)\n\n\(usage)"))
        }
        func takeOption(_ flag: String) -> String? { words.removeValue(after: flag) }
        func takePane() -> String? {
            guard let first = words.first, first.hasPrefix("%") else { return nil }
            return words.removeFirst()
        }

        switch cmd {
        case "list", "ping":
            guard words.isEmpty else { return fail("\(cmd) takes no arguments") }

        case "new-tab":
            args.title = takeOption("--title")
            args.cwd = takeOption("--cwd")
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "split":
            args.name = takeOption("--name")
            args.pane = takePane()
            guard let dir = words.popFirstIfPresent(), ["right", "down"].contains(dir)
            else { return fail("split needs a direction: right or down") }
            args.direction = dir
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "focus", "close":
            guard let target = words.popFirstIfPresent(),
                  target.hasPrefix("%") || target.hasPrefix("@")
            else { return fail("\(cmd) needs a %pane or @tab") }
            args.target = target
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "name":
            args.pane = takePane()
            guard let text = words.popFirstIfPresent()
            else { return fail("name needs the new text") }
            args.text = text
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "title":
            guard let tab = words.popFirstIfPresent(), tab.hasPrefix("@")
            else { return fail("title needs an @tab") }
            args.tab = tab
            guard let text = words.popFirstIfPresent()
            else { return fail("title needs the new text") }
            args.text = text
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "run":
            args.wait = words.removeAll(flag: "--wait") ? true : nil
            if let t = takeOption("--timeout") {
                guard let secs = Double(t) else { return fail("--timeout needs a number") }
                args.timeout = secs
            }
            args.pane = takePane()
            guard let text = words.popFirstIfPresent()
            else { return fail("run needs a command string") }
            args.text = text
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "read":
            if let h = takeOption("--history") {
                guard let n = Int(h), n > 0 else { return fail("--history needs a positive number") }
                args.history = n
            }
            args.pane = takePane()
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        default:
            return fail("unknown command: \(cmd)")
        }

        let hasArgs = args != ControlArgs()
        return .success(CLIInvocation(
            request: ControlRequest(v: 1, cmd: cmd, args: hasArgs ? args : nil),
            json: json))
    }
}

extension Array where Element == String {
    /// Removes every occurrence of `flag`; true when at least one existed.
    mutating func removeAll(flag: String) -> Bool {
        let had = contains(flag)
        removeAll { $0 == flag }
        return had
    }

    /// Removes `--opt value` wherever it sits; returns the value.
    mutating func removeValue(after flag: String) -> String? {
        guard let i = firstIndex(of: flag), i + 1 < count else { return nil }
        let value = self[i + 1]
        removeSubrange(i...(i + 1))
        return value
    }

    mutating func popFirstIfPresent() -> String? {
        isEmpty ? nil : removeFirst()
    }
}
