# Named-Display Targeting Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let the user pin QuikTerm's slide-in panel to a named physical display, from `config.toml` and from a new "Display" submenu in the menu bar.

**Architecture:** `ScreenChoice` grows a `.named(String)` case carrying an `NSScreen.localizedName`. The rules for turning that choice into a screen move into a new pure `ScreenResolver` (no AppKit) so they are testable without a monitor attached; `PanelController.targetScreen` becomes a thin adapter over it. `AppDelegate` gains a "Display" submenu that mirrors the existing "Slide-In Edge" submenu, repopulated on open so hot-plugged monitors appear.

**Tech Stack:** Swift 5.9+, AppKit, TOMLKit, XCTest, Swift Package Manager.

**Spec:** `docs/superpowers/specs/2026-08-12-named-display-targeting-design.md`

## Global Constraints

- Target platform is macOS; `LSMinimumSystemVersion` is `14.0`. No API newer than macOS 14.
- All tests run with `swift test` from the repo root. A single suite runs with `swift test --filter <SuiteName>`.
- `swift test` builds the whole package including `GhosttyKit`; it is slow on a cold build (several minutes) but does not need `make ghostty` — `Frameworks/GhosttyKit.xcframework` is already built.
- `vendor/ghostty` shows as modified in `git status`. That is the expected cmd-click patch applied by `scripts/build-ghosttykit.sh`. **Never stage or commit it.** Stage named paths only, never `git add -A`.
- **Never quit or relaunch the running QuikTerm.app without asking the user first.** The development session runs inside it. Task 5's manual check requires their consent before any relaunch.
- Existing behaviour that must not regress: `screen = "main"` and `screen = "mouse"` keep working exactly as before, including `main` preferring the display whose frame origin is `.zero` over `NSScreen.main`.
- The panel already assumes at least one screen exists (`NSScreen.screens[0]` in the current `targetScreen`). Preserve that assumption; do not add new failure modes for it, and do not try to fix it here.

## File Structure

| File | Responsibility |
|------|----------------|
| `Sources/QuikTermCore/Config/QuikConfig.swift` | `ScreenChoice` model, TOML parse and serialise |
| `Sources/QuikTermCore/Panel/ScreenResolver.swift` | **new** — pure screen-selection rules, no AppKit |
| `Sources/QuikTermCore/Panel/PanelController.swift` | AppKit adapter: `targetScreen`, `apply()` re-frame |
| `Sources/QuikTermCore/App/AppDelegate.swift` | "Display" submenu, `pickScreen`/`setScreen`, checkmarks |
| `Tests/QuikTermTests/QuikConfigTests.swift` | named-screen parse, round-trip, escaping |
| `Tests/QuikTermTests/ScreenResolverTests.swift` | **new** — selection and re-frame rules |
| `README.md` | document the `screen` key |
| `CHANGELOG.md` | release entry |

---

### Task 1: `ScreenChoice.named` and TOML round-trip

**Files:**
- Modify: `Sources/QuikTermCore/Config/QuikConfig.swift:10-12` (enum), `:150-155` (parse), `:226` (serialise)
- Test: `Tests/QuikTermTests/QuikConfigTests.swift`

**Interfaces:**
- Consumes: nothing from earlier tasks.
- Produces: `ScreenChoice` with cases `.main`, `.mouse`, `.named(String)`; `init?(configValue: String)`; `var configValue: String`. Tasks 2, 3 and 4 all depend on these exact names. `ScreenChoice` remains `Equatable` but is **no longer `RawRepresentable`** — `rawValue` disappears.

- [ ] **Step 1: Write the failing tests**

Append to `Tests/QuikTermTests/QuikConfigTests.swift`, inside `final class QuikConfigTests`:

```swift
    func testParseNamedScreen() throws {
        let c = try QuikConfig.parse(toml: "screen = \"Studio Display\"")
        XCTAssertEqual(c.screen, .named("Studio Display"))
    }

    func testParseReservedScreenWordsStillWin() throws {
        XCTAssertEqual(try QuikConfig.parse(toml: "screen = \"main\"").screen, .main)
        XCTAssertEqual(try QuikConfig.parse(toml: "screen = \"mouse\"").screen, .mouse)
    }

    func testParseEmptyScreenThrows() {
        XCTAssertThrowsError(try QuikConfig.parse(toml: "screen = \"\""))
    }

    func testNamedScreenRoundTrips() throws {
        var c = QuikConfig.default
        c.screen = .named("S27C900P")
        let back = try QuikConfig.parse(toml: c.tomlString())
        XCTAssertEqual(back.screen, .named("S27C900P"))
    }

    // A display name is a user-visible string we do not control. Emitting one
    // raw would produce a config file that fails to parse on the next launch.
    func testScreenNameWithQuoteAndBackslashRoundTrips() throws {
        var c = QuikConfig.default
        c.screen = .named("Bill\"s \\ Display")
        let back = try QuikConfig.parse(toml: c.tomlString())
        XCTAssertEqual(back.screen, .named("Bill\"s \\ Display"))
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter QuikConfigTests 2>&1 | tail -30`

Expected: compile failure — `.named` is not a member of `ScreenChoice`. That counts as the failing state; do not proceed until you have seen it.

- [ ] **Step 3: Replace the enum**

In `Sources/QuikTermCore/Config/QuikConfig.swift`, replace lines 10-12:

```swift
public enum ScreenChoice: Equatable {
    case main, mouse
    case named(String)
}
```

with the case list plus its config mapping:

```swift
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
```

- [ ] **Step 4: Update the parser**

In the same file, at what is currently line 151, change `rawValue:` to `configValue:` so the block reads:

```swift
        if let s = table["screen"]?.string {
            guard let sc = ScreenChoice(configValue: s) else {
                throw ConfigError.invalidValue(key: "screen", value: s)
            }
            c.screen = sc
        }
```

- [ ] **Step 5: Update the serialiser and add TOML escaping**

In the same file, at what is currently line 226, change

```swift
        screen = "\(screen.rawValue)"
```

to

```swift
        screen = "\(tomlEscape(screen.configValue))"
```

and add this file-scope helper at the bottom of `QuikConfig.swift` (outside any type):

```swift
/// Minimal TOML basic-string escaping, for values that originate outside our
/// control — currently display names. Order matters: backslashes first, or
/// the backslashes introduced by quote-escaping get escaped a second time.
func tomlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
}
```

- [ ] **Step 6: Run the tests to verify they pass**

Run: `swift test --filter QuikConfigTests 2>&1 | tail -30`

Expected: PASS, including the pre-existing `testDefaults` and `testParseFull`, which still assert `.main` and `.mouse`.

If the compiler reports other uses of `screen.rawValue` or `ScreenChoice(rawValue:)` elsewhere, fix them to `configValue` — the enum is no longer `RawRepresentable`. As of writing, `QuikConfig.swift:151` and `:226` are the only two.

- [ ] **Step 7: Commit**

```bash
git add Sources/QuikTermCore/Config/QuikConfig.swift Tests/QuikTermTests/QuikConfigTests.swift
git commit -m "feat(config): let screen name a physical display"
```

---

### Task 2: The pure `ScreenResolver`

**Files:**
- Create: `Sources/QuikTermCore/Panel/ScreenResolver.swift`
- Test: `Tests/QuikTermTests/ScreenResolverTests.swift`

**Interfaces:**
- Consumes: `ScreenChoice` from Task 1 (`.main`, `.mouse`, `.named(String)`).
- Produces:
  - `ScreenResolver.index(for: ScreenChoice, names: [String], frames: [CGRect], mouse: CGPoint, mainIndex: Int) -> Int`
  - `ScreenResolver.reframeFrame(screenChanged: Bool, currentFrame: CGRect?, targetFrame: CGRect) -> CGRect`

  Task 3 calls both.

- [ ] **Step 1: Write the failing tests**

Create `Tests/QuikTermTests/ScreenResolverTests.swift`:

```swift
import XCTest
@testable import QuikTermCore

final class ScreenResolverTests: XCTestCase {
    // Studio Display at the origin, S27C900P parked to its right.
    let names = ["Studio Display", "S27C900P"]
    let frames = [CGRect(x: 0, y: 0, width: 2560, height: 1440),
                  CGRect(x: 2560, y: 0, width: 2560, height: 1440)]

    func testNamedPicksThatDisplay() {
        XCTAssertEqual(
            ScreenResolver.index(for: .named("S27C900P"), names: names,
                                 frames: frames, mouse: .zero, mainIndex: 0),
            1)
    }

    // Undocked: the config still says "LG HDR 4K", the panel still has to
    // appear somewhere findable.
    func testNamedFallsBackToMainWhenNotConnected() {
        XCTAssertEqual(
            ScreenResolver.index(for: .named("LG HDR 4K"), names: names,
                                 frames: frames, mouse: .zero, mainIndex: 1),
            0)
    }

    func testMousePicksTheScreenUnderTheCursor() {
        XCTAssertEqual(
            ScreenResolver.index(for: .mouse, names: names, frames: frames,
                                 mouse: CGPoint(x: 3000, y: 700), mainIndex: 0),
            1)
    }

    func testMouseOffEveryScreenFallsBackToMain() {
        XCTAssertEqual(
            ScreenResolver.index(for: .mouse, names: names, frames: frames,
                                 mouse: CGPoint(x: -500, y: -500), mainIndex: 0),
            0)
    }

    // NSScreen.main is the screen with the key window, which is not the
    // primary display. The primary display is the one at the origin.
    func testMainPrefersTheZeroOriginFrame() {
        XCTAssertEqual(
            ScreenResolver.index(for: .main, names: names, frames: frames,
                                 mouse: .zero, mainIndex: 1),
            0)
    }

    func testMainFallsBackToMainIndexWhenNoFrameIsAtTheOrigin() {
        let offset = [CGRect(x: -2560, y: 0, width: 2560, height: 1440),
                      CGRect(x: 100, y: 0, width: 2560, height: 1440)]
        XCTAssertEqual(
            ScreenResolver.index(for: .main, names: names, frames: offset,
                                 mouse: .zero, mainIndex: 1),
            1)
    }

    // A config reload must not teleport a "mouse" panel just because the
    // cursor has moved since it was shown.
    func testReframeKeepsTheCurrentScreenWhenTheChoiceDidNotChange() {
        XCTAssertEqual(
            ScreenResolver.reframeFrame(screenChanged: false,
                                        currentFrame: frames[0],
                                        targetFrame: frames[1]),
            frames[0])
    }

    // ...but picking a new display from the menu must actually move it.
    func testReframeMovesToTheTargetWhenTheChoiceChanged() {
        XCTAssertEqual(
            ScreenResolver.reframeFrame(screenChanged: true,
                                        currentFrame: frames[0],
                                        targetFrame: frames[1]),
            frames[1])
    }

    func testReframeFallsBackToTargetWhenThereIsNoCurrentScreen() {
        XCTAssertEqual(
            ScreenResolver.reframeFrame(screenChanged: false,
                                        currentFrame: nil,
                                        targetFrame: frames[1]),
            frames[1])
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter ScreenResolverTests 2>&1 | tail -30`

Expected: compile failure — no such type `ScreenResolver`.

- [ ] **Step 3: Write the implementation**

Create `Sources/QuikTermCore/Panel/ScreenResolver.swift`:

```swift
import Foundation

/// Picks which screen the panel belongs on.
///
/// Pure by design — no AppKit — so the selection rules are testable without a
/// display attached. `PanelController` is the only adapter that feeds it real
/// `NSScreen` data. This mirrors `PanelGeometry`, which keeps the frame maths
/// screen-agnostic for the same reason.
public enum ScreenResolver {
    /// `names` and `frames` are parallel arrays in `NSScreen.screens` order;
    /// `mainIndex` is the last-resort fallback (the caller's `NSScreen.main`).
    /// The result indexes those arrays, and stays in bounds whenever
    /// `mainIndex` does.
    public static func index(
        for choice: ScreenChoice,
        names: [String],
        frames: [CGRect],
        mouse: CGPoint,
        mainIndex: Int
    ) -> Int {
        switch choice {
        case .main:
            return primaryIndex(frames: frames, mainIndex: mainIndex)
        case .mouse:
            return frames.firstIndex { $0.contains(mouse) }
                ?? primaryIndex(frames: frames, mainIndex: mainIndex)
        case .named(let name):
            // Unplugged, asleep, or renamed: fall back rather than fail, so
            // the panel is never somewhere the user cannot find it.
            return names.firstIndex(of: name)
                ?? primaryIndex(frames: frames, mainIndex: mainIndex)
        }
    }

    /// Which visible frame `PanelController.apply()` should re-frame onto.
    ///
    /// Normally the panel stays on the screen it is already on, so reloading
    /// the config cannot teleport a `screen = "mouse"` panel merely because
    /// the cursor moved since it was shown. When the configured choice itself
    /// changes, honouring the current screen would mean a menu-bar display
    /// switch never moved a visible panel at all.
    public static func reframeFrame(
        screenChanged: Bool,
        currentFrame: CGRect?,
        targetFrame: CGRect
    ) -> CGRect {
        screenChanged ? targetFrame : (currentFrame ?? targetFrame)
    }

    /// macOS puts the primary display's frame at the origin. `NSScreen.main`
    /// is the screen holding the key window, which is a different thing and
    /// only a fallback here.
    private static func primaryIndex(frames: [CGRect], mainIndex: Int) -> Int {
        frames.firstIndex { $0.origin == .zero } ?? mainIndex
    }
}
```

Note on `frames.firstIndex { $0.contains(mouse) }`: this replaces the current `NSMouseInRect(mouse, $0.frame, false)`. For the unflipped case the two agree — both include `minX`/`minY` and exclude `maxX`/`maxY` — so `.mouse` behaviour is unchanged, and `contains` keeps the resolver free of AppKit.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter ScreenResolverTests 2>&1 | tail -30`

Expected: PASS, 9 tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Panel/ScreenResolver.swift Tests/QuikTermTests/ScreenResolverTests.swift
git commit -m "feat(panel): add a pure screen resolver"
```

---

### Task 3: Wire `PanelController` to the resolver, and fix the stale-screen trap

**Files:**
- Modify: `Sources/QuikTermCore/Panel/PanelController.swift:64-74` (`targetScreen`), `:222-235` (`apply`)

**Interfaces:**
- Consumes: `ScreenResolver.index(for:names:frames:mouse:mainIndex:)` and `ScreenResolver.reframeFrame(screenChanged:currentFrame:targetFrame:)` from Task 2; `ScreenChoice` from Task 1.
- Produces: no new API. `targetScreen` stays `private`; `apply(config:)` keeps its signature.

This task has no new unit test of its own — the logic it wires up is covered by Task 2, and the remaining code is AppKit glue that cannot be exercised without real displays. Its verification is the full suite plus Task 5's manual check.

- [ ] **Step 1: Replace `targetScreen`**

In `Sources/QuikTermCore/Panel/PanelController.swift`, replace lines 64-74:

```swift
    private var targetScreen: NSScreen {
        switch config.screen {
        case .main:
            return NSScreen.screens.first { $0.frame.origin == .zero }
                ?? NSScreen.main ?? NSScreen.screens[0]
        case .mouse:
            let mouse = NSEvent.mouseLocation
            return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
                ?? NSScreen.main ?? NSScreen.screens[0]
        }
    }
```

with the adapter:

```swift
    /// Adapter over `ScreenResolver`: gathers live AppKit state, delegates the
    /// rules. Recomputed on every show, so unplugging the configured display
    /// drops the panel to main and plugging it back in returns it there, with
    /// no state to invalidate.
    private var targetScreen: NSScreen {
        let screens = NSScreen.screens
        let mainIndex = NSScreen.main.flatMap { screens.firstIndex(of: $0) } ?? 0
        let i = ScreenResolver.index(
            for: config.screen,
            names: screens.map(\.localizedName),
            frames: screens.map(\.frame),
            mouse: NSEvent.mouseLocation,
            mainIndex: mainIndex)
        return screens[i]
    }
```

- [ ] **Step 2: Fix `apply()`**

In the same file, replace lines 222-235:

```swift
    public func apply(config: QuikConfig) {
        self.config = config
        applyLevel()
        if isShown {
            let vf = (panel.screen ?? targetScreen).visibleFrame
```

with a version that notices a changed screen choice. Note the comparison must
happen *before* `self.config` is overwritten, and `targetScreen` must be read
*after*, so it resolves against the new choice:

```swift
    public func apply(config: QuikConfig) {
        let screenChanged = config.screen != self.config.screen
        self.config = config
        applyLevel()
        if isShown {
            let vf = ScreenResolver.reframeFrame(
                screenChanged: screenChanged,
                currentFrame: panel.screen?.visibleFrame,
                targetFrame: targetScreen.visibleFrame)
```

Leave the rest of the method (`clampThickness`, `currentThickness`, `setFrame`) exactly as it is.

Do **not** touch `hide()` at line 201. It deliberately keeps preferring `panel.screen`, so a panel mid-hide animates off the edge of the screen it is actually on rather than jumping to a new monitor first.

- [ ] **Step 3: Run the full suite**

Run: `swift test > /tmp/qt-test.log 2>&1; echo "EXIT=$?"; tail -20 /tmp/qt-test.log`

Expected: `EXIT=0`. Check the exit code, not a grep for "fail" — several test *names* in this repo contain the word "Failed" (e.g. `testAFailedListingIsNotMistakenForAFailedFetch`) and will produce false positives.

If the debounce test fails, re-run it alone before treating it as a real failure; it is known to be timing-flaky.

- [ ] **Step 4: Commit**

```bash
git add Sources/QuikTermCore/Panel/PanelController.swift
git commit -m "feat(panel): resolve the target screen through ScreenResolver

Also stops apply() re-framing onto the screen the panel is already on when
the configured choice itself changed, which would otherwise mean a display
switch never moved a visible panel."
```

---

### Task 4: The "Display" submenu

**Files:**
- Modify: `Sources/QuikTermCore/App/AppDelegate.swift:6` (conformance), `:2241-2251` (menu build), `:2326-2336` (actions), `:2553-2558` (checkmarks)

**Interfaces:**
- Consumes: `ScreenChoice.init?(configValue:)` and `.configValue` from Task 1; `applyConfig()` and `writeConfigBack()`, which already exist at `AppDelegate.swift:2494` and `:2526`.
- Produces: `@objc func pickScreen(_:)`, `func setScreen(_ choice: ScreenChoice)`, `func populateScreenMenu(_ menu: NSMenu)`, and a `private weak var screenMenu: NSMenu?`.

No unit test: `NSMenu` population and `validateMenuItem` need a running app. Verified manually in Task 5.

- [ ] **Step 1: Add the `NSMenuDelegate` conformance**

In `Sources/QuikTermCore/App/AppDelegate.swift`, line 6, change:

```swift
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
```

to:

```swift
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation,
                                NSMenuDelegate {
```

- [ ] **Step 2: Add the stored property**

Immediately after `var statusItem: NSStatusItem!` (line 7), add:

```swift
    /// The "Display" submenu, held weakly so `menuNeedsUpdate` can tell it
    /// apart from the other menus this object is a delegate of.
    private weak var screenMenu: NSMenu?
```

- [ ] **Step 3: Build the submenu**

In `buildMenu()`, immediately after the block that adds `edgeItem` (currently ending `menu.addItem(edgeItem)` at line 2251), insert:

```swift
        let displayMenu = NSMenu()
        displayMenu.delegate = self
        screenMenu = displayMenu
        populateScreenMenu(displayMenu)
        let displayItem = NSMenuItem(title: "Display", action: nil, keyEquivalent: "")
        displayItem.submenu = displayMenu
        menu.addItem(displayItem)
```

- [ ] **Step 4: Add the populate/update/action methods**

Immediately after `setEdge(_:)` (currently ending at line 2336), add:

```swift
    /// Rebuilt on every open rather than once at launch, so a monitor plugged
    /// in after startup appears without a config reload.
    func populateScreenMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ value: String) {
            let item = NSMenuItem(title: title,
                                  action: #selector(pickScreen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            menu.addItem(item)
        }
        add("Main Display", ScreenChoice.main.configValue)
        add("Follow Mouse", ScreenChoice.mouse.configValue)
        menu.addItem(.separator())
        // Two identical monitors report the same localizedName; the name then
        // resolves to whichever comes first. Documented in the README.
        for name in NSScreen.screens.map(\.localizedName) {
            add(name, name)
        }
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === screenMenu else { return }
        populateScreenMenu(menu)
    }

    @objc func pickScreen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let choice = ScreenChoice(configValue: raw) else { return }
        setScreen(choice)
    }

    func setScreen(_ choice: ScreenChoice) {
        config.screen = choice
        applyConfig()
        writeConfigBack()
    }
```

- [ ] **Step 5: Add the checkmark**

In `validateMenuItem(_:)`, immediately after the existing `pickEdge` branch (lines 2554-2558), add:

```swift
        if menuItem.action == #selector(pickScreen(_:)) {
            menuItem.state =
                (menuItem.representedObject as? String) == config.screen.configValue
                ? .on : .off
        }
```

- [ ] **Step 6: Build and run the full suite**

Run: `swift build 2>&1 | tail -20 && swift test > /tmp/qt-test.log 2>&1; echo "EXIT=$?"; tail -20 /tmp/qt-test.log`

Expected: build succeeds, `EXIT=0`.

- [ ] **Step 7: Commit**

```bash
git add Sources/QuikTermCore/App/AppDelegate.swift
git commit -m "feat(menu): add a Display submenu for picking the panel's screen"
```

---

### Task 5: Documentation, manual verification, and knowledge graph

**Files:**
- Modify: `README.md:310`, `CHANGELOG.md` (top), `graphify-out/` (regenerated)

**Interfaces:**
- Consumes: everything from Tasks 1-4.
- Produces: nothing consumed by later tasks.

- [ ] **Step 1: Update the README**

In `README.md`, replace line 310:

```
    screen = "main"             # main | mouse
```

with:

```
    screen = "main"             # main | mouse | a display name as macOS
                                # reports it, e.g. "Studio Display". An
                                # unconnected display falls back to main,
                                # and the panel returns when it is plugged
                                # back in. Two identical monitors share a
                                # name and resolve to the first one.
```

- [ ] **Step 2: Add the CHANGELOG entry**

In `CHANGELOG.md`, insert immediately after the `# Changelog` heading and before `## v1.2.1`:

```markdown
## Unreleased

### Pick which display the panel drops onto

`screen` now accepts a display name as well as `main` and `mouse`:

    screen = "Studio Display"

The same choice is available from the menu bar under **Display**, next to
Slide-In Edge, listing every connected monitor plus Main Display and Follow
Mouse. The list is rebuilt each time the menu opens, so a monitor plugged in
after launch shows up without a reload.

A named display that is not connected falls back to the main display, and the
panel returns to it as soon as it is plugged back in. The trade-off is that a
misspelled name no longer fails to load — it quietly resolves to main — which
is the price of being able to edit the config while undocked.
```

Note: `Resources/Info.plist` is currently at `1.2.1` / `4` even though `CHANGELOG.md` has a `v1.2.1` section and the repo has v1.2.2 release notes. Version bumping belongs to the release process, not this plan — leave `Info.plist` alone and raise the discrepancy with the user.

- [ ] **Step 3: Refresh the knowledge graph**

```bash
graphify update .
git checkout -- graphify-out/graph.html
```

The `git checkout` is required: `graphify update` skips regenerating `graph.html` once the graph exceeds 5000 nodes, which leaves it staged as a spurious deletion.

- [ ] **Step 4: Commit the docs and graph**

```bash
git add README.md CHANGELOG.md graphify-out
git status --short   # confirm vendor/ghostty is NOT staged
git commit -m "docs: document naming a display for the panel"
```

If `git status --short` shows `vendor/ghostty` in the staged column, run `git restore --staged vendor/ghostty` before committing.

- [ ] **Step 5: Manual verification**

This needs a rebuilt app bundle and a relaunch. **Ask the user before relaunching** — the development session runs inside the running QuikTerm and will be killed. Do not run this step unattended.

Once they agree:

```bash
make app     # or the project's usual bundle target; check the Makefile
```

Then, with the new build running, check:

1. Menu bar icon → **Display** lists `Main Display`, `Follow Mouse`, a separator, then `Studio Display` and `S27C900P`, with a checkmark on `Main Display`.
2. Pick `S27C900P` while the panel is **hidden**, then press the hotkey — the panel slides in on the S27C900P.
3. With the panel **showing**, pick `Studio Display` — the panel moves across immediately. This is the Task 3 fix; before it, the panel would have stayed put.
4. `grep screen ~/.config/quik-term/config.toml` shows `screen = "Studio Display"`.
5. Re-open the menu — the checkmark is on `Studio Display`.
6. Set `screen = "Nonexistent Display"` by hand, use **Reload Config**, and press the hotkey — the panel appears on the main display rather than failing to load or vanishing.

---

## Self-Review

**Spec coverage**

| Spec section | Task |
|---|---|
| 1. Config model — `.named`, `configValue`, parse rules | Task 1, steps 3-4 |
| 1. TOML escaping | Task 1, step 5 + escaping test |
| 2. Pure resolver + behaviour table | Task 2 |
| 2. `targetScreen` adapter, free reconnect handling | Task 3, step 1 |
| 3. Display submenu, `pickScreen`/`setScreen`, checkmarks | Task 4, steps 3-5 |
| 3. Live display list via `menuNeedsUpdate` | Task 4, step 4 |
| 4. Stale-screen trap in `apply()`; `hide()` untouched | Task 3, step 2 |
| Testing — QuikConfigTests | Task 1, step 1 |
| Testing — ScreenResolverTests | Task 2, step 1 |
| Testing — re-frame on screen change | Task 2 (`reframeFrame` tests) + Task 5 manual check 3 |
| Known limitation — duplicate names | Task 4 code comment + Task 5 README |
| Out of scope — per-screen thickness | not implemented, as specified |
| Files table | matches File Structure above |

No gaps.

**Placeholder scan:** no TBDs, no "add error handling", no "similar to Task N". Every code step carries the actual code.

**Type consistency:** `configValue` (not `rawValue`) is used identically in Tasks 1, 3 and 4. `ScreenResolver.index(for:names:frames:mouse:mainIndex:)` and `ScreenResolver.reframeFrame(screenChanged:currentFrame:targetFrame:)` are defined in Task 2 and called with matching labels in Task 3. `screenMenu` is declared in Task 4 step 2 and used in steps 3 and 4. `populateScreenMenu(_:)` is defined and called consistently.

One deliberate asymmetry, recorded so a reviewer does not read it as a bug: Task 3 fixes `apply()` but leaves `hide()` using `panel.screen ?? targetScreen`.
