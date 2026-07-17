# Per-Pane Title Strip + Colors Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give every pane in a split a thin top title strip showing a settable name (else the directory), tintable with the tab colors, with title+color persisted per pane.

**Architecture:** Wrap each pane in a `PaneContainer` (title bar + `GhosttySurfaceView`) so the strip reserves space instead of covering terminal output. A pure `paneDisplayTitle` resolves the label; a shared `TabColorMenu` (extracted from the tab bar) powers the color picker; the pane's title+color ride the existing `PaneLayoutSession` persistence and session-save heartbeat.

**Tech Stack:** Swift 5.9, AppKit, SwiftPM, XCTest. macOS 14+.

## Global Constraints

- Swift tools 5.9; deployment target macOS 14.0.
- No new third-party dependencies.
- Per-pane title strips appear ONLY when a tab has more than one pane (`panes.count > 1`); a single unsplit pane looks exactly as it does today.
- The live terminal/OSC title is NOT displayed; title resolution is `customTitle → cwd basename → "Terminal"`, mirroring `Tab.displayTitle`.
- Follow existing patterns: run tests with `swift test`; build with `swift build`.
- After code changes run `graphify update .` before the final commit of the feature (project rule).

---

### Task 1: `paneDisplayTitle` pure title resolution

**Files:**
- Create: `Sources/QuikTermCore/Tabs/PaneTitle.swift`
- Test: `Tests/QuikTermTests/PaneTitleTests.swift`

**Interfaces:**
- Produces: `func paneDisplayTitle(customTitle: String?, cwd: String?) -> String`

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/PaneTitleTests.swift`:

```swift
import XCTest
@testable import QuikTermCore

final class PaneTitleTests: XCTestCase {
    func testCustomTitleWins() {
        XCTAssertEqual(paneDisplayTitle(customTitle: "Build", cwd: "/tmp/x"), "Build")
    }

    func testEmptyCustomTitleFallsBackToDirectory() {
        XCTAssertEqual(paneDisplayTitle(customTitle: "", cwd: "/Users/me/quik-term"), "quik-term")
        XCTAssertEqual(paneDisplayTitle(customTitle: nil, cwd: "/Users/me/quik-term"), "quik-term")
    }

    func testHomeDirectoryShowsTilde() {
        XCTAssertEqual(paneDisplayTitle(customTitle: nil, cwd: NSHomeDirectory()), "~")
        XCTAssertEqual(paneDisplayTitle(customTitle: nil, cwd: "~"), "~")
    }

    func testNoTitleNoCwdIsTerminal() {
        XCTAssertEqual(paneDisplayTitle(customTitle: nil, cwd: nil), "Terminal")
        XCTAssertEqual(paneDisplayTitle(customTitle: "  ", cwd: ""), "Terminal")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PaneTitleTests`
Expected: FAIL — `cannot find 'paneDisplayTitle' in scope`.

- [ ] **Step 3: Write minimal implementation**

Create `Sources/QuikTermCore/Tabs/PaneTitle.swift`:

```swift
import Foundation

/// Label for a pane's title strip: the user-set title when present, else the
/// working directory's basename (home shows as "~"), else "Terminal". Mirrors
/// `Tab.displayTitle` but for an individual pane. The live terminal/OSC title
/// is intentionally not used.
public func paneDisplayTitle(customTitle: String?, cwd: String?) -> String {
    if let customTitle, !customTitle.trimmingCharacters(in: .whitespaces).isEmpty {
        return customTitle
    }
    if let cwd, !cwd.isEmpty {
        if cwd == "~" || cwd == NSHomeDirectory() { return "~" }
        return (cwd as NSString).lastPathComponent
    }
    return "Terminal"
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter PaneTitleTests`
Expected: PASS (4 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Tabs/PaneTitle.swift Tests/QuikTermTests/PaneTitleTests.swift
git commit -m "feat: paneDisplayTitle pure title resolution"
```

---

### Task 2: Extract shared `TabColorMenu`

Extract the color-swatch menu currently inline in `TabBarView` so the tab bar and the new pane strip share one implementation.

**Files:**
- Create: `Sources/QuikTermCore/Tabs/TabColorMenu.swift`
- Modify: `Sources/QuikTermCore/Tabs/TabBarView.swift` (the `colorMenu()`/`colorPicked(_:)`/`swatch(_:)` around lines 384-414)
- Test: `Tests/QuikTermTests/TabColorMenuTests.swift`

**Interfaces:**
- Produces:
  - `enum TabColorMenu { static func menu(current: TabColor?, onPick: @escaping (TabColor?) -> Void) -> NSMenu }`
  - `static func swatch(_ color: NSColor) -> NSImage`

- [ ] **Step 1: Write the failing test**

Create `Tests/QuikTermTests/TabColorMenuTests.swift`:

```swift
import XCTest
@testable import QuikTermCore

final class TabColorMenuTests: XCTestCase {
    func testMenuHasEveryColorPlusNoColor() {
        let menu = TabColorMenu.menu(current: nil) { _ in }
        // 8 named colors + separator + "No Color"
        XCTAssertEqual(menu.items.count, TabColor.allCases.count + 2)
        XCTAssertTrue(menu.items.contains { $0.title == "No Color" })
    }

    func testCurrentColorIsChecked() {
        let menu = TabColorMenu.menu(current: .blue) { _ in }
        let blue = menu.items.first { $0.title == "Blue" }
        XCTAssertEqual(blue?.state, .on)
        let none = menu.items.first { $0.title == "No Color" }
        XCTAssertEqual(none?.state, .off)
    }

    func testPickingMapsToColorAndClear() {
        var picked: [TabColor?] = []
        let menu = TabColorMenu.menu(current: nil) { picked.append($0) }
        let green = menu.items.first { $0.title == "Green" }!
        _ = green.target?.perform(green.action, with: green)
        let none = menu.items.first { $0.title == "No Color" }!
        _ = none.target?.perform(none.action, with: none)
        XCTAssertEqual(picked, [.green, TabColor?.none])
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter TabColorMenuTests`
Expected: FAIL — `cannot find 'TabColorMenu' in scope`.

- [ ] **Step 3: Write the implementation**

Create `Sources/QuikTermCore/Tabs/TabColorMenu.swift`:

```swift
import AppKit

/// The color-swatch context menu shared by tab items and pane title strips.
/// Builds one `NSMenu` of the `TabColor` palette plus a "No Color" clear item,
/// checking the current color and reporting picks (nil = clear) via `onPick`.
public enum TabColorMenu {
    public static func menu(current: TabColor?,
                            onPick: @escaping (TabColor?) -> Void) -> NSMenu {
        let menu = NSMenu()
        let target = Target(onPick: onPick)
        // Retain the target for the menu's lifetime.
        objc_setAssociatedObject(menu, &Target.key, target, .OBJC_ASSOCIATION_RETAIN)
        for c in TabColor.allCases {
            let item = NSMenuItem(title: c.rawValue.capitalized,
                                  action: #selector(Target.pick(_:)), keyEquivalent: "")
            item.target = target
            item.image = swatch(c.nsColor)
            item.representedObject = c.rawValue
            item.state = c == current ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let none = NSMenuItem(title: "No Color",
                              action: #selector(Target.pick(_:)), keyEquivalent: "")
        none.target = target
        none.state = current == nil ? .on : .off
        menu.addItem(none)
        return menu
    }

    public static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }

    private final class Target: NSObject {
        static var key = 0
        let onPick: (TabColor?) -> Void
        init(onPick: @escaping (TabColor?) -> Void) { self.onPick = onPick }
        @objc func pick(_ sender: NSMenuItem) {
            onPick((sender.representedObject as? String).flatMap(TabColor.init(rawValue:)))
        }
    }
}
```

- [ ] **Step 4: Refactor `TabBarView` to use it**

In `Sources/QuikTermCore/Tabs/TabBarView.swift`, replace the `colorMenu()` body and delete `colorPicked(_:)` and the private `swatch(_:)`, keeping the existing `onColor`/`index` wiring:

```swift
    override func menu(for event: NSEvent) -> NSMenu? {
        TabColorMenu.menu(current: color) { [weak self] picked in
            guard let self else { return }
            self.onColor?(self.index, picked)
        }
    }
```

Remove the now-unused `colorMenu()`, `@objc colorPicked(_:)`, and `static swatch(_:)` from `TabBarView.swift`.

- [ ] **Step 5: Run tests + build to verify**

Run: `swift test --filter TabColorMenuTests`
Expected: PASS (3 tests).
Run: `swift build`
Expected: `Build complete!` (no unused-symbol errors from the removed methods).

- [ ] **Step 6: Commit**

```bash
git add Sources/QuikTermCore/Tabs/TabColorMenu.swift Sources/QuikTermCore/Tabs/TabBarView.swift Tests/QuikTermTests/TabColorMenuTests.swift
git commit -m "refactor: extract shared TabColorMenu from the tab bar"
```

---

### Task 3: Persist pane title + color in `PaneLayoutSession`

Add optional `title` and `color` to the layout leaf and thread them through the helpers and snapshot plumbing. Real container values are wired in Task 6; here the closures default to nil so everything still compiles and persists.

**Files:**
- Modify: `Sources/QuikTermCore/Session/SessionStore.swift` (the `PaneLayoutSession` enum, lines ~1-55)
- Modify: `Sources/QuikTermCore/Tabs/TabManager.swift` (`layoutSnapshot` ~46-68, `buildLayout` `.leaf` case ~315)
- Test: `Tests/QuikTermTests/SessionStoreTests.swift` (append)

**Interfaces:**
- Consumes: `paneDisplayTitle` (not needed here).
- Produces:
  - `PaneLayoutSession.leaf(cwd: String, command: String?, zoom: Int?, title: String?, color: String?)`
  - `PaneLayoutSession.leafTitles: [String?]`, `PaneLayoutSession.leafColors: [String?]`
  - `Tab.layoutSnapshot(cwdFor:commandFor:zoomFor:titleFor:colorFor:)` with `titleFor`/`colorFor` defaulting to `{ _ in nil }`.

- [ ] **Step 1: Write the failing tests**

Append to `Tests/QuikTermTests/SessionStoreTests.swift`:

```swift
    func testLeafTitleAndColorRoundTrip() {
        let layout = PaneLayoutSession.split(
            sideBySide: true, ratio: 0.5,
            first: .leaf(cwd: "/tmp", command: nil, zoom: nil,
                         title: "Logs", color: "blue"),
            second: .leaf(cwd: "/usr", command: nil, zoom: nil,
                          title: nil, color: nil))
        var state = SessionState.default
        state.tabs = [TabSession(cwd: "/tmp", layout: layout)]
        let store = SessionStore(url: tempURL())
        store.saveNow(state)
        XCTAssertEqual(store.load(), state)
        XCTAssertEqual(layout.leafTitles, ["Logs", nil])
        XCTAssertEqual(layout.leafColors, ["blue", nil])
    }

    func testLoadOldLeafWithoutTitleColorFields() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A pre-feature session file: leaf has only cwd/command/zoom.
        let old = """
        {"tabs":[{"cwd":"/tmp","layout":{"leaf":{"cwd":"/tmp","command":null,"zoom":null}}}],
         "activeTabIndex":0,"horizontalThickness":450,"verticalThickness":650}
        """
        try old.write(to: url, atomically: true, encoding: .utf8)
        let state = SessionStore(url: url).load()
        XCTAssertEqual(state.tabs.first?.layout?.leafTitles, [nil])
        XCTAssertEqual(state.tabs.first?.layout?.leafColors, [nil])
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter SessionStoreTests`
Expected: FAIL — `.leaf` has no `title:`/`color:` arguments; `leafTitles`/`leafColors` unknown.

- [ ] **Step 3: Extend the enum and helpers**

In `Sources/QuikTermCore/Session/SessionStore.swift`, change the leaf case and add helpers. The enum uses Swift's synthesized `Codable`; making `title`/`color` optional is not enough for OLD files (synthesized enum decoding requires the keys). Add explicit `Codable` so missing keys decode to nil.

Replace the case declaration:

```swift
    case leaf(cwd: String, command: String?, zoom: Int?, title: String?, color: String?)
```

Update every existing helper's `.leaf` pattern to the 5-field shape (add `_` for the new fields where unused):

```swift
    public var firstCwd: String? {
        switch self {
        case .leaf(let cwd, _, _, _, _): return cwd
        case .split(_, _, let first, _): return first.firstCwd
        }
    }

    public var leafCommands: [String?] {
        switch self {
        case .leaf(_, let command, _, _, _): return [command]
        case .split(_, _, let first, let second):
            return first.leafCommands + second.leafCommands
        }
    }

    // leafCwds
    ... case .leaf(let cwd, _, _, _, _): return [cwd] ...

    public var leafZooms: [Int] {
        switch self {
        case .leaf(_, _, let zoom, _, _): return [zoom ?? 0]
        case .split(_, _, let first, let second):
            return first.leafZooms + second.leafZooms
        }
    }
```

(Apply the same `_`-padding to `mapCwd` and any other `.leaf` pattern in the file.)

Add the two new accessors next to `leafCommands`:

```swift
    public var leafTitles: [String?] {
        switch self {
        case .leaf(_, _, _, let title, _): return [title]
        case .split(_, _, let first, let second):
            return first.leafTitles + second.leafTitles
        }
    }

    public var leafColors: [String?] {
        switch self {
        case .leaf(_, _, _, _, let color): return [color]
        case .split(_, _, let first, let second):
            return first.leafColors + second.leafColors
        }
    }
```

Add explicit `Codable` to `PaneLayoutSession` so old files (no title/color keys) decode with nil, and keep the existing on-disk shape (`{"leaf":{...}}` / `{"split":{...}}`):

```swift
extension PaneLayoutSession: Codable {
    private enum Key: String, CodingKey { case leaf, split }
    private struct Leaf: Codable {
        var cwd: String; var command: String?; var zoom: Int?
        var title: String?; var color: String?
    }
    private struct Split: Codable {
        var sideBySide: Bool; var ratio: Double
        var first: PaneLayoutSession; var second: PaneLayoutSession
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        if let leaf = try c.decodeIfPresent(Leaf.self, forKey: .leaf) {
            self = .leaf(cwd: leaf.cwd, command: leaf.command, zoom: leaf.zoom,
                         title: leaf.title, color: leaf.color)
        } else {
            let s = try c.decode(Split.self, forKey: .split)
            self = .split(sideBySide: s.sideBySide, ratio: s.ratio,
                          first: s.first, second: s.second)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .leaf(let cwd, let command, let zoom, let title, let color):
            try c.encode(Leaf(cwd: cwd, command: command, zoom: zoom,
                              title: title, color: color), forKey: .leaf)
        case .split(let sideBySide, let ratio, let first, let second):
            try c.encode(Split(sideBySide: sideBySide, ratio: ratio,
                              first: first, second: second), forKey: .split)
        }
    }
}
```

NOTE: if `PaneLayoutSession` currently declares `: Codable` on the enum itself, remove that conformance from the declaration (keep `Equatable`) so the explicit extension is the only `Codable`. Verify the on-disk key names (`leaf`/`split`, `sideBySide`, `ratio`, `first`, `second`) match what the pre-existing `testSplitLayoutRoundTrips` expects; adjust the structs' property names if the synthesized names differed.

- [ ] **Step 4: Update `TabManager` leaf sites**

In `Sources/QuikTermCore/Tabs/TabManager.swift`:

`layoutSnapshot` — add the two closures and pass their results:

```swift
    public func layoutSnapshot(
        cwdFor: (NSView) -> String?,
        commandFor: (NSView) -> String? = { _ in nil },
        zoomFor: (NSView) -> Int = { _ in 0 },
        titleFor: (NSView) -> String? = { _ in nil },
        colorFor: (NSView) -> String? = { _ in nil }
    ) -> PaneLayoutSession {
        func walk(_ node: NSView) -> PaneLayoutSession {
            if let split = node as? PaneSplitView, split.arrangedSubviews.count == 2 {
                let extent = split.totalExtent
                let ratio = extent > 0 ? Double(split.dividerPosition / extent) : 0.5
                return .split(sideBySide: split.isVertical, ratio: ratio,
                              first: walk(split.arrangedSubviews[0]),
                              second: walk(split.arrangedSubviews[1]))
            }
            let zoom = zoomFor(node)
            return .leaf(cwd: cwdFor(node) ?? NSHomeDirectory(),
                         command: commandFor(node),
                         zoom: zoom == 0 ? nil : zoom,
                         title: titleFor(node),
                         color: colorFor(node))
        }
        guard let root = view.subviews.first else {
            return .leaf(cwd: lastCwd ?? NSHomeDirectory(), command: nil,
                         zoom: nil, title: nil, color: nil)
        }
        return walk(root)
    }
```

`buildLayout` — update the `.leaf` pattern (still only builds the pane from cwd here; title/color are applied in Task 6's `openTab`):

```swift
        case .leaf(let cwd, _, _, _, _):
```

- [ ] **Step 5: Run tests + build**

Run: `swift test --filter SessionStoreTests`
Expected: PASS including the two new tests and the pre-existing `testSplitLayoutRoundTrips`.
Run: `swift build`
Expected: `Build complete!`

- [ ] **Step 6: Commit**

```bash
git add Sources/QuikTermCore/Session/SessionStore.swift Sources/QuikTermCore/Tabs/TabManager.swift Tests/QuikTermTests/SessionStoreTests.swift
git commit -m "feat: carry per-pane title and color in PaneLayoutSession"
```

---

### Task 4: `PaneTitleBar` view

The strip itself: a label + color tint + active state, left-click to focus, right-click for the rename/color menu.

**Files:**
- Create: `Sources/QuikTermCore/Tabs/PaneTitleBar.swift`

**Interfaces:**
- Consumes: `paneDisplayTitle`, `TabColorMenu`, `TabColor`.
- Produces:
  - `final class PaneTitleBar: NSView`
  - `static let height: CGFloat` (fixed strip height)
  - `func update(title: String, color: TabColor?, active: Bool)`
  - closures: `var onFocusRequested: (() -> Void)?`, `var onRename: (() -> Void)?`, `var onColor: ((TabColor?) -> Void)?`

- [ ] **Step 1: Create the view**

Create `Sources/QuikTermCore/Tabs/PaneTitleBar.swift`:

```swift
import AppKit

/// Thin per-pane header shown only while a tab is split. Displays the pane's
/// title, tints to the pane color, dims when its pane isn't active, focuses
/// the pane on left-click, and offers rename + color on right-click.
public final class PaneTitleBar: NSView {
    public static let height: CGFloat = 20

    public var onFocusRequested: (() -> Void)?
    public var onRename: (() -> Void)?
    public var onColor: ((TabColor?) -> Void)?

    private let label = NSTextField(labelWithString: "")
    private let swatch = NSImageView()
    private var color: TabColor?

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        swatch.translatesAutoresizingMaskIntoConstraints = false
        addSubview(swatch)
        addSubview(label)
        NSLayoutConstraint.activate([
            swatch.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            swatch.centerYAnchor.constraint(equalTo: centerYAnchor),
            swatch.widthAnchor.constraint(equalToConstant: 8),
            swatch.heightAnchor.constraint(equalToConstant: 8),
            label.leadingAnchor.constraint(equalTo: swatch.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public func update(title: String, color: TabColor?, active: Bool) {
        self.color = color
        label.stringValue = title
        label.textColor = active ? .labelColor : .secondaryLabelColor
        swatch.image = color.map { TabColorMenu.swatch($0.nsColor) }
        swatch.isHidden = color == nil
        let base = color?.nsColor ?? .separatorColor
        layer?.backgroundColor = base.withAlphaComponent(active ? 0.22 : 0.10).cgColor
    }

    public override func mouseDown(with event: NSEvent) {
        onFocusRequested?()
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let rename = NSMenuItem(title: "Rename…", action: nil, keyEquivalent: "")
        rename.target = self
        rename.action = #selector(renameClicked)
        menu.addItem(rename)
        menu.addItem(.separator())
        let colorMenu = TabColorMenu.menu(current: color) { [weak self] picked in
            self?.onColor?(picked)
        }
        for item in colorMenu.items {
            colorMenu.removeItem(item)   // reparent into our menu
            menu.addItem(item)
        }
        return menu
    }

    @objc private func renameClicked() { onRename?() }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `swift build`
Expected: `Build complete!` (view is standalone, not yet used).

- [ ] **Step 3: Commit**

```bash
git add Sources/QuikTermCore/Tabs/PaneTitleBar.swift
git commit -m "feat: PaneTitleBar strip view"
```

NOTE: This AppKit view is verified manually in Task 7 (no unit test — it has no pure logic beyond `paneDisplayTitle`, already covered).

---

### Task 5: `PaneContainer` wrapper

Hosts the strip above the surface, reserving space when shown.

**Files:**
- Create: `Sources/QuikTermCore/Tabs/PaneContainer.swift`

**Interfaces:**
- Consumes: `GhosttySurfaceView`, `PaneTitleBar`, `paneDisplayTitle`, `TabColor`.
- Produces:
  - `final class PaneContainer: NSView`
  - `let surface: GhosttySurfaceView`
  - `var customTitle: String?`, `var color: TabColor?`
  - `var showsTitleBar: Bool` (drives strip height)
  - `func setActive(_ active: Bool)`
  - `func refreshTitle()`
  - closures: `var onRenameRequested: ((PaneContainer) -> Void)?`, `var onColorChanged: ((PaneContainer) -> Void)?`, `var onFocusRequested: ((PaneContainer) -> Void)?`

- [ ] **Step 1: Create the container**

Create `Sources/QuikTermCore/Tabs/PaneContainer.swift`:

```swift
import AppKit

/// A pane: a `GhosttySurfaceView` with an optional title strip pinned above
/// it. The strip is shown only while the tab is split, so a single pane is
/// laid out identically to a bare surface.
public final class PaneContainer: NSView {
    public let surface: GhosttySurfaceView
    private let titleBar = PaneTitleBar()

    public var customTitle: String? { didSet { refreshTitle() } }
    public var color: TabColor? { didSet { refreshTitle() } }
    public var showsTitleBar: Bool = false {
        didSet { guard showsTitleBar != oldValue else { return }; needsLayout = true }
    }
    private var active = true

    public var onRenameRequested: ((PaneContainer) -> Void)?
    public var onColorChanged: ((PaneContainer) -> Void)?
    public var onFocusRequested: ((PaneContainer) -> Void)?

    public init(surface: GhosttySurfaceView) {
        self.surface = surface
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        addSubview(surface)
        addSubview(titleBar)
        titleBar.onFocusRequested = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.surface)
            self.onFocusRequested?(self)
        }
        titleBar.onRename = { [weak self] in
            guard let self else { return }
            self.onRenameRequested?(self)
        }
        titleBar.onColor = { [weak self] picked in
            guard let self else { return }
            self.color = picked
            self.onColorChanged?(self)
        }
        refreshTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public override var isFlipped: Bool { true }

    public override func layout() {
        super.layout()
        let stripH = showsTitleBar ? PaneTitleBar.height : 0
        titleBar.isHidden = !showsTitleBar
        titleBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: stripH)
        surface.frame = NSRect(x: 0, y: stripH,
                               width: bounds.width, height: bounds.height - stripH)
    }

    public func setActive(_ active: Bool) {
        self.active = active
        refreshTitle()
    }

    public func refreshTitle() {
        titleBar.update(
            title: paneDisplayTitle(customTitle: customTitle, cwd: surface.currentPwd),
            color: color, active: active)
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `swift build`
Expected: `Build complete!`

- [ ] **Step 3: Commit**

```bash
git add Sources/QuikTermCore/Tabs/PaneContainer.swift
git commit -m "feat: PaneContainer wraps a surface with a title strip"
```

---

### Task 6: Integrate containers into the tab tree

Flip panes from bare `GhosttySurfaceView`s to `PaneContainer`s, migrate the pane-cast sites, drive strip visibility/active state, live-refresh on cwd change, and persist/restore title+color. Done as one atomic task because the pane type change ripples; each step keeps the project compiling.

**Files:**
- Create: `Sources/QuikTermCore/Ghostty/PaneSurfaceAccessor.swift`
- Modify: `Sources/QuikTermCore/Ghostty/GhosttySurfaceView.swift` (add `onPwdChanged`, fire it)
- Modify: `Sources/QuikTermCore/Ghostty/GhosttyRuntime.swift` (fire `onPwdChanged` in the PWD action) OR fire from the delegate (see Step 3)
- Modify: `Sources/QuikTermCore/App/AppDelegate.swift` (factory ~58-69; snapshot ~253-266 & ~553-555; `openTab` ~530-548; the 12 pane-cast sites; a `renamePane` helper)
- Modify: `Sources/QuikTermCore/Tabs/TabManager.swift` (`updateFocusDimming` ~127-137, `buildLayout` returns panes; install overlays on `.paneSurface`)
- Modify: `Sources/QuikTermCore/AI/AIActivityMonitor.swift:255` (pane cast)

**Interfaces:**
- Consumes: `PaneContainer`, `paneDisplayTitle`, `TabColor`, `PaneLayoutSession.leafTitles/leafColors`.
- Produces: `extension NSView { var paneSurface: GhosttySurfaceView? }`; `GhosttySurfaceView.onPwdChanged: (() -> Void)?`.

- [ ] **Step 1: Add the `paneSurface` accessor (bridges both pane types)**

Create `Sources/QuikTermCore/Ghostty/PaneSurfaceAccessor.swift`:

```swift
import AppKit

extension NSView {
    /// The terminal surface for a pane, whether the pane is a bare
    /// `GhosttySurfaceView` (pre-migration) or a `PaneContainer` wrapping one.
    var paneSurface: GhosttySurfaceView? {
        (self as? PaneContainer)?.surface ?? (self as? GhosttySurfaceView)
    }
}
```

- [ ] **Step 2: Migrate every pane-cast site to `.paneSurface`**

In `Sources/QuikTermCore/App/AppDelegate.swift`, replace each `(pane as? GhosttySurfaceView)` / `($0 as? GhosttySurfaceView)` with the `paneSurface` accessor. Exact sites (verify by `grep -n "as? GhosttySurfaceView" Sources/QuikTermCore/App/AppDelegate.swift`):
- L146: `guard let surfaceView = pane.paneSurface else { continue }`
- L241: `pane.paneSurface?…`
- L260: `cwdFor: { $0.paneSurface?.currentPwd ?? tab.lastCwd }`
- L263: `? pane.paneSurface?.foregroundCommand`
- L266: `zoomFor: { $0.paneSurface?.zoomSteps ?? 0 }`
- L401: `guard let pane = tabManager.activeTab?.activePane?.paneSurface`
- L496, L617: `…?.paneSurface else { return }`
- L536: `guard let surfaceView = pane.paneSurface else { continue }`
- L553-555: `cwdFor/commandFor/zoomFor` → `$0.paneSurface?…`
- L598: `let cwd = tab.activePane?.paneSurface?.currentPwd`
- L675: `guard let surfaceView = other.paneSurface,`

In `Sources/QuikTermCore/AI/AIActivityMonitor.swift:255`: `guard let surfaceView = pane.paneSurface,`.

Run: `swift build` → `Build complete!` (panes are still bare surfaces; `.paneSurface` returns self-as-surface, behavior unchanged).

- [ ] **Step 3: Add `onPwdChanged` to the surface and fire it**

In `Sources/QuikTermCore/Ghostty/GhosttySurfaceView.swift`, next to `onFocus` (line ~10):

```swift
    /// Fired after `currentPwd` changes — lets a pane refresh its title strip.
    public var onPwdChanged: (() -> Void)?
```

Find where `currentPwd` is assigned on the PWD action. In `Sources/QuikTermCore/Ghostty/GhosttyRuntime.swift`, in the `GHOSTTY_ACTION_PWD` handler (it already sets `view.currentPwd = pwd` and calls `flushPendingCommand()` / `surfacePwdChanged`), add after the assignment, on the main queue:

```swift
                view.onPwdChanged?()
```

Run: `swift build` → `Build complete!`

- [ ] **Step 4: Flip the factory to build containers + wire callbacks**

In `Sources/QuikTermCore/App/AppDelegate.swift`, replace the `viewFactory` closure body (L58-69) with:

```swift
        tabManager = TabManager(viewFactory: { [weak self] cwd in
            guard let self else { return NSView() }
            let surfaceView = GhosttySurfaceView(runtime: self.ghostty, workingDirectory: cwd)
            let container = PaneContainer(surface: surfaceView)
            surfaceView.onFocus = { [weak self, weak surfaceView] in
                guard let self, let surfaceView else { return }
                self.paneDidFocus(surfaceView)
            }
            surfaceView.onOpenFile = { [weak self] url in
                self?.openExternally(url)
            }
            surfaceView.onPwdChanged = { [weak container] in container?.refreshTitle() }
            container.onFocusRequested = { [weak self] c in self?.paneDidFocus(c.surface) }
            container.onColorChanged = { [weak self] _ in
                self?.refreshTabBar(); self?.persistSession()
            }
            container.onRenameRequested = { [weak self] c in self?.renamePane(c) }
            return container
        })
```

- [ ] **Step 5: Add the `renamePane` prompt helper**

In `AppDelegate.swift` (near `saveActiveTab`), add:

```swift
    func renamePane(_ container: PaneContainer) {
        let alert = NSAlert()
        alert.messageText = "Rename Pane"
        alert.informativeText = "Leave blank to use the working directory."
        alert.addButton(withTitle: "Set")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = container.customTitle ?? ""
        alert.accessoryView = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        container.customTitle = name.isEmpty ? nil : name
        persistSession()
    }
```

- [ ] **Step 6: Drive strip visibility + active state from focus bookkeeping**

In `Sources/QuikTermCore/Tabs/TabManager.swift`, update `updateFocusDimming()` so overlays install on the surface and strips are toggled/styled:

```swift
    func updateFocusDimming() {
        for pane in panes {
            let focused = appearsFocused && (panes.count == 1 || pane === activePane)
            let host = pane.paneSurface ?? pane
            let dim = host.subviews.compactMap { $0 as? PaneDimOverlay }.first
                ?? PaneDimOverlay.install(on: host)
            dim.isHidden = focused
            let ring = host.subviews.compactMap { $0 as? PaneFocusRing }.first
                ?? PaneFocusRing.install(on: host)
            ring.isHidden = !(focused && panes.count > 1)
            if let container = pane as? PaneContainer {
                container.showsTitleBar = panes.count > 1
                container.setActive(focused)
            }
        }
    }
```

Run: `swift build` → `Build complete!`

- [ ] **Step 7: Persist title + color in the two snapshot call sites**

In `AppDelegate.swift`, both `snapshotSession` (the `layoutSnapshot(...)` around L256-266) and `saveActiveTab` (around L553-555) gain `titleFor`/`colorFor`:

```swift
                titleFor: { ($0 as? PaneContainer)?.customTitle },
                colorFor: { ($0 as? PaneContainer)?.color?.rawValue },
```

- [ ] **Step 8: Apply title + color on restore in `openTab`**

In `AppDelegate.swift`, `openTab(from:)` (L530-548), read the parallel arrays and apply to each container pane:

```swift
        let commands = layout.leafCommands
        let zooms = layout.leafZooms
        let titles = layout.leafTitles
        let colors = layout.leafColors
        for (i, pane) in tab.panes.enumerated() {
            if let container = pane as? PaneContainer {
                if i < titles.count { container.customTitle = titles[i] }
                if i < colors.count { container.color = colors[i].flatMap(TabColor.init(rawValue:)) }
            }
            guard let surfaceView = pane.paneSurface else { continue }
            if i < commands.count, let command = commands[i] {
                surfaceView.runWhenReady(command)
            }
            if i < zooms.count { surfaceView.adjustFontSize(steps: zooms[i]) }
        }
        return tab
```

(Replace the existing loop that assumed `pane as? GhosttySurfaceView`.)

- [ ] **Step 9: Build + full test run**

Run: `swift build`
Expected: `Build complete!`
Run: `swift test`
Expected: all tests pass (no regressions; Tasks 1-3 tests green).

- [ ] **Step 10: Commit**

```bash
git add -A
git commit -m "feat: wrap panes in PaneContainer with title strip and color, wired end to end"
```

---

### Task 7: Manual verification, docs, graph

**Files:**
- Modify: `README.md` (feature note)

- [ ] **Step 1: Build the app bundle**

Run: `make app`
Expected: `build/QuikTerm.app` produced.

- [ ] **Step 2: Manual verification (quit the installed app first)**

Run: `open build/QuikTerm.app`, then verify:
- Single pane: no title strip (unchanged look).
- Split the pane (existing split shortcut): a thin strip appears on top of BOTH panes; terminal output is not covered (rows reduce slightly).
- The active pane's strip is brighter; inactive dimmed. Clicking a strip focuses its pane.
- Right-click a strip → "Rename…" sets a title that shows immediately; blank clears back to the directory name.
- Right-click a strip → pick a color; the strip tints. "No Color" clears it.
- With no custom title, the strip shows the directory basename and updates on `cd`.
- Quit and relaunch (or `kill -9` + relaunch): a renamed/colored split pane returns with its title and color.

- [ ] **Step 3: Add README note**

Add a short bullet under the features section of `README.md`:

```markdown
- **Per-pane titles** — split panes show a small title strip (top). Right-click
  it to rename the pane or tag it with a color; both persist across restarts.
  Unset titles show the working directory.
```

- [ ] **Step 4: Refresh the knowledge graph**

Run: `graphify update .`

- [ ] **Step 5: Commit**

```bash
git add README.md graphify-out
git commit -m "docs: note per-pane title strips; refresh knowledge graph"
```

---

## Self-Review

**Spec coverage:**
- Title text (custom → dir → "Terminal"): Task 1 (`paneDisplayTitle`), used in Task 5. ✓
- Top placement, reserve space: Task 5 (`PaneContainer.layout`). ✓
- Only when split: Task 6 Step 6 (`showsTitleBar = panes.count > 1`). ✓
- Colors via shared tab menu: Task 2 (extract), Task 4 (use). ✓
- Right-click rename + color, left-click focus: Task 4 + Task 6 Steps 4-5. ✓
- Active/inactive styling folded into focus dimming: Task 6 Step 6. ✓
- Live dir refresh: Task 6 Step 3 (`onPwdChanged`). ✓
- Persist title + color; backward compatible: Task 3 (+ old-file test). ✓
- Refactor pane casts via accessor: Task 6 Steps 1-2. ✓
- Tests: paneDisplayTitle (T1), color menu (T2), layout round-trip + old file (T3). ✓

**Placeholder scan:** No TBD/TODO; all code shown. The one instruction requiring on-site confirmation (exact on-disk key names for `PaneLayoutSession` Codable) is called out explicitly in Task 3 Step 3 with what to check.

**Type consistency:** `paneSurface` (T6), `PaneContainer.surface/customTitle/color/showsTitleBar/setActive/refreshTitle` (T5) used consistently in T6; `leafTitles`/`leafColors` (T3) consumed in T6 Step 8; `TabColorMenu.menu(current:onPick:)`/`swatch` (T2) used in T4. Consistent.
