# Clipboard and a Refresh Button — Design

2026-07-30. Two gaps found while using the browser pane. They are specced
together because they surfaced together, not because they interact: the
clipboard fix is app-wide and the button is local to `BrowserPaneView`.
Follows `2026-07-30-browser-tab-design.md`.

## Problem

**Keyboard cut/copy/paste do nothing.** Pressing `⌘V` in the browser
pane — in the page or in the URL field — has no effect. This is not a
browser bug. QuikTerm is an `LSUIElement` app with no main menu:
`AppDelegate.buildMenu()` builds the *status bar* menu, and `NSApp.mainMenu`
is never set. AppKit routes `⌘X`/`⌘C`/`⌘V` through an Edit menu's key
equivalents, so with no such menu nothing ever sends `cut:`, `copy:` or
`paste:` down the responder chain. Every `NSTextField` in the app has the
same gap; the browser is just where it was noticed, because a terminal
never had the problem — ghostty binds its own clipboard keys.

**There is no refresh button.** The toolbar has back, forward, bookmark and
bookmarks, but nothing to reload. `⌘R` already reloads the page when a
browser tab is active (`AppDelegate.swift:782-789`), so the behaviour
exists and only the affordance is missing.

## Goal

`⌘X`/`⌘C`/`⌘V`/`⌘A` work wherever a responder can service them, without
taking those keys away from the terminal. And a visible reload control in
the browser toolbar.

Decisions taken during brainstorming:

- **The clipboard fix is app-wide**, not scoped to the browser. The cause
  is app-wide, and a browser-only workaround would leave the same hole in
  the palette and rename fields.
- **First-responder dispatch is the mechanism**, not a key monitor.
- **The refresh button adds no keybinding.** `⌘R` already works.

---

## 1. A hidden Edit menu

Set `NSApp.mainMenu` to a menu containing a single Edit submenu:

| Item | Key | Selector |
| --- | --- | --- |
| Cut | `⌘X` | `cut:` |
| Copy | `⌘C` | `copy:` |
| Paste | `⌘V` | `paste:` |
| Select All | `⌘A` | `selectAll:` |

Every item has **`target = nil`**. That is the entire design, and the
reason it is safe.

A nil target means AppKit resolves the action against the first responder
chain when the key equivalent fires. The item is enabled only if something
in that chain implements the selector, and **a disabled item does not
consume its key equivalent** — the event continues to normal dispatch.
So:

- **A terminal is focused.** `GhosttySurfaceView` implements none of the
  four selectors, so each item is disabled, the key equivalent is not
  consumed, and the event reaches `keyDown` and then libghostty — where
  `super+x=copy_to_clipboard` (`GhosttyRuntime.quikTermDefaults`) and
  ghostty's own copy/paste bindings continue to work exactly as today.
  **This is the regression the design must not cause**, and it is the
  first thing to verify by hand.
- **The web view is focused.** `WKWebView` implements all four natively.
- **A text field is focused** — the URL bar, the palette, a rename field.
  The field editor implements all four.

The menu is never seen: an `LSUIElement` app displays no menu bar. It
exists solely to give AppKit a place to route these key equivalents from,
which is the thing that is missing.

**The existing global key monitor does not interfere.** `AppDelegate`
installs an `NSEvent.addLocalMonitorForEvents` monitor that runs before
menu dispatch and swallows anything `handleShortcut` claims.
`handleShortcut` binds none of `c`, `v`, `x` or `a`, so these events pass
through to the menu untouched. If a future shortcut claims one of those
keys, it will silently shadow the menu item — worth knowing, not worth
guarding against now.

**It lives in its own `buildEditMenu()`, beside `buildMenu()` but separate
from it.** `buildMenu()` is the status-bar menu, and
`MenuPaletteParityTests` walks it asserting every item has a command
palette counterpart. Cut and Paste are not palette actions, so adding them
there would fail that test for no reason worth serving. Two menus, two
purposes.

---

## 2. The refresh button

A fifth toolbar button, `reloadButton`, configured exactly like the four
that exist (`NSImage(systemSymbolName:)`, `isBordered = false`, target and
action on the view): SF Symbol `arrow.clockwise`, accessibility
description "Reload", calling the existing `BrowserPaneView.reload()`.

It sits **between forward and the URL field**, the position every browser
puts it in. In `layout()` the leading loop becomes
`[backButton, forwardButton, reloadButton]`; the URL field's frame already
starts from `x` after that loop and derives its width from it, so it
narrows by one button width with no other arithmetic changed. The trailing
pair is untouched.

No keybinding is added. `⌘R` already reaches `browser.reload()`.

---

## Testing

**Unit.** `buildEditMenu()` returns four items with the expected titles,
key equivalents and selectors, and every item has a nil target — the last
assertion is the one that encodes the safety argument above, so it is
worth stating explicitly rather than leaving implicit in the construction.
`MenuPaletteParityTests` must still pass unchanged, which is what pins the
two menus apart.

For the button: it is present in the view, its action calls through to
`reload()`, and `layout()` places it in the leading group with the URL
field starting after it.

**By hand**, in this order, because the first is a regression check and the
others are the feature:

1. `⌘C` in a terminal with a selection still copies; `⌘V` still pastes.
2. `⌘V` into the URL field, and into a text input on a web page.
3. `⌘C` from page content.
4. The refresh button reloads, and `⌘R` still does too.

## Out of scope

- Undo/Redo, and any Edit-menu item beyond the four above.
- A visible menu bar, or making QuikTerm a non-`LSUIElement` app.
- Clipboard behaviour in the remote client, which is the browser's own and
  reaches nothing here.
- Any change to ghostty's clipboard bindings or to `ClipboardPaste`.
- A reload keybinding, a stop-loading control, or a combined
  reload/stop button that changes with load state.
