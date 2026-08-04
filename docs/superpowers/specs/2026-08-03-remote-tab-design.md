# Remote Tab — Design

2026-08-03. A third kind of tab: a live, natively-rendered mirror of one
tab belonging to *another running QuikTerm instance*. Builds directly on
`2026-07-27-remote-access-design.md` (the wire protocol it speaks) and
`2026-07-30-browser-tab-design.md` (the precedent for a tab kind that is
invisible to remote clients, and for peer credentials in the Keychain).

## Problem

QuikTerm can already serve its tabs to a browser, and a browser tab can
already point at another QuikTerm's remote client. But that view is a web
page in a `WKWebView`: xterm.js rendering, browser key handling, none of
the desktop's fonts, themes, copy-on-select, context menu, or link
highlighting. It is a viewer, not a terminal.

What is missing is the reverse framing. The Mac in front of you has a
perfectly good terminal — libghostty, configured the way you like it. The
only thing it lacks is the *shell*, which lives on the other machine.

Typing `ssh host` in a local tab is not that either. It gives you a new
shell on the far side, unrelated to whatever that machine's QuikTerm is
already running, with no access to its tabs, its layout, or the session
you left mid-thought at that desk. (SSH is otherwise well covered: remote
paste and drop already work in a tab whose foreground process is `ssh` —
see `2026-07-14-ssh-remote-paste-design.md`. This design adds nothing
there and is not a replacement for it.)

## Goal

Add a tab that renders locally in ghostty and executes on a peer: a live
mirror of one of the peer's tabs, reproducing its split layout, ratios,
pane titles, pane colors, tab name and tab color, and staying in sync as
either side changes them.

Decisions taken during brainstorming:

- **The local end is a real ghostty surface**, not a viewer. Scrollback,
  selection, copy-on-select, themes, context menu and link highlighting
  all work because there is nothing special about the surface.
- **Peers are other QuikTerm instances only.** Plain ssh hosts are
  already served by typing `ssh` in a tab.
- **Both "attach to an existing tab" and "make a new tab there"** are
  offered, from one picker.
- **Full parity, not a read-only view.** Rename, colour and split-ratio
  changes propagate to the peer, which requires three new protocol
  messages. New *messages*, unlike new *fields*, are not additive — they
  are advertised in `hello.features` and sent only to a peer that named
  them (see "Protocol additions").
- **The mirror follows the peer live.** A pane created or closed at the
  peer's own desk appears or disappears here.
- **The local pane always requests its own size** (`gridPriority`),
  overriding the peer's `hidden_only` policy but not its `local_wins`.
- **Disconnection holds the tab and reconnects with backoff.** The
  peer's shell never died; neither should the view of it.
- **Mirrored tabs are invisible to this Mac's own remote clients**, and
  restore on relaunch.

## Why this is mostly a wiring job

QuikTerm's ghostty surfaces have never been attached to the shell they
display. `PtySession` spawns the shell on an app-owned pty; ghostty is
given `quikterm-relay` as its command, and that helper's stdin/stdout —
ghostty's own pty — is shuttled over a unix socket using a two-frame mux
protocol (`MuxFrame.swift:3`: `[type:1][length:4 BE][payload]`, type 0
data, type 1 winsize). The socket path arrives as `QUIKTERM_MUX_SOCKET`
(`AppDelegate.swift:135`).

So the surface is already decoupled from the source of its bytes. A
remote tab substitutes what answers that socket. Nothing about ghostty,
the relay helper, or the mux protocol changes.

## Architecture

### The seam

`RemotePaneSession` answers the relay's unix socket in place of a
`PtySession`. The two share **no protocol** — only the fact that both
expose a `socketPath`, which is a far weaker coupling than a common
interface and keeps the pane factory at `AppDelegate.swift:118-141`
almost unchanged (same relay binary, same env var).

| relay ↔ session (mux) | session ↔ peer (remote WS protocol) |
|---|---|
| `data` from ghostty | binary frame, streamId-prefixed |
| `data` to ghostty | binary frame from peer |
| `winsize` | `resize{streamId,cols,rows}` |
| relay socket closes | `detach{streamId}` |
| — | `exited{streamId}` → close the relay socket |

### `muxSession` stays nil

`GhosttySurfaceView.muxSession` is already `PtySession?`, and nil is
already a live production path — "nil only if mux spawn failed and the
pane fell back to a ghostty-spawned shell" (`GhosttySurfaceView.swift:150`).
A remote pane leaves it nil and holds a new `remoteSession:
RemotePaneSession?` alongside. No abstraction over `PtySession` is
introduced, because there are only five consumers and each has a correct
answer:

| Site | Local pane | Remote pane |
|---|---|---|
| `AppDelegate.swift:141` | `muxSession = s` | `remoteSession = s`, `muxSession` nil |
| `GhosttySurfaceView.swift:76` (deinit) | `terminate()` — kills the shell | `close()` — detach and close; **the peer's shell survives** |
| `GhosttySurfaceView.swift:162` `foregroundProcessID` | `muxSession.foregroundPID` | **nil** |
| `AppControlFacade.swift:283` `muxSession(target:)` | the session | `.failure(.notFound)` |
| `RemoteBroker.swift:772` | the session | unreachable — the tab is filtered first |

Two of those deserve their reasons recorded.

**deinit is inverted.** The comment at `GhosttySurfaceView.swift:62` is
emphatic that "I closed that tab" must mean "that shell is gone", because
the broker holds a strong `PtySession` and ARC alone would orphan a live
shell. For a mirror the opposite is required: closing your view of a
peer's shell must no more kill it than closing the browser client does.
`RemotePaneSession.close()` detaches and drops the stream; the peer's
`PtySession` is untouched.

**`foregroundProcessID` must return nil, not fall through.** The fallback
path calls `ghostty_surface_foreground_pid`, which for a remote pane
reports the *local relay helper*. That is a real pid, so nothing would
crash — it would just quietly be wrong: `foregroundCommand` would read
"quikterm-relay", the AI-activity monitor would track the relay, and the
ssh-paste heuristic (which asks whether the foreground process is `ssh`)
would consult a process that is never either. Returning nil makes every
one of those correctly do nothing.

### Mirror model

A remote tab mirrors exactly one peer tab. Everything needed is already
on the wire: `TabInfo` carries `layout: LayoutNode` (the full split tree,
with `sideBySide` and `ratio`), `panes: [PaneInfo]`, `color` and `title`;
`PaneInfo` carries `name`, `title`, `color`, `pwd`, `busy`, `focused`,
`width`, `height`. `broadcastSessions()` (`RemoteBroker.swift:187`)
already pushes on every change.

**One WebSocket per peer, not per pane.** A mirrored 4-pane tab uses four
of the connection's streams, and several mirrored tabs from the same peer
share one connection. Stream ids are `0...15`
(`RemoteMessages.swift:56`), so **16 mirrored panes per peer is a hard
cap**. Exceeding it fails the pane with a stated reason rather than
silently rendering nothing.

The local tab bar labels a mirror `peer · tabtitle` (e.g. `studio ·
build`) so it is never mistaken for a local tab.

### Hiding from this Mac's own remotes

Exactly the browser tab's mechanism: a new `TabInfo.remoteKind`, added to
the filter at `RemoteBroker.swift:103`
(`tabs.filter { $0.kind != TabInfo.browserKind }` becomes a two-kind
exclusion). `quikterm list` still shows mirrors locally, as it does
browser tabs.

This is not only tidiness. Without it, this Mac would relay another
machine's shells to anything holding *this* Mac's token — laundering the
peer's credentials through a machine the peer's owner never authorised.

## Reconciliation

The one genuinely new algorithm, and it is pure:

```
RemoteTabMirror.plan(current: LocalPaneTree,
                     desired: LayoutNode,
                     panes: [PaneInfo]) -> [Operation]
```

with `Operation` being `.createPane(peerID)`, `.removePane(peerID)`,
`.reshape(LayoutNode)`, `.retitle(peerID, title:color:)`,
`.retitleTab(title:color:)`. No sockets, no ghostty, no main thread — the
bulk of the logic is table-testable.

Applied on every `sessions` push: an unseen peer pane id gets a pane and
a freshly attached stream; a vanished id has its pane torn down and its
stream detached; a reshaped tree restructures the split views; titles and
colours are written through. If the mirrored tab is absent from the push
entirely, the peer closed it and the local tab closes with it.

**Local edits do not race the mirror.** A local ⌘D sends `split` and then
*waits* for the resulting `sessions` push to build the pane, rather than
building optimistically and reconciling into it. One writer, no flicker,
no divergent-tree edge cases. The same rule holds for ⌘W, rename, colour
and ratio.

**Ratio drags are sent on drag end, not during**, following the
`resizeHandle.onDragEnd` precedent at `AppDelegate.swift:167`. A stream
of `set-ratio` messages during a drag would each provoke a `sessions`
broadcast that reconciles the divider out from under the cursor.

## Protocol additions

One new field on an existing message, and three new messages. **The field
is additive; the messages are not** — this design said all four were, and
that was wrong about half of it:

- An unknown **field** is genuinely ignored. `RemoteClientMessage.Raw` is
  `Codable`, and `JSONDecoder` discards a key the struct does not
  declare, so an older peer reads the `attach` and simply does not grant
  priority. `gridPriority` degrades exactly as described below.
- An unknown **`type`** is not ignored. `RemoteClientMessage.decode`
  falls to `default: return nil`, and `RemoteBroker.Connection
  .handleText` reads a nil decode as a protocol violation: it answers
  `error{code:"protocol"}` and calls `requestClose()`. The peer hangs up.
  The client then reconnects and the mirrored tab flaps — silently, and
  in response to an ordinary rename or divider drag.

**So the three verbs are gated behind capability advertisement**, using
the mechanism the file-transfer work introduced for the same reason: the
peer's `hello` carries `features: [...]` naming the optional verbs it
answers (`RemoteFeature`, `RemoteBroker.features`), and a mirror sends one
of them only if its peer advertised it. A peer that advertises none — or,
being older than the list, sends no `features` key at all, which reads as
*none* rather than *all* — gets nothing on the wire; the edit is refused
locally and the mirror's status strip says that Mac's QuikTerm is too old.

The protocol **version is deliberately not bumped** for any of this.
`Resources/remote/protocol.js` requires exact version equality, so a bump
is a fatal error on every browser page left open across an app update,
for a feature browsers do not have. A feature list is also the honest
shape: verbs land one at a time, and a client wants to know which ones
exist rather than how many releases have happened.

```
attach    { ..., gridPriority: "client" }   // new field
rename    { target, name }                  // new message
set-color { target, color }                 // new message
set-ratio { target, ratio }                 // new message
```

`target` follows the convention `close(target:)` already establishes at
`AppControlFacade.swift:221`: an `@`-prefixed id addresses a tab,
anything else a pane. So `rename` and `set-color` cover both the tab and
the pane case without a `kind` field, and `set-ratio` (pane-only by
construction) answers `not_found` for an `@` target.

Every one of `rename`, `set-color` and `set-ratio` **must pass the
`isRemotelyAddressable(target)` guard** before touching the facade — the
lesson `RemoteBroker.swift:167` already records for `sessions` and
`close-tab`. The target arrives as a raw string, so without the guard a
client could rename or recolour a browser tab it was never shown. All
three answer `error{code:"not_found"}` and never close the connection: a
target that vanished between the last `sessions` push and the request is
ordinary and recoverable, not a wire violation. All three
`broadcastSessions()` on success so both ends converge.

### `gridPriority`

Implements "the local pane always requests its own size" without touching
`PtySession`. The broker already drives suppression per session
(`RemoteBroker.swift:234-239`); the rule becomes:

```
session.setRemoteGridSuppressed(policySuppressed && !hasPriorityClient(session))
```

Interaction with the existing `resize_policy` (`QuikConfig.swift:55`):

- `remote_wins` — priority is irrelevant; the remote already wins.
- `hidden_only` (default) — a priority client bypasses suppression. This
  is the case that matters, and it is a deliberate trade: `hidden_only`
  exists to stop a phone reflowing what someone is reading at the peer's
  desk, and a priority client opts out of that protection.
- `local_wins` — priority is **ignored**. That setting means "the desktop
  always wins", and it must keep meaning it.

No new config key: `resize_policy` is already the right home for this
decision, and the three cases above give its owner a way to refuse.

Any authenticated client may claim priority, phones included. That is
consistent with the existing trust model — the token is the boundary —
but it is worth stating that a leaked token can now reflow the peer's
panes under `hidden_only`, where before it could not.

### `set-ratio` addressing

A split node has no id; only panes and tabs do. So `set-ratio` addresses
a split **by a pane it directly contains**: `target` is a pane id, and
`ratio` is *that pane's own share* of its immediate parent split. Every
pane has at most one parent split, so this is unambiguous even when
nested. When the target is the parent's second child the server stores
`1 - ratio`, since `LayoutNode.ratio` is defined as the leading child's
share.

Server-side the value is clamped to `0.05...0.95`, matching
`TabManager.swift:351`. A pane with no parent split (an unsplit tab)
answers `not_found`.

## New facade methods

`rename` needs none — `namePane` and `titleTab` already exist
(`AppControlFacade.swift:234`, `:247`). The other two do:

- `colorPane(_:color:)` / `colorTab(_:color:)` — colours currently live
  on `PaneContainer.customColor` and `TabColor` and are set from
  `AppDelegate`, with nothing on `AppFacade`. The colour name is
  validated against `TabColor`'s raw values; an unknown name answers
  `not_found`.
- `setSplitRatio(pane:ratio:)` — `ratio` is presently *derived* on read
  (`TabManager.swift:56`, `AppControlFacade.swift:157`) and only applied
  when a layout is rebuilt (`TabManager.swift:348`). This sets a live
  split view's `dividerPosition` from a ratio, which is the same
  arithmetic in reverse.

## Peers, credentials and entry point

Peer credentials already exist: `KeychainPeerTokenStore` stores another
QuikTerm's token per origin, `ThisDeviceOnly` and `AfterFirstUnlock`,
built for the browser tab. `PeerTokenStore.swift` **moves from `Browser/`
to a new `Peer/`**, since two features now depend on it and `Browser/` is
no longer an honest home.

Peers themselves get a `PeerStore` JSON file following the `Bookmark`
precedent — deliberately not `config.toml`, because `writeConfigBack()`
does not preserve comments and would eat hand-written config, which is
the same reason bookmarks are JSON.

Entry point is a command-palette action, "Add Remote Tab": pick a peer,
then pick from its live tab list with "New tab" at the top (`list` and
`create-tab`, both already in the protocol).

New files, all under `Sources/QuikTermCore/Peer/`:

- `RemotePaneSession.swift` — unix listener plus mux ↔ WS translation.
- `PeerClient.swift` — the WS client: auth, list, attach, detach,
  resize, the new verbs, binary frames, reconnect backoff.
- `RemoteTabMirror.swift` — the pure differ.
- `PeerStore.swift` — the peer list.
- `PeerTokenStore.swift` — moved from `Browser/`.

## Error handling

**Disconnection.** The tab is held, not closed. The pane shows a dim
status line (`reconnecting to studio…`) over its preserved scrollback,
and `PeerClient` retries with exponential backoff from 1s to a 30s cap.
On re-attach the peer replays its ring buffer, so the pane lands where it
left off.

**Auth failure stops retrying**, immediately and visibly. The peer's
`RemoteAuth` allows 3 failures per 300s per host
(`RemoteAuth.swift:18-19`); blind backoff against a rotated token would
lock you out of your own Mac for five minutes at a time.

**The mirrored tab is gone but the peer is reachable** — the tab stays,
showing "that tab is no longer on studio" with a way to pick another.
Silently closing a tab is worse than an explicable dead one.

**Stream cap reached** (17th pane on one peer) — the pane is created and
shows the reason rather than rendering nothing.

**Peer pane ids are not stable across a peer relaunch.** Restore matches
by id only; when the id is absent the tab lands in the "no longer there"
state above. Matching by title instead would silently attach you to a
different shell that happens to share a name, which is a worse failure
than being asked.

**Local-only failures** — the relay binary missing, or the unix socket
failing to bind — surface exactly as they do for a local pane today.

## Testing

- `RemoteTabMirror` — pure, table-driven: pane added, removed, tree
  reshaped, ratio changed, title/colour changed, tab vanished, and a
  no-op push producing an empty plan.
- `RemotePaneSession` — socketpair on the relay side, fake peer on the WS
  side, mirroring `PtySessionRelayTests`: bytes both ways, winsize →
  `resize`, `exited` → socket close, `close()` → `detach` **without**
  terminating anything.
- Reconnect and backoff against a manual clock (`ControlScheduling`,
  `AppFacade.swift:84`, exists for exactly this); plus the assertion that
  an auth failure schedules no retry.
- Broker-side tests for `rename`, `set-color` and `set-ratio` on the
  `RemoteBrokerTests` fake-facade pattern, each including the
  `isRemotelyAddressable` rejection and the "recoverable error, no close"
  case.
- `set-ratio` addressing: target as first child, as second child (assert
  the stored value is `1 - ratio`), clamping at both ends, and an unsplit
  pane answering `not_found`.
- `gridPriority` end to end: with the peer's panel visible under
  `hidden_only`, a priority client's resize reaches the pty
  (`gridForTesting()`), a non-priority client's does not, and under
  `local_wins` neither does.
- `remoteKind` is filtered from `sessions` while still appearing in
  `quikterm list`.

## Deferred

- Mixed local and remote panes in one tab. The hide filter is a per-tab
  predicate and the wire has no way to express per-pane visibility.
- Chaining — exposing mirrors to this Mac's own remote clients.
- Mirrors in saved-tab snapshots (`SavedTab`).
- Remote paste and drop into a mirrored pane. The existing ssh path
  keys off the local foreground process, which a mirror deliberately
  reports as nil.
