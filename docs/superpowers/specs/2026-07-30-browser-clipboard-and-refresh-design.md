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
- **First-responder dispatch is the mechanism.** Which selector to send is
  decided by the responder chain, not by us.
- **The refresh button adds no keybinding.** `⌘R` already works.

---

## 1. Clipboard keys from the global key monitor

`AppDelegate` already installs an `NSEvent.addLocalMonitorForEvents(.keyDown)`
monitor that hands every key press to `handleShortcut` and swallows the event
when it returns true. The clipboard keys are one more branch in there:

```swift
if flags == .command, let action = Self.clipboardAction(for: chars) {
    return NSApp.sendAction(action, to: nil, from: nil)
}
```

`clipboardAction(for:)` is a pure static mapping — `x`/`c`/`v`/`a` to
`cut:`/`copy:`/`paste:`/`selectAll:`, nil for everything else — so the
decision that matters can be unit tested without a key window.

| Key | Selector |
| --- | --- |
| `⌘X` | `cut:` |
| `⌘C` | `copy:` |
| `⌘V` | `paste:` |
| `⌘A` | `selectAll:` |

**A nil target is what makes this safe.** `NSApp.sendAction(_:to:from:)`
with a nil target walks the responder chain and **returns false when nothing
implements the selector**, dispatching nothing. So:

- **A terminal is focused.** `GhosttySurfaceView` implements none of the four
  selectors, `sendAction` returns false, `handleShortcut` returns false, the
  monitor hands the event back unchanged, and it reaches `keyDown` and then
  libghostty — where `super+x=copy_to_clipboard`
  (`GhosttyRuntime.quikTermDefaults`) and ghostty's own copy/paste bindings
  behave byte-for-byte as they did before. **This is the regression the design
  must not cause**, and it is the first thing to verify by hand.
- **The web view is focused.** `WKWebView` implements all four natively.
- **A text field is focused** — the URL bar, the palette, a rename field.
  The field editor implements all four.

**Placement inside `handleShortcut` is load-bearing, in both directions.**

1. It must sit **after** the `flags`/`chars` computation at the top, which it
   reads.
2. It must sit **before** the three overlay early-returns (help, file browser,
   command palette). Those `return` outright, so anything below them never runs
   while an overlay is open — and the command palette's own
   `handleKeyEquivalent` answers `false` for `⌘V`, so the palette is precisely
   one of the places that needs this branch.

No `⌘`-only shortcut in `handleShortcut` binds `x`, `c`, `v` or `a`, so
nothing is shadowed. If a future shortcut claims one of those keys it will
shadow the clipboard action instead — worth knowing, not worth guarding
against now.

### Rejected: a hidden `NSApp.mainMenu` Edit menu

The first implementation set `NSApp.mainMenu` to an invisible Edit submenu
whose items had nil targets, on the theory that **a disabled menu item does
not consume its key equivalent**, leaving `⌘C` free to reach the terminal.

**That claim is false, and was disproven empirically on this machine** with
compiled AppKit probes: `NSMenu.performKeyEquivalent(with:)` returns `true`
for a *disabled* item and swallows the event. A/B tested with a borderless
key `NSPanel` whose first responder implemented none of the clipboard
selectors — without the menu, `⌘X`/`⌘C`/`⌘V`/`⌘A` reached `keyDown`; with it,
they were swallowed and `keyDown` never ran. (`⌘K` reached `keyDown` in both,
so the harness was sound.)

Shipping that would have silently broken copy and paste in every terminal
pane — the app's primary function. Do not re-propose it.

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

**Unit.** `clipboardAction(for:)` maps `x`/`c`/`v`/`a` to `cut:`/`copy:`/
`paste:`/`selectAll:`, and maps everything else — live chords like `k`, `r`,
`t`, and the empty string an event with no characters yields — to nil, which
is what keeps the branch from swallowing keys the rest of `handleShortcut`
and libghostty are entitled to.

There is deliberately no end-to-end key-dispatch test: it needs a key window
and a live responder chain, which is not reliable under `swift test`. The
dispatch half is covered by the manual gate below.

For the button: it is present in the view, its action calls through to
`reload()`, and `layout()` places it in the leading group with the URL
field starting after it.

**By hand**, in this order, because the first is a regression check and the
others are the feature:

1. `⌘C` in a terminal with a selection still copies; `⌘V` still pastes.
2. `⌘V` into the URL field, and into a text input on a web page.
3. `⌘C` from page content.
4. `⌘V` into the command palette's field while it is open — the overlay case
   the branch placement exists for.
5. The refresh button reloads, and `⌘R` still does too.

## Out of scope

- Undo/Redo, and any Edit-menu item beyond the four above.
- A visible menu bar, or making QuikTerm a non-`LSUIElement` app.
- Clipboard behaviour in the remote client, which is the browser's own and
  reaches nothing here.
- Any change to ghostty's clipboard bindings or to `ClipboardPaste`.
- A reload keybinding, a stop-loading control, or a combined
  reload/stop button that changes with load state.
