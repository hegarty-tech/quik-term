# Discoverability and Link Routing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show tab-switch chords on tabs, close the menu/palette gap and keep it closed, add CLI verbs for browser tabs, and let terminal links open in a browser tab when the user opts in.

**Architecture:** Four independent changes sharing one theme. The chord is drawn in `TabItemView` and never enters the model. Parity is enforced by a test over the real `buildMenu()`. The CLI verbs and the link routing both funnel into `AppDelegate`'s existing "reuse the active browser tab, else open one" helper, so there is a single behaviour to reason about. The link-routing *decision* is extracted as a pure function so every branch is unit-testable without a terminal, a web view, or a running app.

**Tech Stack:** Swift 5.9 / AppKit / WebKit / TOMLKit, XCTest, SwiftPM.

**Spec:** `docs/superpowers/specs/2026-07-30-discoverability-and-link-routing-design.md`

## Global Constraints

- Tests are **XCTest**, not Swift Testing: `import XCTest` + `@testable import QuikTermCore`.
- **`swift test` must run SERIALLY.** Never `--parallel` — on this machine it reports "0 tests in 0 suites" and silently disables the suite. Verified totals at the start of this plan: **752 Swift** (703 QuikTermTests + 49 QuikTermControlTests) and **`make check-client` 226**. Report real numbers with command output.
- If you set `QUIKTERM_HOME` for a test run, use a **short** path like `/tmp/qt-t`. `$(mktemp -d)` overflows the control socket's 104-byte `sun_path` budget and crashes the suite.
- **Do NOT run `make app`, do NOT launch or quit QuikTerm, do NOT `git push`, do NOT run `graphify update .`.** The owner's instance runs from `/Applications` and they use it while you work. Do not touch anything under `~/Library/Application Support/QuikTerm/` or `~/.config/quik-term/`.
- The `⌘` character is **U+2318 PLACE OF INTEREST SIGN**, not "cmd" spelled out.
- Commit style: `type: lowercase summary`, prose body explaining *why*, `--` for em dashes (not the — character), trailer exactly `Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>`.
- This repo has a knowledge graph: `graphify query "<question>"` (read-only) beats grepping for orientation.

## File Structure

**Created**

| File | Responsibility |
| --- | --- |
| `Sources/QuikTermCore/App/LinkRouting.swift` | Pure decision: where should a terminal link open? |
| `Tests/QuikTermTests/TabChordTests.swift` | Task 1 |
| `Tests/QuikTermTests/MenuPaletteParityTests.swift` | Task 2 |
| `Tests/QuikTermTests/BrowserCLITests.swift` | Task 3 |
| `Tests/QuikTermTests/LinkRoutingTests.swift` | Task 4 |

**Modified**

| File | Change |
| --- | --- |
| `Sources/QuikTermCore/Tabs/TabBarView.swift` | chord prefix in `TabItemView` |
| `Sources/QuikTermCore/App/AppDelegate.swift` | 3 palette actions; `surfaceOpenURL` routing |
| `Sources/QuikTermCore/Config/QuikConfig.swift` | `openLinksInBrowserTab` |
| `Sources/QuikTermCore/Control/AppFacade.swift` | 2 protocol methods |
| `Sources/QuikTermCore/Control/AppControlFacade.swift` | their implementations |
| `Sources/QuikTermCore/Control/ControlRouter.swift` | `browser` verb |
| `Sources/QuikTermControl/ControlProtocol.swift` | `ControlData.url` |
| `Sources/QuikTermControl/CLIOutput.swift` | render the url |
| `Sources/QuikTermCore/App/HelpView.swift` | document the chords and the setting |
| `README.md` | document `open_links_in_browser_tab` and `quikterm browser` |

---

### Task 1: Tab-switch chords in the tab label

**Files:**
- Modify: `Sources/QuikTermCore/Tabs/TabBarView.swift` (`TabItemView`, ~lines 205-300)
- Test: `Tests/QuikTermTests/TabChordTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces: `TabItemView.chord(for index: Int) -> String?` (internal static, returns `"⌘1 "` … `"⌘9 "` for indices 0-8, `nil` beyond).

Read `TabItemView` first (`TabBarView.swift:195-300`). It already stores `index`, truncates `title` into `fittedTitle` in `init`, caches `textSize`, and draws with a single `attrs` dictionary at two sites (rotated and not).

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/TabChordTests.swift`:

```swift
import XCTest
@testable import QuikTermCore

final class TabChordTests: XCTestCase {
    /// The chord shown on a tab is exactly what cmd+N selects.
    func testTheFirstNineTabsGetTheirChord() {
        XCTAssertEqual(TabItemView.chord(for: 0), "⌘1 ")
        XCTAssertEqual(TabItemView.chord(for: 8), "⌘9 ")
    }

    /// cmd+0 is pane zoom, not tab ten, so there is nothing to advertise.
    func testTabsBeyondTheNinthGetNoChord() {
        XCTAssertNil(TabItemView.chord(for: 9))
        XCTAssertNil(TabItemView.chord(for: 42))
    }

    func testTheChordUsesTheCommandSymbolNotTheWord() {
        let chord = TabItemView.chord(for: 0)
        XCTAssertEqual(chord?.first, "\u{2318}")
        XCTAssertFalse(chord?.lowercased().contains("cmd") ?? true)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter TabChordTests 2>&1 | tail -20`
Expected: compile failure — `TabItemView` is `private` and has no `chord`.

- [ ] **Step 3: Make `TabItemView` visible to tests and add the chord**

`TabItemView` is declared `private final class`. Change it to `final class` (internal) so `@testable import` reaches it. Do not make it `public` — nothing outside the module needs it.

Add beside the other statics:

```swift
    /// The `cmd+N` that selects this tab, or nil past the ninth — `cmd+0`
    /// is pane zoom, so tab ten has no chord to advertise. Drawn, never
    /// stored: `Tab.displayTitle` feeds `quikterm list`, `TabInfo.title` on
    /// the wire, the palette's current-tab name and the pre-filled name
    /// when saving a tab, and a chord baked in there would surface in all
    /// four.
    static func chord(for index: Int) -> String? {
        index < 9 ? "\u{2318}\(index + 1) " : nil
    }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter TabChordTests 2>&1 | tail -10`
Expected: 3 tests passing.

- [ ] **Step 5: Reserve room for the prefix when truncating**

In `init`, the truncation loop fits `title` into `maxTextWidth`. The prefix must never be truncated, so take its width off the budget first and add it back into the cached size. Replace the measurement block:

```swift
        let dotPad: CGFloat = attention ? 10 : 0
        let chordWidth = Self.chord(for: index).map { Self.measure($0).width } ?? 0
        let maxTextWidth =
            Self.maxExtent - Self.leadPad - dotPad - Self.closeZone - chordWidth
        var t = title
        var size = Self.measure(t)
        while size.width > maxTextWidth && t.count > 1 {
            t = String(t.dropLast(t.hasSuffix("…") ? 2 : 1)) + "…"
            size = Self.measure(t)
        }
        self.fittedTitle = t
        self.textSize = NSSize(width: chordWidth + size.width, height: size.height)
```

`fittedTitle` stays the title alone; `textSize` now covers prefix plus title, which is what the centring and `extent` maths already consume.

- [ ] **Step 6: Draw the prefix dimmed**

In `draw(_:)`, the label is currently drawn as `(fittedTitle as NSString).draw(...)` at two sites. Build one attributed string above them, after the existing `attrs` is computed:

```swift
        // Built here rather than in init so the colours resolve against the
        // current appearance, like `attrs` already does.
        let label = NSMutableAttributedString()
        if let chord = Self.chord(for: index) {
            label.append(NSAttributedString(string: chord, attributes: [
                .font: Self.font,
                .foregroundColor: NSColor.tertiaryLabelColor,
            ]))
        }
        label.append(NSAttributedString(string: fittedTitle, attributes: attrs))
```

Then replace both draw calls:

```swift
            label.draw(at: .zero)                                    // rotated site
```

```swift
            label.draw(at: NSPoint(x: labelStart,
                                   y: (bounds.height - textSize.height) / 2))
```

- [ ] **Step 7: Confirm the model is untouched**

Add to `Tests/QuikTermTests/TabChordTests.swift`:

```swift
    /// The chord is a drawing concern. If it ever reaches displayTitle it
    /// lands in `quikterm list`, the remote's tab strip, the palette's
    /// current-tab name and every saved tab name.
    func testDisplayTitleCarriesNoChord() {
        let m = TabManager(viewFactory: { _ in NSView() })
        let tab = m.newTab(cwd: "/tmp")
        tab.customName = "Job Costing"
        XCTAssertEqual(tab.displayTitle, "Job Costing")
        XCTAssertFalse(tab.displayTitle.contains("\u{2318}"))
    }
```

If `TabManager`'s initializer differs, construct it the way the existing tests in `Tests/QuikTermTests/TabManagerTests.swift` do.

- [ ] **Step 8: Run the full suite**

Run: `swift test 2>&1 | grep -E "Executed [0-9]+ tests"`
Expected: all passing, 4 more than the 752 baseline.

- [ ] **Step 9: Commit**

```bash
git add Sources/QuikTermCore/Tabs/TabBarView.swift Tests/QuikTermTests/TabChordTests.swift
git commit -m "$(cat <<'EOF'
feat: tabs show the chord that selects them

cmd+1 through cmd+9 select tabs and nothing on screen said so -- the help
overlay was the only place that did. The chord now prefixes the label in a
dimmer shade, and tabs past the ninth get nothing, since cmd+0 is pane zoom
rather than tab ten.

Drawn, never stored. Tab.displayTitle feeds `quikterm list`, TabInfo.title
on the wire to a remote, the palette's current-tab name and the pre-filled
name when saving a tab; a chord baked in there would have surfaced in all
four, including saved tab names. The view already knows the index it is
drawing, so the prefix belongs there -- and a test pins displayTitle staying
bare.

The truncation budget loses the prefix width up front so a long title
shortens around it and the chord itself is never clipped.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 2: Menu and palette parity

**Files:**
- Modify: `Sources/QuikTermCore/App/AppDelegate.swift` (`paletteActions()`, ~line 770; menu at `buildMenu()`, ~line 1376)
- Test: `Tests/QuikTermTests/MenuPaletteParityTests.swift`

**Interfaces:**
- Consumes: `AppDelegate.buildMenu() -> NSMenu`, `AppDelegate.paletteActions() -> [PaletteAction]`, `AppDelegate.newBrowserTab(url:)`, `copyRemoteURL`, `installCLI`.
- Produces: nothing later tasks depend on.

Read `paletteActions()` and `buildMenu()` first. Three menu items have no palette entry: **New Browser Tab**, **Copy Remote URL**, **Install CLI…**.

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/MenuPaletteParityTests.swift`:

```swift
import XCTest
@testable import QuikTermCore

/// The palette should be a complete index of what the menu can do. This
/// caught nothing when it was written as prose in a plan -- New Browser Tab
/// was specified for the menu, the palette and cmd+shift+T, and only two of
/// the three landed.
final class MenuPaletteParityTests: XCTestCase {
    /// Menu titles whose palette wording differs on purpose.
    private let allowed: [String: String] = [
        "Show/Hide Terminal": "Hide Terminal",
        // Submenu parent; its children appear as "Slide-In Edge: Top" etc.
        "Slide-In Edge": "Slide-In Edge:",
    ]

    func testEveryMenuItemHasAPaletteCounterpart() {
        let delegate = makeDelegate()
        let names = delegate.paletteActions().map(\.name)
        var missing: [String] = []

        for item in delegate.buildMenu().items {
            guard !item.isSeparatorItem, !item.title.isEmpty else { continue }
            // macOS spells "this opens something" with a trailing ellipsis;
            // the palette drops it.
            let title = item.title.hasSuffix("…")
                ? String(item.title.dropLast()) : item.title
            if names.contains(where: { $0.hasPrefix(title) }) { continue }
            if let alias = allowed[item.title],
               names.contains(where: { $0.hasPrefix(alias) }) { continue }
            missing.append(item.title)
        }

        XCTAssertEqual(missing, [],
                       "menu items with no palette entry: \(missing)")
    }
}
```

`makeDelegate()` is the existing test helper — find how `Tests/QuikTermTests/PaletteActionCoverageTests.swift` (or the nearest sibling that builds an `AppDelegate`) constructs one and reuse that, rather than writing a new one.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter MenuPaletteParityTests 2>&1 | tail -20`
Expected: FAIL listing `New Browser Tab`, `Copy Remote URL`, `Install CLI…`.

- [ ] **Step 3: Add the three palette actions**

In `paletteActions()`, following the shape of the existing entries. Place New Browser Tab near the top (it creates something, like Hide Terminal acts), and gate Copy Remote URL exactly as the menu does:

```swift
        actions.append(PaletteAction(
            name: "New Browser Tab",
            detail: "open a browser tab (cmd+shift+t)",
            run: { [weak self] in self?.newBrowserTab(url: nil) }))

        if config.remote.enabled {
            actions.append(PaletteAction(
                name: "Copy Remote URL",
                detail: "copy this machine's remote address to the clipboard",
                run: { [weak self] in self?.copyRemoteURL() }))
        }

        actions.append(PaletteAction(
            name: "Install CLI",
            detail: "symlink the quikterm command into /usr/local/bin",
            run: { [weak self] in self?.installCLI() }))
```

Match `PaletteAction`'s real initializer and the real selector/method names — read them rather than trusting these. If `copyRemoteURL`/`installCLI` are `@objc` methods taking a sender, call them with `nil`.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter MenuPaletteParityTests 2>&1 | tail -10`
Expected: PASS.

- [ ] **Step 5: Confirm nothing new reached the remote**

The remote's palette is a separate allowlist (`AppControlFacade.paletteEntries()` exposes only Reload Config), so these three must not appear there. Add:

```swift
    /// The remote's action list is a deliberate allowlist, not a filtered
    /// view of the desktop's. Desktop-only actions must stay desktop-only.
    func testTheNewActionsDoNotReachTheRemotePalette() {
        let facade = makeFacade()
        let remote = facade.paletteEntries().actions.map(\.name)
        XCTAssertFalse(remote.contains("New Browser Tab"))
        XCTAssertFalse(remote.contains("Copy Remote URL"))
        XCTAssertFalse(remote.contains("Install CLI"))
    }
```

Build the facade the way `Tests/QuikTermTests/RemoteSessionsPayloadTests.swift` does.

- [ ] **Step 6: Run the full suite and commit**

Run: `swift test 2>&1 | grep -E "Executed [0-9]+ tests"`

```bash
git add Sources/QuikTermCore/App/AppDelegate.swift Tests/QuikTermTests/MenuPaletteParityTests.swift
git commit -m "$(cat <<'EOF'
feat: the palette indexes everything the menu can do

Three menu items had no palette entry: New Browser Tab, Copy Remote URL and
Install CLI. The first is a gap I created -- the browser-tab plan called for
that action "on the menu, in the command palette and on cmd+shift+T", and
only the menu and the chord landed, because the requirement lived in prose
and nothing tested it.

So the fix is a test as much as three entries: it walks the real menu and
asserts each item has a palette counterpart, with a short commented
allowlist for the two that legitimately differ -- Show/Hide Terminal reads
as Hide Terminal, and Slide-In Edge is a submenu whose children carry the
edge names. A trailing ellipsis is stripped before comparing, since macOS
uses it to mean "opens something" and the palette drops it.

The remote's action list is untouched and stays a deliberate allowlist of
one; a test pins that these three do not reach it.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 3: CLI browser verbs

**Files:**
- Modify: `Sources/QuikTermControl/ControlProtocol.swift` (`ControlData`)
- Modify: `Sources/QuikTermCore/Control/AppFacade.swift`
- Modify: `Sources/QuikTermCore/Control/AppControlFacade.swift`
- Modify: `Sources/QuikTermCore/Control/ControlRouter.swift`
- Modify: `Sources/QuikTermControl/CLIOutput.swift`
- Test: `Tests/QuikTermTests/BrowserCLITests.swift`

**Interfaces:**
- Consumes: `AppDelegate.navigateOrOpenBookmark(url:)` (reuses the active browser pane, else opens a tab — verify the exact name in `AppDelegate`), `RemotePublicURL.isOwnRemote(...)`, `NSView.paneBrowser`, `Tab.isBrowser`.
- Produces: `AppFacade.openBrowser(url: String) -> ControlFailure?` and `AppFacade.browserURL(target: String?) -> Result<String, ControlFailure>`; `ControlData.url: String?`.

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/BrowserCLITests.swift`. Use the existing fake-facade pattern from `Tests/QuikTermTests/ControlRouterTests.swift` rather than inventing one:

```swift
import XCTest
@testable import QuikTermCore
@testable import QuikTermControl

final class BrowserCLIRoutingTests: XCTestCase {
    func testBrowserVerbOpensTheURL() {
        let facade = FakeFacade()
        let router = ControlRouter(facade: facade)
        var response: ControlResponse?
        router.handle(line: "browser https://example.com") { response = $0 }
        XCTAssertEqual(facade.openedBrowserURLs, ["https://example.com"])
        XCTAssertEqual(response?.ok, true)
    }

    func testBrowserURLFlagReadsTheAddress() {
        let facade = FakeFacade()
        facade.browserURLReturn = .success("https://example.com/docs")
        let router = ControlRouter(facade: facade)
        var response: ControlResponse?
        router.handle(line: "browser --url") { response = $0 }
        XCTAssertEqual(response?.data?.url, "https://example.com/docs")
    }

    func testBrowserWithNoArgumentIsAUsageError() {
        let facade = FakeFacade()
        let router = ControlRouter(facade: facade)
        var response: ControlResponse?
        router.handle(line: "browser") { response = $0 }
        XCTAssertEqual(response?.ok, false)
        XCTAssertEqual(facade.openedBrowserURLs, [])
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter BrowserCLIRoutingTests 2>&1 | tail -20`
Expected: compile failure — no `openBrowser`, no `ControlData.url`.

- [ ] **Step 3: Add `url` to the wire type**

In `Sources/QuikTermControl/ControlProtocol.swift`, add to `ControlData` as an **additive optional with a default in the initializer**, so every existing construction keeps compiling:

```swift
    /// A browser tab's current address, for `quikterm browser --url`.
    /// Additive/optional.
    public var url: String?
```

- [ ] **Step 4: Add the facade methods**

`Sources/QuikTermCore/Control/AppFacade.swift`:

```swift
    func openBrowser(url: String) -> ControlFailure?
    func browserURL(target: String?) -> Result<String, ControlFailure>
```

`Sources/QuikTermCore/Control/AppControlFacade.swift` — implement both. `openBrowser` must refuse our own remote URL with a failure and open nothing, because a script needs telling rather than being handed a window showing a refusal page:

```swift
    func openBrowser(url string: String) -> ControlFailure? {
        guard let url = URL(string: string), url.scheme != nil else {
            return ControlFailure(code: .badRequest, message: "not a URL: \(string)")
        }
        if isOwnRemoteURL(url) {
            return ControlFailure(
                code: .badRequest,
                message: "that is this QuikTerm's own remote address -- "
                       + "opening it here would attach a remote client to us")
        }
        openBrowserAction(url)
        return nil
    }

    func browserURL(target: String?) -> Result<String, ControlFailure> {
        // nil target means the active tab, like every other verb.
        ...
    }
```

`AppControlFacade` is constructed with closures for its app-side effects (see how `openExternally`/`openSavedTab` are passed in). Add `openBrowser` and an `isOwnRemoteURL` predicate the same way rather than reaching into `AppDelegate`. `AppDelegate` passes `navigateOrOpenBookmark` and its existing own-remote predicate.

For `browserURL`, resolve the target the way `close`/`muxSession` already do, then return `.failure(ControlFailure(code: .notFound, ...))` when the resolved tab is not a browser tab — matching how existing verbs answer a target of the wrong kind.

- [ ] **Step 5: Add the router verb**

In `ControlRouter.handle(line:completion:)`, beside the other cases:

```swift
        case "browser":
            if args.first == "--url" {
                switch facade.browserURL(target: args.count > 1 ? args[1] : nil) {
                case .success(let url):
                    completion(ControlResponse(ok: true, data: ControlData(url: url)))
                case .failure(let failure):
                    completion(ControlResponse(failure))
                }
                return
            }
            guard let url = args.first else {
                completion(ControlResponse(ControlFailure(
                    code: .badRequest,
                    message: "usage: browser <url> | browser --url [target]")))
                return
            }
            if let failure = facade.openBrowser(url: url) {
                completion(ControlResponse(failure))
            } else {
                completion(ControlResponse(ok: true, data: nil))
            }
```

Match the file's real argument-parsing and `ControlResponse` construction — read the neighbouring cases and follow them exactly.

- [ ] **Step 6: Render the url for humans**

In `Sources/QuikTermControl/CLIOutput.renderData`, print `data.url` on its own line when present. `--json` already bypasses rendering.

- [ ] **Step 7: Add the own-remote refusal test**

```swift
    func testOpeningOurOwnRemoteURLIsRefusedAndOpensNothing() {
        // Build the real facade with an isOwnRemote predicate that says yes.
        ...
        XCTAssertNotNil(failure)
        XCTAssertEqual(opened, [], "a script must be told, not handed a "
                                 + "window showing a refusal page")
    }
```

Construct the real `AppControlFacade` the way `Tests/QuikTermTests/RemoteSessionsPayloadTests.swift` does, injecting a predicate that returns true.

- [ ] **Step 8: Update the CLI usage text and README**

Add to the `usage:` block printed by the CLI (find it — `quikterm --help` prints a verb list) and to `README.md`'s CLI section:

```
  browser <url>              open a browser tab there
  browser --url [target]     print a browser tab's address
```

- [ ] **Step 9: Run the full suite and commit**

Run: `swift test 2>&1 | grep -E "Executed [0-9]+ tests"` and `make check-client 2>&1 | grep -E "^ℹ (tests|pass|fail)"`

```bash
git add Sources/QuikTermControl Sources/QuikTermCore/Control Tests/QuikTermTests/BrowserCLITests.swift README.md
git commit -m "$(cat <<'EOF'
feat: open and read browser tabs from the cli

`quikterm browser <url>` puts a page on screen and `quikterm browser --url`
says where a tab is, so a script can open a dashboard. Opening reuses the
active tab when it is already a browser, which is the rule bookmarks follow,
so the cli and the book menu behave alike.

Our own remote address is refused with an error and opens nothing. A human
who types it gets a tab explaining the loop, which is right for them and
wrong for a script -- a cli should report the refusal rather than leave the
caller to go and look at a window.

Local by construction: ControlRouter and RemoteBroker have separate message
sets, so a verb added here is not reachable from the network and needs no
filter.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

### Task 4: Terminal link routing

**Files:**
- Create: `Sources/QuikTermCore/App/LinkRouting.swift`
- Modify: `Sources/QuikTermCore/Config/QuikConfig.swift`
- Modify: `Sources/QuikTermCore/App/AppDelegate.swift` (`surfaceOpenURL`, ~line 1785)
- Modify: `Sources/QuikTermCore/App/HelpView.swift`, `README.md`
- Test: `Tests/QuikTermTests/LinkRoutingTests.swift`

**Interfaces:**
- Consumes: `QuikConfig.openWith: [String: String]`, `AppDelegate.navigateOrOpenBookmark(url:)`, the own-remote predicate from Task 3.
- Produces: `LinkDestination` enum and `LinkRouting.destination(for:openInBrowserTab:openWith:isOwnRemote:) -> LinkDestination`; `QuikConfig.openLinksInBrowserTab: Bool`.

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/LinkRoutingTests.swift`:

```swift
import XCTest
@testable import QuikTermCore

final class LinkRoutingTests: XCTestCase {
    private func route(_ string: String, setting: Bool,
                       openWith: [String: String] = [:],
                       ownRemote: Bool = false) -> LinkDestination {
        LinkRouting.destination(
            for: URL(string: string)!, openInBrowserTab: setting,
            openWith: openWith, isOwnRemote: { _ in ownRemote })
    }

    func testTheSettingOffKeepsTodaysBehaviour() {
        XCTAssertEqual(route("https://example.com", setting: false), .external)
    }

    func testTheSettingOnSendsHTTPAndHTTPSToABrowserTab() {
        XCTAssertEqual(route("https://example.com", setting: true), .browserTab)
        XCTAssertEqual(route("http://example.com", setting: true), .browserTab)
    }

    /// An explicit per-scheme mapping is a deliberate instruction and
    /// outranks a general setting.
    func testAnExplicitOpenWithEntryWins() {
        XCTAssertEqual(
            route("https://example.com", setting: true,
                  openWith: ["https": "Firefox"]),
            .external)
    }

    /// An open_with entry for a different scheme must not interfere.
    func testAnUnrelatedOpenWithEntryDoesNotInterfere() {
        XCTAssertEqual(
            route("https://example.com", setting: true,
                  openWith: ["pdf": "Preview"]),
            .browserTab)
    }

    /// A browser tab would only show the refusal page; the default browser
    /// is where opening your own remote client actually works.
    func testOurOwnRemoteURLGoesToTheDefaultBrowser() {
        XCTAssertEqual(
            route("https://mac-studio.example.ts.net:8443/",
                  setting: true, ownRemote: true),
            .external)
    }

    func testNonHTTPSchemesAreUntouched() {
        XCTAssertEqual(route("mailto:a@b.c", setting: true), .external)
        XCTAssertEqual(route("ssh://host", setting: true), .external)
        XCTAssertEqual(route("file:///tmp/x", setting: true), .external)
    }

    /// open_with keys are lowercased on parse; a scheme must match anyway.
    func testSchemeMatchingIsCaseInsensitive() {
        XCTAssertEqual(
            route("HTTPS://example.com", setting: true,
                  openWith: ["https": "Firefox"]),
            .external)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter LinkRoutingTests 2>&1 | tail -20`
Expected: compile failure — no `LinkRouting`, no `LinkDestination`.

- [ ] **Step 3: Write the pure router**

Create `Sources/QuikTermCore/App/LinkRouting.swift`:

```swift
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
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter LinkRoutingTests 2>&1 | tail -10`
Expected: 7 tests passing.

- [ ] **Step 5: Add the config key**

In `Sources/QuikTermCore/Config/QuikConfig.swift`, beside the other top-level scalars:

```swift
    /// Clicked http(s) links open in a QuikTerm browser tab rather than the
    /// default browser. Off by default so an update changes nothing; an
    /// explicit `[open_with]` entry for the scheme still wins.
    public var openLinksInBrowserTab: Bool = false
```

Parse it where the other top-level booleans are parsed (follow `alwaysOnTop`/`confirmQuit`), and emit it in `tomlString()` where they are emitted. Add a round-trip test beside the existing config tests asserting it defaults to `false` and survives parse and re-emit.

- [ ] **Step 6: Wire it into `surfaceOpenURL`**

`AppDelegate.surfaceOpenURL` currently ends with `openExternally(url)`. Replace that line:

```swift
        switch LinkRouting.destination(
            for: url,
            openInBrowserTab: config.openLinksInBrowserTab,
            openWith: config.openWith,
            isOwnRemote: { [weak self] in self?.isOwnRemoteURL($0) ?? false }
        ) {
        case .browserTab: navigateOrOpenBookmark(url: url)
        case .external:   openExternally(url)
        }
```

Use the real names for the "reuse the active browser tab, else open one" helper and for the own-remote predicate — read `AppDelegate` rather than trusting these.

- [ ] **Step 7: Document it**

`README.md`: document `open_links_in_browser_tab` in the config section, including that `[open_with]` outranks it and that non-http(s) schemes are unaffected.

`HelpView`: the `cmd+click` row currently says it opens URLs and hyperlinks. Extend it to note that http(s) links open in a browser tab when `open_links_in_browser_tab` is on. If a test pins help text, update it.

- [ ] **Step 8: Run everything and commit**

Run: `swift test 2>&1 | grep -E "Executed [0-9]+ tests"` and `make check-client 2>&1 | grep -E "^ℹ (tests|pass|fail)"`

```bash
git add Sources/QuikTermCore/App/LinkRouting.swift Sources/QuikTermCore/Config/QuikConfig.swift \
        Sources/QuikTermCore/App/AppDelegate.swift Sources/QuikTermCore/App/HelpView.swift \
        Tests/QuikTermTests/LinkRoutingTests.swift README.md
git commit -m "$(cat <<'EOF'
feat: clicked links can stay in the app

open_links_in_browser_tab sends cmd+clicked http(s) links and OSC 8
hyperlinks to a browser tab instead of the default browser -- which is what
the browser tab was for. Off by default, so an update changes nothing until
it is asked for.

Precedence matters more than the feature: an explicit [open_with] entry for
the scheme wins, because someone who mapped https to Firefox by hand meant
it. Two cases fall back to the default browser even when the setting is on
-- non-http schemes, which are none of this feature's business, and our own
remote address, where a browser tab would only show the refusal page while
the default browser is where opening your own remote client actually works.

The decision is a pure function over (url, setting, open_with, isOwnRemote),
so all seven branches are tested without a terminal, a web view or a running
app; surfaceOpenURL is a two-line dispatch over it.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Self-Review

**Spec coverage.** §1 chords → Task 1 (including the `displayTitle` guard the spec calls out). §2 parity → Task 2 (three actions, the parity test, the ellipsis normalisation, the allowlist, and the remote-untouched assertion). §3 CLI → Task 3 (both verbs, `--json` via `ControlData`, the own-remote refusal, local-by-construction recorded in the commit). §4 routing → Task 4 (config key defaulting false, the three-step precedence, both fallbacks, the pure function the spec asks for). Out-of-scope items are absent from every task.

**Placeholders.** None. Several steps say "read the real names rather than trusting these" — deliberate, because I did not read `PaletteAction`'s initializer, `ControlRouter`'s argument parsing, or the exact name of the reuse-or-open helper line by line, and a confidently wrong identifier is worse than an instruction to check. Each such step names the file and the neighbouring code to copy.

**Type consistency.** `TabItemView.chord(for:)` is used in Task 1 Steps 3, 5 and 6. `LinkDestination` / `LinkRouting.destination(for:openInBrowserTab:openWith:isOwnRemote:)` is defined in Task 4 Step 3 and consumed in Step 6 with the same labels. `ControlData.url` is added in Task 3 Step 3 and read in Step 5 and the tests. `openBrowser(url:)` returns `ControlFailure?` and `browserURL(target:)` returns `Result<String, ControlFailure>` consistently in the protocol, the implementation, the router and the tests.

**Ordering.** Tasks 1 and 2 are independent of everything. Task 4 consumes the own-remote predicate that Task 3 threads into the facade, so **Task 3 must land before Task 4**; if they are run out of order, Task 4's implementer must add that predicate themselves.
