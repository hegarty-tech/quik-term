# Browser Tab — Design

2026-07-30. Adds a second kind of tab to the desktop app. Touches
`2026-07-27-remote-access-design.md` only at its boundary: the new tab kind
is deliberately absent from everything the remote sees.

## Problem

QuikTerm is where the work happens, but a chunk of that work is reading a
page next to a terminal — docs, a dashboard, a PR, and increasingly another
machine's QuikTerm remote client. Today that means leaving the panel for
Safari, which defeats the point of a quake-style terminal you summon with a
hotkey.

The remote client complicates this. A browser tab is a *local* affordance:
its content is whatever the Mac's WKWebView is showing, there is no pty to
stream, and mirroring it to a phone would at best be useless and at worst
leak whatever page happens to be open onto whatever device is attached.

## Goal

A tab that is a browser: URL bar, bookmarks, back/forward/reload, and the
Web Inspector. Invisible to and unaddressable from remote clients. Bookmarks
may point at another QuikTerm's remote client without that machine's auth
token ending up in a plaintext file.

Decisions taken during brainstorming:

- **Whole tab, not a pane.** A tab is either terminals or one browser, never
  mixed. There is no docs-beside-code split. This keeps the remote rule to a
  filter over a tab list rather than surgery on the `LayoutNode` tree.
- **The remote keeps its own active tab.** When the desktop is focused on a
  browser tab, no tab is marked active on the wire and the remote carries on
  showing whatever it was showing. Remote and desktop legitimately look at
  different things.
- **Bookmarks are a JSON store with in-app add.** Not `config.toml`:
  `writeConfigBack()` does not preserve comments, so a ⌘D that wrote there
  would eat hand-written config.
- **Peer tokens live in the Keychain**, never in the bookmark file. See
  "Bookmarks and peer tokens".
- **Browser tabs restore on relaunch**, like terminal tabs restore their cwd.
- **v1 chrome is URL bar, bookmarks, back/forward/reload, and the Web
  Inspector.** The inspector earns its place because the page this will most
  often point at is our own remote client, and debugging it currently means
  leaving the app. No find-in-page, no downloads UI, no history.

## Architecture

A browser tab is an ordinary `Tab` whose `panes` is exactly one
`BrowserPaneView`. `paneSurface` returns nil for it.

That works because the codebase is already nil-tolerant for a pane with no
terminal, which was verified rather than assumed: of 35 `paneSurface` call
sites there are **zero** force-unwraps; 24 use `if let`/`guard let`/
`compactMap`/optional chaining, and the remaining 10 are `?? pane` fallbacks
or `===` identity comparisons that behave correctly against nil — a browser
pane simply never matches. `AppControlFacade` already writes
`surface?.currentPwd` and `surface.map(isBusy) ?? false`.

The alternatives were a `Tab.content` enum and a separate `BrowserTab` type
in a heterogeneous tab list. Both were rejected as disproportionate: the enum
buys compiler-checked exhaustiveness but gives it back the moment
`Tab.panes` becomes a computed property returning `[]` for browsers, and the
separate type touches every tab consumer in the app — tab bar, ordering,
active index, ⌘1-9, saved sessions, the facade — for what is one view and a
URL bar. If the implicitness becomes a problem, this design converts to the
enum mechanically.

### New — `Sources/QuikTermCore/Browser/`

- **`BrowserPaneView: NSView`** — owns a `WKWebView` with a slim URL bar
  pinned above it, the way `PaneTitleBar` pins above a surface. Exposes
  `url`, `load(_:)`, `onTitleChange`, `onURLChange`.
  `allowsBackForwardNavigationGestures = true`, `isInspectable = true`.
- **`BookmarkStore`** — `[Bookmark]` as pretty-printed JSON, mirroring
  `SavedTabStore` in shape and style.
- **`PeerTokenStore`** — Keychain access for other machines' remote tokens,
  behind a protocol so tests substitute an in-memory double.

### Changed

- `QuikPaths` — add `bookmarkStore()` beside `savedTabStore()`.
- `QuikTermControl/ControlProtocol.swift` — `TabInfo.kind: String?`,
  additive and optional exactly like `color` and `layout`.
- `AppDelegate` — a "New Browser Tab" action on the menu, in the command
  palette and on `⌘⇧T`; the browser-tab chords in the key handler; a guard so
  split refuses on a pane with no surface.
- `CommandPaletteView` — a bookmarks section beside commands and saved tabs.
- `RemoteBroker` — the visibility filter and the control guard below.
- `SessionStore.TabSession` — `browserURL: String?`.
- `HelpView` — a browser-tab section, since `⌘D` and `⌘[`/`⌘]` mean different
  things there and an undocumented contextual chord is a trap.

The tab's title follows `webView.title`, so the tab bar, ⌘1-9, reordering,
close and colours work unchanged.

## Keyboard and UI surface

Chords are dispatched from the existing `AppDelegate` key handler
(`flags == .command` switch), which already routes per active tab, so a
browser tab reinterprets a few chords that are meaningless in it rather than
introducing new global ones.

| Chord | Terminal tab | Browser tab |
| --- | --- | --- |
| `⌘⇧T` | — | New Browser Tab |
| `⌘L` | — | focus the URL bar, select all |
| `⌘[` `⌘]` | cycle panes | back / forward |
| `⌘R` | — | reload |
| `⌘=` `⌘-` `⌘0` | zoom pane font | page zoom |
| `⌘D` | split side-by-side | bookmark this page |
| right-click → Inspect | — | Web Inspector |

Three of these deserve their reasoning recorded:

- **`⌘[` / `⌘]`** are pane cycling today, but `tab.pane(after:)` on a
  single-pane tab returns the same pane, so they are already no-ops in a tab
  that has one pane. A browser tab always has one. Nothing is taken away.
- **`⌘D`** is deliberately contextual. It is the universal bookmark chord and
  this design already refuses split in a browser tab, so the alternative was
  leaving a keyboard-driven app with no keyboard way to bookmark. The cost is
  that one chord means two things depending on tab kind; that is judged
  better than the alternative, and the help overlay must say so.
- **`⌘R`** is unbound in the key handler, but the status-bar menu carries
  `keyEquivalent: "r"` for Reload Config. A status item's menu is not the
  main menu, so its equivalents should not fire globally — **verify this at
  implementation time** and fall back to `⌘⇧R` for page reload if it does.

**Opening a bookmark.** Two ways, no new concepts:

- A ★ button in the URL bar adds the current page; a ▾ button beside it
  lists bookmarks and navigates on click.
- Bookmarks appear as their own section in the command palette, beside
  commands and saved tabs. Selecting one in a browser tab navigates it;
  selecting one in a terminal tab opens a new browser tab at that URL.

The palette route means bookmarks must obey the remote rule too — see
"Control" below.

## The remote boundary

The rule: **a browser tab is invisible to the remote and unaddressable by
it.** Both halves are enforced at `RemoteBroker`, not scattered through the
facade, because the broker is the one place that knows a request came from
the network.

### Visibility

`TabInfo` is constructed in exactly one place, `AppControlFacade.listTabs()`,
which has exactly two consumers: `ControlRouter` (the CLI) and
`RemoteBroker`. So the filter belongs at the broker:

```swift
.sessions(facade.listTabs().filter { $0.kind != "browser" }, edge: edge)
```

`quikterm list` keeps showing browser tabs, and can label them by `kind`.

**This requires no browser-client changes**, verified against the client:

- `parseSessions` (`state.js`) copies only `id`, `title`, `color`, `layout`
  and `panes`. It never reads `position`, so the numbering gaps left by
  filtering are invisible.
- It never reads `active` either. The `tab.active` at `tabstrip.js:156` comes
  from `buildTabModel(tabs, activeTabId)` — the client's own state.
- `activeTab()` is `tabs.find(t => t.id === activeTabId) || tabs[0] || null`,
  so the remote already keeps its own active tab and falls back to the first.
  The chosen behaviour is what the client does today.

### Control

Hiding a tab from the payload is not enough. `RemoteBroker` passes a
client-supplied `target` to `facade.close(target:)`, and
`ControlNameResolver` accepts names and paths, not just ids — so a remote
could otherwise name a tab it cannot see.

Every broker entry point taking a client-supplied target — `close`, `split`,
`changeDirectory`, `muxSession`, `runPaletteCommand(pane:)` — resolves
through one guard that returns the existing `not_found` error when the
target is a browser tab or its pane. `not_found` is already what a stale
palette entry returns and the client already renders it inline, so this adds
no error path and leaks nothing about what exists.

Two consequences of the same rule:

- `saveCurrentTab` refuses when the active tab is a browser, so the remote
  cannot mint a saved tab it can neither see nor open.
- Neither a saved browser tab nor a bookmark can reach the palette the remote
  receives. Both are structural rather than filtered, which is stronger — as
  built there is nothing for a filter to remove:
  - **Bookmarks** exist only in `CommandPaletteView.PaletteEntry`, the
    desktop's own enum. The wire `PalettePayload` has `commands`, `savedTabs`
    and `actions` and no bookmarks field, and `paletteEntries()` never reads
    `bookmarkStore`. (This corrects an earlier draft of this section, which
    assumed one palette type and therefore a filter.)
  - **Saved browser tabs** cannot exist. `SavedTab` is `id`/`name`/`layout`/
    `color` with no notion of kind, and a browser tab's `layout` is an
    ordinary `.leaf`, so a filter would have had nothing to test against.
    Instead every producer refuses: `AppControlFacade.saveCurrentTab` for the
    remote, and `AppDelegate.saveActiveTab` plus the ⌘⇧S chord and the
    "Save Tab As…" palette entry for the desktop. Closing the door *is* this
    requirement. The desktop half was missed until the final whole-branch
    review — until then ⌘⇧S on a browser tab minted a saved tab named after
    the page, and that name reached the remote's palette.

## Bookmarks and peer tokens

```swift
public struct Bookmark: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var url: String   // never carries a token fragment
}
```

`protocol.js` already took a position on this, and the design honours it:
the token lives only in the URL fragment and is scrubbed on load, precisely
because otherwise it "lands in the address bar, in history, in iOS Safari's
iCloud-synced open tabs, and in any bookmark, indefinitely". A bookmark file
holding `https://host/#<token>` would walk straight into the case that
comment argues against. `sessionStorage` is no help — it survives a same-tab
reload, not a fresh visit from a bookmark.

`PeerTokenStore` therefore uses `kSecClassGenericPassword`, service
`…quikterm.peer-token`, account = origin, accessibility
`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` — no iCloud sync, same
instinct as the `readToken` comment.

The flow:

1. Paste `https://host:8443/#<64 hex>` into the URL bar; it loads normally.
2. On **bookmark**, a fragment matching `^[0-9a-f]{64}$` is moved to the
   Keychain and the bookmark stores the bare origin. Adding a bookmark opens
   a small sheet pre-filled with the page title as the name and the URL
   below it, both editable; when a token was detected the sheet says it was
   moved to the Keychain, so the stripping is never silent.
3. On **navigating that bookmark**, the token is re-appended in memory.
   `readToken` scrubs it via `replaceState`, and because the URL bar mirrors
   `webView.url`, it disappears from view on its own.

The pattern is exact rather than fuzzy — `RemoteAuth` mints 32 random bytes
as lowercase hex, so a real token is always exactly 64 hex characters.
Ordinary anchors (`#installation`, `#L42`) never match. A false positive is
benign: a 64-hex anchor would be stripped and re-appended on navigation,
yielding an identical URL and costing one stray Keychain entry.

**Asymmetry, noted deliberately.** QuikTerm keeps its *own* token in a 0600
file at `QuikPaths.remoteToken()`; `RemoteAuth` imports `Security` only for
`SecRandomCopyBytes`. Peer tokens are held more carefully than our own. The
justification is that our own token is read by our own server at startup and
is already scoped to this machine, whereas a peer token is someone else's
credential that we chose to store. If this asymmetry proves annoying, a 0600
file beside `remoteToken()` is the consistent alternative.

## Persistence

`TabSession` gains `browserURL: String?`, written **token-free** — the
secret is re-fetched from the Keychain on restore and never persisted twice.
`cwd` stays required and gets the home directory for a browser tab, so the
file format is unchanged for existing readers. On load, a non-nil
`browserURL` builds a browser tab; otherwise the existing terminal path runs.

Old files decode as terminals unchanged. A newer file opened by an older
build ignores the unknown key and restores that tab as a home-directory
terminal — harmless, and recorded here so it is not a surprise.

## Corrections found during implementation

Three things this design got wrong or left out, recorded here rather than
quietly patched, since the code now differs from what the sections above
originally promised.

**New windows and JS dialogs were overlooked, and the omission made the
browser look broken.** With no `WKUIDelegate`, WKWebView silently drops
`createWebViewWith:` — so every `target="_blank"` link, `window.open()` and
JS `alert`/`confirm`/`prompt` did nothing at all, on exactly the PR and
dashboard pages this feature exists for. `BrowserPaneView` now conforms to
`WKUIDelegate`: a new-window request loads in the same web view (there is no
second web view to hand it to), and the three JS dialogs are plain
`NSAlert`s. A request carrying no URL, or `about:blank`, is dropped rather
than loaded in place — loading it would blank the page being read.

**The Web Inspector is a context-menu item, not a chord.** `isInspectable`
adds "Inspect Element" to the web view's own menu; it does not install ⌥⌘I.
In Safari that chord comes from Safari's Develop menu, and QuikTerm is
`LSUIElement` with no main menu to carry it — and there is no public API to
open the inspector programmatically. This design promised ⌥⌘I and `HelpView`
documented it; both were wrong, which is worse than documenting nothing.

**Bookmark deletion is not in v1.** Bookmarks can be added (⌘D or the book
icon) and opened (the book menu or the palette), but the only way to remove
one is to edit `bookmarks.json`. An omission noticed late rather than a
decision; recorded so it is a known limitation and not a surprise.

## Error handling

A failed load renders WKWebView's own error page; no custom chrome. A
bookmark whose Keychain token is missing or rejected loads the bare origin,
and the remote client's existing `auth failed — check the URL token` message
says what to do. Bookmarking again overwrites the Keychain entry.

## Testing

Swift-side only — the browser client is untouched, so `make check-client`
stays at 226 green.

- `BookmarkStore` load/save round-trip, beside `SavedTabTests`.
- Fragment detection as pure unit tests: a real 64-hex token is stripped;
  `#installation` and `#L42` are preserved.
- A browser tab absent from the payload, in `RemoteSessionsPayloadTests`.
- `close` and `split` at a browser target returning `not_found`,
  `saveCurrentTab` refusing on a browser active tab, and `paletteEntries()`
  carrying no bookmarks section for the remote, in `RemoteBrokerTests`.
- `TabSession` decoding an old file without `browserURL`, and a round-trip
  with it, in `SessionStoreTests`.
- `PeerTokenStore` behind a protocol with an in-memory double; a real
  Keychain in `swift test` is a CI trap.

Note `swift test` must stay serial — `--parallel` reports "0 tests in 0
suites" on this machine.

## Out of scope

Find-in-page, downloads UI, browsing history, multiple web views inside one
tab, splitting a browser beside a terminal, and any form of remote mirroring
of browser content.
