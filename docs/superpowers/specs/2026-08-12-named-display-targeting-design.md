# Named-display targeting for the slide-in panel

**Date:** 2026-08-12
**Status:** approved, not yet implemented

## Problem

The panel's slide-in edge is fully controllable: `edge` in `config.toml` and a
"Slide-In Edge" submenu in the status-item menu. The display it appears on is
not. `ScreenChoice` offers only `main` and `mouse`, it is settable only by hand
in TOML, and neither value lets you say "always put the panel on the S27C900P".

On a multi-display desk that means the panel either pins to the primary display
forever or wanders with the cursor. Neither is what you want when one monitor is
the terminal monitor.

## Goal

Let the user name a physical display, in `config.toml` and from the menu bar,
and have the panel appear there.

Non-goal: per-screen thickness memory. `thickness` stays keyed by orientation.
`PanelGeometry.clampThickness` already keeps it sane when the panel moves
between a 5K display and a scaled 1440p one.

## Design

### 1. Config model

`ScreenChoice` gains a case with an associated value:

```swift
public enum ScreenChoice: Equatable {
    case main, mouse
    case named(String)
}
```

The associated value drops `RawRepresentable`, so the enum gets an explicit
pair to replace `rawValue`:

```swift
public init?(configValue: String)
public var configValue: String { get }
```

Parsing rules:

- `"main"` and `"mouse"` are reserved and map to the existing cases.
- Any other non-empty string is a display name: `.named(s)`.
- The empty string still throws `ConfigError.invalidValue(key: "screen", ...)`.

Call sites to update: `QuikConfig.parse` (currently
`ScreenChoice(rawValue: s)`, QuikConfig.swift:151) and `QuikConfig.tomlString`
(currently `screen = "\(screen.rawValue)"`, QuikConfig.swift:226).

**Accepted trade-off.** A typo'd display name no longer fails at parse time; it
resolves to main instead. This is deliberate — the user must be able to write
`screen = "S27C900P"` while undocked, and a config that refuses to load because
a monitor is unplugged would be worse than a panel in the wrong place. The cost
is that `screen` loses its typo detection.

**TOML escaping.** `tomlString()` hand-builds `screen = "\(...)"`. A display
name containing `"` or `\` would emit invalid TOML, which would then fail to
parse on next launch — a corrupted config from a rare but real input. Escape
backslashes and double quotes when writing the value.

### 2. A pure resolver

Screen selection moves out of AppKit into a pure function so it can be tested,
following the precedent set by `PanelGeometry` (pure, screen-agnostic, has its
own test file):

```swift
public enum ScreenResolver {
    public static func index(
        for choice: ScreenChoice,
        names: [String],
        frames: [CGRect],
        mouse: CGPoint,
        mainIndex: Int
    ) -> Int
}
```

Behaviour:

| choice           | result                                                        |
|------------------|---------------------------------------------------------------|
| `.main`          | index of the frame whose origin is `.zero`, else `mainIndex`  |
| `.mouse`         | index of the frame containing `mouse`, else `mainIndex`       |
| `.named(n)`      | index of the first name equal to `n`, else the `.main` result |

`PanelController.targetScreen` (PanelController.swift:64) becomes a thin
adapter that gathers `NSScreen.screens` names and frames, `NSEvent.mouseLocation`,
and the index of `NSScreen.main`, then returns `NSScreen.screens[resolved]`.

Because `targetScreen` is recomputed on every `show()`, reconnect handling is
free: unplugging the named display drops the panel to main, and plugging it
back in returns the panel there on the next show. No state to invalidate.

### 3. Menu bar

A "Display" submenu is added immediately after "Slide-In Edge" in `buildMenu()`
(AppDelegate.swift:2241-2251):

```
Slide-In Edge      ▸
Display            ▸   ┌──────────────────┐
                       │ ✓ Main Display   │
                       │   Follow Mouse   │
                       │──────────────────│
                       │   Studio Display │
                       │   S27C900P       │
                       └──────────────────┘
```

Each item carries its `configValue` string in `representedObject`.
`pickScreen(_:)` → `setScreen(_:)` mirrors `pickEdge`/`setEdge`
(AppDelegate.swift:2326-2336) exactly, including `applyConfig()` and
`writeConfigBack()`.

Checkmarks use the existing mechanism: a `validateMenuItem` branch comparing
`representedObject` to `config.screen.configValue`, alongside the `pickEdge`
branch at AppDelegate.swift:2554.

**Live display list.** `buildMenu()` runs only at launch (AppDelegate.swift:119)
and on config reload (AppDelegate.swift:2521), so a hot-plugged monitor would
not appear until a reload. `AppDelegate` becomes the display submenu's
`NSMenuDelegate` and repopulates it in `menuNeedsUpdate(_:)`, so the list is
rebuilt from live `NSScreen.screens` each time the menu opens.

### 4. Fixing the stale-screen trap

`PanelController.apply()` (line 226) and `hide()` (line 201) resolve their frame
as `(panel.screen ?? targetScreen)`. While the panel is showing, `panel.screen`
is non-nil, so `targetScreen` is never consulted.

Today that is harmless, because nothing changes the target screen at runtime.
Once the menu can, it becomes a bug: picking a new display while the panel is
visible would re-frame it on the old screen and it would never move.

`apply()` must prefer `targetScreen` when the resolved screen differs from
`panel.screen`. `hide()` keeps `panel.screen` as its preference so that a panel
mid-hide animates off the edge it is actually on.

## Testing

**`QuikConfigTests`**

- `screen = "Studio Display"` parses to `.named("Studio Display")`.
- `screen = "main"` and `screen = "mouse"` still parse to the existing cases.
- `screen = ""` throws `ConfigError.invalidValue`.
- Round-trip: `parse(tomlString())` preserves a named screen.
- A name containing a double quote round-trips rather than emitting broken TOML.

**`ScreenResolverTests`** (new)

- `.named` matching a connected display returns that index.
- `.named` matching nothing falls back to the main index.
- `.mouse` with the cursor inside a frame returns that index.
- `.mouse` with the cursor outside every frame falls back to main.
- `.main` prefers the zero-origin frame over `mainIndex`.

**`PanelGeometryTests` / panel behaviour**

- Changing the configured screen while the panel is shown re-frames it onto the
  newly resolved screen rather than the one it is currently on.

## Known limitation

Two identical monitors report the same `NSScreen.localizedName`, so a name
resolves to whichever appears first in `NSScreen.screens`. The menu lists both;
picking either lands on the first.

Identifying displays by `CGDisplayCreateUUIDFromDisplayID` would solve this, and
was considered and rejected: a UUID is unreadable in a hand-edited TOML and
requires a separate command to discover. Readability won. The escape hatch for
anyone hitting this is `main` or `mouse`.

## Files

| File | Change |
|------|--------|
| `Sources/QuikTermCore/Config/QuikConfig.swift` | `ScreenChoice.named`, `configValue`, parse, TOML escaping |
| `Sources/QuikTermCore/Panel/ScreenResolver.swift` | new, pure |
| `Sources/QuikTermCore/Panel/PanelController.swift` | `targetScreen` adapter; `apply()` stale-screen fix |
| `Sources/QuikTermCore/App/AppDelegate.swift` | Display submenu, `pickScreen`/`setScreen`, `menuNeedsUpdate`, `validateMenuItem` |
| `Tests/QuikTermTests/QuikConfigTests.swift` | named-screen cases |
| `Tests/QuikTermTests/ScreenResolverTests.swift` | new |
| `README.md` | document the `screen` key |
| `CHANGELOG.md` | release entry |
