# Terminal Context Menu and Link Highlighting — Design

2026-07-30. Two small gaps in the terminal surface, specced together because
both live in the same mouse/modifier path and one supplies the other's data.

## Problem

**No context menu on the terminal.** Right-clicking terminal text does
nothing visible. `GhosttySurfaceView.rightMouseDown` forwards the click into
libghostty as a mouse event and no `NSMenu` has ever been attached to that
view. Copy and paste *do* work — `⌘C`/`⌘X` copy, selecting with the mouse
already copies, `⌘V` pastes — but the right-click affordance every other
terminal offers is absent, and Ghostty.app has one, which is where the
expectation comes from.

**`⌘`-hover does not highlight links.** Ghostty matches URLs on hover with
command pressed (`Config.zig:3916`, `hover_mods = ctrlOrSuper`) and renders
the underline itself. Two separate causes were found, and only the second
remains:

1. **Mouse capture — fixed.** Inside a program that turns on mouse
   reporting (Claude Code, vim, tmux), ghostty skipped link refresh
   entirely: `Surface.zig` gated it on "mouse reporting off OR shift held".
   This is why highlighting and `⌘`-click both appeared broken in Claude
   Code while working perfectly at a shell prompt — and why no
   `GHOSTTY_ACTION_OPEN_URL` ever reached us there. Fixed by
   `patches/0001-cmd-overrides-mouse-capture-for-links.patch`, which lets
   `cmd` override capture on macOS as Terminal.app and iTerm2 do.
2. **Stationary `⌘` — open.** Ghostty refreshes links on a modifier change
   in `keyCallback`, but `GhosttySurfaceView` overrides only `keyDown` and
   `keyUp`; a bare modifier press produces neither, so nothing reaches
   `ghostty_surface_key`. Holding `⌘` and *moving* highlights (that is the
   `cursorPosCallback` path); holding `⌘` dead still does not.

## Goal

A right-click menu offering Copy, Paste, and Open Link when the pointer is
over one — without taking right-click away from TUI applications that use
it. And `⌘`-hover highlighting that works whether or not the mouse is
moving.

Decisions taken during brainstorming:

- **Copy and Paste route through libghostty's own binding actions**, not a
  second clipboard implementation, so they behave exactly as `⌘C`/`⌘V`.
- **Open Link routes through the existing `surfaceOpenURL`**, inheriting
  `open_links_in_browser_tab`, `[open_with]` and the own-remote fallback.
- **A captured mouse keeps the raw right-click.** TUI apps win.
- **We render no highlight.** Ghostty draws it; we only supply modifier
  state.

---

## 1. Modifier state reaches libghostty

**Not via `sendMousePos`.** An earlier draft of this design proposed
`flagsChanged(with:) { sendMousePos(event) }`. That was wrong: the mouse
path is not what re-evaluates a hover on a modifier change. Ghostty does
that in `keyCallback` (`Surface.zig:2718`), which fires on
`!self.mouse.mods.equal(event.mods)` — a *key* event, not a mouse event.

So the fix is to forward the modifier change as a key event, the way
Ghostty.app does: override `flagsChanged` and send it through the existing
`handleKey` path to `ghostty_surface_key`, deriving press-vs-release from
whether the modifier's bit is set in `event.modifierFlags`.

This is the one remaining piece; §1 of the Problem section records why. It
is independent of the context menu below and can land separately.

**Prediction that validates the diagnosis:** holding `⌘` and *then moving*
over a link highlights today (the `cursorPosCallback` path, now reached
inside TUIs as well after the capture patch); holding `⌘` while stationary
does not. If stationary `⌘` already highlights, this section is unnecessary.

---

## 2. The hovered link is remembered

`GhosttyRuntime.handleAction` currently lists
`GHOSTTY_ACTION_MOUSE_OVER_LINK` among the cases it accepts and ignores
("no-op in v1"). Give it a case of its own.

The payload is `ghostty_action_mouse_over_link_s { const char* url; size_t
len; }` — the same shape as `open_url`, and decoded the same way, honouring
`len` because the string is not NUL-terminated. Store the result on the
surface view as `hoveredLink: URL?`; a zero length or absent pointer clears
it, which is how libghostty signals that the pointer left the link.

**Set it synchronously**, unlike the `OPEN_URL` case which hops to the main
queue. This is a stored property with no UI work, and a right-click builds
its menu synchronously moments later — an async hop would race it.

---

## 3. The context menu

`GhosttySurfaceView.rightMouseDown` gains a branch:

```
if ghostty_surface_mouse_captured(surface) -> forward the click, as today
else -> sendMousePos(event), then pop the menu
```

**The captured-mouse guard is the important half.** vim, htop, tmux and
anything else in mouse-reporting mode use right-click themselves; taking it
from them would be a regression introduced by this feature. `libghostty`
answers the question directly via `ghostty_surface_mouse_captured`.

**Popped explicitly, not via `menu(for:)`.** `TabItemView` and
`PaneTitleBar` both do this already, with the same comment: in a borderless
non-activating panel the default `menu(for:)` path does not fire when the
app is inactive. `NSMenu.popUpContextMenu(_:with:for:)` is the established
call.

The mouse position is sent first so libghostty's hover state — and
therefore `hoveredLink` — is current for the click's location rather than
wherever the pointer last moved.

| Item | Shown | Enabled |
| --- | --- | --- |
| Open Link | only when `hoveredLink != nil`, first, followed by a separator | always |
| Copy | always | `ghostty_surface_has_selection(surface)` |
| Paste | always | the general pasteboard holds a string |

- **Copy** runs the `copy_to_clipboard` binding action; **Paste** runs
  `paste_from_clipboard`. Both go through `ghostty_surface_binding_action`
  with the `withCString` shape the font-zoom code already uses
  (`GhosttySurfaceView.swift:132-148`), so they are the same code path as
  `⌘C`/`⌘V` rather than a parallel implementation.
- **Open Link** goes through the same delegate call
  `GHOSTTY_ACTION_OPEN_URL` uses — `surfaceOpenURL(view, url:)`, reaching
  `AppDelegate.surfaceOpenURL` and its `LinkRouting` dispatch. It therefore
  inherits every routing rule `⌘`-click has: `[open_with]` overrides,
  `open_links_in_browser_tab`, and the fallback to the default browser for
  our own remote URL. Nothing about routing is re-decided here.

---

## Testing

Menu construction moves into its own method taking the three inputs it
depends on — has-selection, pasteboard-has-text, hovered link — and
returning the `NSMenu`. That makes item titles, ordering, the separator and
the enabled flags unit-testable without a live surface or a real
right-click, which is the same reason `PaneTitleBar.makeContextMenu()` is
already factored that way.

Covered: no selection disables Copy; a selection enables it; an empty
pasteboard disables Paste; no hovered link omits Open Link *and* its
separator; a hovered link puts Open Link first.

Not covered by tests, and needing a human: that `flagsChanged` actually
produces the highlight, that the captured-mouse guard leaves vim's
right-click alone, and that the menu appears at all in a non-activating
panel.

## Out of scope

- Select All, Clear, or any other item beyond the three above.
- A link *preview* (ghostty's `link-previews`), and any change to
  `link-url` or ghostty's link configuration.
- Changing which modifier activates links — that is ghostty's, and it
  already matches the `⌘`-click this app documents.
- Right-click behaviour anywhere but the terminal surface; the tab bar and
  pane title strip keep their existing menus untouched.
