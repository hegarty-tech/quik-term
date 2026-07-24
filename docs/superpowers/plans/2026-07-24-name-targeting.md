# Name-Based CLI Targeting Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let `quikterm` commands address panes and tabs by name (`quikterm run logs "make test"`, `quikterm read build/logs`) with an `ambiguous` error carrying structured candidates when names collide.

**Architecture:** The CLI passes target strings through unchanged; a new pure resolver (`ControlNameResolver`) in QuikTermCore turns names into `%`/`@` ids against a `listTabs()` snapshot, called by `ControlRouter` in a single pre-pass before command dispatch. The protocol gains one error code (`ambiguous`) and one optional `ControlData` field (`candidates`). Spec: `docs/superpowers/specs/2026-07-24-name-targeting-design.md`.

**Tech Stack:** Swift 5.9 SwiftPM, XCTest. Targets: QuikTermControl (protocol + CLI parsing, AppKit-free), QuikTermCore (router + resolver), QuikTermCLI (untouched).

## Global Constraints

- Protocol version stays 1; all wire changes are additive.
- New error code string is exactly `ambiguous`; the existing four (`bad_request`, `not_found`, `pane_busy`, `wait_timeout`) are unchanged.
- `CandidateInfo` fields exactly: `id`, `kind` (values `"pane"` or `"tab"`), `tab` (containing tab title; nil/omitted for tab candidates), `name`.
- Name matching is case-insensitive exact via Swift `lowercased()` — no prefix or substring matching.
- Sigils are authoritative: targets starting with `%`/`@` never go through name matching.
- Pane-wins applies only to the `target` field (focus/close, kind `.either`) and only when exactly one pane matches; two matches of one kind are always ambiguous.
- The first `/` in a path target splits tab from pane (pane names may contain `/`; tab titles containing `/` are not path-addressable).
- Exit codes unchanged: 0 ok, 1 error (including `ambiguous`), 2 wait timeout.
- `swift test` runs TWO bundles (QuikTermTests.xctest and QuikTermControlTests.xctest) and prints an "All tests passed" style line PER BUNDLE — report both summaries; one green line is not the whole suite.
- Baseline before this plan: 305 tests in QuikTermTests, 18 in QuikTermControlTests, all green.
- Every commit message ends with: `Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>`
- Work from repo root `/Users/wmhegarty/work/personal/quik-term`. Do not touch `vendor/ghostty` or `Frameworks/`.

---

### Task 1: Protocol additions — `ambiguous` code, `CandidateInfo`, `ControlData.candidates`

**Files:**
- Modify: `Sources/QuikTermControl/ControlProtocol.swift`
- Test: `Tests/QuikTermControlTests/ControlProtocolTests.swift`

**Interfaces:**
- Consumes: nothing new.
- Produces: `ControlErrorCode.ambiguous` (raw `"ambiguous"`); `public struct CandidateInfo { id: String; kind: String; tab: String?; name: String }` with memberwise `init(id:kind:tab:name:)`; `ControlData.candidates: [CandidateInfo]?` with `candidates:` added last in its init (default nil). Later tasks (2, 4, 5) rely on these exact names.

- [ ] **Step 1: Write the failing tests**

Append inside `final class ControlProtocolTests` in `Tests/QuikTermControlTests/ControlProtocolTests.swift`:

```swift
    func testAmbiguousResponseEncodesCandidates() {
        var resp = ControlResponse.failure(.ambiguous, "\"logs\" is ambiguous — matches:")
        resp.data = ControlData(candidates: [
            CandidateInfo(id: "%3", kind: "pane", tab: "build", name: "logs")
        ])
        let line = ControlCodec.encode(resp)
        XCTAssertTrue(line.contains(#""code":"ambiguous""#), line)
        XCTAssertTrue(
            line.contains(#""candidates":[{"id":"%3","kind":"pane","name":"logs","tab":"build"}]"#),
            line)
    }

    func testCandidatesRoundTrip() throws {
        let original = ControlResponse(
            ok: false, code: "ambiguous", error: "ambiguous",
            data: ControlData(candidates: [
                CandidateInfo(id: "%3", kind: "pane", tab: "build", name: "logs"),
                CandidateInfo(id: "@2", kind: "tab", tab: nil, name: "logs"),
            ]))
        let line = ControlCodec.encode(original)
        let decoded = try JSONDecoder().decode(ControlResponse.self, from: Data(line.utf8))
        XCTAssertEqual(decoded, original)
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter ControlProtocolTests`
Expected: COMPILE ERROR — `type 'ControlErrorCode' has no member 'ambiguous'` and `cannot find 'CandidateInfo' in scope`. A compile failure is the RED state for additive API tests.

- [ ] **Step 3: Implement the protocol additions**

In `Sources/QuikTermControl/ControlProtocol.swift`, change `ControlErrorCode`:

```swift
public enum ControlErrorCode: String, Codable {
    case badRequest = "bad_request"
    case notFound = "not_found"
    case paneBusy = "pane_busy"
    case waitTimeout = "wait_timeout"
    case ambiguous = "ambiguous"
}
```

Add after the `TabInfo` struct:

```swift
/// One match for an ambiguous name — enough for a caller to retry by id.
public struct CandidateInfo: Codable, Equatable {
    public var id: String
    public var kind: String        // "pane" | "tab"
    public var tab: String?        // containing tab title; nil for tabs
    public var name: String

    public init(id: String, kind: String, tab: String?, name: String) {
        self.id = id; self.kind = kind; self.tab = tab; self.name = name
    }
}
```

Replace the `ControlData` struct:

```swift
public struct ControlData: Codable, Equatable {
    public var version: String?
    public var tabs: [TabInfo]?
    public var tab: String?
    public var pane: String?
    public var text: String?
    public var candidates: [CandidateInfo]?

    public init(version: String? = nil, tabs: [TabInfo]? = nil,
                tab: String? = nil, pane: String? = nil, text: String? = nil,
                candidates: [CandidateInfo]? = nil) {
        self.version = version; self.tabs = tabs; self.tab = tab
        self.pane = pane; self.text = text; self.candidates = candidates
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter ControlProtocolTests`
Expected: PASS (7 tests: the existing 5 plus the 2 new ones).

- [ ] **Step 5: Run the full suite**

Run: `swift test`
Expected: both bundles pass (existing `ControlData` call sites use labeled defaults, so the added parameter is source-compatible).

- [ ] **Step 6: Commit**

```bash
git add Sources/QuikTermControl/ControlProtocol.swift Tests/QuikTermControlTests/ControlProtocolTests.swift
git commit -m "feat: ambiguous error code and structured candidates in control protocol

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 2: `ControlNameResolver` — pure name → id resolution

**Files:**
- Create: `Sources/QuikTermCore/Control/ControlNameResolver.swift`
- Test: `Tests/QuikTermTests/ControlNameResolverTests.swift` (create)
- Modify: `docs/superpowers/specs/2026-07-24-name-targeting-design.md` (one edge-case bullet, Step 5)

**Interfaces:**
- Consumes: `TabInfo`, `PaneInfo`, `CandidateInfo` from QuikTermControl (Task 1).
- Produces (internal to QuikTermCore, used by Task 4):
  - `enum TargetKind { case pane, tab, either }`
  - `enum ResolvedTarget: Equatable { case pane(String); case tab(String); var id: String }`
  - `enum ResolveFailure: Error, Equatable { case badRequest(String); case notFound(String); case ambiguous(message: String, candidates: [CandidateInfo]) }`
  - `enum ControlNameResolver { static func resolve(target: String, kind: TargetKind, tabs: [TabInfo]) -> Result<ResolvedTarget, ResolveFailure> }`

- [ ] **Step 1: Write the failing tests**

Create `Tests/QuikTermTests/ControlNameResolverTests.swift`:

```swift
import QuikTermControl
import XCTest

@testable import QuikTermCore

final class ControlNameResolverTests: XCTestCase {
    private func pane(_ id: String, _ name: String?) -> PaneInfo {
        PaneInfo(id: id, name: name, pwd: nil, busy: false,
                 focused: false, width: 80, height: 24)
    }

    private func tab(_ id: String, _ title: String, _ panes: [PaneInfo]) -> TabInfo {
        TabInfo(id: id, position: 1, title: title, active: false, panes: panes)
    }

    /// build: logs, api • deploy: logs • tab "logs" with an unnamed pane
    private var world: [TabInfo] {
        [
            tab("@1", "build", [pane("%1", "logs"), pane("%2", "api")]),
            tab("@2", "deploy", [pane("%3", "logs")]),
            tab("@3", "logs", [pane("%4", nil)]),
        ]
    }

    private func resolve(_ target: String, _ kind: TargetKind,
                         _ tabs: [TabInfo]) -> Result<ResolvedTarget, ResolveFailure> {
        ControlNameResolver.resolve(target: target, kind: kind, tabs: tabs)
    }

    func testSigilsPassThroughUntouched() {
        XCTAssertEqual(resolve("%9", .pane, []), .success(.pane("%9")))
        XCTAssertEqual(resolve("@9", .either, []), .success(.tab("@9")))
    }

    func testUniqueBareNameResolvesPane() {
        XCTAssertEqual(resolve("api", .pane, world), .success(.pane("%2")))
    }

    func testMatchingIsCaseInsensitiveExact() {
        XCTAssertEqual(resolve("API", .pane, world), .success(.pane("%2")))
        guard case .failure(.notFound) = resolve("ap", .pane, world) else {
            return XCTFail("prefix must not match")
        }
    }

    func testPathFormQualifiesByTab() {
        XCTAssertEqual(resolve("deploy/logs", .pane, world), .success(.pane("%3")))
        XCTAssertEqual(resolve("Build/Logs", .pane, world), .success(.pane("%1")))
    }

    func testFirstSlashSplitsSoPaneNamesMayContainSlash() {
        let tabs = [tab("@1", "t", [pane("%1", "a/b")])]
        XCTAssertEqual(resolve("t/a/b", .pane, tabs), .success(.pane("%1")))
    }

    func testAmbiguousBareNameListsAllCandidates() {
        guard case .failure(.ambiguous(let message, let candidates)) =
            resolve("logs", .pane, world) else {
            return XCTFail("expected ambiguous")
        }
        XCTAssertEqual(message, "\"logs\" is ambiguous — matches:")
        XCTAssertEqual(candidates, [
            CandidateInfo(id: "%1", kind: "pane", tab: "build", name: "logs"),
            CandidateInfo(id: "%3", kind: "pane", tab: "deploy", name: "logs"),
        ])
    }

    func testAmbiguousWithinOneTab() {
        let tabs = [tab("@1", "t", [pane("%1", "x"), pane("%2", "x")])]
        guard case .failure(.ambiguous(_, let candidates)) = resolve("t/x", .pane, tabs) else {
            return XCTFail("expected ambiguous")
        }
        XCTAssertEqual(candidates.map(\.id), ["%1", "%2"])
    }

    func testEitherKindPaneWinsOverTab() {
        // pane "logs" ambiguous among panes → no pane win; make it unique:
        let tabs = [
            tab("@1", "build", [pane("%1", "logs")]),
            tab("@2", "logs", [pane("%2", nil)]),
        ]
        XCTAssertEqual(resolve("logs", .either, tabs), .success(.pane("%1")))
    }

    func testEitherKindTwoPanesStillAmbiguousDespiteTab() {
        guard case .failure(.ambiguous(_, let candidates)) =
            resolve("logs", .either, world) else {
            return XCTFail("expected ambiguous")
        }
        XCTAssertEqual(candidates, [
            CandidateInfo(id: "%1", kind: "pane", tab: "build", name: "logs"),
            CandidateInfo(id: "%3", kind: "pane", tab: "deploy", name: "logs"),
            CandidateInfo(id: "@3", kind: "tab", tab: nil, name: "logs"),
        ])
    }

    func testEitherKindFallsBackToUniqueTab() {
        XCTAssertEqual(resolve("build", .either, world), .success(.tab("@1")))
    }

    func testTabKindIgnoresPanesAndPaths() {
        guard case .failure(.notFound) = resolve("api", .tab, world) else {
            return XCTFail("pane names must not match tab kind")
        }
        // A tab titled with "/" is matched literally under .tab kind.
        let tabs = [tab("@1", "web/api", [])]
        XCTAssertEqual(resolve("web/api", .tab, tabs), .success(.tab("@1")))
    }

    func testUnnamedPanesNeverMatch() {
        guard case .failure(.notFound) = resolve("logs/anything", .pane, world) else {
            return XCTFail("unnamed pane must not match")
        }
    }

    func testNotFoundMessagesNameTheKind() {
        XCTAssertEqual(resolve("nope", .pane, world),
                       .failure(.notFound("no pane named \"nope\"")))
        XCTAssertEqual(resolve("nope", .tab, world),
                       .failure(.notFound("no tab titled \"nope\"")))
        XCTAssertEqual(resolve("nope", .either, world),
                       .failure(.notFound("no pane or tab named \"nope\"")))
    }

    func testBadRequests() {
        XCTAssertEqual(resolve("", .pane, world),
                       .failure(.badRequest("empty target")))
        XCTAssertEqual(resolve("build/", .pane, world),
                       .failure(.badRequest("path form needs tab/pane, got \"build/\"")))
        XCTAssertEqual(resolve("/logs", .pane, world),
                       .failure(.badRequest("path form needs tab/pane, got \"/logs\"")))
    }

    func testPathIntoMissingTabIsNotFound() {
        XCTAssertEqual(resolve("nosuch/logs", .pane, world),
                       .failure(.notFound("no tab titled \"nosuch\"")))
        XCTAssertEqual(resolve("build/nope", .pane, world),
                       .failure(.notFound("no pane named \"nope\" in tab \"build\"")))
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter ControlNameResolverTests`
Expected: COMPILE ERROR — `cannot find 'ControlNameResolver' in scope` (and `TargetKind`, `ResolvedTarget`, `ResolveFailure`).

- [ ] **Step 3: Implement the resolver**

Create `Sources/QuikTermCore/Control/ControlNameResolver.swift`:

```swift
import QuikTermControl

/// Which namespace a command's target may match.
enum TargetKind { case pane, tab, either }

/// A resolved control target: a %pane or @tab id.
enum ResolvedTarget: Equatable {
    case pane(String)
    case tab(String)

    var id: String {
        switch self {
        case .pane(let id), .tab(let id): return id
        }
    }
}

/// Name-resolution failure; the router maps these onto wire responses.
enum ResolveFailure: Error, Equatable {
    case badRequest(String)
    case notFound(String)
    case ambiguous(message: String, candidates: [CandidateInfo])
}

/// Turns a target string (id, bare name, or tab/pane path) into a %/@ id
/// against a listTabs() snapshot. Pure — all state comes in as arguments.
/// Matching is case-insensitive exact; sigils bypass matching entirely.
enum ControlNameResolver {
    static func resolve(
        target: String, kind: TargetKind, tabs: [TabInfo]
    ) -> Result<ResolvedTarget, ResolveFailure> {
        guard !target.isEmpty else { return .failure(.badRequest("empty target")) }
        if target.hasPrefix("%") { return .success(.pane(target)) }
        if target.hasPrefix("@") { return .success(.tab(target)) }
        // Tab titles may contain "/" — only pane-capable kinds read paths.
        if kind != .tab, target.contains("/") {
            return resolvePath(target, tabs: tabs)
        }

        let panes: [CandidateInfo] =
            kind == .tab ? [] : paneCandidates(named: target, in: tabs)
        let tabMatches: [CandidateInfo] =
            kind == .pane ? [] : tabCandidates(titled: target, in: tabs)

        if kind == .either, panes.count == 1 {
            return .success(.pane(panes[0].id)) // pane wins over tab matches
        }
        let all = panes + tabMatches
        switch all.count {
        case 0:
            return .failure(.notFound(notFoundMessage(target, kind: kind)))
        case 1:
            return .success(all[0].kind == "tab" ? .tab(all[0].id) : .pane(all[0].id))
        default:
            return .failure(.ambiguous(
                message: "\"\(target)\" is ambiguous — matches:", candidates: all))
        }
    }

    /// tab/pane path: the FIRST "/" splits, so pane names may contain "/".
    private static func resolvePath(
        _ target: String, tabs: [TabInfo]
    ) -> Result<ResolvedTarget, ResolveFailure> {
        let slash = target.firstIndex(of: "/")!
        let tabPart = String(target[..<slash])
        let panePart = String(target[target.index(after: slash)...])
        guard !tabPart.isEmpty, !panePart.isEmpty else {
            return .failure(.badRequest("path form needs tab/pane, got \"\(target)\""))
        }
        let matchingTabs = tabs.filter { $0.title.lowercased() == tabPart.lowercased() }
        guard !matchingTabs.isEmpty else {
            return .failure(.notFound("no tab titled \"\(tabPart)\""))
        }
        let panes = matchingTabs.flatMap { tab in
            tab.panes
                .filter { ($0.name ?? "").lowercased() == panePart.lowercased() }
                .map { CandidateInfo(id: $0.id, kind: "pane", tab: tab.title, name: $0.name ?? "") }
        }
        switch panes.count {
        case 0:
            return .failure(.notFound("no pane named \"\(panePart)\" in tab \"\(tabPart)\""))
        case 1:
            return .success(.pane(panes[0].id))
        default:
            return .failure(.ambiguous(
                message: "\"\(target)\" is ambiguous — matches:", candidates: panes))
        }
    }

    private static func paneCandidates(named name: String, in tabs: [TabInfo]) -> [CandidateInfo] {
        let needle = name.lowercased()
        return tabs.flatMap { tab in
            tab.panes
                .filter { ($0.name ?? "").lowercased() == needle }
                .map { CandidateInfo(id: $0.id, kind: "pane", tab: tab.title, name: $0.name ?? "") }
        }
    }

    private static func tabCandidates(titled title: String, in tabs: [TabInfo]) -> [CandidateInfo] {
        let needle = title.lowercased()
        return tabs
            .filter { $0.title.lowercased() == needle }
            .map { CandidateInfo(id: $0.id, kind: "tab", tab: nil, name: $0.title) }
    }

    private static func notFoundMessage(_ target: String, kind: TargetKind) -> String {
        switch kind {
        case .pane: return "no pane named \"\(target)\""
        case .tab: return "no tab titled \"\(target)\""
        case .either: return "no pane or tab named \"\(target)\""
        }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter ControlNameResolverTests`
Expected: PASS (15 tests).

- [ ] **Step 5: Update the spec's slash edge case to match the first-slash rule**

In `docs/superpowers/specs/2026-07-24-name-targeting-design.md`, replace this bullet:

```
- A pane whose name contains a literal `/` may exist but cannot be addressed
  via the path form (no escaping mechanism); use its `%id`.
```

with:

```
- The first `/` splits tab from pane, so a pane named `a/b` is addressable
  as `tab/a/b`. A tab whose title contains `/` cannot appear in the path
  form, and for pane/dual commands a bare name containing `/` is always
  read as a path — use `@id`/`%id` in those cases. Tab-only commands
  (`title`) never path-split, so slash-y tab titles match literally there.
```

- [ ] **Step 6: Commit**

```bash
git add Sources/QuikTermCore/Control/ControlNameResolver.swift Tests/QuikTermTests/ControlNameResolverTests.swift docs/superpowers/specs/2026-07-24-name-targeting-design.md
git commit -m "feat: pure name->id resolver for control targets

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 3: CLI grammar — accept bare names and paths

**Files:**
- Modify: `Sources/QuikTermControl/CLICommand.swift`
- Test: `Tests/QuikTermControlTests/CLICommandTests.swift`

**Interfaces:**
- Consumes: nothing new (pure argv parsing; names travel as opaque strings in the existing `pane`/`tab`/`target` fields).
- Produces: parse behavior later tasks' users rely on — one positional to `run`/`name` is the command/text, two means the first is the target; `focus`/`close`/`title` accept any word; `read` accepts any single word; `split` accepts a bare target before the direction.

- [ ] **Step 1: Write the failing tests**

Append inside `final class CLICommandTests` in `Tests/QuikTermControlTests/CLICommandTests.swift`:

```swift
    func testFocusCloseTitleAcceptBareNames() throws {
        XCTAssertEqual(try parsed(["focus", "logs"]).request.args?.target, "logs")
        XCTAssertEqual(try parsed(["close", "build/logs"]).request.args?.target, "build/logs")
        let title = try parsed(["title", "build", "new title"])
        XCTAssertEqual(title.request.args?.tab, "build")
        XCTAssertEqual(title.request.args?.text, "new title")
    }

    func testRunOnePositionalIsTheCommand() throws {
        let inv = try parsed(["run", "logs"])
        XCTAssertNil(inv.request.args?.pane)
        XCTAssertEqual(inv.request.args?.text, "logs")
    }

    func testRunTwoPositionalsFirstIsTheTarget() throws {
        let inv = try parsed(["run", "logs", "make test", "--wait"])
        XCTAssertEqual(inv.request.args?.pane, "logs")
        XCTAssertEqual(inv.request.args?.text, "make test")
        XCTAssertEqual(inv.request.args?.wait, true)
    }

    func testNameTwoPositionalsFirstIsTheTarget() throws {
        let inv = try parsed(["name", "logs", "api server"])
        XCTAssertEqual(inv.request.args?.pane, "logs")
        XCTAssertEqual(inv.request.args?.text, "api server")
    }

    func testSplitBareTargetBeforeDirection() throws {
        let inv = try parsed(["split", "logs", "right"])
        XCTAssertEqual(inv.request.args?.pane, "logs")
        XCTAssertEqual(inv.request.args?.direction, "right")
        XCTAssertNil(try parsed(["split", "down"]).request.args?.pane)
    }

    func testReadBareTarget() throws {
        XCTAssertEqual(try parsed(["read", "build/logs"]).request.args?.pane, "build/logs")
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter CLICommandTests`
Expected: FAIL — `testFocusCloseTitleAcceptBareNames`, `testRunTwoPositionalsFirstIsTheTarget`, `testNameTwoPositionalsFirstIsTheTarget`, `testSplitBareTargetBeforeDirection`, `testReadBareTarget` fail (bare words rejected or misparsed today). `testRunOnePositionalIsTheCommand` may already pass — that is expected (it pins today's behavior against regression).

- [ ] **Step 3: Implement the grammar changes**

In `Sources/QuikTermControl/CLICommand.swift`:

Replace the `usage` constant:

```swift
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
      ping

    targets: a %N pane id, @N tab id, a name (case-insensitive), or a
    tab/pane path. With run and name, a bare-name target needs both
    positionals: `run logs "make test"` targets the pane named logs,
    `run logs` runs the command `logs` in the focused pane.
    """
```

Below `takePane()` add:

```swift
        /// Bare-name target for commands with a required positional after
        /// the optional target: only unambiguous when another word follows.
        func takeTargetBeforeRequired() -> String? {
            takePane() ?? (words.count >= 2 ? words.removeFirst() : nil)
        }
```

Change the `split` case's target line from `args.pane = takePane()` to:

```swift
            args.pane = takeTargetBeforeRequired()
```

Replace the `focus`/`close` case:

```swift
        case "focus", "close":
            guard let target = words.popFirstIfPresent()
            else { return fail("\(cmd) needs a pane or tab (id, name, or tab/pane)") }
            args.target = target
            guard words.isEmpty else { return fail("unexpected argument \(words[0])") }
```

Replace the `name` case's target line from `args.pane = takePane()` to:

```swift
            args.pane = takeTargetBeforeRequired()
```

Replace the `title` case's tab guard:

```swift
        case "title":
            guard let tab = words.popFirstIfPresent()
            else { return fail("title needs a tab") }
            args.tab = tab
```

(keep the rest of the `title` case unchanged.)

Change the `run` case's target line from `args.pane = takePane()` to:

```swift
            args.pane = takeTargetBeforeRequired()
```

Change the `read` case's target line from `args.pane = takePane()` to:

```swift
            args.pane = takePane() ?? words.popFirstIfPresent()
```

Also update the type comment above the enum:

```swift
/// argv → ControlRequest. A positional target is a %/@ id, a bare name,
/// or a tab/pane path; for commands with a required argument after the
/// optional target (run/name/split), a bare-name target must be followed
/// by that argument, so a single positional is never ambiguous.
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter CLICommandTests`
Expected: PASS (14 tests: 8 existing + 6 new). The existing `testErrors` still passes: `["focus"]` fails on the missing target and `["title", "frontend"]` fails on the missing text.

- [ ] **Step 5: Run the QuikTermControlTests bundle**

Run: `swift test --filter QuikTermControlTests`
Expected: PASS (all tests in the bundle).

- [ ] **Step 6: Commit**

```bash
git add Sources/QuikTermControl/CLICommand.swift Tests/QuikTermControlTests/CLICommandTests.swift
git commit -m "feat: CLI accepts names and tab/pane paths as targets

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 4: Router integration — resolve names before dispatch

**Files:**
- Modify: `Sources/QuikTermCore/Control/ControlRouter.swift`
- Test: `Tests/QuikTermTests/ControlRouterTests.swift`

**Interfaces:**
- Consumes: `ControlNameResolver.resolve(target:kind:tabs:)`, `TargetKind`, `ResolveFailure` (Task 2); `CandidateInfo`, `ControlData.candidates`, `.ambiguous` (Task 1); `FakeFacade.tabs` (existing test seam).
- Produces: every command resolves `args.pane` (kind `.pane`), `args.tab` (kind `.tab`), and `args.target` (kind `.either`) before dispatch; `run --wait` polls the RESOLVED id.

- [ ] **Step 1: Write the failing tests**

Append inside `final class ControlRouterTests` in `Tests/QuikTermTests/ControlRouterTests.swift`:

```swift
    /// build: %1 "logs" (focused) • deploy: %2 "logs"
    private func namedWorld() {
        facade.tabs = [
            TabInfo(id: "@1", position: 1, title: "build", active: true, panes: [
                PaneInfo(id: "%1", name: "logs", pwd: nil, busy: false,
                         focused: true, width: 80, height: 24)
            ]),
            TabInfo(id: "@2", position: 2, title: "deploy", active: false, panes: [
                PaneInfo(id: "%2", name: "logs", pwd: nil, busy: false,
                         focused: false, width: 80, height: 24)
            ]),
        ]
    }

    func testRunResolvesPathTargetToPaneID() {
        namedWorld()
        let resp = response(for: request("run", ControlArgs(pane: "deploy/logs", text: "ls")))
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(facade.ranCommands.first?.pane, "%2")
    }

    func testAmbiguousNameReturnsStructuredCandidates() {
        namedWorld()
        let resp = response(for: request("read", ControlArgs(pane: "logs")))
        XCTAssertEqual(resp.code, "ambiguous")
        XCTAssertEqual(resp.data?.candidates, [
            CandidateInfo(id: "%1", kind: "pane", tab: "build", name: "logs"),
            CandidateInfo(id: "%2", kind: "pane", tab: "deploy", name: "logs"),
        ])
    }

    func testFocusResolvesUniquePaneNameAndPaneWinsOverTab() {
        facade.tabs = [
            TabInfo(id: "@1", position: 1, title: "logs", active: true, panes: [
                PaneInfo(id: "%1", name: "logs", pwd: nil, busy: false,
                         focused: true, width: 80, height: 24)
            ])
        ]
        XCTAssertTrue(response(for: request("focus", ControlArgs(target: "logs"))).ok)
        XCTAssertEqual(facade.focused, ["%1"])
    }

    func testTitleResolvesTabName() {
        namedWorld()
        XCTAssertTrue(response(for: request("title", ControlArgs(tab: "deploy", text: "x"))).ok)
        XCTAssertEqual(facade.titled.first?.tab, "@2")
    }

    func testUnknownNameIsNotFound() {
        namedWorld()
        XCTAssertEqual(response(for: request("read", ControlArgs(pane: "nope"))).code,
                       "not_found")
    }

    func testWaitRunsAgainstResolvedPane() {
        namedWorld()
        facade.busyAnswers = [false, false] // idle at submit; idle at first poll
        var result: ControlResponse?
        router.handle(line: request("run", ControlArgs(pane: "deploy/logs", text: "ls",
                                                       wait: true))) {
            result = $0
        }
        XCTAssertEqual(facade.ranCommands.first?.pane, "%2")
        scheduler.advance(by: 0.5)
        XCTAssertEqual(try? XCTUnwrap(result).ok, true)
    }

    func testSigilTargetsBypassNameResolution() {
        // No tabs set on the facade: a name would fail, an id must not.
        XCTAssertTrue(response(for: request("run", ControlArgs(pane: "%7", text: "ls"))).ok)
        XCTAssertEqual(facade.ranCommands.first?.pane, "%7")
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter ControlRouterTests`
Expected: FAIL — the four name-target tests fail (facade receives the raw name string, or lookups behave as literal ids). `testSigilTargetsBypassNameResolution` may already pass (regression pin).

- [ ] **Step 3: Implement router-side resolution**

In `Sources/QuikTermCore/Control/ControlRouter.swift`, change the top of `handle(line:completion:)` — replace:

```swift
        let args = request.args ?? ControlArgs()
```

with:

```swift
        var args = request.args ?? ControlArgs()
        if let errorResponse = resolveNames(in: &args) {
            return completion(errorResponse)
        }
```

Add these methods after `handleRun` (before `pollUntilIdle`):

```swift
    /// Resolves name-form targets to %/@ ids against the live tab
    /// snapshot before dispatch. Each field has a fixed namespace:
    /// pane → panes, tab → tabs, target → either (pane wins).
    private func resolveNames(in args: inout ControlArgs) -> ControlResponse? {
        func fix(_ field: inout String?, _ kind: TargetKind) -> ControlResponse? {
            guard let raw = field else { return nil }
            switch ControlNameResolver.resolve(target: raw, kind: kind,
                                               tabs: facade.listTabs()) {
            case .success(let target):
                field = target.id
                return nil
            case .failure(let failure):
                return Self.response(for: failure)
            }
        }
        return fix(&args.pane, .pane) ?? fix(&args.tab, .tab) ?? fix(&args.target, .either)
    }

    private static func response(for failure: ResolveFailure) -> ControlResponse {
        switch failure {
        case .badRequest(let message):
            return .failure(.badRequest, message)
        case .notFound(let message):
            return .failure(.notFound, message)
        case .ambiguous(let message, let candidates):
            var response = ControlResponse.failure(.ambiguous, message)
            response.data = ControlData(candidates: candidates)
            return response
        }
    }
```

No other change: every later `args.pane`/`args.tab`/`args.target` use (including `handleRun`'s poll chain) now sees the resolved id.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter ControlRouterTests`
Expected: PASS (24 tests: 17 existing + 7 new).

- [ ] **Step 5: Run the full suite**

Run: `swift test`
Expected: both bundles pass; report both summaries.

- [ ] **Step 6: Commit**

```bash
git add Sources/QuikTermCore/Control/ControlRouter.swift Tests/QuikTermTests/ControlRouterTests.swift
git commit -m "feat: router resolves name targets before dispatch

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 5: CLI output — render candidates in text mode

**Files:**
- Modify: `Sources/QuikTermControl/CLIOutput.swift`
- Test: `Tests/QuikTermControlTests/CLIOutputTests.swift`

**Interfaces:**
- Consumes: `CandidateInfo`, `ControlData.candidates` (Task 1).
- Produces: text-mode error output appends one `  <id>  <tab>/<name>` line per candidate (tab candidates render as `  <id>  <name>`); exit code for `ambiguous` is 1. `--json` mode is already a raw passthrough and needs no change.

- [ ] **Step 1: Write the failing test**

Append inside `final class CLIOutputTests` in `Tests/QuikTermControlTests/CLIOutputTests.swift`:

```swift
    func testAmbiguousRendersCandidateListAndExits1() {
        var resp = ControlResponse.failure(.ambiguous, "\"logs\" is ambiguous — matches:")
        resp.data = ControlData(candidates: [
            CandidateInfo(id: "%3", kind: "pane", tab: "build", name: "logs"),
            CandidateInfo(id: "%7", kind: "pane", tab: "deploy", name: "logs"),
            CandidateInfo(id: "@2", kind: "tab", tab: nil, name: "logs"),
        ])
        let (text, code) = CLIOutput.render(resp, rawLine: "raw", json: false)
        XCTAssertEqual(code, 1)
        XCTAssertEqual(text, """
        error (ambiguous): "logs" is ambiguous — matches:
          %3  build/logs
          %7  deploy/logs
          @2  logs
        """)
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter CLIOutputTests`
Expected: FAIL — `testAmbiguousRendersCandidateListAndExits1` fails (candidates are not rendered; the text lacks the id lines).

- [ ] **Step 3: Implement candidate rendering**

In `Sources/QuikTermControl/CLIOutput.swift`, replace the `if !response.ok` block:

```swift
        if !response.ok {
            let code = response.code ?? "error"
            var text = "error (\(code)): \(response.error ?? "unknown")"
            if let candidates = response.data?.candidates, !candidates.isEmpty {
                text += "\n" + candidates.map(candidateLine).joined(separator: "\n")
            }
            // A timed-out wait still carries the current screen — show it.
            if let screen = response.data?.text, !screen.isEmpty {
                text += "\n" + screen
            }
            return (text, exitCode(for: response))
        }
```

Add after `exitCode(for:)`:

```swift
    private static func candidateLine(_ candidate: CandidateInfo) -> String {
        if candidate.kind == "tab" { return "  \(candidate.id)  \(candidate.name)" }
        let tabPrefix = candidate.tab.map { "\($0)/" } ?? ""
        return "  \(candidate.id)  \(tabPrefix)\(candidate.name)"
    }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter CLIOutputTests`
Expected: PASS (6 tests: 5 existing + 1 new).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermControl/CLIOutput.swift Tests/QuikTermControlTests/CLIOutputTests.swift
git commit -m "feat: CLI renders ambiguous-name candidates with ids

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```

---

### Task 6: Documentation and final suite

**Files:**
- Modify: `README.md` (Control CLI section)
- Modify: `Sources/QuikTermCore/App/HelpView.swift` (Control CLI section, around line 74)

**Interfaces:**
- Consumes: final behavior from Tasks 1–5 (docs must match it exactly).
- Produces: user-facing docs; nothing depends on this task.

- [ ] **Step 1: Update README.md**

In the "Control CLI (for humans and AI agents)" section, replace the example block:

```
    quikterm list                       # tabs and panes with stable ids
    quikterm new-tab --title build      # open + name a tab
    quikterm split %1 right --name logs # split a pane
    quikterm run %2 "make test" --wait  # type a command, wait, get the screen
    quikterm read %2 --history 200      # dump a pane's screen (+ scrollback)
    quikterm name %2 "api server"       # rename a pane
```

with:

```
    quikterm list                       # tabs and panes with stable ids
    quikterm new-tab --title build      # open + name a tab
    quikterm split %1 right --name logs # split a pane
    quikterm run logs "make test" --wait # type a command, wait, get the screen
    quikterm read build/logs --history 200 # dump a pane's screen (+ scrollback)
    quikterm name %2 "api server"       # rename a pane
```

Then insert this paragraph directly after the paragraph that begins "Add `--json` for machine-readable output." (keeping that paragraph unchanged):

```
Targets can be names, not just ids: a bare name matches a pane name or
tab title (case-insensitive), and `tab/pane` qualifies by tab when names
collide. An ambiguous name fails listing each match with its id —
structured as `data.candidates` under `--json`, so an agent can retry by
id in one step. For `run` and `name`, a bare-name target needs both
positionals: `quikterm run logs` runs the command `logs` in the focused
pane, `quikterm run logs "make test"` targets the pane named `logs`.
```

- [ ] **Step 2: Update HelpView.swift**

In `Sources/QuikTermCore/App/HelpView.swift`, in the `Section(title: "Control CLI", ...)` items array, insert after the `("list / new-tab / split / run / read", ...)` line:

```swift
                ("names as targets", "run logs …, read build/logs — %N/@N ids always work"),
```

- [ ] **Step 3: Build and run the full suite**

Run: `swift build && swift test`
Expected: build succeeds; both bundles pass (QuikTermTests ≥ 327, QuikTermControlTests ≥ 27). Report both bundle summaries.

- [ ] **Step 4: Commit**

```bash
git add README.md Sources/QuikTermCore/App/HelpView.swift
git commit -m "docs: name-based targeting in README and in-app help

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>"
```
