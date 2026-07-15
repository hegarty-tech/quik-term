# SSH Remote Paste — Design

**Date:** 2026-07-14
**Status:** Approved

## Problem

Pasting an image or drag-dropping a file into a QuikTerm surface types a
**local** file path (see `ClipboardPaste.swift`). When the surface is running
`ssh`, that path reaches the remote program (e.g. Claude Code on a remote
machine) but points at a file that only exists on the Mac, so the remote tool
cannot read it. A terminal can only send text over the pty — there is no
in-band way to deliver file bytes to the remote.

## Goal

When the terminal's foreground process is `ssh`, transfer the pasted/dropped
content to the remote host out-of-band (scp) and paste the **remote** path
instead of the local one. Everything else keeps today's behavior.

## Decisions (from brainstorming)

- **Auth model — auto-setup ControlMaster:** QuikTerm manages its own SSH
  control socket for transfers (`ControlMaster=auto`, private `ControlPath`,
  `ControlPersist=10m`). First transfer to a host authenticates — silently
  via key/agent, or via a native macOS password dialog through an
  `SSH_ASKPASS` helper. Subsequent pastes to that host reuse the live master
  and are near-instant. QuikTerm cannot retrofit multiplexing onto the user's
  already-running ssh session; it only manages its own.
- **Scope — everything:** clipboard images, dragged files, and dragged
  folders (recursive) are all transferred when ssh is detected.
- **Ordering:** nothing is typed into the terminal until the transfer
  completes. Large transfers show a progress notification.
- **Failure UX:** any failure (unreachable host, auth declined, scp error)
  falls back to today's local-path paste plus a user notification
  ("Couldn't copy to remote: …").

## Architecture

Three units, integrated at the existing `ClipboardPaste` choke point.

### 1. `SSHSession` (new, detection)

Given a surface's foreground pid (`surfaceView.foregroundProcessID`), walk
the ancestor chain — same walk as `AIProcess.aiCLI(startingAt:matching:)` —
looking for a process whose comm is `ssh`. When found, parse its argv
(`ForegroundCommand.argv(of:)`) into:

```swift
struct SSHDestination: Equatable {
    var destination: String   // [user@]host or config alias, first non-option arg
    var port: String?         // -p value
    var login: String?        // -l value
}
```

Parsing rules:

- Skip option flags and their values (ssh's option list with arguments:
  `-b -c -D -E -e -F -I -i -J -L -l -m -O -o -p -Q -R -S -W -w`); the first
  remaining argument is the destination. Anything after it is the remote
  command — if a remote command is present, still treat it as a session
  (scp goes to the same host).
- Config aliases pass through untouched — scp reads the same `~/.ssh/config`.
- Pure function over `[String]` argv → unit-testable without processes.

### 2. `RemoteTransfer` (new, transfer)

Given local paths + an `SSHDestination`, produce remote paths:

1. Build a per-paste remote directory: `/tmp/quikterm-<uuid>/`.
2. Run OpenSSH:
   `scp -r -o ControlMaster=auto -o ControlPath=<socket> -o ControlPersist=10m
   [-P port] <locals> <dest>:/tmp/quikterm-<uuid>/`
   (directory created via a preliminary `ssh <dest> mkdir -p …` over the same
   control socket). `ControlPath` uses `%C` hashing under
   `~/Library/Application Support/QuikTerm/ssh/` to stay short enough for a
   unix socket.
3. First attempt runs with `BatchMode=yes` (never blocks). On auth failure,
   retry once with the `SSH_ASKPASS` helper (`SSH_ASKPASS_REQUIRE=force`),
   which shows a native password dialog.
4. Return `<remote-dir>/<original-basename>` for each input — original
   filenames are preserved so the remote tool sees `report.pdf`, not a UUID.
5. Async with a completion; posts a progress notification when a transfer
   runs longer than 2 seconds, updated on completion.

`SSH_ASKPASS` helper: a tiny executable bundled with QuikTerm that shows an
`NSAlert`-style secure text field and prints the password to stdout.

### 3. `ClipboardPaste` integration

`pasteText(from:)` resolves items exactly as today (file URL → materialized
image → text). New final step, only when `SSHSession` detects ssh on the
target surface:

- Collect the resolved local paths (file URLs and materialized image temp
  PNGs). Plain-text items are untouched.
- Hand them to `RemoteTransfer`; on success substitute each local path with
  its shell-escaped remote path and inject the joined string.
- On any failure: inject the original local-path string (today's behavior)
  and post the failure notification.

Because transfer is async, the paste callback becomes async for the ssh case;
the non-ssh path stays synchronous and unchanged.

## Error handling

| Failure | Behavior |
|---|---|
| argv parse can't find destination | treat as non-ssh; paste local path |
| `mkdir`/`scp` non-zero (BatchMode) | one askpass retry, then fallback + notification |
| user cancels password dialog | fallback + notification |
| transfer succeeds partially (multi-item) | treat as failure; fallback for all items |

## Testing

- `SSHDestination.parse(argv:)` — flags with values, aliases, `user@host`,
  `-p`, remote-command trailing args, pathological cases. Pure unit tests.
- Remote-path assembly (basename preservation, shell escaping) — pure.
- `ClipboardPaste` ssh branch with an injected fake transfer (success,
  failure, cancel) asserting substitution vs fallback.
- Detection walk with injected process-info, mirroring existing
  `AIProcess` test style.
- Manual end-to-end: ssh to a real host, paste screenshot into remote
  Claude Code.

## Out of scope

- Retrofitting multiplexing onto the user's own ssh sessions (documented
  `~/.ssh/config` guidance may ship in README instead).
- Remote cleanup of `/tmp/quikterm-*` (remote OS tmp reaping handles it).
- tmux-on-the-local-side detection (foreground pid is the tmux client; ssh
  lives under the tmux server's tree — future work).
- Non-OpenSSH clients (mosh, et).
