# QuikTerm

A fast quake-style slide-in terminal for macOS, built on
[libghostty](https://github.com/ghostty-org/ghostty).

- Global hotkey (default `` ctrl+` ``) slides a terminal in from a
  configurable screen edge (top/bottom/left/right).
- Full screen width on top/bottom, full height on left/right; thickness is
  drag-resizable and remembered.
- Simple tabs, placed opposite the slide-in edge. `cmd+t` new, `cmd+w`
  close, `cmd+1..9` jump, `ctrl+tab` cycle. Option-click a tab to close it.
- Each tab's working directory is restored across relaunches.
- Auto-hides on focus loss; pin button keeps it open.
- Fonts/themes come from your regular [Ghostty config](https://ghostty.org/docs/config).

## Build

Requirements: macOS 14+, Xcode (recent), zig 0.15.x.

    git submodule update --init
    make ghostty     # builds GhosttyKit.xcframework (slow, once)
    make app         # builds build/QuikTerm.app
    make run

## Config

`~/.config/quik-term/config.toml` (all keys optional):

    edge = "top"                # top | bottom | left | right
    hotkey = "ctrl+`"           # e.g. "cmd+shift+t", "f12"
    screen = "main"             # main | mouse
    animation_duration = 0.18

The panel only hides via the hotkey (or the menu bar toggle) — losing
focus never hides it. The menu bar icon has quick toggles (edge, reload).
Picking an edge from the menu rewrites the config file (comments are not
preserved). Right-click a tab to give it a color; the color persists
across restarts.

## Splits

Each tab can be split into panes, Ghostty-style:

- `cmd+d` split right, `cmd+shift+d` split down
- `cmd+opt+arrows` focus pane in that direction; `cmd+]` / `cmd+[` next/previous pane
- `cmd+ctrl+arrows` move the divider; drag it with the mouse; `cmd+ctrl+=` equalize
- `cmd+w` closes the active pane (closes the tab when it's the last one)

Splits (orientation, sizes, and each pane's directory) are restored across
restarts. If a pane had a foreground app running when QuikTerm quit (vim,
htop, ssh…), the same command is re-run in the restored pane; idle shells
are left alone. Font zoom (`cmd+=` / `cmd+-` / `cmd+0` to reset) is
remembered per pane and restored too.

## Known v1 limitations

- IME/preedit composition (CJK input, dead keys) is implemented but has
  had little real-world testing — report issues.
- No scrollback restore.
- Session state: `~/Library/Application Support/QuikTerm/session.json`.
