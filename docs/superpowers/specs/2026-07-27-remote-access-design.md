# Remote Access — Design

2026-07-27. Approved in brainstorming; supersedes nothing.

## Goal

Attach to a running QuikTerm's live tabs from another machine — full
interactivity, "everything I can do as if I was on the machine" — from a
browser on macOS or iOS. Reachability is assumed to come from a
Tailscale/VPN tailnet; QuikTerm adds lightweight auth, not a public
internet posture. The protocol must be clean enough that a native client
can be added later without rework.

Decisions made during brainstorming:

- **Core goal:** mirror the *same live sessions* (not just "a shell on
  that Mac"), with full control.
- **Client:** browser first; protocol designed for a native client later.
- **Network:** tailnet/VPN provides encryption + device identity;
  QuikTerm listens on a configured address with token auth.
- **Resize policy:** remote wins while attached (tmux-style); local grid
  restored on detach.
- **Architecture:** in-app mux (below). Rejected: patching vendored
  ghostty (permanent patch burden on the submodule); plain-text
  mirroring via `ghostty_surface_read_text` (no colors/TUI fidelity).

## Constraint that shaped the design

libghostty owns each pane's PTY internally and exposes no raw output
stream to the host app. Input injection exists (`ghostty_surface_key`,
`ghostty_surface_text`) and plain-text screen dumps exist
(`ghostty_surface_read_text`), but there is no byte-level output tap.
However, `ghostty_surface_config_s` accepts a custom `command` — which
lets QuikTerm interpose on the byte stream without touching vendor code.

## Architecture: SessionMux

A new **SessionMux** layer in QuikTermCore takes PTY ownership for every
pane. The mux is **always on** — one spawning path, no dual-mode code —
so any tab is attachable at any moment. The remote server is separately
gated by config and off by default.

Per pane:

1. SessionMux allocates a PTY pair (`openpty`) and spawns the user's
   login shell on the slave (pane working directory, normal env,
   `setsid` + `TIOCSCTTY`). The app keeps the master fd.
2. The ghostty surface is created with `command` set to a small bundled
   helper, **quikterm-relay**, with the session's Unix-socket path as an
   argument. The relay's stdin/stdout are ghostty's own PTY; it sets
   that tty raw and shuttles bytes between it and the app's socket
   (a trivially framed stream: data frames plus a winsize control
   frame).
   Ghostty therefore renders exactly the bytes the real shell produces:
   colors, OSC 7 pwd reports, shell integration, and mouse reporting
   all pass through unchanged.
3. The master fd is the single tap point. Output fans out to:
   (a) the relay socket → local ghostty rendering;
   (b) a per-session ring buffer (~1 MB) for attach replay;
   (c) any attached remote client.
   Input from the relay (local typing) or a remote client is written to
   the same master.
4. Resize. Ghostty resizing its PTY hits the relay as SIGWINCH; the
   relay forwards the new grid to the app as a control message. Policy:
   - No remote attached: real PTY tracks the local ghostty grid.
   - Remote attached: **remote wins** — real PTY is set to the remote
     client's grid (SIGWINCH makes full-screen apps reflow). Locally the
     app draws in the top-left region of the larger ghostty grid, as
     tmux does with a smaller client attached.
   - On detach: restore the last local grid.

### Knock-on changes

- `GhosttySurfaceView.foregroundProcessID` (powers ssh remote-paste and
  the pwd fallback) moves from `ghostty_surface_foreground_pid` to
  `tcgetpgrp()` on the session's master fd, exposed via SessionMux.
- Lifecycle: shell exits → app closes the session socket → relay exits
  → ghostty reports child-exited exactly as today. Conversely, if the
  relay dies, the shell keeps running and reopening the pane attaches a
  fresh relay to the surviving session.

## RemoteServer

Network.framework only — `NWListener` with `NWProtocolWebSocket` for the
terminal channel plus a minimal HTTP responder serving the static client
from app Resources. No third-party server dependency.

Config (`~/.config/quik-term/config.toml`):

    [remote]
    enabled = false        # off by default
    bind = "127.0.0.1"     # tailnet IP, or localhost + `tailscale serve`
    port = 7677

### Security

- On first enable, generate a random token into
  `~/.config/quik-term/remote-token` (mode 0600).
- Menu bar gains "Copy Remote URL" → `http://<bind>:<port>/#<token>`.
- Client presents the token in its first WebSocket message; three
  failures put the source IP in a cooldown. Failures are logged.
- Transport encryption/identity comes from the tailnet. `tailscale
  serve` on top yields real HTTPS and a stable `*.ts.net` URL (also
  unlocks the browser clipboard API). QuikTerm never listens beyond the
  configured bind address.

### Protocol (v1, versioned)

JSON control frames + binary data frames over one WebSocket; one
attached session per socket (the client's tab strip re-attaches on
switch). Targets use the existing `ControlNameResolver` semantics
(`build`, `t2`, `t2.1` …), matching the CLI.

Client → server: `auth {token}`, `list`, `attach {target, cols, rows}`,
`detach`, `resize {cols, rows}`, `input` (binary), `create-tab {cwd?}`,
`close-tab {target}`. Switching tabs remotely is just `attach` to a new
target (no separate select message, and it does not move the local app's
tab selection); after `create-tab`, the client attaches to the new
target from the pushed `sessions` update.

Multiple clients may attach to the same session; all receive output,
and the most recent `attach`/`resize` sets the grid (last writer wins).

Server → client: `sessions` (tab/pane tree: ids, names, colors, titles —
pushed on every change), `attached` (replay follows), `output` (binary),
`exited`, `error {code, message}`.

Attach sequence: send ring buffer, then apply remote-wins resize — the
SIGWINCH forces full-screen apps to redraw at the new grid, cleaning up
any replay artifacts.

## Web client

One static page in `Resources/remote/` (vendored xterm.js + fit addon,
~500 KB, no build system): xterm.js terminal, a tab strip mirroring
QuikTerm's tabs (names, colors, live updates), "+" for a new tab, and an
iOS accessory row (Esc / Tab / Ctrl / arrows). Copy-on-select to match
QuikTerm. Auto-reconnect with backoff, re-attaching to the same target.

## Scope

**In (v1):** full-fidelity attach to any tab/pane; live tab list;
create/close/switch tabs remotely; remote-wins resize with restore;
token auth; ring-buffer replay; `foregroundProcessID` migration.

**Out (v1):** creating splits remotely (attaching to existing panes
works); file browser / command palette / help overlay in the web client;
clipboard sync beyond xterm.js's native OSC 52 support; session
persistence past app quit; the native client (protocol-ready, built
later); non-tailnet public exposure.

## Error handling

- Relay death → ghostty child-exited UI as today; shell survives;
  reopening the pane re-attaches.
- Shell exit → session closes end-to-end; remote gets `exited`.
- Remote WebSocket closes (lock screen, network blip) → detach + local
  grid restore; client reconnects with backoff.
- Port bind failure → menu bar shows the error; app runs without remote.
- Backpressure: output always drains to ghostty and the ring buffer; a
  remote reader that falls too far behind is dropped with an error and
  re-attaches via replay. A slow remote can never block the PTY.

## Testing

- SessionMux unit tests (no ghostty): spawn `/bin/cat` or a script on a
  mux PTY; assert byte round-trip, ring-buffer contents, winsize policy
  transitions, `tcgetpgrp` reporting.
- Protocol codec: frame encode/decode tests.
- Integration: RemoteServer + in-process WebSocket client — auth, list,
  attach, type `echo hi`, assert output, resize, detach.
- Relay: pipe-based loopback test.
- Existing session-restore and remote-paste tests guard the mux
  migration.
- Manual pass on iOS Safari over the tailnet (touch scroll, accessory
  row, reconnect on lock/unlock).
