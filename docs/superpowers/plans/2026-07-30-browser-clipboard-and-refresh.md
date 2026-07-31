# Clipboard and Refresh Button Implementation Plan

> **⚠️ Task 1 of this plan is SUPERSEDED. Do not execute it.** Its hidden
> `NSApp.mainMenu` Edit menu rests on the claim that *a disabled menu item does
> not consume its key equivalent*. That claim is **false** — disproven
> empirically with compiled AppKit probes: `NSMenu.performKeyEquivalent(with:)`
> returns `true` for a disabled item and swallows the event, which silently
> broke `⌘C`/`⌘V` in every terminal pane. The shipped mechanism dispatches
> `NSApp.sendAction(_:to:from:)` from the existing global key monitor instead.
> See §1 of the spec, including its "Rejected" note. Task 2 (the refresh
> button) is unaffected and was implemented as written.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `⌘X`/`⌘C`/`⌘V`/`⌘A` work throughout the app, and add a refresh button to the browser toolbar.

**Architecture:** QuikTerm is an `LSUIElement` app that never sets `NSApp.mainMenu`, and AppKit routes clipboard key equivalents through an Edit menu — so nothing dispatches `cut:`/`copy:`/`paste:` today. Task 1 adds an invisible main menu holding only an Edit submenu, whose items use nil targets so they resolve against the first responder. Task 2 adds a fifth toolbar button wired to the `reload()` that already exists.

**Tech Stack:** Swift 5, AppKit, WebKit, XCTest, SwiftPM.

Spec: `docs/superpowers/specs/2026-07-30-browser-clipboard-and-refresh-design.md`

## Global Constraints

- Every Edit menu item MUST have `target = nil`. This is the safety property, not a detail: an item whose selector no responder implements is disabled, and a disabled item does not consume its key equivalent, which is what leaves `⌘X`/`⌘C`/`⌘V` to libghostty when a terminal is focused.
- The terminal's clipboard MUST keep working. `GhosttySurfaceView` implements none of the four selectors, and `GhosttyRuntime.quikTermDefaults` binds `super+x=copy_to_clipboard`. This is the regression bar for the whole plan.
- `buildEditMenu()` MUST be separate from `buildMenu()`. `MenuPaletteParityTests.swift:48` walks `delegate.buildMenu().items` demanding a palette counterpart for every item; Cut and Paste are not palette actions. That test must pass unchanged.
- No new keybinding for reload. `⌘R` already reaches `browser.reload()` at `AppDelegate.swift:782-789`.
- Reload button: SF Symbol `arrow.clockwise`, accessibility description exactly `"Reload"`, positioned between forward and the URL field.
- Run the suite with serial `swift test`. `swift test --parallel` reports "0 tests in 0 suites" on this machine and silently disables the suite.
- Do not rebuild or install the app. The user runs QuikTerm as their daily driver; they perform the swap themselves.

---

### Task 1: A hidden Edit menu gives the app clipboard keys

**Files:**
- Modify: `Sources/QuikTermCore/App/AppDelegate.swift` (add `buildEditMenu()` next to `buildMenu()` at line 1402; set `NSApp.mainMenu` in `applicationDidFinishLaunching`, which begins at line 81)
- Test: `Tests/QuikTermTests/EditMenuTests.swift` (create)

**Interfaces:**
- Consumes: nothing from earlier tasks.
- Produces: `func buildEditMenu() -> NSMenu` on `AppDelegate` — internal (not `private`), because the test calls it. Returns a root menu whose single item's `submenu` holds the four clipboard items in order Cut, Copy, Paste, Select All.

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/EditMenuTests.swift`:

```swift
import XCTest
import AppKit
@testable import QuikTermCore

/// QuikTerm is LSUIElement and sets no main menu, so AppKit had nowhere to
/// route cmd+X/C/V from and they did nothing anywhere in the app. This menu
/// is never displayed; it exists purely as that routing target.
final class EditMenuTests: XCTestCase {
    private func editMenu() -> NSMenu {
        let root = AppDelegate().buildEditMenu()
        return root.items.first!.submenu!
    }

    func testEditMenuCarriesTheFourClipboardItems() {
        let edit = editMenu()
        XCTAssertEqual(edit.items.map(\.title),
                       ["Cut", "Copy", "Paste", "Select All"])
        XCTAssertEqual(edit.items.map(\.keyEquivalent), ["x", "c", "v", "a"])
        XCTAssertEqual(edit.items.map { NSStringFromSelector($0.action!) },
                       ["cut:", "copy:", "paste:", "selectAll:"])
    }

    /// The safety property the whole design rests on. A nil target makes
    /// AppKit resolve the action against the first responder chain, so with
    /// a terminal focused -- GhosttySurfaceView implements none of these --
    /// every item is disabled, and a disabled item does NOT consume its key
    /// equivalent. That is what leaves cmd+x/c/v to libghostty's own
    /// bindings. A non-nil target here would silently break terminal copy.
    func testEveryItemUsesFirstResponderDispatch() {
        for item in editMenu().items {
            XCTAssertNil(item.target, "\(item.title) must dispatch to the first responder")
        }
    }

    /// The parity test walks buildMenu() demanding a palette counterpart for
    /// every item. Cut and Paste are not palette actions, so the two menus
    /// must stay apart.
    func testTheEditMenuIsNotPartOfTheStatusBarMenu() {
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        _ = delegate.tabManager.newTab(cwd: nil)
        let titles = delegate.buildMenu().items.map(\.title)
        for clipboard in ["Cut", "Copy", "Paste", "Select All"] {
            XCTAssertFalse(titles.contains(clipboard))
        }
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `swift test --filter EditMenuTests`

Expected: compilation failure — `value of type 'AppDelegate' has no member 'buildEditMenu'`.

- [ ] **Step 3: Add `buildEditMenu()`**

In `Sources/QuikTermCore/App/AppDelegate.swift`, immediately **before** `func buildMenu() -> NSMenu` (line 1402):

```swift
/// Cut/Copy/Paste/Select All for the whole app.
///
/// Never displayed: an LSUIElement app shows no menu bar. It exists because
/// AppKit routes these key equivalents through a main menu and nothing else
/// does, so without it cmd+X/C/V did nothing in the browser pane, the URL
/// bar, the palette and every other text field.
///
/// Every item has a nil target, which is the safety property rather than a
/// stylistic choice. A nil target resolves the action against the first
/// responder chain: WKWebView and the field editor implement all four, so
/// the item is enabled and fires. GhosttySurfaceView implements none, so
/// the item is disabled -- and a disabled item does not consume its key
/// equivalent, leaving the event to reach keyDown and libghostty's own
/// `super+x=copy_to_clipboard`. A concrete target here would capture those
/// keys and break copy in every terminal.
///
/// Separate from `buildMenu()` (the status bar menu) on purpose:
/// MenuPaletteParityTests walks that one demanding a palette counterpart
/// for every item, and Cut and Paste are not palette actions.
func buildEditMenu() -> NSMenu {
    let root = NSMenu()
    let editItem = NSMenuItem()
    let edit = NSMenu(title: "Edit")
    let items: [(String, String, Selector)] = [
        ("Cut", "x", #selector(NSText.cut(_:))),
        ("Copy", "c", #selector(NSText.copy(_:))),
        ("Paste", "v", #selector(NSText.paste(_:))),
        ("Select All", "a", #selector(NSText.selectAll(_:))),
    ]
    for (title, key, action) in items {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = nil
        edit.addItem(item)
    }
    editItem.submenu = edit
    root.addItem(editItem)
    return root
}
```

If `#selector(NSText.copy(_:))` fails to compile as ambiguous with `NSObject.copy()`, use the string selectors instead — they are equivalent here and the test asserts the resulting names:

```swift
    let items: [(String, String, Selector)] = [
        ("Cut", "x", Selector(("cut:"))),
        ("Copy", "c", Selector(("copy:"))),
        ("Paste", "v", Selector(("paste:"))),
        ("Select All", "a", Selector(("selectAll:"))),
    ]
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `swift test --filter EditMenuTests`

Expected: PASS, 3 tests.

- [ ] **Step 5: Install the menu at launch**

In `applicationDidFinishLaunching`, immediately after the `do { ghostty = try GhosttyRuntime() } catch { ... }` block ends (the `}` closing the catch, around line 92) and before the next statement, add:

```swift
        // Invisible in an LSUIElement app; present so AppKit has somewhere
        // to route cmd+X/C/V from. See buildEditMenu().
        NSApp.mainMenu = buildEditMenu()
```

- [ ] **Step 6: Run the full suite**

Run: `swift test`

Expected: all tests pass, including `MenuPaletteParityTests` unchanged. If parity fails, the Edit menu has leaked into `buildMenu()` — revert Step 5's placement and re-check.

- [ ] **Step 7: Commit**

```bash
git add Sources/QuikTermCore/App/AppDelegate.swift Tests/QuikTermTests/EditMenuTests.swift
git commit -m "feat: cmd+X/C/V work app-wide via a hidden Edit menu"
```

---

### Task 2: A refresh button in the browser toolbar

**Files:**
- Modify: `Sources/QuikTermCore/Browser/BrowserPaneView.swift` (declare the button near line 16; configure it after the `forwardButton` block ending line 105; add the click handler near `goForwardClicked` at line 399; extend the leading loop in `layout()` at line 203)
- Test: `Tests/QuikTermTests/BrowserToolbarTests.swift` (create)

**Interfaces:**
- Consumes: `BrowserPaneView.reload()` (already exists, line 350) and `BrowserPaneView(tokens:)`, the initialiser the existing browser tests use with `InMemoryPeerTokenStore()`.
- Produces: nothing other tasks depend on.

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/BrowserToolbarTests.swift`:

```swift
import XCTest
import AppKit
@testable import QuikTermCore

/// cmd+R already reloaded the page; only the visible control was missing.
final class BrowserToolbarTests: XCTestCase {
    private func laidOutPane() -> BrowserPaneView {
        let pane = BrowserPaneView(tokens: InMemoryPeerTokenStore())
        pane.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        pane.layoutSubtreeIfNeeded()
        return pane
    }

    private func button(_ description: String, in pane: BrowserPaneView) -> NSButton? {
        pane.subviews.compactMap { $0 as? NSButton }
            .first { $0.image?.accessibilityDescription == description }
    }

    func testReloadButtonExistsAndIsWiredToReload() {
        let pane = laidOutPane()
        guard let reload = button("Reload", in: pane) else {
            return XCTFail("toolbar has no Reload button")
        }
        XCTAssertTrue(reload.target === pane)
        XCTAssertEqual(NSStringFromSelector(reload.action!), "reloadClicked")
    }

    /// Between forward and the address field, where every browser puts it.
    func testReloadSitsBetweenForwardAndTheURLField() {
        let pane = laidOutPane()
        guard let reload = button("Reload", in: pane),
              let forward = button("Forward", in: pane),
              let field = pane.subviews.compactMap({ $0 as? NSTextField }).first
        else { return XCTFail("toolbar is missing an expected control") }
        XCTAssertGreaterThanOrEqual(reload.frame.minX, forward.frame.maxX)
        XCTAssertLessThanOrEqual(reload.frame.maxX, field.frame.minX)
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `swift test --filter BrowserToolbarTests`

Expected: FAIL — "toolbar has no Reload button" in both tests.

- [ ] **Step 3: Declare the button**

In `Sources/QuikTermCore/Browser/BrowserPaneView.swift`, after `private let forwardButton = NSButton()` (line 15):

```swift
    private let reloadButton = NSButton()
```

- [ ] **Step 4: Configure it**

Immediately after the `forwardButton` configuration block (which ends with `addSubview(forwardButton)` at line 105), matching that block exactly:

```swift

        reloadButton.image = NSImage(systemSymbolName: "arrow.clockwise",
                                     accessibilityDescription: "Reload")
        reloadButton.isBordered = false
        reloadButton.target = self
        reloadButton.action = #selector(reloadClicked)
        addSubview(reloadButton)
```

Note there is no `isEnabled = false` line: back and forward start disabled because there is no history yet, but reload is always available.

- [ ] **Step 5: Add the click handler**

Beside the other click handlers, after `@objc private func goForwardClicked() { goForward() }` (line 399):

```swift
    @objc private func reloadClicked() { reload() }
```

- [ ] **Step 6: Place it in the layout**

In `layout()`, change the leading button loop (line 203) from:

```swift
        for button in [backButton, forwardButton] {
```

to:

```swift
        for button in [backButton, forwardButton, reloadButton] {
```

Nothing else in `layout()` changes: the URL field's frame already starts from `x` after this loop and derives its width from it, so it narrows by exactly one button width.

- [ ] **Step 7: Run the test to verify it passes**

Run: `swift test --filter BrowserToolbarTests`

Expected: PASS, 2 tests.

- [ ] **Step 8: Run the full suite**

Run: `swift test`

Expected: all tests pass.

- [ ] **Step 9: Commit**

```bash
git add Sources/QuikTermCore/Browser/BrowserPaneView.swift Tests/QuikTermTests/BrowserToolbarTests.swift
git commit -m "feat: a refresh button in the browser toolbar"
```

---

## Manual verification (after both tasks, by the user)

Needs `make app` and an install, which the user performs. In this order — the first is the regression check, the rest are the feature:

1. `⌘C` in a terminal with a selection still copies; `⌘V` still pastes.
2. `⌘V` into the browser's URL field, and into a text input on a web page.
3. `⌘C` from page content, and `⌘A` selects all.
4. The refresh button reloads, and `⌘R` still does too.

## Self-review notes

- **Spec coverage.** Spec §1 (hidden Edit menu) → Task 1. Spec §2 (refresh button) → Task 2. Spec "Testing" unit items → Task 1 Steps 1-4 and Task 2 Steps 1-2, 7. Spec "Testing" by-hand list → Manual verification above. Spec "Out of scope" items appear in no task, as intended.
- **Type consistency.** `buildEditMenu()` is named identically in Task 1's test, implementation and launch wiring. `reloadClicked` matches between Task 2 Steps 4, 5 and the test's selector assertion. `reload()` is pre-existing and unchanged.
- **Known fragility.** Both Task 2 tests identify controls by `image?.accessibilityDescription`. If that reads back nil on this macOS version, switch the helper to index the buttons in `subviews` order (back, forward, reload, bookmark, bookmarks) and keep the assertions as they are.
