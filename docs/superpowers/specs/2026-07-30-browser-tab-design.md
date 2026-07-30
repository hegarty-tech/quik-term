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
- `RemoteBroker` — the visibility filters (tabs *and* palette) and the
  control guard below.
- `SessionStore.TabSession` — `browserURL: String?`.
- `SavedTabStore.SavedTab` — `browserURL: String?`, mirroring `TabSession`
  field for field, so ⌘⇧S round-trips a browser tab. See "Saving a browser
  tab".
- `RemotePublicURL` — `isOwnRemote(_:bind:port:serveBase:)`, so a browser tab
  can recognise and refuse this machine's own remote URL. See "Refusing our
  own remote".
- `RemoteServeBaseCache` + `QuikPaths.remoteServeBase()` — the detected serve
  base, remembered across launches so the refusal holds during session
  restore, which is the launch that matters.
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
| `⌘⇧S` | save the tab under a name | *same* — saves the URL |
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
- **`⌘⇧S`** is deliberately *not* contextual, which corrects an earlier
  decision recorded here. See "Saving a browser tab".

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

- `saveCurrentTab` refuses when the active tab is a browser. Not because a
  browser tab cannot be saved — it can, see "Saving a browser tab" — but
  because this call names *whatever is active on the desktop*, and that is
  precisely what a remote cannot see. A client asking to save "the current
  tab" would otherwise mint a saved tab out of a page it has no idea is
  there, named after it. ⌘⇧S on the desk is fine; this is not.
- Neither a saved browser tab nor a bookmark can reach the palette the remote
  receives. The two are closed differently, because only one of them can
  exist:
  - **Bookmarks** exist only in `CommandPaletteView.PaletteEntry`, the
    desktop's own enum. The wire `PalettePayload` has `commands`, `savedTabs`
    and `actions` and no bookmarks field, and `paletteEntries()` never reads
    `bookmarkStore`. Structural rather than filtered, which is stronger:
    there is nothing for a filter to remove. (This corrects an earlier draft
    of this section, which assumed one palette type and therefore a filter.)
  - **Saved browser tabs** do exist, and are filtered. `SavedTab.browserURL`
    is what identifies one (see "Saving a browser tab"), so
    `RemoteBroker.remoteVisiblePalette` drops those rows exactly as
    `remoteVisibleTabs` drops browser tabs from `sessions` — at the broker,
    so the desktop palette keeps showing them. A saved browser tab's name is
    user-chosen and its URL is local browsing history; neither may leave the
    machine, and the remote could not open one anyway (no pty).

    Two details worth pinning. The marker `PaletteEntryInfo.browser` is
    deliberately left out of that struct's `CodingKeys`, unlike
    `TabInfo.kind` which the local CLI has a use for: nothing off-machine has
    a use for this one, so forgetting the filter could never turn it into a
    wire field. And the URL is never put into `PalettePayload` at all —
    `AppControlFacade.savedTabDetail` keeps the directory summary for a saved
    browser tab while the *desktop* palette shows the URL, which is the
    useful thing to show locally.

    Filtering the payload is not sufficient on its own, the same lesson this
    section already records for `sessions`: `palette-run kind:"saved-tab"`
    takes a raw id string, so the broker also refuses an id that is not in
    the filtered list, with the same `not_found` a stale entry returns.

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

### Saving a browser tab

`SavedTab` gains `browserURL: String?` too, mirroring `TabSession` field for
field: additive, optional, defaulted in the initializer, so an existing
`saved-tabs.json` decodes unchanged and reads back as a terminal tab.

**⌘⇧S behaves the same whichever kind of tab is in front.** An earlier
version of this design had it beep and refuse on a browser tab, on the
grounds that `SavedTab` could not represent one and the artifact would
restore as a terminal at `$HOME`. That reasoning was about the *storage*, and
the storage was the thing to fix. A saved tab is how a user keeps a working
layout, and "the docs page beside this project" is such a layout — so the
refusal has been removed from `AppDelegate.saveActiveTab`, from the ⌘⇧S
chord, and from the "Save Tab As…" palette entry, whose `canSaveTab` gate
existed only for this and is gone entirely.

Three rules carry over verbatim from `TabSession`, because they were learned
there:

- **Browser-ness is the key's presence, not its value.** A never-navigated
  tab saves `""`, never nil, or it comes back as a terminal at `$HOME`
  (`URL(string: "")` is non-nil on recent Foundation, so leaning on the
  optional does not work).
- **`layout` stays required**, holding a `$HOME` leaf placeholder, so the
  file format is unchanged for existing readers.
- **The URL is token-free**: `BrowserPaneView.currentURL`, never
  `webView.url`. A peer's auth token lives in the Keychain and must never
  reach `saved-tabs.json` — the same rule bookmarks follow.

Opening one runs the same browser-or-terminal decision `restoreTab` makes,
and is subject to the refusal below.

The consequence is that saved browser tabs now exist and can reach
`paletteEntries()`. That is handled at the broker — see "Control".

## Refusing our own remote

**A browser tab must refuse to load *this* QuikTerm's own remote URL.**

Learned from real use, and worth recording in full because the failure is not
obvious from any one component. Pointing a browser tab at this machine's own
remote address (`https://mac-studio.tail07292f.ts.net:8443/`) is a loop:
QuikTerm serves the remote client, its own browser tab loads it, the client
authenticates and **attaches as a remote**, `hide_panel_on_attach` then slides
the desktop panel away, and under the default `hidden_only` resize policy the
now-hidden panel hands the pane grid to the remote. The app hides itself in
response to its own browser tab. Because the offending tab was the active one
it was persisted and restored, so it re-ran at every launch and the way out
was a force-quit.

Every design decision here was individually right — the remote client is
meant to attach, hiding on attach is meant to clear the desk, `hidden_only`
is meant to give a hidden panel's grid away. The loop is what they compose
into. Refusing the URL is the one place to break it.

**What counts as ours.** `RemotePublicURL.isOwnRemote(_:bind:port:serveBase:)`
— beside the helpers that compose the public URL in the first place, so the
matching rules cannot drift from the URL construction:

- the configured `remote.bind` on `remote.port`;
- loopback on that port — `127.0.0.0/8`, `localhost`, `::1` — which is how
  the default `bind = "127.0.0.1"` is actually typed;
- the `tailscale serve` base fronting us, host *and* port, which is the form
  the menu bar's "Copy Remote URL" hands over. Detected once per server start
  on a background queue and held in memory, because the reader is on a browser
  tab's navigation path and `detectServeBase` shells out — and remembered on
  disk between launches, for the reason in "Session restore" below.

Deliberately narrow in three ways. Scheme is not compared (whatever answers
on our host and port *is* us). The whole rule is off when `remote.enabled` is
false, since nothing is listening and `127.0.0.1:7677` is then somebody
else's server. And a `bind` of `0.0.0.0` also answers on this Mac's LAN
address, which is not enumerated — that would mean walking the interface list
to refuse an address the user would have had to go looking for. **Pointing a
browser tab at some other machine's QuikTerm is the headline use case and
must keep working perfectly**; only our own origin is refused.

**Where it is enforced.** Three layers, each catching what the one before
cannot:

- `BrowserPaneView.load(_:)` — the single funnel for every explicit
  navigation: the URL bar, a bookmark, session restore, a saved tab, the menu.
  The guard sits ahead of the Keychain write, so a refused load leaves no side
  effect.
- `WKNavigationDelegate.decidePolicyFor` — the navigations the page starts
  itself: a link, and the `window.open()` that `createWebViewWith` turns into
  an in-place load. A cancelled *subframe* navigation is not given the
  explanation page: blowing away the surrounding page because an iframe
  pointed at us would be worse than the silent cancel.
- `didCommitNavigation` → `refuseIfOwnRemote()` — whatever actually committed.
  The action policy above is re-invoked for a main-frame redirect in practice
  but is not *guaranteed* to be, and it is the only thing between an
  already-loaded page and a 30x into the loop. Checking the committed URL
  costs one comparison per navigation and does not care how the URL got there.

The refusal is applied on the next main-queue turn rather than inside the
delegate callback that noticed it. Starting a load from inside
`decidePolicyFor`'s decision handler is a known way to have it silently
dropped — and a dropped explanation page leaves the pane blank, the one
outcome this mechanism exists to prevent. The *state* (`refusedURL`, the URL
bar, `currentURL`) still moves synchronously, so nothing observes a gap.

That deferral needs a generation counter rather than a re-read of
`refusedURL`. Cancelling a **redirect** cancels a navigation already in
flight, so WebKit reverts `webView.url` to the previously committed page —
which fires the `url` KVO and clears `refusedURL` before the deferred block
runs. A block that re-read it would conclude it had been superseded and drop
the explanation silently, leaving a reverted URL bar and a link that appeared
to do nothing. Only an allowed load or a newer refusal bumps the generation;
WebKit reverting a URL does not.

**How the user is told.** A small generated HTML page, loaded into the web
view, naming the refused address and explaining the loop. Not an `NSAlert`:
this is reachable from the global key-monitor callback, where `runModal()` is
already suspected of wedging the app, and from session restore at launch,
where a modal would greet the user before the panel is even up. And not a
beep or a log line, because the requirement was that it must not leave the
user staring at a blank pane. The URL bar keeps showing the refused address
rather than the explanation page's `about:blank`, so it can be read and
edited.

**Session restore is where this has to hold, and it is the hardest place to
hold it.** A `session.json` already holding such a URL — the owner's did — is
the whole reason the loop repeated rather than happening once.

The trap, found in review of the first implementation: `restoreTab` runs
*synchronously* inside `applicationDidFinishLaunching`, while
`detectServeBase` shells out to the tailscale CLI and hops back to main. The
detected address therefore **cannot** be in hand at restore, under any
ordering — so a check that relied on it refused nothing at exactly the launch
that mattered, and the loop ran again. Three parts fix it:

1. **The serve base is remembered across launches**, in
   `~/.config/quik-term/remote-serve-base` (`QuikPaths.remoteServeBase`), and
   seeded into memory *synchronously before the restore loop*. Beside
   `remote-token` rather than in `session.json`: it is remote-server state,
   not window state, it must be readable before the session is, and storing
   the guard inside the thing it guards would make it a hostage of it.

   **Only a fact may clear it.** Detection is three-way
   (`RemotePublicURL.ServeDetection`): `.served`, `.notServed` (the CLI
   answered and nothing serves our port), and `.unknown` (no CLI, the CLI
   failed, unreadable output). A single `nil` covering all three was a real
   defect: QuikTerm launches at login and can beat `tailscaled` to it — a
   Tailscale restart or VPN toggle does the same mid-session — so a transient
   failure deleted the cache, and the *next* launch seeded nil, failed to
   recognise the tailnet URL the persisted tab still held, and re-entered the
   loop by an ordinary login race. The asymmetry only points one way: a stale
   base costs one false refusal of one URL, explained in the pane and editable
   in the URL bar, while a missing one costs a force-quit. So `.unknown`
   changes nothing.
2. **A sweep when detection lands.** `AppDelegate.adoptServeBase` re-checks
   every open browser pane through `BrowserPaneView.refuseIfOwnRemote()`. This
   covers the one launch the cache cannot help with — the first one ever — and
   a serve mapping that appears mid-session, via `reloadConfig` or the
   re-claim in `claimTailscaleServe`.
3. **Detection runs even when our own listener fails to bind.** A serve
   mapping fronting a *previous* instance is still an address a browser tab
   must not load.

What the user sees: the tab comes back as a browser tab showing the
explanation. The refused address is **kept**, not discarded —
`BrowserPaneView.currentURL` reports it in preference to the explanation
page's `about:blank`, so the session and any saved tab keep it and the user is
not left with a blank tab and no idea what it used to be. Restoring it simply
re-runs the refusal. That is only safe because the refusal is now
deterministic at launch; without the seed it would be the loop coming back.

**Bookmarks are refused on open, not on creation.** Open covers everything: a
bookmark added before this rule existed, and a hand-edited `bookmarks.json`.
A creation-time guard would be unreachable code — the only way to make a
bookmark is from the page you are on, and this rule means you can never be on
that page.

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
- `isOwnRemote` as pure unit tests beside the other `RemotePublicURL` ones:
  the serve URL, every loopback spelling, and — the ones that matter most —
  another machine's tailnet host and another port on our own host staying
  allowed.
- The refusal reached through the app, in `BrowserOwnRemoteTests`: a refused
  load stores no peer token, a bookmark at our own remote is refused in a new
  tab and in the active one, and the refused address is reported by
  `currentURL` while never being loaded (`loadedURL`).
- **A restore that refuses with `ownRemoteServeBase` still nil**, which is the
  production condition — plus the negative case (no seed, so it would load)
  that keeps it from passing for an unrelated reason, and the sweep landing
  after a tab is already open. `OwnRemoteServeBaseSeedTests`.
- `RemoteServeBaseCache` round-trip, clearing, and whitespace handling; and
  each arm of `ServeDetection` — a failed query leaves an existing cache
  intact, an answer with no mapping clears it.

One thing deliberately **not** pinned: the *call-site ordering*. If the seed
were moved below the restore loop the whole suite would stay green and the
loop would return in full. `applicationDidFinishLaunching` cannot be driven
from this suite, so this is a structural limit, recorded rather than papered
over with a test that does not really test it.
- A saved browser tab round-tripping (`SavedTabTests`), an existing
  `saved-tabs.json` without `browserURL` decoding unchanged, and the
  never-navigated `""` case both ways.
- A saved browser tab absent from the remote's `PalettePayload`, present in
  the desktop palette, and a terminal saved tab unaffected — plus the
  `browser` marker never appearing in the encoded JSON.

Note `swift test` must stay serial — `--parallel` reports "0 tests in 0
suites" on this machine.

## Out of scope

Find-in-page, downloads UI, browsing history, multiple web views inside one
tab, splitting a browser beside a terminal, and any form of remote mirroring
of browser content.
