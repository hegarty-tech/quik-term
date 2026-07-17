# Per-Pane Title Strip + Colors — Design

**Date:** 2026-07-17
**Status:** Approved

## Problem

When a tab is split into multiple panes there is nothing labelling each pane.
The user cannot tell at a glance what each split is, and cannot tag panes the
way tabs can be tagged with a color. We want a small per-pane title strip,
shown only while a tab is split, that names each pane and can be colored — and
a pane title the user can set by hand.

## Goal

For every pane in a split (`panes.count > 1`), show a thin strip across the
top of the pane that:

- displays the pane's title (a name the user set, else the working directory),
- can be tinted with one of the tab colors,
- lets the user set the title and color from a right-click menu,
- focuses the pane on left-click.

A set title and color persist with the saved session, so a renamed/colored
pane returns after restart (and after a crash, via the existing session-save
heartbeat). Single, unsplit panes show no strip — the tab bar already
identifies them.

## Decisions (from brainstorming)

- **Title text:** the user-set custom title if present, otherwise the current
  working directory's basename, otherwise `"Terminal"`. The live terminal/OSC
  title is intentionally **not** used — this mirrors `Tab.displayTitle`
  (`customName → dir → "Terminal"`).
- **Placement:** a thin strip across the **top** of each pane.
- **Space:** the strip **reserves space** (it does not overlay terminal
  output). libghostty renders across the surface view's full bounds, so
  reserving space requires wrapping each pane; the wrapper is also the natural
  home for the strip, title, and color.
- **Colors:** reuse the existing `TabColor` palette and the same swatch menu
  the tab bar uses, extracted into a shared helper.
- **Visibility:** strips appear only when the tab has more than one pane,
  gated exactly like the existing focused-pane ring.
- **Setting:** right-click the strip for a menu with "Rename…", the color
  swatches, and clear actions. Left-click focuses the pane.

## Architecture

### 1. `PaneContainer` (new) — the pane wrapper

A plain `NSView` that hosts a `PaneTitleBar` pinned to the top and a
`GhosttySurfaceView` filling the remainder. It becomes the unit the tab tree
manipulates, replacing the bare `GhosttySurfaceView` as a pane.

```swift
final class PaneContainer: NSView {
    let surface: GhosttySurfaceView
    let titleBar: PaneTitleBar
    var customTitle: String?      // user-set; nil → fall back to directory
    var color: TabColor?
    var showsTitleBar: Bool       // driven by the tab (split vs single)
}
```

- `surface` is the accessor every existing consumer uses instead of casting
  the pane straight to `GhosttySurfaceView`.
- When `showsTitleBar` is false the bar is hidden and contributes no height,
  so a single pane is pixel-identical to today.
- Title-bar height is a small fixed value (~20pt at 1x).

The `viewFactory` (in `AppDelegate`) returns a `PaneContainer` wrapping a
freshly built `GhosttySurfaceView` with the surface's callbacks
(`onFocus`, `onOpenFile`, and a new pwd hook) wired as they are today.

### 2. `PaneTitleBar` (new) — the strip

- Renders `paneDisplayTitle(customTitle:cwd:)` in a small label.
- Tints its background/accent from `color` when set, neutral otherwise.
- Active vs inactive appearance is set by the tab's focus bookkeeping
  (full strength for the active pane, dimmed for the rest), consistent with
  the existing dim overlay / focus ring.
- Left-click → invokes a `onFocusRequested` closure that focuses the pane.
- Right-click → shows the context menu (rename + colors).

### 3. `paneDisplayTitle` (new) — pure title resolution

```swift
func paneDisplayTitle(customTitle: String?, cwd: String?) -> String
```

Returns `customTitle` when non-empty; else the directory label of `cwd`
(home → `~`, otherwise last path component); else `"Terminal"`. Pure and
unit-tested, mirroring `Tab.displayTitle`'s directory handling.

### 4. `TabColorMenu` (new, small refactor) — shared color menu

The swatch-building menu code currently inline in `TabBarView` moves into a
shared helper:

```swift
enum TabColorMenu {
    static func items(current: TabColor?,
                      onPick: @escaping (TabColor?) -> Void) -> [NSMenuItem]
}
```

`TabBarView` and `PaneTitleBar` both build their color menus from it, so the
palette and swatch rendering stay in one place.

### 5. Focus, visibility, and dimming

`Tab.updateFocusDimming()` already iterates `panes`, installs the dim overlay
and focus ring, and gates the ring on `panes.count > 1`. It is extended to:

- set each container's `showsTitleBar = (panes.count > 1)`,
- set each title bar's active/inactive appearance from
  `appearsFocused && (panes.count == 1 || pane === activePane)`.

To keep concerns separate, the dim overlay and focus ring install on the
container's `surface` (not the container), so they cover only the terminal
area and never sit over the strip. The strip is not dimmed by the overlay;
instead it carries its own active/inactive styling set in the same pass. This
matches today's behavior, where those overlays were installed on the pane that
was itself the surface.

### 6. Live directory updates

`GhosttySurfaceView` already learns its cwd (`currentPwd`, driven by
`GHOSTTY_ACTION_PWD`). It gains an `onPwdChanged` closure (peer to `onFocus`)
that the container uses to refresh its title bar when no custom title is set.
No OSC-title hook is needed since the live title is not displayed.

### 7. Persistence

`PaneLayoutSession.leaf` gains two optional fields:

```swift
case leaf(cwd: String, command: String?, zoom: Int?,
          title: String?, color: String?)
```

- `title` = the pane's custom title (nil when unset).
- `color` = `TabColor.rawValue` (nil when unset).

Both are optional for backward compatibility with existing session files.
`Tab.layoutSnapshot` writes them via `titleFor`/`colorFor` closures (peers of
the existing `cwdFor`/`commandFor`/`zoomFor`); `TabManager.buildLayout` /
`AppDelegate.openTab` replay them onto the rebuilt `PaneContainer`. This rides
the existing continuous session-save heartbeat, so renamed/colored panes
survive both clean quit and crash.

## Refactor scope

Introducing `PaneContainer` changes the pane type from `GhosttySurfaceView`
to `PaneContainer`. Sites that currently cast a pane to `GhosttySurfaceView`
(in `AppDelegate` and `TabManager`, e.g. `($0 as? GhosttySurfaceView)?.foregroundCommand`,
`.currentPwd`, `.zoomSteps`, focus wiring, `firstLeaf`) change to reach the
surface through the container (`(pane as? PaneContainer)?.surface`). The split
/ close / neighbor / resize geometry in `TabManager` operates on generic
`NSView`s and is unaffected beyond the type of the leaves. This is mechanical
but touches roughly a dozen call sites; it is the cost of reserving strip
space without covering terminal output.

## Data flow

1. `viewFactory(cwd)` builds a `GhosttySurfaceView`, wraps it in a
   `PaneContainer`, wires surface callbacks, returns the container.
2. Split/restore places containers in the `PaneSplitView` tree; `panes` holds
   containers.
3. `updateFocusDimming()` shows/hides and styles each strip on focus and
   structure changes.
4. Right-click a strip → rename prompt or color pick → updates the container
   and calls back into `AppDelegate` to persist the session.
5. cwd change → surface `onPwdChanged` → container refreshes its strip (only
   matters when no custom title is set).
6. Session save → `layoutSnapshot` records each leaf's title + color; restore
   rebuilds and reapplies them.

## Error handling / edge cases

| Case | Behavior |
|---|---|
| Empty rename input | Clears the custom title; strip falls back to the directory. |
| Unknown color string on load | Treated as no color (`TabColor.init(rawValue:)` returns nil). |
| Old session file without title/color fields | Decodes fine; fields default to nil. |
| Single pane | No strip; layout identical to today. |
| Pane closed / split collapsed | Container removed with its strip; sibling takes the slot as today. |

## Testing

- `paneDisplayTitle` — custom title wins, directory fallback, home → `~`,
  empty/nil → `"Terminal"`. Pure unit tests.
- `PaneLayoutSession` round-trip carrying `title` and `color` through
  `SessionStore` save/load, plus decoding an old file that lacks the fields.
- `TabColorMenu.items` — correct swatches, current-color check mark, and that
  picking maps to the right `TabColor?` (including clear).
- Manual: strip appears only when split; rename and color via right-click;
  left-click focuses; active/inactive dimming; title + color persist across
  restart.

## Out of scope

- Title strips on a single, unsplit pane.
- A close button or other controls on the strip.
- Displaying the live terminal/OSC title.
- Drag-to-reorder or drag-to-move panes via the strip.
