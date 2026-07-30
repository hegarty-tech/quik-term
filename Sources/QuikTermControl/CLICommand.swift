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

/// argv → ControlRequest. A positional target is a %/@ id, a bare name,
/// or a tab/pane path; for commands with a required argument after the
/// optional target (run/name/split), a bare-name target must be followed
/// by that argument, so a single positional is never ambiguous.
public enum CLICommand {
    public static let usage = """
    usage: quikterm <command> [args] [--json]
      list
      new-tab [--title T] [--cwd D]
      split [pane] right|down [--name N]
      focus <pane|tab>
      close <pane|tab>
      name [pane] <text>
      title <tab> <text>
      run [pane] <command> [--wait] [--timeout SECS]
      read [pane] [--history N]
      panel show|hide|toggle|status
      browser <url>
      browser --url [target]
      ping

    targets: a %N pane id, @N tab id, a name (case-insensitive), or a
    tab/pane path. With run and name, a bare-name target needs both
    positionals: `run logs "make test"` targets the pane named logs,
    `run logs` runs the command `logs` in the focused pane.
    """

    public static func parse(_ argv: [String]) -> Result<CLIInvocation, CLIParseError> {
        var words = argv
        let json = words.removeAll(flag: "--json")
        guard !words.isEmpty else { return .failure(CLIParseError(usage)) }
        var cmd = words.removeFirst()
        var args = ControlArgs()

        func fail(_ msg: String) -> Result<CLIInvocation, CLIParseError> {
            .failure(CLIParseError("\(msg)\n\n\(usage)"))
        }
        func takeOption(_ flag: String) -> String? { words.removeValue(after: flag) }
        func takePane() -> String? {
            guard let first = words.first, first.hasPrefix("%") else { return nil }
            return words.removeFirst()
        }
        /// Bare-name target for commands with a required positional after
        /// the optional target: only unambiguous when another word follows.
        func takeTargetBeforeRequired() -> String? {
            takePane() ?? (words.count >= 2 ? words.removeFirst() : nil)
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
            args.pane = takeTargetBeforeRequired()
            guard let dir = words.popFirstIfPresent(), ["right", "down"].contains(dir)
            else { return fail("split needs a direction: right or down") }
            args.direction = dir
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "focus", "close":
            guard let target = words.popFirstIfPresent()
            else { return fail("\(cmd) needs a pane or tab (id, name, or tab/pane)") }
            args.target = target
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "name":
            args.pane = takeTargetBeforeRequired()
            guard let text = words.popFirstIfPresent()
            else { return fail("name needs the new text") }
            args.text = text
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "title":
            guard let tab = words.popFirstIfPresent()
            else { return fail("title needs a tab") }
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
            args.pane = takeTargetBeforeRequired()
            guard let text = words.popFirstIfPresent()
            else { return fail("run needs a command string") }
            args.text = text
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "read":
            if let h = takeOption("--history") {
                guard let n = Int(h), n > 0 else { return fail("--history needs a positive number") }
                args.history = n
            }
            args.pane = takePane() ?? words.popFirstIfPresent()
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "panel":
            guard let action = words.popFirstIfPresent(),
                  ["show", "hide", "toggle", "status"].contains(action)
            else { return fail("panel needs an action: show, hide, toggle or status") }
            // `text`, not `target`: the router name-resolves `target`, and
            // there is no pane called "show".
            args.text = action
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }

        case "browser":
            if words.removeAll(flag: "--url") {
                // Reading is its own wire command: `target` (name-resolved
                // by the router, like focus/close) cannot double as the
                // open-vs-read discriminator when both forms may omit it.
                cmd = "browser-url"
                args.target = words.popFirstIfPresent()
            } else {
                guard let url = words.popFirstIfPresent()
                else { return fail("browser needs a url (or --url to read one)") }
                // `text`, not `target`: the router name-resolves `target`,
                // and a URL is not the name of a pane.
                args.text = url
            }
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
