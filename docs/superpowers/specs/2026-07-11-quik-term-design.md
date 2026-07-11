# QuikTerm — Design Spec

**Date:** 2026-07-11
**Status:** Approved

## Summary

QuikTerm is a macOS quake-style terminal: an extremely fast slide-in panel built on
libghostty (Ghostty's embeddable terminal core). It lives as a menu-bar agent, toggles
with a global hotkey, slides in from a user-configurable screen edge, has simple tabs
placed on the side opposite the slide-in edge, and restores each tab's working
directory across app restarts.

## Goals

- Instant summon/dismiss: app stays resident; panel slide is ~180 ms.
- Ghostty-class terminal performance (Metal renderer via libghostty).
- Slide-in edge configurable: `top | bottom | left | right`.
- Full screen width when edge is top/bottom; full screen height when edge is left/right.
- Simple tabs; tab bar sits opposite the slide-in edge.
- Per-tab working directory restored on app relaunch.
- Panel thickness resizable by dragging; size remembered.
- Auto-hide on focus loss, with a pin toggle to suppress it.

## Non-goals (v1)

- Linux/Windows support.
- Splits, session/scrollback restore, profiles.
- Settings window (config file + menu bar only).
- User-selectable tab position (design keeps the door open; see Tabs).

## Platform & stack

- macOS 14+, Apple Silicon + Intel.
- Swift / AppKit. Menu-bar agent (`LSUIElement = true`, no Dock icon).
- **GhosttyKit.xcframework** built from a pinned `vendor/ghostty` git submodule via
  `zig build` (same artifact Ghostty's own mac app links). One libghostty surface per tab.
- Terminal appearance (font, theme, padding, shell integration…) comes from the user's
  standard Ghostty config, which libghostty loads by default. QuikTerm's own config
  stays minimal.
- Risk accepted: libghostty's C API is unstable. The submodule is pinned to a
  known-good commit and bumped deliberately, fixing breakage at bump time.

## Repository layout

```
quik-term/
├── vendor/ghostty/               # git submodule, pinned
├── scripts/build-ghosttykit.sh   # zig build → GhosttyKit.xcframework
├── QuikTerm.xcodeproj
└── Sources/QuikTerm/
    ├── App/       # NSApplicationDelegate, status item + menu
    ├── Ghostty/   # Swift wrapper over libghostty C API (app, surface view, callbacks)
    ├── Panel/     # SlidePanelController, geometry, animation, drag resize
    ├── Tabs/      # TabManager, TabBarView, keyboard shortcuts
    ├── Config/    # TOML config load/reload (TOMLKit)
    └── Session/   # cwd + panel-size persistence (JSON)
```

## Components

### App shell (`App/`)

- `NSStatusItem` menu: Show/Hide, Edge picker (top/bottom/left/right), Pin,
  Reload Config, Launch at Login, Quit.
- Edge changes from the menu take effect immediately and are written back to config.

### Ghostty wrapper (`Ghostty/`)

- Thin Swift layer over the libghostty C API: runtime init, `ghostty_app`,
  per-tab `ghostty_surface` hosted in an `NSView` with a Metal layer.
- Wires libghostty callbacks: title change, pwd change (shell-integration OSC 7),
  bell, close request, clipboard.
- Modeled on Ghostty's own macOS embedding code.

### Slide panel (`Panel/`)

- Borderless, non-activating `NSPanel`; floating window level; joins all Spaces and
  appears over fullscreen apps (`canJoinAllSpaces`, `fullScreenAuxiliary`).
- Geometry derives from the target screen's `visibleFrame` (never under menu bar/Dock):
  - edge `top`/`bottom` → width = full visible width, height = remembered thickness
  - edge `left`/`right` → height = full visible height, width = remembered thickness
- Slide animation: frame animates from offscreen along the edge axis, ~180 ms
  ease-out (duration configurable).
- Global hotkey via Carbon `RegisterEventHotKey` (no accessibility permission).
  Default `ctrl+backtick`; parsed from a config string like `"cmd+shift+t"`.
- Drag resize: a slim (~5 px) grab zone along the panel's inner edge (side facing
  screen center) shows a resize cursor; dragging changes thickness. Thickness is
  remembered separately for horizontal (top/bottom) and vertical (left/right)
  orientations.
- Focus loss: auto-hide by default (`auto_hide = true`); the tab bar's pin toggle
  suppresses auto-hide while active. The hotkey always toggles.
- Multi-display: config `screen = main | mouse` (default `main`); `mouse` targets the
  display containing the pointer at summon time.

### Tabs (`Tabs/`)

- `TabBarPlacement` is an enum resolved from an `auto` mode: placement = opposite of
  slide edge (top edge → tab bar at panel bottom; bottom → top; left → right;
  right → left). Side placements render a vertical strip. A future `tab_position`
  config key maps onto this enum with no refactor.
- Custom lightweight tab bar view (no `NSTabView`): per-tab title (from ghostty title
  callback), close button, `+` new-tab button, and the pin toggle.
- Keyboard: `Cmd+T` new tab, `Cmd+W` close tab, `Cmd+1–9` jump, `Ctrl+Tab` /
  `Ctrl+Shift+Tab` cycle.
- Closing the last tab hides the panel; the next summon creates a fresh tab.

### Config (`Config/`)

`~/.config/quik-term/config.toml`, parsed with TOMLKit:

```toml
edge = "top"            # top | bottom | left | right
hotkey = "ctrl+`"
auto_hide = true
screen = "main"         # main | mouse
animation_duration = 0.18
```

- Missing file → defaults. Parse error → defaults + warning badge on menu-bar icon;
  Reload Config retries.

### Session persistence (`Session/`)

`~/Library/Application Support/QuikTerm/session.json`:

- Per-tab cwd (updated live from ghostty pwd-change callbacks), active tab index,
  and panel thickness for each orientation.
- Saved debounced (~1 s) on change and synchronously at quit.
- On relaunch, tabs are recreated in order with each surface's shell started in its
  saved directory (fresh shells; no scrollback/process restore). Invalid/deleted
  directories fall back to `$HOME`.

## Data flow

hotkey → `SlidePanelController.toggle()` → animate frame.
libghostty callbacks (title / pwd / close / bell) → `TabManager` updates model →
`TabBarView` re-renders; `SessionStore` schedules a debounced save.
Config reload → panel re-derives geometry/placement and re-registers the hotkey.

## Error handling

- libghostty runtime init failure → modal alert, app exits.
- Config parse error → run on defaults, warn via menu-bar icon badge.
- Shell exit or ghostty close-request → close that tab (last tab: hide panel).
- Saved cwd no longer exists → start that tab in `$HOME`.

## Testing

Pure, unit-tested units:

- Edge/frame geometry: expected panel frames per edge × screen `visibleFrame`,
  including offscreen start frames for animation.
- `TabBarPlacement` resolution from edge.
- Config parsing (valid, missing, malformed, hotkey-string parsing).
- Session store round-trip (encode → decode; invalid-cwd fallback).

Verified by running the app (manual smoke): slide animation on each edge, hotkey
toggle, pin behavior, drag resize, over-fullscreen display, cwd restore after
relaunch.
