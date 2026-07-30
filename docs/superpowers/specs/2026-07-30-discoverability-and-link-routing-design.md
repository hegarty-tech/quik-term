# Discoverability and Link Routing — Design

2026-07-30. Four small features, landing together because two of them
(the CLI verbs and link routing) both need "open a browser tab at this URL"
and would otherwise grow two versions of it. Follows
`2026-07-30-browser-tab-design.md`, whose own-remote refusal both inherit.

## Problem

Four separate papercuts, none large:

1. **The tab-switch chords are invisible.** `⌘1`-`⌘9` select tabs, but
   nothing on screen says so, and the help overlay is the only place that
   does.
2. **The menu and the palette have drifted.** Three menu items have no
   palette entry: New Browser Tab, Copy Remote URL, Install CLI. The first
   is a miss from the browser-tab plan, which specified the action "on the
   menu, in the command palette and on `⌘⇧T`" — the menu and the chord
   landed, the palette entry did not, and nothing caught it because the
   requirement lived in prose rather than in a test.
3. **Browser tabs are invisible to the CLI.** `quikterm list` shows them
   (`kind=browser`) but there is no way to open one or read where it is,
   so a script cannot put a dashboard on screen.
4. **Terminal links always leave the app.** Clicking an http(s) link hands
   it to the default browser, which is exactly what the browser tab exists
   to avoid.

## Goal

Make the chords visible, make the palette a complete index of what the menu
can do and keep it that way, let a script open and inspect a browser tab,
and let terminal links stay in the app when the user wants them to.

Decisions taken during brainstorming:

- **The chord is drawn, not stored.** It never enters `Tab.displayTitle`.
- **Parity is enforced by a test**, not by restructuring menu construction.
- **The CLI gets two verbs**, open and read, not a full browser API.
- **The link setting is a boolean and `[open_with]` outranks it**, so an
  explicit per-scheme mapping keeps working.
- **The setting defaults to `false`**, so updating changes nothing until
  the user opts in.

---

## 1. Tab-switch chords in the tab label

`TabItemView.draw(_:)` (`Sources/QuikTermCore/Tabs/TabBarView.swift:261`)
prefixes the label with `⌘N` (U+2318 PLACE OF INTEREST SIGN) for tab
indices 0-8, drawn in a dimmer shade than the name. Indices 9 and beyond
get no prefix, because `⌘0` is pane zoom and there is no chord to
advertise.

**The prefix is applied at draw time and never enters the model.**
`Tab.displayTitle` feeds four other consumers: `quikterm list`,
`TabInfo.title` on the wire to a remote client, `palette.currentTabName`,
and the pre-filled name when saving a tab. A chord baked into
`displayTitle` would surface as "⌘1 Job Costing" in all four. The view
already knows the index it is drawing, so the prefix belongs there.

The vertical strip needs no special handling: `#tabs.vertical` rotates the
whole label, prefix included.

**Testing.** `displayTitle` is unchanged, which is the property worth
pinning — a test asserts it still returns the bare name for a tab at index
0. The drawing itself is verified by eye.

---

## 2. Menu and palette parity

Add the three missing palette actions:

| Menu item | Palette action | Condition |
| --- | --- | --- |
| New Browser Tab | New Browser Tab | always |
| Copy Remote URL | Copy Remote URL | only when `remote.enabled`, matching the menu |
| Install CLI… | Install CLI | always |

Then a test that builds the real menu (`AppDelegate.buildMenu()`) walks its
items and asserts each has a palette counterpart, so the next feature
cannot land in one place only.

Comparison normalises one thing: a **trailing `…` is stripped** from the
menu title. macOS uses it to mean "this opens something", so `Edit Config…`
and `Install CLI…` legitimately appear in the palette without it, and that
is a convention rather than a divergence worth listing per item.

Beyond that, two categories legitimately differ and get an explicit,
commented allowlist rather than a fudged comparison:

- **Separators**, which have no title.
- **Wording that differs on purpose**: `Show/Hide Terminal` appears in the
  palette as `Hide Terminal`; `Slide-In Edge` is a submenu parent whose
  children appear as `Slide-In Edge: Top` and so on.

The allowlist is a dictionary from menu title to palette name. A menu item
that is neither in the palette (after the ellipsis strip) nor in the
allowlist fails the test.

**The remote palette is untouched.** `AppControlFacade.paletteEntries()`
exposes exactly one action, Reload Config — a deliberate allowlist, not a
filtered view of the desktop's. Nothing here reaches a remote client.

---

## 3. CLI browser verbs

```
quikterm browser <url>          open a browser tab at <url>
quikterm browser --url [target] print a browser tab's current address
```

`browser <url>` reuses the active tab when it is already a browser tab and
opens a new one otherwise — the same rule bookmarks already follow, so the
CLI and the book menu behave alike.

`browser --url` defaults to the active tab and takes an optional target
resolved the same way every other verb resolves one. A target that is not
a browser tab is a `not_found` failure, matching how the existing verbs
answer a target of the wrong kind.

Both go through `AppControlFacade`, so `--json` works as it does elsewhere.

**Local-only by construction.** `ControlRouter` and `RemoteBroker` have
separate message sets; a verb added to the router is not reachable from the
network. This is the same structural argument the browser-tab design used
for keeping bookmarks off the wire, and it is why no filter is needed here.

**Only `http`/`https` URLs are accepted.** Any other scheme — `file:`,
`javascript:`, `data:` — is refused the same way a malformed URL is:
nothing else renders in a browser tab, and any URL handed on would still
reach `BrowserPaneView.load`'s `#token=` handling.

**Our own remote URL is refused with an error, and no tab is opened.**
`BrowserPaneView` would otherwise open a tab showing the refusal page,
which is right for a human who typed it and wrong for a script: a CLI
must *tell* the caller — an error line and a non-zero exit code, the way
every verb reports a server-answered failure — rather than leave the
caller to go and look at a window.

---

## 4. Terminal link routing

New config key, in the top-level table beside the existing scalars:

```toml
open_links_in_browser_tab = false
```

Default `false`, so an update changes nothing until the user opts in.

`AppDelegate.surfaceOpenURL` (`AppDelegate.swift:1785`) is the single
entry point — libghostty raises `GHOSTTY_ACTION_OPEN_URL` for both
`⌘`-clicked bare URLs and OSC 8 hyperlinks, and both arrive here. The
routing decision, in order:

1. An explicit `[open_with]` entry for the URL's scheme wins. If the user
   has mapped `https` to Firefox by hand, that is a deliberate instruction
   and outranks a general setting.
2. Otherwise, if `open_links_in_browser_tab` is true and the scheme is
   `http` or `https`, open a **new** browser tab — every clicked link gets
   its own. (§3's reuse rule was written for bookmarks and the CLI, which
   can be invoked *while* a browser tab is active; a clicked link's caller
   is a focused terminal surface, so the active tab is never a browser and
   the reuse arm cannot apply.)
3. Otherwise, today's behaviour: `openExternally`.

Two cases fall back to `openExternally` even with the setting on:

- **Our own remote URL.** Opening a browser tab would show the refusal
  page; the default browser is where opening your own remote client
  actually works, and is almost certainly what was wanted.
- **Any non-http(s) scheme.** `mailto:`, `ssh:`, plain file paths and OSC 8
  links to anything else are untouched.

**Testing.** The routing decision is extracted as a pure function over
(url, setting, `[open_with]` map, isOwnRemote) returning an enum —
`.browserTab` / `.external` — so every branch above is unit-testable
without a web view, a terminal or a running app. `surfaceOpenURL` becomes
a thin dispatch over it.

---

## Out of scope

- Chords for tabs 10+, and any chord display beyond the tab label.
- Restructuring menu construction into a shared action model (§2 records
  why the parity test was preferred).
- CLI verbs to navigate an existing browser tab, close one, or manage
  bookmarks.
- Routing rules beyond scheme matching — no per-host or per-path rules.
- Changing what `[open_with]` means or how it is parsed.
