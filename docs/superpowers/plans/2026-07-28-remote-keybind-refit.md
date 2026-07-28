# Remote Keybind Refit + Remote Splits Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development.

**Goal:** Rebind the remote leader keys to QuikTerm's own mnemonics (user request), and add remote split creation.

## Global Constraints
- Serial `swift test` only (`--parallel` runs zero tests here). Client: `node --test 'Tests/client/*.test.js'` + `make check-client`.
- Protocol stays v2; additions optional. Unknown-stream rule: `split` on an unknown stream is **non-fatal** (`error{code:"not_found"}`), matching detach/resize/input recoverability.
- Do NOT launch/rebuild the app if `pgrep -f "MacOS/QuikTerm$"` shows it running; use `QUIKTERM_HOME=/tmp/qtkb` (short path) for any scratch instance.
- Help overlay stays generated from the shortcuts table — bindings and help cannot drift.

### Task 1 (Swift): `split` protocol message
**Files:** `Sources/QuikTermCore/Remote/RemoteMessages.swift`, `RemoteBroker.swift`; tests.
- `RemoteClientMessage.split(streamId: UInt8, sideBySide: Bool)` → broker resolves the stream's pane target, calls the existing `facade.split(pane:sideBySide:name:)` (already used by the CLI), then `broadcastSessions()`. Failure → `error{code:"not_found"}`, connection survives. Unknown stream → same, non-fatal.
- Tests: split reaches the facade with the right pane and orientation; sessions broadcast follows; unknown stream answers not_found and the connection stays usable.

### Task 2 (client): rebind + split keys
**Files:** `Resources/remote/shortcuts.js`, `panes.js` or `app.js` as fits, help via the table; tests.
- Primary bindings: `t` new tab · `p` palette · `[` prev tab · `]` next tab · `d` split right · `D` (shift+d) split down · unchanged: `x` close, `1`–`9`, `o` next pane, `f` files, `?` help.
- Silent aliases kept (absent from help): `c` new tab, `,` palette, `n` next tab. `p`-as-previous is REMOVED (now palette).
- Split sends the Task 1 message with the focused pane's stream id; the new pane arrives via the `sessions` push.
- Tests: each new binding dispatches the right action; aliases work; help lists primaries only; `d` vs `D` distinguishes shift; split emits the right message shape.

### Task 3: docs + verify
- README binding table update; e2e: attach, `split` a pane, assert `sessions` gains a pane and the new pane echoes independently.
- Full suites; live check optional if a scratch instance is warranted.
