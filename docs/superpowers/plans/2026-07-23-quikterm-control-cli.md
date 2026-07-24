# QuikTerm Control CLI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `quikterm` CLI that controls the running app over a Unix socket so agents can open/name panes, run commands, and read screens.

**Architecture:** New AppKit-free `QuikTermControl` library holds the JSON protocol, argv parsing, and output formatting; `QuikTermCore` gains `ControlRouter` (pure logic behind an `AppFacade` protocol), `ControlIDRegistry` (stable `%N`/`@N` handles), and `ControlServer` (BSD socket); a thin `quikterm` executable ships inside the app bundle. Spec: `docs/superpowers/specs/2026-07-23-quikterm-control-cli-design.md`.

**Tech Stack:** Swift 5.9 SwiftPM, macOS 14+, XCTest, BSD sockets + GCD (no new dependencies).

## Global Constraints

- macOS 14+ / Swift 5.9; no new package dependencies.
- Socket path: `~/Library/Application Support/QuikTerm/control.sock`, mode 0600.
- Protocol: newline-delimited JSON, connection-per-request, `"v":1`.
- Error codes exactly: `bad_request`, `not_found`, `pane_busy`, `wait_timeout`.
- CLI exit codes: 0 success, 1 error, 2 wait timeout.
- All TabManager/AppKit access on the main thread.
- Run full suite (`swift test`) before every commit; all existing tests must stay green.
- Match existing code style: focused files, doc comments explain constraints not mechanics.

---

### Task 1: QuikTermControl target + protocol types

**Files:**
- Modify: `Package.swift`
- Create: `Sources/QuikTermControl/ControlProtocol.swift`
- Test: `Tests/QuikTermControlTests/ControlProtocolTests.swift`

**Interfaces:**
- Produces: `ControlRequest` (fields `v: Int`, `cmd: String`, `args: ControlArgs?`), `ControlArgs` (all-optional: `pane`, `tab`, `target`, `text`, `title`, `cwd`, `direction`, `name`, `wait: Bool?`, `timeout: Double?`, `history: Int?`), `ControlResponse` (`ok`, `code: String?`, `error: String?`, `data: ControlData?`), `ControlData` (all-optional: `version`, `tabs: [TabInfo]?`, `tab: String?`, `pane: String?`, `text: String?`), `TabInfo` (`id`, `position: Int`, `title`, `active: Bool`, `panes: [PaneInfo]`), `PaneInfo` (`id`, `name: String?`, `pwd: String?`, `busy: Bool`, `focused: Bool`, `width: Int`, `height: Int`), `ControlErrorCode` enum, `ControlCodec.decodeRequest(_ line: String) -> ControlRequest?`, `ControlCodec.encode(_ response: ControlResponse) -> String` (single line, sorted keys).

- [ ] **Step 1: Add targets to Package.swift**

```swift
// in targets: [ ... ] add BEFORE the QuikTermCore target:
.target(
    name: "QuikTermControl",
    path: "Sources/QuikTermControl"
),
.testTarget(
    name: "QuikTermControlTests",
    dependencies: ["QuikTermControl"],
    path: "Tests/QuikTermControlTests"
),
// and add "QuikTermControl" to QuikTermCore's dependencies array:
dependencies: [
    "GhosttyKit",
    "QuikTermControl",
    .product(name: "TOMLKit", package: "TOMLKit"),
],
```

- [ ] **Step 2: Write the failing test**

`Tests/QuikTermControlTests/ControlProtocolTests.swift`:

```swift
import XCTest

@testable import QuikTermControl

final class ControlProtocolTests: XCTestCase {
    func testRequestDecodesFromWireLine() throws {
        let line = #"{"v":1,"cmd":"run","args":{"pane":"%2","text":"make test","wait":true,"timeout":30}}"#
        let req = try XCTUnwrap(ControlCodec.decodeRequest(line))
        XCTAssertEqual(req.v, 1)
        XCTAssertEqual(req.cmd, "run")
        XCTAssertEqual(req.args?.pane, "%2")
        XCTAssertEqual(req.args?.text, "make test")
        XCTAssertEqual(req.args?.wait, true)
        XCTAssertEqual(req.args?.timeout, 30)
    }

    func testMalformedLineDecodesToNil() {
        XCTAssertNil(ControlCodec.decodeRequest("not json"))
        XCTAssertNil(ControlCodec.decodeRequest(#"{"cmd":"list"}"#)) // missing v
    }

    func testResponseEncodesToSingleSortedLine() throws {
        let resp = ControlResponse(
            ok: false, code: ControlErrorCode.notFound.rawValue,
            error: "no pane %9", data: nil)
        let line = ControlCodec.encode(resp)
        XCTAssertFalse(line.contains("\n"))
        XCTAssertEqual(line, #"{"code":"not_found","error":"no pane %9","ok":false}"#)
    }

    func testResponseRoundTripsData() throws {
        let data = ControlData(
            version: nil,
            tabs: [TabInfo(id: "@1", position: 1, title: "work", active: true,
                           panes: [PaneInfo(id: "%1", name: nil, pwd: "/tmp",
                                            busy: false, focused: true,
                                            width: 800, height: 600)])],
            tab: nil, pane: nil, text: nil)
        let line = ControlCodec.encode(ControlResponse(ok: true, code: nil, error: nil, data: data))
        let decoded = try JSONDecoder().decode(ControlResponse.self, from: Data(line.utf8))
        XCTAssertEqual(decoded.data?.tabs?.first?.panes.first?.id, "%1")
    }
}
```

- [ ] **Step 3: Run test to verify it fails**

Run: `swift test --filter ControlProtocolTests`
Expected: build FAILURE — `no such module 'QuikTermControl'` types missing.

- [ ] **Step 4: Write the implementation**

`Sources/QuikTermControl/ControlProtocol.swift`:

```swift
import Foundation

/// Wire protocol for the control socket: one JSON request line in, one
/// JSON response line out. AppKit-free so the CLI links only this target.
public enum ControlErrorCode: String, Codable {
    case badRequest = "bad_request"
    case notFound = "not_found"
    case paneBusy = "pane_busy"
    case waitTimeout = "wait_timeout"
}

public struct ControlArgs: Codable, Equatable {
    public var pane: String?
    public var tab: String?
    public var target: String?
    public var text: String?
    public var title: String?
    public var cwd: String?
    public var direction: String?
    public var name: String?
    public var wait: Bool?
    public var timeout: Double?
    public var history: Int?

    public init(pane: String? = nil, tab: String? = nil, target: String? = nil,
                text: String? = nil, title: String? = nil, cwd: String? = nil,
                direction: String? = nil, name: String? = nil, wait: Bool? = nil,
                timeout: Double? = nil, history: Int? = nil) {
        self.pane = pane; self.tab = tab; self.target = target
        self.text = text; self.title = title; self.cwd = cwd
        self.direction = direction; self.name = name; self.wait = wait
        self.timeout = timeout; self.history = history
    }
}

public struct ControlRequest: Codable, Equatable {
    public var v: Int
    public var cmd: String
    public var args: ControlArgs?

    public init(v: Int = 1, cmd: String, args: ControlArgs? = nil) {
        self.v = v; self.cmd = cmd; self.args = args
    }
}

public struct PaneInfo: Codable, Equatable {
    public var id: String
    public var name: String?
    public var pwd: String?
    public var busy: Bool
    public var focused: Bool
    public var width: Int
    public var height: Int

    public init(id: String, name: String?, pwd: String?, busy: Bool,
                focused: Bool, width: Int, height: Int) {
        self.id = id; self.name = name; self.pwd = pwd; self.busy = busy
        self.focused = focused; self.width = width; self.height = height
    }
}

public struct TabInfo: Codable, Equatable {
    public var id: String
    public var position: Int
    public var title: String
    public var active: Bool
    public var panes: [PaneInfo]

    public init(id: String, position: Int, title: String, active: Bool, panes: [PaneInfo]) {
        self.id = id; self.position = position; self.title = title
        self.active = active; self.panes = panes
    }
}

public struct ControlData: Codable, Equatable {
    public var version: String?
    public var tabs: [TabInfo]?
    public var tab: String?
    public var pane: String?
    public var text: String?

    public init(version: String? = nil, tabs: [TabInfo]? = nil,
                tab: String? = nil, pane: String? = nil, text: String? = nil) {
        self.version = version; self.tabs = tabs; self.tab = tab
        self.pane = pane; self.text = text
    }
}

public struct ControlResponse: Codable, Equatable {
    public var ok: Bool
    public var code: String?
    public var error: String?
    public var data: ControlData?

    public init(ok: Bool, code: String? = nil, error: String? = nil, data: ControlData? = nil) {
        self.ok = ok; self.code = code; self.error = error; self.data = data
    }

    public static func failure(_ code: ControlErrorCode, _ message: String) -> ControlResponse {
        ControlResponse(ok: false, code: code.rawValue, error: message)
    }
}

public enum ControlCodec {
    /// nil on malformed JSON or a missing/invalid `v` — callers answer
    /// with bad_request.
    public static func decodeRequest(_ line: String) -> ControlRequest? {
        try? JSONDecoder().decode(ControlRequest.self, from: Data(line.utf8))
    }

    /// Sorted keys so tests (and agents diffing output) see stable lines.
    public static func encode(_ response: ControlResponse) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(response) else {
            return #"{"error":"encoding failed","ok":false}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}
```

- [ ] **Step 5: Run tests to verify they pass**

Run: `swift test --filter ControlProtocolTests`
Expected: 4 tests PASS. Note the "missing v" test passes because `v` is non-optional, so decoding `{"cmd":"list"}` throws → nil.

- [ ] **Step 6: Full suite + commit**

```bash
swift test && git add Package.swift Sources/QuikTermControl Tests/QuikTermControlTests \
  && git commit -m "feat: control protocol types and codec"
```

---

### Task 2: CLI argv → request mapping

**Files:**
- Create: `Sources/QuikTermControl/CLICommand.swift`
- Test: `Tests/QuikTermControlTests/CLICommandTests.swift`

**Interfaces:**
- Consumes: `ControlRequest`, `ControlArgs` from Task 1.
- Produces: `CLICommand.parse(_ argv: [String]) -> Result<CLIInvocation, CLIParseError>` where `CLIInvocation` has `request: ControlRequest` and `json: Bool`, and `CLIParseError` is a small struct wrapping the usage/error text in `.message` (reviewer-flagged: a `String` failure type would force a retroactive `String: Error` conformance). `CLICommand.usage: String`.

- [ ] **Step 1: Write the failing test**

`Tests/QuikTermControlTests/CLICommandTests.swift`:

```swift
import XCTest

@testable import QuikTermControl

final class CLICommandTests: XCTestCase {
    private func parsed(_ argv: [String]) throws -> CLIInvocation {
        try XCTUnwrap(try? CLICommand.parse(argv).get())
    }

    func testList() throws {
        let inv = try parsed(["list", "--json"])
        XCTAssertEqual(inv.request.cmd, "list")
        XCTAssertTrue(inv.json)
    }

    func testRunWithWaitAndTimeout() throws {
        let inv = try parsed(["run", "%2", "make test", "--wait", "--timeout", "60"])
        XCTAssertEqual(inv.request.cmd, "run")
        XCTAssertEqual(inv.request.args?.pane, "%2")
        XCTAssertEqual(inv.request.args?.text, "make test")
        XCTAssertEqual(inv.request.args?.wait, true)
        XCTAssertEqual(inv.request.args?.timeout, 60)
    }

    func testRunDefaultsToFocusedPane() throws {
        let inv = try parsed(["run", "echo hi"])
        XCTAssertNil(inv.request.args?.pane)
        XCTAssertEqual(inv.request.args?.text, "echo hi")
    }

    func testSplitDirectionAndName() throws {
        let inv = try parsed(["split", "%1", "down", "--name", "logs"])
        XCTAssertEqual(inv.request.args?.pane, "%1")
        XCTAssertEqual(inv.request.args?.direction, "down")
        XCTAssertEqual(inv.request.args?.name, "logs")
    }

    func testNewTabTitleAndCwd() throws {
        let inv = try parsed(["new-tab", "--title", "build", "--cwd", "/tmp"])
        XCTAssertEqual(inv.request.args?.title, "build")
        XCTAssertEqual(inv.request.args?.cwd, "/tmp")
    }

    func testReadHistory() throws {
        let inv = try parsed(["read", "%3", "--history", "200"])
        XCTAssertEqual(inv.request.args?.pane, "%3")
        XCTAssertEqual(inv.request.args?.history, 200)
    }

    func testFocusCloseNameTitlePing() throws {
        XCTAssertEqual(try parsed(["focus", "@2"]).request.args?.target, "@2")
        XCTAssertEqual(try parsed(["close", "%4"]).request.args?.target, "%4")
        let name = try parsed(["name", "%1", "api server"])
        XCTAssertEqual(name.request.args?.pane, "%1")
        XCTAssertEqual(name.request.args?.text, "api server")
        let nameFocused = try parsed(["name", "api server"])
        XCTAssertNil(nameFocused.request.args?.pane)
        XCTAssertEqual(nameFocused.request.args?.text, "api server")
        let title = try parsed(["title", "@1", "frontend"])
        XCTAssertEqual(title.request.args?.tab, "@1")
        XCTAssertEqual(title.request.args?.text, "frontend")
        XCTAssertEqual(try parsed(["ping"]).request.cmd, "ping")
    }

    func testErrors() {
        // Unknown command, bad direction, focus without target, title
        // without @tab, non-numeric timeout: all Result.failure with a
        // message mentioning usage.
        for argv in [[String]](arrayLiteral:
            ["bogus"], ["split", "%1", "sideways"], ["focus"],
            ["title", "frontend"], ["run", "ls", "--timeout", "soon"], []) {
            if case .success = CLICommand.parse(argv) {
                XCTFail("expected failure for \(argv)")
            }
        }
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter CLICommandTests`
Expected: build FAILURE — `CLICommand`/`CLIInvocation` undefined.

- [ ] **Step 3: Write the implementation**

`Sources/QuikTermControl/CLICommand.swift`:

```swift
import Foundation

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
        guard !words.isEmpty else { return .failure(usage) }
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
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter CLICommandTests`
Expected: PASS (8 tests).

- [ ] **Step 5: Full suite + commit**

```bash
swift test && git add Sources/QuikTermControl/CLICommand.swift Tests/QuikTermControlTests/CLICommandTests.swift \
  && git commit -m "feat: control CLI argument parsing"
```

---

### Task 3: CLI output formatting + exit codes

**Files:**
- Create: `Sources/QuikTermControl/CLIOutput.swift`
- Test: `Tests/QuikTermControlTests/CLIOutputTests.swift`

**Interfaces:**
- Consumes: `ControlResponse`, `TabInfo`, `PaneInfo`, `ControlErrorCode`.
- Produces: `CLIOutput.render(_ response: ControlResponse, rawLine: String, json: Bool) -> (text: String, exitCode: Int32)`. Exit codes: 0 ok, 1 error, 2 `wait_timeout`. `json: true` returns `rawLine` verbatim.

- [ ] **Step 1: Write the failing test**

`Tests/QuikTermControlTests/CLIOutputTests.swift`:

```swift
import XCTest

@testable import QuikTermControl

final class CLIOutputTests: XCTestCase {
    func testJSONModePassesRawLineThrough() {
        let resp = ControlResponse(ok: true, data: ControlData(version: "1.0.8"))
        let raw = ControlCodec.encode(resp)
        let out = CLIOutput.render(resp, rawLine: raw, json: true)
        XCTAssertEqual(out.text, raw)
        XCTAssertEqual(out.exitCode, 0)
    }

    func testErrorRendersToCodeAndMessage() {
        let resp = ControlResponse.failure(.notFound, "no pane %9")
        let out = CLIOutput.render(resp, rawLine: "", json: false)
        XCTAssertEqual(out.text, "error (not_found): no pane %9")
        XCTAssertEqual(out.exitCode, 1)
    }

    func testWaitTimeoutExitsTwoButStillPrintsScreen() {
        let resp = ControlResponse(
            ok: false, code: ControlErrorCode.waitTimeout.rawValue,
            error: "still running after 30s",
            data: ControlData(text: "compiling..."))
        let out = CLIOutput.render(resp, rawLine: "", json: false)
        XCTAssertEqual(out.exitCode, 2)
        XCTAssertTrue(out.text.contains("compiling..."))
        XCTAssertTrue(out.text.contains("wait_timeout"))
    }

    func testListRendersTree() {
        let resp = ControlResponse(ok: true, data: ControlData(tabs: [
            TabInfo(id: "@1", position: 1, title: "work", active: true, panes: [
                PaneInfo(id: "%1", name: "api", pwd: "/srv", busy: true,
                         focused: true, width: 800, height: 300),
                PaneInfo(id: "%2", name: nil, pwd: "/tmp", busy: false,
                         focused: false, width: 800, height: 300),
            ]),
        ]))
        let out = CLIOutput.render(resp, rawLine: "", json: false)
        XCTAssertEqual(out.text, """
        @1* work
          %1* api  /srv  busy
          %2   /tmp
        """)
        XCTAssertEqual(out.exitCode, 0)
    }

    func testScalarPayloads() {
        let created = ControlResponse(ok: true, data: ControlData(tab: "@2", pane: "%5"))
        XCTAssertEqual(CLIOutput.render(created, rawLine: "", json: false).text, "@2 %5")
        let text = ControlResponse(ok: true, data: ControlData(text: "hello\nworld"))
        XCTAssertEqual(CLIOutput.render(text, rawLine: "", json: false).text, "hello\nworld")
        let pong = ControlResponse(ok: true, data: ControlData(version: "1.0.8"))
        XCTAssertEqual(CLIOutput.render(pong, rawLine: "", json: false).text, "QuikTerm 1.0.8")
        let bare = ControlResponse(ok: true)
        XCTAssertEqual(CLIOutput.render(bare, rawLine: "", json: false).text, "ok")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter CLIOutputTests`
Expected: build FAILURE — `CLIOutput` undefined.

- [ ] **Step 3: Write the implementation**

`Sources/QuikTermControl/CLIOutput.swift`:

```swift
import Foundation

/// Renders a response for humans; `--json` bypasses rendering entirely
/// so agents get the wire line untouched.
public enum CLIOutput {
    public static func render(
        _ response: ControlResponse, rawLine: String, json: Bool
    ) -> (text: String, exitCode: Int32) {
        if json { return (rawLine, exitCode(for: response)) }
        if !response.ok {
            let code = response.code ?? "error"
            var text = "error (\(code)): \(response.error ?? "unknown")"
            // A timed-out wait still carries the current screen — show it.
            if let screen = response.data?.text, !screen.isEmpty {
                text += "\n" + screen
            }
            return (text, exitCode(for: response))
        }
        return (renderData(response.data), 0)
    }

    private static func exitCode(for response: ControlResponse) -> Int32 {
        if response.ok { return 0 }
        return response.code == ControlErrorCode.waitTimeout.rawValue ? 2 : 1
    }

    private static func renderData(_ data: ControlData?) -> String {
        guard let data else { return "ok" }
        if let tabs = data.tabs { return renderTabs(tabs) }
        if let version = data.version { return "QuikTerm \(version)" }
        if data.tab != nil || data.pane != nil {
            return [data.tab, data.pane].compactMap { $0 }.joined(separator: " ")
        }
        if let text = data.text { return text }
        return "ok"
    }

    private static func renderTabs(_ tabs: [TabInfo]) -> String {
        tabs.map { tab in
            let head = "\(tab.id)\(tab.active ? "*" : " ") \(tab.title)"
            let panes = tab.panes.map { pane in
                var parts = ["  \(pane.id)\(pane.focused ? "*" : " ")"]
                if let name = pane.name { parts.append(name) }
                if let pwd = pane.pwd { parts.append(pwd) }
                if pane.busy { parts.append("busy") }
                return parts.joined(separator: "  ").trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: "^", with: "")
            }
            return ([head] + panes.map { "  " + $0 }).joined(separator: "\n")
        }.joined(separator: "\n")
    }
}
```

Note: get the exact `testListRendersTree` string right by construction — pane line is `"  %1* api  /srv  busy"`: two-space indent, id, `*` only when focused (a space that is then trimmed when unfocused id ends the token), fields joined by two spaces. If the first implementation disagrees with the test on trailing spaces, fix the *implementation* (trim line ends), not the test.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter CLIOutputTests`
Expected: PASS (5 tests).

- [ ] **Step 5: Full suite + commit**

```bash
swift test && git add Sources/QuikTermControl/CLIOutput.swift Tests/QuikTermControlTests/CLIOutputTests.swift \
  && git commit -m "feat: control CLI output rendering and exit codes"
```

---

### Task 4: Stable ID registry

**Files:**
- Create: `Sources/QuikTermCore/Control/ControlIDs.swift`
- Test: `Tests/QuikTermTests/ControlIDsTests.swift`

**Interfaces:**
- Produces: `final class ControlIDRegistry<Object: AnyObject>` with `init(prefix: String)`, `func id(for object: Object) -> String` (assigns `"<prefix>N"` once, N starts at 1, never reused), `func object(for id: String) -> Object?` (nil once the object deallocated).

- [ ] **Step 1: Write the failing test**

`Tests/QuikTermTests/ControlIDsTests.swift`:

```swift
import XCTest

@testable import QuikTermCore

final class ControlIDsTests: XCTestCase {
    private final class Thing {}

    func testAssignsStableSequentialIDs() {
        let registry = ControlIDRegistry<Thing>(prefix: "%")
        let a = Thing(), b = Thing()
        XCTAssertEqual(registry.id(for: a), "%1")
        XCTAssertEqual(registry.id(for: b), "%2")
        XCTAssertEqual(registry.id(for: a), "%1") // stable on re-ask
        XCTAssertTrue(registry.object(for: "%2") === b)
    }

    func testIDsNeverReusedAfterDeallocation() {
        let registry = ControlIDRegistry<Thing>(prefix: "@")
        var a: Thing? = Thing()
        XCTAssertEqual(registry.id(for: a!), "@1")
        a = nil
        XCTAssertNil(registry.object(for: "@1"))
        XCTAssertEqual(registry.id(for: Thing()), "@2") // @1 not recycled
    }

    func testUnknownIDIsNil() {
        let registry = ControlIDRegistry<Thing>(prefix: "%")
        XCTAssertNil(registry.object(for: "%7"))
        XCTAssertNil(registry.object(for: "nonsense"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter ControlIDsTests`
Expected: build FAILURE — `ControlIDRegistry` undefined.

- [ ] **Step 3: Write the implementation**

`Sources/QuikTermCore/Control/ControlIDs.swift`:

```swift
import Foundation

/// tmux-style stable handles (%1, @2, …): assigned on first sight, held
/// weakly, never reused — an agent's saved handle can go stale but can
/// never silently point at a different pane.
final class ControlIDRegistry<Object: AnyObject> {
    private struct WeakBox { weak var object: Object? }

    private let prefix: String
    private var next = 1
    private var idsByObject = [ObjectIdentifier: String]()
    private var objectsByID = [String: WeakBox]()

    init(prefix: String) {
        self.prefix = prefix
    }

    func id(for object: Object) -> String {
        if let existing = idsByObject[ObjectIdentifier(object)] { return existing }
        let id = "\(prefix)\(next)"
        next += 1
        idsByObject[ObjectIdentifier(object)] = id
        objectsByID[id] = WeakBox(object: object)
        return id
    }

    func object(for id: String) -> Object? {
        guard let boxed = objectsByID[id]?.object else {
            objectsByID[id] = nil // prune the dead entry
            return nil
        }
        return boxed
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter ControlIDsTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Full suite + commit**

```bash
swift test && git add Sources/QuikTermCore/Control/ControlIDs.swift Tests/QuikTermTests/ControlIDsTests.swift \
  && git commit -m "feat: stable control handle registry"
```

---

### Task 5: AppFacade protocol + ControlRouter (sync commands)

**Files:**
- Create: `Sources/QuikTermCore/Control/AppFacade.swift`
- Create: `Sources/QuikTermCore/Control/ControlRouter.swift`
- Test: `Tests/QuikTermTests/ControlRouterTests.swift`

**Interfaces:**
- Consumes: protocol types from Task 1.
- Produces:

```swift
struct ControlFailure: Error, Equatable {
    let code: ControlErrorCode
    let message: String
}

protocol AppFacade: AnyObject {
    func appVersion() -> String
    func listTabs() -> [TabInfo]
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String)
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure>
    func focus(target: String) -> ControlFailure?
    func close(target: String) -> ControlFailure?
    func namePane(_ pane: String?, name: String) -> ControlFailure?
    func titleTab(_ tab: String, title: String) -> ControlFailure?
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure>
    func run(pane: String?, command: String) -> ControlFailure?
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure>
}

protocol ControlScheduling: AnyObject {
    func after(_ seconds: Double, _ work: @escaping () -> Void)
}

final class ControlRouter {
    init(facade: AppFacade, scheduler: ControlScheduling)
    /// Decodes one wire line and completes exactly once with a response.
    func handle(line: String, completion: @escaping (ControlResponse) -> Void)
}
```

`pane: String?` of nil always means "the focused pane". `split` direction mapping: `"right"` → `sideBySide: true`, `"down"` → `sideBySide: false`.

- [ ] **Step 1: Write the failing test**

`Tests/QuikTermTests/ControlRouterTests.swift` (FakeFacade + ManualScheduler are also used by Task 6 — keep them in this file):

```swift
import QuikTermControl
import XCTest

@testable import QuikTermCore

final class FakeFacade: AppFacade {
    var tabs: [TabInfo] = []
    var busy = false
    var busyError: ControlFailure?
    var ranCommands: [(pane: String?, command: String)] = []
    var named: [(pane: String?, name: String)] = []
    var titled: [(tab: String, title: String)] = []
    var focused: [String] = []
    var closed: [String] = []
    var failEverythingWith: ControlFailure?
    var screenText = "screen"

    func appVersion() -> String { "test-1.0" }
    func listTabs() -> [TabInfo] { tabs }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) { ("@9", "%9") }
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        if let f = failEverythingWith { return .failure(f) }
        return .success("%8")
    }
    func focus(target: String) -> ControlFailure? {
        focused.append(target); return failEverythingWith
    }
    func close(target: String) -> ControlFailure? {
        closed.append(target); return failEverythingWith
    }
    func namePane(_ pane: String?, name: String) -> ControlFailure? {
        named.append((pane, name)); return failEverythingWith
    }
    func titleTab(_ tab: String, title: String) -> ControlFailure? {
        titled.append((tab, title)); return failEverythingWith
    }
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> {
        if let e = busyError { return .failure(e) }
        return .success(busy)
    }
    func run(pane: String?, command: String) -> ControlFailure? {
        ranCommands.append((pane, command)); return failEverythingWith
    }
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> {
        if let f = failEverythingWith { return .failure(f) }
        return .success(screenText)
    }
}

/// Test scheduler: work runs only when the test calls advance().
final class ManualScheduler: ControlScheduling {
    private var queue: [(Double, () -> Void)] = []
    private(set) var now: Double = 0

    func after(_ seconds: Double, _ work: @escaping () -> Void) {
        queue.append((now + seconds, work))
    }

    func advance(by seconds: Double) {
        now += seconds
        while let i = queue.firstIndex(where: { $0.0 <= now }) {
            let (_, work) = queue.remove(at: i)
            work()
        }
    }
}

final class ControlRouterTests: XCTestCase {
    private var facade = FakeFacade()
    private var scheduler = ManualScheduler()
    private lazy var router = ControlRouter(facade: facade, scheduler: scheduler)

    private func response(for line: String) -> ControlResponse {
        var result: ControlResponse?
        router.handle(line: line) { result = $0 }
        return result ?? ControlResponse(ok: false, error: "no completion")
    }

    private func request(_ cmd: String, _ args: ControlArgs? = nil, v: Int = 1) -> String {
        let encoder = JSONEncoder()
        let data = try! encoder.encode(ControlRequest(v: v, cmd: cmd, args: args))
        return String(decoding: data, as: UTF8.self)
    }

    func testMalformedLineIsBadRequest() {
        let resp = response(for: "🥕 not json")
        XCTAssertEqual(resp.code, "bad_request")
    }

    func testWrongVersionIsBadRequest() {
        XCTAssertEqual(response(for: request("ping", v: 2)).code, "bad_request")
    }

    func testUnknownCommandIsBadRequest() {
        XCTAssertEqual(response(for: request("teleport")).code, "bad_request")
    }

    func testPing() {
        let resp = response(for: request("ping"))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.data?.version, "test-1.0")
    }

    func testListReturnsFacadeTabs() {
        facade.tabs = [TabInfo(id: "@1", position: 1, title: "t", active: true, panes: [])]
        XCTAssertEqual(response(for: request("list")).data?.tabs, facade.tabs)
    }

    func testNewTabReturnsIDs() {
        let resp = response(for: request("new-tab"))
        XCTAssertEqual(resp.data?.tab, "@9")
        XCTAssertEqual(resp.data?.pane, "%9")
    }

    func testSplitMapsDirection() {
        let resp = response(for: request("split", ControlArgs(direction: "right")))
        XCTAssertEqual(resp.data?.pane, "%8")
        XCTAssertEqual(response(for: request("split", ControlArgs(direction: "diagonal"))).code,
                       "bad_request")
    }

    func testRunRefusesBusyPane() {
        facade.busy = true
        let resp = response(for: request("run", ControlArgs(text: "ls")))
        XCTAssertEqual(resp.code, "pane_busy")
        XCTAssertTrue(facade.ranCommands.isEmpty)
    }

    func testRunTypesIntoIdlePane() {
        let resp = response(for: request("run", ControlArgs(pane: "%2", text: "ls")))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(facade.ranCommands.first?.pane, "%2")
        XCTAssertEqual(facade.ranCommands.first?.command, "ls")
    }

    func testRunRequiresText() {
        XCTAssertEqual(response(for: request("run")).code, "bad_request")
    }

    func testNotFoundPropagates() {
        facade.failEverythingWith = ControlFailure(code: .notFound, message: "no pane %7")
        let resp = response(for: request("focus", ControlArgs(target: "%7")))
        XCTAssertEqual(resp.code, "not_found")
        XCTAssertEqual(resp.error, "no pane %7")
    }

    func testNameTitleFocusCloseReadHappyPaths() {
        XCTAssertTrue(response(for: request("name", ControlArgs(text: "api"))).ok)
        XCTAssertEqual(facade.named.first?.name, "api")
        XCTAssertTrue(response(for: request("title", ControlArgs(tab: "@1", text: "x"))).ok)
        XCTAssertEqual(facade.titled.first?.tab, "@1")
        XCTAssertTrue(response(for: request("focus", ControlArgs(target: "@1"))).ok)
        XCTAssertTrue(response(for: request("close", ControlArgs(target: "%1"))).ok)
        let read = response(for: request("read"))
        XCTAssertEqual(read.data?.text, "screen")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter ControlRouterTests`
Expected: build FAILURE — `AppFacade`/`ControlRouter` undefined.

- [ ] **Step 3: Write the implementation**

`Sources/QuikTermCore/Control/AppFacade.swift`:

```swift
import QuikTermControl

/// A control-command failure with its wire code. Messages are meant for
/// agents' logs — short, factual, includes the offending handle.
struct ControlFailure: Error, Equatable {
    let code: ControlErrorCode
    let message: String
}

/// Everything the control router may do to the app, and nothing more.
/// AppDelegate implements it against TabManager; tests implement fakes.
/// All calls arrive on the main thread. `pane: nil` means the focused pane.
protocol AppFacade: AnyObject {
    func appVersion() -> String
    func listTabs() -> [TabInfo]
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String)
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure>
    func focus(target: String) -> ControlFailure?
    func close(target: String) -> ControlFailure?
    func namePane(_ pane: String?, name: String) -> ControlFailure?
    func titleTab(_ tab: String, title: String) -> ControlFailure?
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure>
    func run(pane: String?, command: String) -> ControlFailure?
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure>
}

/// Seam for time so wait-loops test with a manual clock.
protocol ControlScheduling: AnyObject {
    func after(_ seconds: Double, _ work: @escaping () -> Void)
}
```

`Sources/QuikTermCore/Control/ControlRouter.swift`:

```swift
import Foundation
import QuikTermControl

/// Wire line in, response out. Owns request validation and the
/// run-with-wait polling loop; everything stateful goes through AppFacade.
final class ControlRouter {
    static let waitPollInterval = 0.5
    static let defaultWaitTimeout = 30.0

    private let facade: AppFacade
    private let scheduler: ControlScheduling

    init(facade: AppFacade, scheduler: ControlScheduling) {
        self.facade = facade
        self.scheduler = scheduler
    }

    func handle(line: String, completion: @escaping (ControlResponse) -> Void) {
        guard let request = ControlCodec.decodeRequest(line) else {
            return completion(.failure(.badRequest, "malformed request"))
        }
        guard request.v == 1 else {
            return completion(.failure(.badRequest, "unsupported protocol version \(request.v)"))
        }
        let args = request.args ?? ControlArgs()

        switch request.cmd {
        case "ping":
            completion(ControlResponse(ok: true, data: ControlData(version: facade.appVersion())))

        case "list":
            completion(ControlResponse(ok: true, data: ControlData(tabs: facade.listTabs())))

        case "new-tab":
            let (tab, pane) = facade.newTab(cwd: args.cwd, title: args.title)
            completion(ControlResponse(ok: true, data: ControlData(tab: tab, pane: pane)))

        case "split":
            let sideBySide: Bool
            switch args.direction {
            case "right": sideBySide = true
            case "down": sideBySide = false
            default:
                return completion(.failure(.badRequest, "split direction must be right or down"))
            }
            complete(facade.split(pane: args.pane, sideBySide: sideBySide, name: args.name)
                .map { ControlData(pane: $0) }, completion)

        case "focus":
            guard let target = args.target else {
                return completion(.failure(.badRequest, "focus needs a target"))
            }
            complete(facade.focus(target: target), completion)

        case "close":
            guard let target = args.target else {
                return completion(.failure(.badRequest, "close needs a target"))
            }
            complete(facade.close(target: target), completion)

        case "name":
            guard let text = args.text else {
                return completion(.failure(.badRequest, "name needs text"))
            }
            complete(facade.namePane(args.pane, name: text), completion)

        case "title":
            guard let tab = args.tab, let text = args.text else {
                return completion(.failure(.badRequest, "title needs a tab and text"))
            }
            complete(facade.titleTab(tab, title: text), completion)

        case "run":
            guard let command = args.text else {
                return completion(.failure(.badRequest, "run needs a command"))
            }
            handleRun(command: command, args: args, completion: completion)

        case "read":
            complete(facade.readText(pane: args.pane, history: args.history)
                .map { ControlData(text: $0) }, completion)

        default:
            completion(.failure(.badRequest, "unknown command: \(request.cmd)"))
        }
    }

    private func handleRun(
        command: String, args: ControlArgs,
        completion: @escaping (ControlResponse) -> Void
    ) {
        switch facade.paneBusy(args.pane) {
        case .failure(let failure):
            return completion(.failure(failure.code, failure.message))
        case .success(true):
            return completion(.failure(.paneBusy, "pane's foreground process is not an idle shell"))
        case .success(false):
            break
        }
        if let failure = facade.run(pane: args.pane, command: command) {
            return completion(.failure(failure.code, failure.message))
        }
        guard args.wait == true else {
            return completion(ControlResponse(ok: true))
        }
        let deadline = args.timeout ?? Self.defaultWaitTimeout
        pollUntilIdle(pane: args.pane, remaining: deadline, completion: completion)
    }

    /// Waits for the shell prompt to come back: the command's process is
    /// the pane's foreground process while it runs, so busy==false means
    /// done. The first poll is one interval in — a command needs a moment
    /// to even start, and an instant busy-check would race it.
    private func pollUntilIdle(
        pane: String?, remaining: Double,
        completion: @escaping (ControlResponse) -> Void
    ) {
        // Strong capture on purpose: the poll chain must outlive external
        // references to the router so completion fires exactly once; it
        // self-terminates within the wait deadline, so nothing leaks.
        scheduler.after(Self.waitPollInterval) {
            switch self.facade.paneBusy(pane) {
            case .failure(let failure): // pane died mid-wait
                completion(.failure(failure.code, failure.message))
            case .success(false):
                self.complete(self.facade.readText(pane: pane, history: nil)
                    .map { ControlData(text: $0) }, completion)
            case .success(true):
                let left = remaining - Self.waitPollInterval
                if left <= 0 {
                    let screen = (try? self.facade.readText(pane: pane, history: nil).get()) ?? ""
                    var resp = ControlResponse.failure(.waitTimeout, "command still running")
                    resp.data = ControlData(text: screen)
                    completion(resp)
                } else {
                    self.pollUntilIdle(pane: pane, remaining: left, completion: completion)
                }
            }
        }
    }

    private func complete(
        _ result: Result<ControlData, ControlFailure>,
        _ completion: (ControlResponse) -> Void
    ) {
        switch result {
        case .success(let data): completion(ControlResponse(ok: true, data: data))
        case .failure(let failure): completion(.failure(failure.code, failure.message))
        }
    }

    private func complete(
        _ failure: ControlFailure?, _ completion: (ControlResponse) -> Void
    ) {
        if let failure { completion(.failure(failure.code, failure.message)) }
        else { completion(ControlResponse(ok: true)) }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter ControlRouterTests`
Expected: PASS (12 tests).

- [ ] **Step 5: Full suite + commit**

```bash
swift test && git add Sources/QuikTermCore/Control Tests/QuikTermTests/ControlRouterTests.swift \
  && git commit -m "feat: control router and app facade seam"
```

---

### Task 6: run --wait polling

**Files:**
- Modify: `Tests/QuikTermTests/ControlRouterTests.swift` (append tests; implementation already landed in Task 5's `pollUntilIdle`)

**Interfaces:**
- Consumes: `FakeFacade`, `ManualScheduler`, `ControlRouter` from Task 5.

- [ ] **Step 1: Write the failing-or-passing wait tests**

Append inside `ControlRouterTests`:

```swift
    func testWaitReturnsScreenWhenPaneGoesIdle() {
        facade.busy = true // the command we type keeps the pane busy...
        var result: ControlResponse?
        router.handle(line: request("run", ControlArgs(text: "make", wait: true))) {
            result = $0
        }
        XCTAssertNil(result) // still waiting
        scheduler.advance(by: 1.0)
        XCTAssertNil(result) // still busy
        facade.busy = false // ...until it finishes
        scheduler.advance(by: 0.5)
        let resp = try! XCTUnwrap(result)
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.data?.text, "screen")
    }

    func testWaitTimesOutWithScreenIncluded() {
        facade.busy = true
        var result: ControlResponse?
        router.handle(line: request("run", ControlArgs(text: "sleep 999", wait: true,
                                                       timeout: 2))) {
            result = $0
        }
        scheduler.advance(by: 2.5)
        let resp = try! XCTUnwrap(result)
        XCTAssertEqual(resp.code, "wait_timeout")
        XCTAssertEqual(resp.data?.text, "screen")
    }

    func testWaitBusyCheckBeforeTypingStillApplies() {
        // busy at request time refuses immediately even with --wait
        facade.busy = true
        facade.busyError = nil
        // note: same as testRunRefusesBusyPane — but --wait must not
        // change the refusal into a wait-for-my-turn.
        let resp = response(for: request("run", ControlArgs(text: "ls", wait: true)))
        XCTAssertEqual(resp.code, "pane_busy")
    }
```

**Wait — contradiction alert:** `testWaitReturnsScreenWhenPaneGoesIdle` sets `facade.busy = true` before the request, which `handleRun` refuses as `pane_busy`. The fake must distinguish "busy at submit time" from "busy after the command starts". Fix the fake, not the router: give `FakeFacade` a `busyAnswers: [Bool]` queue consumed by `paneBusy` (falling back to `busy` when empty), and write the wait tests as:

```swift
    func testWaitReturnsScreenWhenPaneGoesIdle() {
        facade.busyAnswers = [false, true, true, false] // submit, poll, poll, poll
        var result: ControlResponse?
        router.handle(line: request("run", ControlArgs(text: "make", wait: true))) {
            result = $0
        }
        XCTAssertNil(result)
        scheduler.advance(by: 0.5) // poll 1: busy
        scheduler.advance(by: 0.5) // poll 2: busy
        XCTAssertNil(result)
        scheduler.advance(by: 0.5) // poll 3: idle → read screen
        let resp = try! XCTUnwrap(result)
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.data?.text, "screen")
    }

    func testWaitTimesOutWithScreenIncluded() {
        facade.busy = true
        facade.busyAnswers = [false] // idle at submit; busy forever after
        var result: ControlResponse?
        router.handle(line: request("run", ControlArgs(text: "sleep 999", wait: true,
                                                       timeout: 2))) {
            result = $0
        }
        scheduler.advance(by: 2.5)
        let resp = try! XCTUnwrap(result)
        XCTAssertEqual(resp.code, "wait_timeout")
        XCTAssertEqual(resp.data?.text, "screen")
    }
```

with this added to `FakeFacade`:

```swift
    var busyAnswers: [Bool] = []
    // and paneBusy becomes:
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> {
        if let e = busyError { return .failure(e) }
        if !busyAnswers.isEmpty { return .success(busyAnswers.removeFirst()) }
        return .success(busy)
    }
```

- [ ] **Step 2: Run tests**

Run: `swift test --filter ControlRouterTests`
Expected: PASS (15 tests). If `pollUntilIdle` from Task 5 has an off-by-one in `remaining`, these tests catch it — fix the router.

- [ ] **Step 3: Full suite + commit**

```bash
swift test && git add Tests/QuikTermTests/ControlRouterTests.swift \
  && git commit -m "test: run --wait polling and timeout coverage"
```

---

### Task 7: ControlServer socket layer

**Files:**
- Create: `Sources/QuikTermCore/Control/ControlServer.swift`
- Test: `Tests/QuikTermTests/ControlServerTests.swift`

**Interfaces:**
- Produces:

```swift
final class ControlServer {
    /// handler receives one request line (no newline) and must call the
    /// reply closure exactly once, from any thread.
    init(socketPath: String,
         handler: @escaping (String, @escaping (String) -> Void) -> Void)
    func start() throws
    func stop()
}
```

- [ ] **Step 1: Write the failing test**

`Tests/QuikTermTests/ControlServerTests.swift`:

```swift
import XCTest

@testable import QuikTermCore

final class ControlServerTests: XCTestCase {
    private var dir: URL!
    private var server: ControlServer?

    override func setUpWithError() throws {
        // sun_path caps socket paths at 104 bytes; the default
        // temporaryDirectory (/var/folders/…) is too long, so use /tmp.
        dir = URL(fileURLWithPath: "/tmp/qt-ctl-\(UUID().uuidString.prefix(8))",
                  isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        server?.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    private var socketPath: String { dir.appendingPathComponent("control.sock").path }

    /// Minimal blocking test client: connect, send one line, read reply.
    private func roundTrip(_ line: String) throws -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            _ = socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, size)
            }
        }
        XCTAssertEqual(connected, 0, "connect failed: \(String(cString: strerror(errno)))")
        let payload = line + "\n"
        _ = payload.withCString { Darwin.write(fd, $0, strlen($0)) }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
            if buf[0..<n].contains(UInt8(ascii: "\n")) { break }
        }
        return String(decoding: out, as: UTF8.self)
            .trimmingCharacters(in: .newlines)
    }

    func testEchoRoundTripAndPermissions() throws {
        let server = ControlServer(socketPath: socketPath) { line, reply in
            reply("got:" + line)
        }
        self.server = server
        try server.start()

        let perms = try FileManager.default
            .attributesOfItem(atPath: socketPath)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600) // validity: a wrong mode must fail here

        XCTAssertEqual(try roundTrip(#"{"cmd":"ping"}"#), #"got:{"cmd":"ping"}"#)
        XCTAssertEqual(try roundTrip("second"), "got:second") // fresh connection each time
    }

    func testStaleSocketFileIsReplaced() throws {
        FileManager.default.createFile(atPath: socketPath, contents: Data("stale".utf8))
        let server = ControlServer(socketPath: socketPath) { line, reply in reply(line) }
        self.server = server
        try server.start() // must not throw EADDRINUSE
        XCTAssertEqual(try roundTrip("x"), "x")
    }

    func testAsyncReplyDelivered() throws {
        // Replies may come later and from another queue (run --wait).
        let server = ControlServer(socketPath: socketPath) { line, reply in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { reply("late:" + line) }
        }
        self.server = server
        try server.start()
        XCTAssertEqual(try roundTrip("hello"), "late:hello")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter ControlServerTests`
Expected: build FAILURE — `ControlServer` undefined.

- [ ] **Step 3: Write the implementation**

`Sources/QuikTermCore/Control/ControlServer.swift`:

```swift
import Foundation

/// Accepts connections on a Unix socket; one newline-terminated request
/// per connection, one response line back, then the server closes. All
/// socket work stays on private queues — the handler decides threading.
final class ControlServer {
    private let socketPath: String
    private let handler: (String, @escaping (String) -> Void) -> Void
    private let queue = DispatchQueue(label: "quikterm.control-server")
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    /// Requests have no business being big; cap protects the app from a
    /// runaway client.
    private static let maxRequestBytes = 1 << 20

    init(socketPath: String,
         handler: @escaping (String, @escaping (String) -> Void) -> Void) {
        self.socketPath = socketPath
        self.handler = handler
    }

    deinit { stop() }

    func start() throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlServerError.socket(errno) }
        unlink(socketPath) // stale file from a previous run

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard socketPath.utf8.count <= maxLen else {
            Darwin.close(fd)
            throw ControlServerError.pathTooLong
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            _ = socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, size)
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            throw ControlServerError.bind(errno)
        }
        // The socket is a command channel into the user's shells — owner only.
        chmod(socketPath, 0o600)
        guard Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            throw ControlServerError.listen(errno)
        }

        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        source.resume()
        acceptSource = source
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        if listenFD >= 0 {
            Darwin.close(listenFD)
            listenFD = -1
        }
        unlink(socketPath)
    }

    private func acceptOne() {
        let fd = accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        // Each connection is tiny (one line in, one out); a global-queue
        // blocking read keeps the code simple and can't wedge the app.
        DispatchQueue.global(qos: .userInitiated).async { [handler] in
            guard let line = Self.readLine(fd) else {
                Darwin.close(fd)
                return
            }
            handler(line) { response in
                let payload = response + "\n"
                payload.withCString { _ = Darwin.write(fd, $0, strlen($0)) }
                Darwin.close(fd)
            }
        }
    }

    private static func readLine(_ fd: Int32) -> String? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while data.count < maxRequestBytes {
            let n = Darwin.read(fd, &buf, buf.count)
            guard n > 0 else { return nil }
            if let newline = buf[0..<n].firstIndex(of: UInt8(ascii: "\n")) {
                data.append(contentsOf: buf[0..<newline])
                return String(decoding: data, as: UTF8.self)
            }
            data.append(contentsOf: buf[0..<n])
        }
        return nil
    }
}

enum ControlServerError: Error {
    case socket(Int32), bind(Int32), listen(Int32), pathTooLong
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter ControlServerTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Full suite + commit**

```bash
swift test && git add Sources/QuikTermCore/Control/ControlServer.swift Tests/QuikTermTests/ControlServerTests.swift \
  && git commit -m "feat: control socket server"
```

---

### Task 8: TabManager.split(pane:) + live AppFacade + wiring

**Files:**
- Modify: `Sources/QuikTermCore/Tabs/TabManager.swift` (add `split(pane:cwd:sideBySide:)`, refactor `splitActivePane` onto it)
- Create: `Sources/QuikTermCore/Control/AppControlFacade.swift`
- Modify: `Sources/QuikTermCore/App/AppDelegate.swift` (instantiate facade + router + server at startup)
- Test: `Tests/QuikTermTests/TabManagerTests.swift` (append)

**Interfaces:**
- Consumes: everything above; `TabManager` (`tabs`, `activeTab`, `activeIndex`, `newTab(cwd:)`, `closePane(_:)`, `closeTab(at:)`, `select(index:)`, `tab(for:)`), `Tab` (`id: UUID`, `customName`, `title`, `panes: [NSView]`, `activePane`), `PaneContainer` (`surface`, `customTitle`, `refreshTitle()`), `NSView.paneSurface`, `GhosttySurfaceView` (`currentPwd`, `run(command:)`, `surface: ghostty_surface_t?`), `ForegroundCommand.capture(pid:)`, C API `ghostty_surface_foreground_pid`, `ghostty_surface_read_text`, `ghostty_surface_free_text`.
- Produces: `TabManager.split(pane: NSView, cwd: String?, sideBySide: Bool) -> NSView?` (public); `final class AppControlFacade: AppFacade` with `init(tabManager: TabManager, appVersion: String, focusPane: @escaping (NSView) -> Void, persist: @escaping () -> Void)`.

- [ ] **Step 1: Write the failing TabManager test**

Append to `Tests/QuikTermTests/TabManagerTests.swift` (match the file's existing viewFactory pattern — read the file's first test before writing):

```swift
    func testSplitSpecificPaneSplitsThatPaneNotTheActiveOne() {
        let manager = TabManager(viewFactory: { _ in NSView() })
        let tab = manager.newTab(cwd: nil)
        let first = tab.panes[0]
        manager.splitActivePane(cwd: nil, sideBySide: true) // active is now pane 2
        let newPane = manager.split(pane: first, cwd: nil, sideBySide: false)
        XCTAssertNotNil(newPane)
        XCTAssertEqual(tab.panes.count, 3)
        // The new pane sits right after `first` in pane order.
        XCTAssertTrue(tab.panes[1] === newPane)
    }

    func testSplitUnknownPaneReturnsNil() {
        let manager = TabManager(viewFactory: { _ in NSView() })
        manager.newTab(cwd: nil)
        XCTAssertNil(manager.split(pane: NSView(), cwd: nil, sideBySide: true))
    }
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter TabManagerTests`
Expected: build FAILURE — no `split(pane:cwd:sideBySide:)`.

- [ ] **Step 3: Implement TabManager.split and refactor splitActivePane**

In `TabManager` (next to `splitActivePane`, `TabManager.swift:354`):

```swift
    /// Splits a specific pane (control CLI); pane may be the container or
    /// its surface. Returns the new pane, focused.
    @discardableResult
    public func split(pane: NSView, cwd: String?, sideBySide: Bool) -> NSView? {
        guard let tab = tab(for: pane) else { return nil }
        let container = tab.panes.first { $0 === pane || $0.paneSurface === pane } ?? pane
        let newPane = viewFactory(cwd)
        tab.split(pane: container, newPane: newPane, sideBySide: sideBySide)
        onChange?()
        return newPane
    }

    /// Splits the active pane of the active tab, focusing the new pane.
    @discardableResult
    public func splitActivePane(cwd: String?, sideBySide: Bool) -> NSView? {
        guard let tab = activeTab, let pane = tab.activePane else { return nil }
        return split(pane: pane, cwd: cwd, sideBySide: sideBySide)
    }
```

Run: `swift test --filter TabManagerTests` → PASS, then commit:

```bash
swift test && git add Sources/QuikTermCore/Tabs/TabManager.swift Tests/QuikTermTests/TabManagerTests.swift \
  && git commit -m "feat: split a specific pane in TabManager"
```

- [ ] **Step 4: Write AppControlFacade**

`Sources/QuikTermCore/Control/AppControlFacade.swift` (no unit tests — this is the thin
live adapter; its logic is the registry + TabManager, both already tested. Verified
end-to-end in Task 10):

```swift
import AppKit
import GhosttyKit
import QuikTermControl

/// Live AppFacade over TabManager. Handle registries live here so ids
/// stay stable for the app's lifetime regardless of tab order.
final class AppControlFacade: AppFacade {
    private let tabManager: TabManager
    private let version: String
    private let focusPane: (NSView) -> Void
    private let persist: () -> Void
    private let paneIDs = ControlIDRegistry<NSView>(prefix: "%")
    private let tabIDs = ControlIDRegistry<Tab>(prefix: "@")

    init(tabManager: TabManager, appVersion: String,
         focusPane: @escaping (NSView) -> Void,
         persist: @escaping () -> Void) {
        self.tabManager = tabManager
        self.version = appVersion
        self.focusPane = focusPane
        self.persist = persist
    }

    func appVersion() -> String { version }

    func listTabs() -> [TabInfo] {
        tabManager.tabs.enumerated().map { index, tab in
            TabInfo(
                id: tabIDs.id(for: tab),
                position: index + 1,
                title: tab.customName ?? tab.title,
                active: index == tabManager.activeIndex,
                panes: tab.panes.map { pane in
                    let surface = pane.paneSurface
                    return PaneInfo(
                        id: paneIDs.id(for: pane),
                        name: (pane as? PaneContainer)?.customTitle,
                        pwd: surface?.currentPwd,
                        busy: surface.map(isBusy) ?? false,
                        focused: index == tabManager.activeIndex && pane === tab.activePane,
                        width: Int(pane.frame.width),
                        height: Int(pane.frame.height))
                })
        }
    }

    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) {
        let tab = tabManager.newTab(cwd: cwd ?? tabManager.activeTab?.lastCwd)
        if let title { tab.customName = title }
        persist()
        return (tabIDs.id(for: tab),
                tab.panes.first.map { paneIDs.id(for: $0) } ?? "%0")
    }

    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        switch resolvePane(pane) {
        case .failure(let failure): return .failure(failure)
        case .success(let target):
            guard let newPane = tabManager.split(
                pane: target, cwd: target.paneSurface?.currentPwd, sideBySide: sideBySide)
            else { return .failure(.init(code: .notFound, message: "pane vanished")) }
            if let name, let container = newPane as? PaneContainer {
                container.customTitle = name
            }
            persist()
            return .success(paneIDs.id(for: newPane))
        }
    }

    func focus(target: String) -> ControlFailure? {
        if target.hasPrefix("@") {
            guard let tab = tabIDs.object(for: target),
                  let index = tabManager.tabs.firstIndex(where: { $0 === tab })
            else { return notFound(target) }
            tabManager.select(index: index)
            return nil
        }
        guard let pane = paneIDs.object(for: target),
              let tab = tabManager.tab(for: pane),
              let index = tabManager.tabs.firstIndex(where: { $0 === tab })
        else { return notFound(target) }
        tabManager.select(index: index)
        tab.activePane = pane
        focusPane(pane)
        return nil
    }

    func close(target: String) -> ControlFailure? {
        if target.hasPrefix("@") {
            guard let tab = tabIDs.object(for: target),
                  let index = tabManager.tabs.firstIndex(where: { $0 === tab })
            else { return notFound(target) }
            tabManager.closeTab(at: index)
        } else {
            guard let pane = paneIDs.object(for: target) else { return notFound(target) }
            tabManager.closePane(pane)
        }
        persist()
        return nil
    }

    func namePane(_ pane: String?, name: String) -> ControlFailure? {
        switch resolvePane(pane) {
        case .failure(let failure): return failure
        case .success(let target):
            guard let container = target as? PaneContainer else {
                return ControlFailure(code: .notFound, message: "pane has no title bar")
            }
            container.customTitle = name
            persist()
            return nil
        }
    }

    func titleTab(_ tab: String, title: String) -> ControlFailure? {
        guard let target = tabIDs.object(for: tab) else { return notFound(tab) }
        target.customName = title
        tabManager.onChange?() // repaint the tab bar
        persist()
        return nil
    }

    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> {
        resolvePane(pane).map { $0.paneSurface.map(isBusy) ?? false }
    }

    func run(pane: String?, command: String) -> ControlFailure? {
        switch resolvePane(pane) {
        case .failure(let failure): return failure
        case .success(let target):
            guard let surface = target.paneSurface else {
                return ControlFailure(code: .notFound, message: "pane has no surface")
            }
            surface.run(command: command)
            return nil
        }
    }

    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> {
        resolvePane(pane).flatMap { target in
            guard let surface = target.paneSurface,
                  let text = surface.readScreenText(historyLines: history)
            else { return .failure(.init(code: .notFound, message: "pane has no surface")) }
            return .success(text)
        }
    }

    // MARK: - Helpers

    /// nil handle = focused pane of the active tab.
    private func resolvePane(_ handle: String?) -> Result<NSView, ControlFailure> {
        if let handle {
            guard let pane = paneIDs.object(for: handle) else {
                return .failure(.init(code: .notFound, message: "no pane \(handle)"))
            }
            return .success(pane)
        }
        guard let pane = tabManager.activeTab?.activePane else {
            return .failure(.init(code: .notFound, message: "no focused pane"))
        }
        return .success(pane)
    }

    private func isBusy(_ surface: GhosttySurfaceView) -> Bool {
        guard let s = surface.surface else { return false }
        return ForegroundCommand.capture(pid: ghostty_surface_foreground_pid(s)) != nil
    }

    private func notFound(_ handle: String) -> ControlFailure {
        ControlFailure(code: .notFound, message: "no \(handle.hasPrefix("@") ? "tab" : "pane") \(handle)")
    }
}
```

- [ ] **Step 5: Add readScreenText to GhosttySurfaceView**

In `Sources/QuikTermCore/Ghostty/GhosttySurfaceView.swift`, next to `sendText` (~line 295):

```swift
    /// Plain-text dump for the control CLI. Default: the visible screen.
    /// historyLines extends the top of the range into scrollback; the
    /// selection API tolerates out-of-range starts by clamping.
    func readScreenText(historyLines: Int?) -> String? {
        guard let surface else { return nil }
        var selection = ghostty_selection_s()
        selection.rectangle = false
        if historyLines != nil {
            // SCREEN space = scrollback + active area from the very top.
            selection.top_left = ghostty_point_s(
                tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
        } else {
            selection.top_left = ghostty_point_s(
                tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
        }
        selection.bottom_right = ghostty_point_s(
            tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let ptr = text.text else { return nil }
        let full = String(decoding: UnsafeRawBufferPointer(start: ptr, count: Int(text.text_len)),
                          as: UTF8.self)
        guard let historyLines else { return full }
        // Trim to viewport + the requested history depth.
        let lines = full.split(separator: "\n", omittingEmptySubsequences: false)
        let viewportRows = lines.count // upper bound; cheap and safe
        _ = viewportRows
        let keep = historyLines + Int(bounds.height / 10) // never fewer than viewport rows
        return lines.suffix(max(keep, historyLines)).joined(separator: "\n")
    }
```

**Simplification directive:** the `keep` math above is a placeholder-quality guess — replace it during implementation with the simplest honest contract: when `historyLines` is set, return `lines.suffix(historyLines)` **of the full SCREEN text** and document `--history N` as "the last N rows including the visible screen". Update the spec's `--history` sentence to match ("last N rows of screen+scrollback"). Do not invent viewport-row math the C API doesn't offer.

- [ ] **Step 6: Wire into AppDelegate**

In `AppDelegate` (find `applicationDidFinishLaunching`; `tabManager` and `persistSession()` already exist — see `AppDelegate.swift:265-291` for the session snapshot pattern). Add a property and a setup call:

```swift
    private var controlServer: ControlServer?
    private var controlRouter: ControlRouter?

    /// GCD-backed scheduler for run --wait polling.
    private final class MainQueueScheduler: ControlScheduling {
        func after(_ seconds: Double, _ work: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    func startControlServer() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let facade = AppControlFacade(
            tabManager: tabManager,
            appVersion: version,
            focusPane: { [weak self] pane in
                guard let surface = pane.paneSurface else { return }
                self?.panel?.makeFirstResponder(surface)
            },
            persist: { [weak self] in self?.persistSession() })
        let router = ControlRouter(facade: facade, scheduler: MainQueueScheduler())
        controlRouter = router
        let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                           in: .userDomainMask)[0]
            .appendingPathComponent("QuikTerm", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let server = ControlServer(socketPath: dir.appendingPathComponent("control.sock").path) {
            line, reply in
            // Socket thread → main thread: all facade work touches AppKit.
            DispatchQueue.main.async {
                router.handle(line: line) { response in
                    reply(ControlCodec.encode(response))
                }
            }
        }
        controlServer = server
        do { try server.start() } catch {
            NSLog("QuikTerm control server failed to start: \(error)")
        }
    }
```

Adjustments to make while wiring (read the real AppDelegate first): the window property may not be named `panel` — use whatever `AppDelegate` calls its main window/panel for `makeFirstResponder`; `persistSession()` visibility; add `import QuikTermControl` at the top; call `startControlServer()` at the end of `applicationDidFinishLaunching`.

- [ ] **Step 7: Full suite + commit**

```bash
swift test && git add Sources/QuikTermCore Tests/QuikTermTests \
  && git commit -m "feat: live control facade wired to a socket server"
```

---

### Task 9: quikterm executable + bundle/signing + docs

**Files:**
- Modify: `Package.swift` (add executable target)
- Create: `Sources/QuikTermCLI/main.swift`
- Modify: `Makefile` (bundle + ad-hoc sign the CLI)
- Modify: `.github/workflows/release.yml` (sign the nested CLI before the app)
- Modify: `README.md`, `Sources/QuikTermCore/App/HelpView.swift` (document)
- Modify: `Sources/QuikTermCore/App/AppDelegate.swift` (menu item "Install CLI…")

**Interfaces:**
- Consumes: `CLICommand.parse`, `CLIOutput.render`, `ControlCodec` from QuikTermControl.

- [ ] **Step 1: Add the executable target**

In `Package.swift` targets:

```swift
.executableTarget(
    name: "QuikTermCLI",
    dependencies: ["QuikTermControl"],
    path: "Sources/QuikTermCLI"
),
```

- [ ] **Step 2: Write main.swift**

`Sources/QuikTermCLI/main.swift`:

```swift
import Darwin
import Foundation
import QuikTermControl

/// quikterm — control a running QuikTerm. Thin by design: parse argv,
/// one request over the control socket, print, exit. Logic lives in
/// QuikTermControl where it is unit-tested.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let invocation: CLIInvocation
switch CLICommand.parse(Array(CommandLine.arguments.dropFirst())) {
case .failure(let error): fail(error.message)
case .success(let inv): invocation = inv
}

let socketPath = FileManager.default.urls(for: .applicationSupportDirectory,
                                          in: .userDomainMask)[0]
    .appendingPathComponent("QuikTerm/control.sock").path

let fd = socket(AF_UNIX, SOCK_STREAM, 0)
guard fd >= 0 else { fail("socket() failed") }
var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
guard socketPath.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else {
    fail("socket path too long: \(socketPath)")
}
withUnsafeMutableBytes(of: &addr.sun_path) { raw in
    _ = socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
}
let connected = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
}
guard connected == 0 else {
    fail("QuikTerm isn't running (or is an old version without the control socket)")
}

let payload = ControlCodec.encodeRequestLine(invocation.request) + "\n"
_ = payload.withCString { write(fd, $0, strlen($0)) }

var response = Data()
var buf = [UInt8](repeating: 0, count: 65536)
while true {
    let n = read(fd, &buf, buf.count)
    if n <= 0 { break }
    response.append(contentsOf: buf[0..<n])
    if buf[0..<n].contains(UInt8(ascii: "\n")) { break }
}
close(fd)

let rawLine = String(decoding: response, as: UTF8.self)
    .trimmingCharacters(in: .newlines)
guard let decoded = try? JSONDecoder().decode(ControlResponse.self, from: Data(rawLine.utf8))
else { fail("unreadable response: \(rawLine)") }

let rendered = CLIOutput.render(decoded, rawLine: rawLine, json: invocation.json)
print(rendered.text)
exit(rendered.exitCode)
```

This needs one addition to `ControlCodec` (TDD it in `ControlProtocolTests` first — test that `encodeRequestLine` round-trips through `decodeRequest`):

```swift
    /// Wire form of a request (CLI side).
    public static func encodeRequestLine(_ request: ControlRequest) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(request) else { return #"{"cmd":"ping","v":1}"# }
        return String(decoding: data, as: UTF8.self)
    }
```

Note: `run --wait` can take up to the timeout; the CLI's blocking read simply waits — no client-side timeout logic (the server always answers by deadline+poll interval).

- [ ] **Step 3: Bundle + sign**

Makefile `app` target — add after the `cp $(BINARY) ...` line:

```makefile
	cp .build/release/QuikTermCLI $(APP)/Contents/MacOS/quikterm
```

(the trailing `codesign --force --sign - $(APP)` line already ad-hoc signs; add before it:)

```makefile
	codesign --force --sign - $(APP)/Contents/MacOS/quikterm
```

`.github/workflows/release.yml` — in the "Sign (Developer ID, hardened runtime)" step, sign the nested binary first:

```yaml
      - name: Sign (Developer ID, hardened runtime)
        run: |
          codesign --force --options runtime --timestamp \
            --sign "$SIGN_IDENTITY" build/QuikTerm.app/Contents/MacOS/quikterm
          codesign --force --options runtime --timestamp \
            --sign "$SIGN_IDENTITY" build/QuikTerm.app
          codesign --verify --strict --deep --verbose=2 build/QuikTerm.app
```

- [ ] **Step 4: "Install CLI…" menu item + docs**

AppDelegate menu construction (find where "Edit Config…" is added; insert nearby):

```swift
        menu.addItem(withTitle: "Install CLI…", action: #selector(installCLI), keyEquivalent: "")
```

```swift
    @objc func installCLI() {
        let source = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/quikterm").path
        let dest = "/usr/local/bin/quikterm"
        let fm = FileManager.default
        try? fm.removeItem(atPath: dest)
        if (try? fm.createSymbolicLink(atPath: dest, withDestinationPath: source)) != nil {
            let alert = NSAlert()
            alert.messageText = "quikterm installed"
            alert.informativeText = "Symlinked \(dest) → the app bundle."
            alert.runModal()
        } else {
            // /usr/local/bin isn't always user-writable; hand over the command.
            let alert = NSAlert()
            alert.messageText = "Couldn't write \(dest)"
            alert.informativeText = "Run this in a terminal:\n\nsudo ln -sf \"\(source)\" \(dest)"
            alert.runModal()
        }
    }
```

README — new section after "Command palette":

```markdown
## Control CLI (for humans and AI agents)

The app listens on a local control socket
(`~/Library/Application Support/QuikTerm/control.sock`, owner-only). The
bundled `quikterm` CLI drives it — menu bar → "Install CLI…" symlinks it
into /usr/local/bin:

    quikterm list                       # tabs and panes with stable ids
    quikterm new-tab --title build      # open + name a tab
    quikterm split %1 right --name logs # split a pane
    quikterm run %2 "make test" --wait  # type a command, wait, get the screen
    quikterm read %2                    # dump a pane's screen
    quikterm name %2 "api server"       # rename a pane

Add `--json` for machine-readable output. `run` refuses panes whose
foreground process isn't an idle shell (`pane_busy`), so agents can't
type into vim by mistake. Exit codes: 0 ok, 1 error, 2 wait timeout.
```

HelpView — add a section after "Saved tabs":

```swift
            Section(title: "Control CLI", items: [
                ("quikterm", "bundled CLI drives QuikTerm (menu bar → Install CLI…)"),
                ("list / new-tab / split / run / read", "agents can open, name, drive, and inspect panes"),
                ("--json", "machine-readable output for scripts and AI agents"),
            ]),
```

- [ ] **Step 5: Build the app and verify the binary landed**

```bash
make app && ls -l build/QuikTerm.app/Contents/MacOS/
```
Expected: both `QuikTerm` and `quikterm` present.

- [ ] **Step 6: Full suite + commit**

```bash
swift test && git add -A && git commit -m "feat: quikterm control CLI, bundling, and docs"
```

---

### Task 10: End-to-end smoke test (manual, scripted)

**Files:** none (verification only; fix whatever it exposes before calling the feature done)

- [ ] **Step 1: Launch the dev build**

```bash
make app && ./build/QuikTerm.app/Contents/MacOS/QuikTerm &
sleep 2
```

- [ ] **Step 2: Exercise every command**

```bash
CLI=build/QuikTerm.app/Contents/MacOS/quikterm
$CLI ping                                  # QuikTerm <version>
$CLI list --json                           # one tab, one pane, ids present
$CLI new-tab --title agents --cwd /tmp     # prints @N %N
$CLI split right --name logs               # prints %N
$CLI name "main work"                      # names the focused pane
$CLI run "echo control-cli-works" --wait   # output contains control-cli-works
$CLI read                                  # same screen text
$CLI run %1 "sleep 5" --wait --timeout 2; echo "exit=$?"   # exit=2
$CLI focus @1
$CLI close %2                              # logs pane closes
$CLI bogus; echo "exit=$?"                 # usage on stderr, exit=1
```

- [ ] **Step 3: Verify socket permissions and busy-guard**

```bash
stat -f '%Lp' ~/Library/Application\ Support/QuikTerm/control.sock   # 600
$CLI run %1 "vim" && sleep 1 && $CLI run %1 "echo nope"; echo "exit=$?"
# second run must print a pane_busy error, exit=1; then quit vim manually
```

- [ ] **Step 4: Quit the dev instance, update graph, commit any fixes**

```bash
git add -A && git commit -m "fix: control CLI e2e findings" # only if fixes were needed
```

---

## Self-Review Notes

- **Spec coverage:** list/new-tab/split/focus/close/name/title/run(±wait)/read/ping — Tasks 2, 5, 6, 8; socket+0600+stale removal — Task 7; ids — Task 4; CLI+bundle+Install CLI+docs — Task 9; error codes and exit codes — Tasks 3, 5. `--history` ships with the simplified "last N rows of screen+scrollback" contract (Task 8 Step 5 directive) — update the spec file's read sentence in the same commit.
- **Known judgment calls for the implementer:** AppDelegate property names (window/panel) and menu insertion point must be read from the real file (Task 8 Step 6, Task 9 Step 4 call this out); `CLIOutput` list-format spacing is defined by its test.
- **Type consistency check:** `ControlArgs.name` (split --name) vs `text` (name/title commands) — CLICommand maps `name <text>` positional to `args.text`, `split --name` to `args.name`; ControlRouter reads them accordingly. Verified consistent across Tasks 2 and 5.
