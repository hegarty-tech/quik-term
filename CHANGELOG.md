# Changelog

## Unreleased

### Pick which display the panel drops onto

`screen` now accepts a display name as well as `main` and `mouse`:

    screen = "Studio Display"

The same choice is available from the menu bar under **Display**, next to
Slide-In Edge, listing every connected monitor plus Main Display and Follow
Mouse. The list is rebuilt each time the menu opens, so a monitor plugged in
after launch shows up without a reload.

The command palette carries matching `Display:` entries, so the same
choice is reachable without the mouse.

A named display that is not connected falls back to the main display, and the
panel returns to it as soon as it is plugged back in. The trade-off is that a
misspelled name no longer fails to load — it quietly resolves to main — which
is the price of being able to edit the config while undocked.
It also stays listed in the Display menu, marked "(not connected)", so
picking another display is a deliberate act rather than something the
menu tricks you into.

## v1.2.1

### cmd-click reaches a release build

cmd-click and cmd-shift-click on URLs and file paths work again in
released builds — including inside anything holding the mouse (Claude
Code, vim, any TUI with mouse reporting on), which is where they had
stopped.

The patch itself was never the problem. The cmd-click patch in
`patches/` — cmd overrides mouse capture for link handling, so a link
stays clickable in a full-screen TUI the way Terminal.app and iTerm2 do
it — landed in v1.1.0 and works in a local build. It shipped in neither
v1.1.0 nor v1.2.0.

`release.yml` keyed the GhosttyKit cache and the prebuilt lookup on the
ghostty submodule SHA alone. `patches/` is not part of that SHA, so
adding a patch did not move the key: CI kept resolving a prebuilt
uploaded before the patch existed, and the prebuilt path never runs
`build-ghosttykit.sh` — the only thing that applies `patches/`. Both
releases went out with stock ghostty, where only *shift* overrides mouse
capture. cmd-click still worked at a bare shell prompt, which is why this
read as intermittent rather than broken.

A GhosttyKit build is now identified by the ghostty commit *and* a digest
of `patches/` (`scripts/ghosttykit-key.sh`). One value feeds the cache
key, the prebuilt release tag, and a `.ghosttykit-key` marker stamped
inside the framework, so those three cannot drift apart. The release
verifies that marker against the tree it is building and fails loudly on
a mismatch — or on an artifact predating the stamp — instead of quietly
shipping a terminal missing its patches. `scripts/upload-ghosttykit.sh`
publishes a prebuilt under the correct name and refuses to upload one
that does not match the tree.

## v1.2.0

### Remote tabs

Mirror a tab from another running QuikTerm onto this one — real ghostty
locally (scrollback, copy-on-select, themes, link highlighting) with the
shell running on the peer. Splits, ratios, per-pane titles and colours
reproduce the peer tab's layout and stay in sync as either side edits it.

- **Add Remote Tab** (command palette, desktop only — deliberately absent
  from the palette a browser client can run) pairs a peer, name + origin
  in `peers.json` and the token in the Keychain, then lists its tabs to
  mirror or opens a new one there.
- One WebSocket per peer, streams `0...15` — 16 mirrored panes per peer.
- A mirror claims grid priority on its panes, so under the default
  `resize_policy = "hidden_only"` attaching one can reflow the panes of
  whoever is at the *peer's* desk, even with their panel visible.
  `local_wins` is how that person refuses; `remote_wins` makes it moot.
- Closing a mirrored tab detaches — it never touches the peer's shell.
- Mirrored tabs are invisible to this Mac's own remote clients, same
  reasoning as browser tabs: relaying a peer's shell onward would launder
  a credential nobody there authorised.
- Restored across relaunch, matched by the peer's tab id only; a tab the
  peer no longer has comes back as a visible dead mirror rather than a
  silent reattach to something else.
- Protocol additions: `rename`, `set-color`, `set-ratio`, and a string
  `gridPriority` field (value `"client"`) on `attach`. **A new field is
  additive; a new message type is not.** `gridPriority` really does
  degrade — `Codable` ignores a JSON key it does not declare, so an older
  peer reads the `attach` and simply does not grant priority. An
  unrecognised `type` is the opposite: it decodes as nothing, which the
  broker treats as a protocol error, answers `error{code:"protocol"}` and
  *closes the connection*. So the three verbs are gated behind capability
  advertisement instead — the peer names them in `hello.features`, and a
  mirror sends one only if its peer said it speaks it.
- A peer that advertises none of them (or sends no `features` at all,
  which is what a build older than the list does) is refused locally and
  out loud: the mirror's status strip says that Mac's QuikTerm is too old
  and to update it, and nothing goes on the wire. Before this, renaming a
  pane, recolouring one or dragging a divider on such a mirror made the
  peer hang up and the tab flap, with nothing on screen to explain it.

### Peer files

A mirrored tab's file browser, file opening, editing and drops all act on
the *peer's* filesystem rather than this Mac's. Bytes ride a reserved
binary channel (`0xF0`) alongside the pane streams — no pane stream can
ever take it, since ids are capped at 16 and both ends reject anything
above. Base64 inside JSON was the alternative and costs 33% on every byte:
43 MB of text for a 32 MB file, over the frame decoder's own limit before
chunking is even considered.

- **⌘⇧F on a mirrored tab browses the peer.** It used to list *this* Mac —
  the peer's cwd does not exist here, so it fell back to the local home and
  offered a tree the user cannot reach from the shell in front of them. The
  wire already carried `fs-list`/`fs-cd`/`fs-open` and the peer already
  answered them; nothing on this side ever sent one.
- **Opening a peer's file fetches it first.** Handing the peer's
  `/Users/me/notes.md` to this Mac's opener would open a *different* file of
  the same name and let the user edit it believing it was the peer's. The
  bytes come here instead, into a temp copy under the peer's name, with
  progress while they arrive and esc to cancel. Nothing partial is ever
  presented as complete: bytes land in a `.part` file and are renamed only
  once the count matches what `fs-begin` announced.
- **Saving that copy pushes the edit back — atomically, or not at all.** The
  peer stages incoming bytes in a dotfile *beside* the destination and
  installs them with a single `rename(2)`. Beside, not in a temp dir,
  because `rename` is only atomic within one filesystem, and a staging file
  on another volume would silently degrade into the truncating,
  interruptible copy this design exists to avoid. There is no instant at
  which the user's file is half a file.
- **The conflict rule is a SHA-256, not an mtime.** An mtime answers "was
  this touched", which is the wrong question — `touch` moves it without
  changing anything, and a one-second-resolution filesystem can hide a
  change that matters. The digest answers what is actually being asked: are
  these still the bytes the user was handed. It is checked twice, before
  staging and again immediately before the rename, because a transfer takes
  as long as it takes and the file may be edited at the peer's desk while it
  runs. A write with no expectation at all is refused outright.
- **The save watch is on the directory, not the file.** Almost every serious
  editor saves by writing a sibling and renaming it over the top — so a
  watch on the file's descriptor follows the inode and sits watching a
  deleted file forever, silently never pushing the user's second save.
- **Nothing is lost quietly.** Every ending that is not "it is on the peer"
  reports a sentence naming the local path, and leaves the local file where
  the editor still has it open. A conflict keeps both copies and says so. A
  failure keeps the watch so the next save retries, and a connection that
  returns pushes an edit that could not go while it was down. Quitting with
  an undelivered edit now warns first — outranking `confirm_quit`, which
  means "do not ask me every time", not "discard work" — and rescues the
  bytes to `~/Library/Application Support/QuikTerm/unsaved-peer-edits`.
- **Pasting an image or dropping a file into a mirrored pane transfers it**
  and types the *peer's* path. Before, the ssh remote-paste route keyed off
  a foreground pid a mirror deliberately reports as nil, so it typed THIS
  Mac's path into a shell on another machine — naming a file that either is
  not there or, worse, is a different one. This uses `fs-put`, not
  `fs-write`: `fs-write` refuses a destination that is not already there and
  does not hash to what the writer claims to be replacing, and a pasted
  screenshot has no such expectation, so accepting one would punch a
  create-hole through the single check protecting an existing file. Nothing
  is typed unless every transfer succeeded.
- **A transfer never starves the terminal.** At most 128 KB may be in flight
  before the receiver's `fs-ack`, so a keystroke's echo queues behind four
  chunks rather than behind a file. There is no timer — the acks are the
  clock, so a slow link slows the transfer down by itself instead of
  building a backlog. Files are capped at 32 MB; one that shrinks
  mid-transfer fails rather than completing short, a duplicate transfer id
  is refused rather than merged, and a dropped connection releases every
  open file handle.

### Fixes

- **Every pane socket now has a name no other live session can draw.**
  `PtySession` and `RemotePaneSession` named their unix socket from a single
  32-bit random draw, and both `unlink` that path before `bind` — which they
  must, since a crash leaves a stale socket behind. Two *live* sessions
  drawing the same number (roughly one run in 2¹⁶ once a run has opened 300
  panes) meant the second deleted the first's live socket. What the user saw
  was a pane whose relay could never reconnect, with no error anywhere.
- **The relay fd is never closed while a dispatch source is still registered
  on it.** `cancel()` is asynchronous and the read and write sources'
  unregistrations are not ordered against each other, so the read handler
  could close a descriptor the write source still held — leaving the kernel
  event machinery pointing at a number a later `socket()` has been handed.
  Reachable on the ordinary path, not only under stress.
- **Quitting actually reaches the peer, and takes its sockets with it.**
  Closing every mirror writes a `detach` per stream, but the sends are
  asynchronous twice over, so the process died with those frames still in
  the pipeline and the peer went on holding every stream and the shell
  behind it until TCP keepalive noticed, tens of seconds later. Shutdown now
  flushes every connection and *then* stops it, under one half-second
  deadline shared across all peers rather than one per peer.
- **`split` is gated on what the peer advertises**, like every other verb. It
  was the one client→peer verb sent unconditionally; a peer that cannot
  decode it answers `error{code:"protocol"}` and closes the socket, which the
  client reconnects and the tab flaps — silent, confusing, and triggered by
  ⌘D.
- **A mirror names its own directory when the browser opens.** ⌘⇧F sent
  `fs-list` with a nil path whenever the peer's shell had not yet emitted an
  OSC 7, which for a freshly attached mirror is always. A nil path is not
  "this tab's directory" — `fs-list` carries no tab id, so nil means "peer,
  pick one", and two mirrored tabs of the same peer both showed the peer's
  focused tab.
- **Temp trees from file transfers are bounded.** `quikterm-dropped/` had no
  sweep at all and only ever grew; its sibling `quikterm-peer-files/` was
  swept when a mirrored tab closed, so only a crash leaked one. Both are
  swept now by one rule, once at launch, before anything in the run can
  fetch or drop.

### Performance

- **Prompt events that changed nothing no longer run the pipeline.** Every
  prompt in every local shell emits an OSC title and an OSC 7 pwd, and a TUI
  with a titlestring re-emits the title per keystroke. Almost all carry the
  value the tab already holds, and each was costing a tab-bar
  teardown-and-rebuild, a session snapshot (one sysctl per pane) and a
  `sessions` frame encoded once per attached device.
- **The 5s save heartbeat no longer rewrites an unchanged session file.** An
  idle app was performing an atomic temp-file-and-rename (~17k a day) on the
  main thread to persist bytes identical to those already on disk.
- **The AI monitor checks a pane's `comm` against the shell list before
  fetching argv**, rather than after. The 1.5s tick was paying a
  `KERN_PROCARGS2` sysctl pair and a full argv decode for every pane to
  learn what `comm` had already said. Trade, noted at the method: a process
  whose `comm` is a shell never has its argv consulted.
- **A streamed binary frame is built in one allocation instead of three** —
  two intermediate copies per pty output chunk, on the hottest path in the
  app.
- **Socket reads reuse a per-session scratch buffer** instead of allocating
  and zeroing a fresh 64 KB per read — a malloc plus memset thousands of
  times a second under a build log, usually to hold a few dozen bytes.

### Upgrading

Nothing to do on this Mac. Remote tabs are opt-in — pairing a peer is a
deliberate act, and nothing listens until `[remote] enabled` is on.

**Both Macs need 1.2.0 to get more than a bare mirror.** v1.1.0's `hello`
carries no `features` field at all, and a peer that advertises nothing is
treated as supporting nothing — so against a 1.1.0 peer, `split`, renaming a
pane, recolouring one, dragging a divider and every file verb are refused.
Attaching, the pane streams and detaching still work, so the mirror itself
is usable.

That refusal is the deliberate part: gating on advertised features rather
than on a version number is what turns "too old" into a sentence you can
read — the mirror's status strip names it and tells you to update that Mac —
instead of the peer answering `error{code:"protocol"}`, closing the socket,
and leaving the tab flapping with nothing on screen to explain it.

## v1.1.0

The first release since `v1.0.10`, and a large one: 102 user-facing commits
across two new subsystems — a remote client you can reach from any browser
on your tailnet, and native browser tabs alongside your terminals.

### Remote access

Serve QuikTerm to a browser and drive your real session from an iPad, a
phone or another Mac. Off by default; turn it on under `[remote]`.

- One port serves the static client and the WebSocket bridge.
- Protocol v2, multi-stream: every pane of every tab attaches at once, and
  an unknown stream id is recoverable rather than fatal.
- The client mirrors the desktop rather than approximating it — tab strip
  with colours, split layout, pane title headers, and the slide-in edge.
- Command palette, file browser and help overlay in the client.
- A tmux-style **leader key** (`ctrl+b` by default) replaces chords the
  browser refuses to give up. Brackets move between panes, shifted
  brackets between tabs.
- `resize_policy` decides who owns the terminal size, so a phone attaching
  does not reflow the terminals on your desk.
- `hide_panel_on_attach` slides the desktop panel away when a client
  attaches.
- `serve_https_port` re-claims the `tailscale serve` mapping at launch.
- **Copy Remote URL** prefers the tailscale serve address — the one another
  device can actually reach — over the loopback bind.

### Browser tabs

A tab can now hold a web view instead of a shell, using the system WebKit.

- URL bar, back/forward, and a **refresh button**.
- Bookmarks, including bookmarks pointing at another QuikTerm's remote
  client. Peer tokens are split out of the URL and kept in the keychain,
  never in the bookmark file.
- Browser tabs survive a restart and round-trip through saved tabs.
- **Invisible to remote clients** by construction, and unaddressable from
  one — a remote cannot see, target, or splice a pane into a browser tab.
- Opening this QuikTerm's *own* remote URL is refused with an explanation
  rather than nesting the app inside itself; the refusal holds across
  redirects and at session restore.
- `quikterm browser <url>` and `quikterm browser --url` drive it from a
  script.

### Links

- `open_links_in_browser_tab` (default `false`) keeps clicked `http(s)`
  links inside QuikTerm in their own browser tab. An `[open_with]` entry
  for the scheme still wins.
- **⌘-click now works inside full-screen TUIs** — vim, tmux, Claude Code.
  Such programs enable mouse reporting and would otherwise take the click;
  QuikTerm reserves ⌘ for the terminal the way Terminal.app and iTerm2 do.
  This is a patch to the vendored ghostty, applied at build time from
  `patches/`.

### Everywhere else

- **⌘X / ⌘C / ⌘V / ⌘A now work app-wide** — the browser pane, the URL bar,
  the command palette, rename fields. Terminals are untouched and keep
  using ghostty's own clipboard bindings.
- Tabs display the chord that selects them (`⌘1`…`⌘9`).
- The command palette is a complete index of what the menu can do, with a
  test that keeps it that way.
- `quikterm panel show|hide|toggle|status` drives panel visibility
  headlessly.
- Help overlay, multi-pane rendering, responsive split layout, and per-tab
  colours and grouping.

### Notable fixes

- Copying the remote URL could mint and write a **new** token, silently
  unpairing every device. It now reads the token the running server
  verifies.
- Overlays never took focus, so their keystrokes went to the shell behind
  them.
- Attach now sizes the pty before replaying scrollback, and acks before
  replay, so a client renders its history immediately.
- Remote terminals fit the pane body rather than its padding, and dragging
  a divider refits the terminals it resized.
- Peer tokens are upserted rather than deleted-then-added, and `isToken`
  uses ASCII-only checks so Unicode digits cannot pose as a token.

### Upgrading

Nothing to do. Every new subsystem is off by default: `[remote] enabled`
and `open_links_in_browser_tab` are both `false`, and browser tabs only
exist once you open one.

If you previously bound something to `ctrl+b` inside a remote session, that
is now the leader key — change it with `[remote] leader_key`.
