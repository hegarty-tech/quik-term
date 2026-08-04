# Changelog

## Unreleased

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
