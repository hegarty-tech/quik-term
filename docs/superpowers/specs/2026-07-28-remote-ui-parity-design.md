# Remote UI Parity — Design

2026-07-28. Extends `2026-07-27-remote-access-design.md`, which shipped a
minimal browser client (flat tab strip + one terminal).

## Problem

The shipped web client renders one button per *pane* labelled with raw
internal ids (`Job Costing·%1`), no tab colours, no splits, and none of
the desktop app's overlays. Five tabs with splits appear as eleven
identical grey buttons. The design promised a strip mirroring QuikTerm's
tabs "names, colors, live updates"; colours never reached the wire and
the layout was never modelled.

## Goal

Desktop parity in the browser: real splits, correct tab/pane naming and
colours, the command palette, the file browser, and the help overlay.

Decisions taken during brainstorming:

- **Responsive splits.** Faithful side-by-side layout (matching desktop
  ratios) on a wide viewport; on a narrow one, the active tab's panes
  become a secondary switcher and each pane gets full width. Terminals
  below ~40 columns are unusable, so true splits on a phone are not
  attempted.
- **All visible panes stream live.** A split showing a build log beside
  a shell updates both in real time.
- **Browser-safe shortcuts.** QuikTerm's `cmd+…` bindings are remapped
  onto `ctrl+shift+…`; the help overlay documents the web bindings, not
  the desktop ones.
- **File open mirrors the desktop**: Return on a file opens it in the
  Mac's default app (`open_with` aware). Return on a folder `cd`s the
  focused pane. No file content crosses the network.
- **Palette omits destructive app actions.** Commands, saved tabs, and
  "Save Tab As…" are included, plus Reload Config. Quit, Hide Panel and
  Edit Config are not exposed remotely.
- **Buildless client.** No npm, no bundler; `app.js` is split into
  native ES modules. `make app` keeps copying files verbatim.

## Protocol v2

`hello` advertises `version: 2`. The client refuses to attach against an
unexpected major version and says so on screen.

### Multiplexed attach

Binary frames gain a **one-byte unsigned stream-id prefix in both
directions**; the remaining bytes are terminal data as before. Control
messages address panes by stream id:

- `attach {target, streamId, cols, rows}` → `attached {target, streamId}`
- `detach {streamId}`, `resize {streamId, cols, rows}`
- `exited {streamId}`

Streams are per-connection and capped at **16**. A duplicate, unknown, or
out-of-range stream id is a protocol error: the server sends
`error {code:"protocol"}` and closes, matching how the frame decoder
already treats malformed input.

`RemoteBroker.Connection`'s single `attached` session, sink id, and
replay gate become a per-stream `Stream` value keyed by stream id. The
existing per-*session* bookkeeping — writer ownership, grid handoff, exit
fan-out — is unchanged; it already keys on session identity, not
connection. Backpressure stays **per connection**, so one runaway pane
trips the single lagging cap rather than needing N budgets.

### Richer `sessions`

`TabInfo` gains `color: String?` (the `TabColor` raw value: red, orange,
yellow, green, teal, blue, purple, pink) and `layout`, a nested tree
mirroring `PaneLayoutSession`:

```
layout := {"split": {"sideBySide": Bool, "ratio": Double,
                     "first": layout, "second": layout}}
        | {"leaf": {"pane": "%3"}}
```

`PaneInfo` gains `title: String?` — the user's custom pane name
(`PaneContainer.customTitle`), which the client prefers over the id.

Ratios come from the live `PaneSplitView.dividerPosition / totalExtent`,
so the browser reproduces the layout as it currently stands rather than
as it was restored.

### Palette API

- `palette-list` → `palette {commands: [{id, name, command}],
  savedTabs: [{id, name, detail, color}], actions: [{id, name, detail}]}`
- `palette-run {kind: "command"|"saved-tab"|"save-tab"|"action",
  id, streamId?, name?}`

`kind:"command"` runs a `PaletteCommand` in the pane named by `streamId`.
`saved-tab` reopens a `SavedTab`. `save-tab` snapshots the active tab
under `name`. `action` covers only Reload Config in v1; the id space is
open so more non-destructive actions can be added without a protocol
change.

### Filesystem API

- `fs-list {path?}` → `fs-listing {path, parent, entries:[{name, dir}]}`
  — `path` defaults to the focused pane's cwd. Entries are sorted
  directories-first then case-insensitively, matching the desktop tree.
- `fs-cd {streamId, path}` — types `cd <quoted>` into that pane, exactly
  as the desktop browser does.
- `fs-open {path}` — opens the file on the Mac via the existing
  `AppOpener` (honouring `[open_with]`).

Both listing and open resolve through a single guard: the path is
canonicalised (symlinks resolved) and must exist. There is deliberately
**no path allow-list** — a client that can attach to a pane already has a
shell, so the filesystem is reachable regardless; the guard exists to
give predictable errors, not to create a boundary that does not exist.
`fs-list` on an unreadable directory returns
`error {code:"fs", message}` rather than closing the connection.

## Client architecture

`Resources/remote/` becomes native ES modules, one responsibility each,
loaded by `<script type="module">`:

| Module | Responsibility |
|---|---|
| `protocol.js` | socket lifecycle, auth, framing, reconnect, message dispatch |
| `sessions.js` | the `sessions` model: tabs, layout tree, colours, titles |
| `layout.js` | renders a layout tree into nested flex containers; responsive collapse |
| `panes.js` | one xterm instance per stream; attach/detach/resize; fit |
| `tabstrip.js` | tab buttons with colour accents, active state, new/close |
| `palette.js` | overlay: filter list, keyboard nav, run |
| `files.js` | overlay: tree, cd/open, keyboard nav |
| `help.js` | static overlay listing the web bindings |
| `shortcuts.js` | key handling and the remap table |
| `app.js` | wiring only |

**Layout.** The tree renders as nested flexbox: a `split` becomes a flex
row (sideBySide) or column with `flex-grow` on each child set from
`ratio`, and a 4px divider between. Below a 700px viewport the tree
collapses: only the focused leaf renders, and the tab's panes appear as a
second-level switcher under the tab strip. Dividers are draggable on
desktop and adjust local `flex-grow` only — the desktop layout is not
changed by a remote drag, matching the "remote never restructures the
local app" stance (it only resizes grids, which is already true).

**Panes.** One xterm per visible leaf, each bound to its own stream id.
Focus follows click/tap; input goes only to the focused pane. On tab
switch, all streams for the old tab detach and the new tab's attach.

**Shortcuts** (web bindings; help overlay lists these):

| Action | Web | Desktop |
|---|---|---|
| New tab | `ctrl+shift+T` | `cmd+t` |
| Close pane/tab | `ctrl+shift+W` | `cmd+w` |
| Tab 1..9 | `ctrl+shift+1..9` | `cmd+1..9` |
| Cycle tab | `ctrl+shift+Tab` | `ctrl+tab` |
| Next pane | `ctrl+shift+]` | — |
| Palette | `ctrl+shift+P` | `cmd+shift+p` |
| File browser | `ctrl+shift+F` | `cmd+shift+f` |
| Help | `ctrl+shift+H` | `cmd+h` |

Everything else falls through to the terminal. The iOS accessory row
gains a button for palette/files/help since those chords are unavailable
on a phone keyboard.

## Scope

**In:** protocol v2 with multiplexed attach; colours, pane titles and
layout in `sessions`; responsive split rendering; palette (commands,
saved tabs, save-tab, reload-config); file browser (list, cd, open);
help overlay; shortcut remap; ES-module client.

**Out:** editing commands/saved tabs from the browser (read and run
only); drag-reordering tabs remotely; creating or closing *splits*
remotely (existing splits render; `ctrl+shift+W` closes a pane, which the
facade already supports); tab colour *editing*; file download or upload;
native app clients.

## Error handling

- Unexpected `hello.version` → banner, no attach.
- Unknown/duplicate stream id → `error{code:"protocol"}`, close.
- `fs-list`/`fs-open` failure → `error{code:"fs"}`, overlay shows it,
  connection survives.
- `palette-run` on a vanished target → `error{code:"not_found"}`.
- A pane closing locally while rendered → its `exited{streamId}` removes
  that leaf and re-renders the tab from the next `sessions` push.
- Reconnect re-attaches every previously visible pane, each replaying its
  own ring.

## Testing

- Swift: stream-id multiplexing (attach/detach/resize/exited addressing,
  duplicate and out-of-range rejection); `sessions` payload carries
  colour, title and a correct layout tree for a nested split; palette
  list/run for each kind; `fs-list` ordering and error path; `fs-cd`
  quoting; two clients each with several streams.
- E2E (`scripts/remote-e2e.py`): attach two panes of one tab over one
  socket, assert both echo independently; assert `sessions` contains a
  split layout; run a palette command; list a directory.
- Client: `node --check` per module, plus a DOM-free unit check of the
  layout tree → flex structure mapping run under `node --test`.
- Manual: iPhone Safari — narrow collapse, accessory buttons, overlays.
