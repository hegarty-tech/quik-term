# QuikTerm Control CLI — Design

2026-07-23. Approved by Bill via brainstorming session.

## Purpose

Let external processes — primarily AI agents — control a running QuikTerm:
open tabs and panes, name them, type commands into shells, and read screen
contents back. Agents get a terminal they can drive the way a human does,
with plain CLI calls instead of accessibility hacks.

## Decisions made

- Full v1 operation set: structure (tabs/panes), naming, run, read.
- `run` ships with both models: fire-and-forget and `--wait`.
- Control endpoint is **on by default** — Unix socket, 0600, same user
  only. No new config keys in v1. (Any same-user process can already
  execute commands, so this adds no new privilege.)
- Mechanism: Unix domain socket + JSON protocol + bundled CLI
  (approach A; AppleScript and URL-scheme approaches rejected — TCC
  prompts and no-response semantics respectively).

## Architecture

Three components; nearly all logic sits behind a facade so it tests
without a running app.

1. **`ControlServer`** (QuikTermCore) — socket lifecycle only. Creates
   `~/Library/Application Support/QuikTerm/control.sock` at startup
   (removing a stale file first), enforces 0600, accepts connections,
   reads one newline-terminated JSON request per connection, hops to the
   main thread, hands the decoded request to the router, writes the JSON
   response, closes. No interpretation.
2. **`ControlRouter`** (QuikTermCore, pure) —
   `(ControlRequest, AppFacade) → ControlResponse`. All command behavior,
   validation, and errors live here. **`AppFacade`** is a protocol
   exposing exactly: list tabs/panes, new tab, split, focus, close,
   rename pane, retitle tab, send text, read text, pane-busy state.
   Implemented by AppDelegate/TabManager in the app; by a fake in tests.
3. **`quikterm` CLI** (new SwiftPM executable target, shipped at
   `QuikTerm.app/Contents/MacOS/quikterm`) — parses argv, sends one
   request, prints the response. Human-readable by default, `--json` for
   agents. Exit 0 success, 1 error, 2 wait-timeout. No business logic.
   Discoverability: menu-bar "Install CLI…" item symlinks it into
   `/usr/local/bin`; README documents the manual `ln -s`.

Threading: all TabManager/AppKit access happens on the main thread; the
server marshals requests there and returns responses asynchronously (only
`run --wait` actually takes time).

## Addressing

tmux-style stable handles, assigned once per app run, never reused:
panes `%1, %2, …`; tabs `@1, @2, …`. `list` shows ids alongside
position/title so handles survive reordering and closures. Pane argument
omitted ⇒ focused pane.

## Commands

```
quikterm list [--json]                 tree: tabs (@id, position, title, active)
                                         → panes (%id, name, pwd, busy, focused, size)
quikterm new-tab [--title T] [--cwd D] prints new @tab and %pane ids
quikterm split [%pane] right|down [--name N]   prints new %pane id
quikterm focus <@tab|%pane>
quikterm close <@tab|%pane>            closing the last pane closes its tab
quikterm name [%pane] <text>           pane title-strip name (persists like UI rename)
quikterm title <@tab> <text>           tab display name (saved-tab naming mechanism)
quikterm run [%pane] <command> [--wait] [--timeout SECS]
quikterm read [%pane] [--history N]    visible screen; --history N adds scrollback rows
quikterm ping                          liveness + app version
```

### run semantics

Types the command plus return into the pane's shell — the same path
palette commands use, including the existing idle-shell guard: if the
pane's foreground process is not an idle shell, respond `pane_busy`
(exit 1) rather than typing into vim/ssh/etc. With `--wait` (default
timeout 30 s): after sending, watch the pane via the existing
foreground-process + CPU-quiet detection; when idle, respond with the
pane's visible screen text. On timeout: `wait_timeout`, exit 2, current
screen text included, command left running.

### read semantics

Visible screen via `ghostty_surface_read_text`. `--history N` extends
into scrollback **if** the selection API supports arbitrary ranges —
confirm during planning; if not, `--history` is dropped from v1 rather
than blocking it.

## Protocol

Connection-per-request; newline-delimited JSON.

```
→ {"v":1,"cmd":"run","args":{"pane":"%2","text":"make test","wait":true,"timeout":30}}
← {"ok":true,"data":{…}}
← {"ok":false,"code":"pane_not_found","error":"no pane %2"}
```

`v` is checked first; unknown versions get a clear `bad_request`.

Error codes (stable, agents branch on them): `bad_request`, `not_found`
(unknown or closed-mid-request id, including mid-wait), `pane_busy`,
`wait_timeout`. CLI-side connect failure ⇒ stderr "QuikTerm isn't
running (or is an old version)", exit 1. If two app instances run, the
newest owns the socket — documented, not defended.

## Testing

- **ControlRouter + fake AppFacade** (bulk): every command happy path and
  error path — busy-pane refusal, id resolution after reorder,
  focused-pane defaulting, wait timeout via fake clock.
- **Codec**: round-trips, malformed JSON ⇒ `bad_request`, unknown `v`.
- **ControlServer socket test**: real socket in temp dir + fake facade;
  connect, ping/list, assert reply and 0600 perms (validity guard: wrong
  perms must fail).
- **CLI parsing**: argv → request mapping; `--json` vs human output.
- `--wait` idle detection reuses already-tested foreground/CPU-quiet
  code.

## Out of scope (v1)

- Auth beyond socket file permissions.
- Streaming/subscription APIs (watch a pane for changes).
- Controlling panel visibility/hotkey, config reload, saved-tab CRUD —
  all possible later over the same protocol.
- Windows/Linux anything.
