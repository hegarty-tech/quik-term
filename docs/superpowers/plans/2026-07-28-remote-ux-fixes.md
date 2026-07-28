# Remote UX Fixes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task.

**Goal:** Fix four problems reported after living with the remote UI: attaching remotely reflows the desk terminals; the client's shortcuts steal terminal keys; the tab strip is horizontal even when the desktop's is vertical; and split panes have no headers remotely.

**Architecture:** Two independent tracks. Swift adds a resize policy and ships panel-edge/visibility facts to the client. The JS client replaces chorded shortcuts with a tmux-style leader key, mirrors the desktop's tab orientation, and renders pane headers.

## Global Constraints

- No new SPM dependencies; no bundler for the client.
- Swift tests XCTest in `Tests/QuikTermTests`; client tests `node --test 'Tests/client/*.test.js'`.
- Serial `swift test` is the suite command (`--parallel` reports zero tests on this setup — do not switch it).
- Run `graphify update .` after each commit.
- Protocol stays **v2**; all additions are optional fields so an older client still works.
- Existing invariants must survive: `attached` ack precedes replay; `ReplayGate` holds its lock across both sends; backpressure per-connection; unknown stream ids are non-fatal (only duplicate/out-of-range close).
- **Do not launch or rebuild the app** while the user's instance is running — check `pgrep -f "MacOS/QuikTerm$"` and stop if present. Use `QUIKTERM_HOME=/tmp/qtdbg` (short path — the control socket has ~53 bytes of budget) for any instance you start yourself.

---

### Task 1: `resize_policy` config

**Files:** `Sources/QuikTermCore/Config/QuikConfig.swift`; `Tests/QuikTermTests/QuikConfigTests.swift`

Add to `RemoteConfig`:

```swift
public enum ResizePolicy: String, Equatable {
    case hiddenOnly = "hidden_only"   // default
    case localWins  = "local_wins"
    case remoteWins = "remote_wins"
}
public var resizePolicy: ResizePolicy = .hiddenOnly
public var leaderKey: String = "ctrl+b"
```

Parse `resize_policy` and `leader_key` from the `[remote]` table; an unrecognised policy throws `ConfigError.invalidValue`. Emit both in `tomlString()` only when non-default (the menu rewrite must not freeze defaults into a user's file — same rule the existing keys follow).

- [ ] Tests first: each policy value parses; unknown value throws; defaults are `hidden_only`/`ctrl+b`; defaults absent from `tomlString()`; a non-default round-trips.
- [ ] Red → implement → green (`swift test --filter QuikConfigTests`), full suite, commit `feat: remote resize_policy and leader_key config`.

---

### Task 2: Enforce the resize policy

**Files:** `Sources/QuikTermCore/Mux/PtySession.swift`; `Sources/QuikTermCore/Remote/RemoteBroker.swift`; `Sources/QuikTermCore/App/AppDelegate.swift`; `Sources/QuikTermCore/Remote/RemoteServer.swift`; tests in `Tests/QuikTermTests/`

The remote grid is currently applied unconditionally. Gate it:

- `PtySession` gains `remoteGridSuppressed: Bool` (queue-confined, default false). `applyEffectiveGrid()` uses `remoteGrid` only when it is set **and** not suppressed; otherwise `localGrid`. Setting or clearing suppression re-applies immediately, so the pty snaps back the moment the panel appears.
- `RemoteBroker` gains `setRemoteGridSuppressed(_:)` which fans out to every session it has attached (main thread, then each session's own queue).
- `AppDelegate` calls it on panel show/hide. Find the existing show/hide path (`PanelController` toggle and the auto-hide/focus-loss path) and notify from the single point both funnel through — do not sprinkle calls.
- Policy mapping: `.hiddenOnly` → suppressed while the panel is **visible**; `.localWins` → always suppressed; `.remoteWins` → never suppressed (today's behaviour).

Read the policy once at server start and on config reload, alongside `startRemoteServerIfEnabled`.

- [ ] Tests: `PtySession` applies local grid while suppressed and the remote grid when unsuppressed, and re-applies on each transition; broker fans out to several attached sessions; each policy maps to the right suppression for visible/hidden. Use the existing injected-`main` pattern in `RemoteBrokerTests`.
- [ ] Red → implement → green, full suite, commit `feat: resize policy keeps the desk terminals stable`.

---

### Task 3: Ship edge, pane titles and leader key to the client

**Files:** `Sources/QuikTermControl/ControlProtocol.swift`; `Sources/QuikTermCore/Control/AppControlFacade.swift`; `Sources/QuikTermCore/Remote/RemoteMessages.swift`; `Sources/QuikTermCore/Remote/RemoteBroker.swift`; tests

- `hello` gains `leaderKey: String` so the client uses the configured prefix.
- `sessions` gains a top-level `edge: String` (`top`/`bottom`/`left`/`right`) from `QuikConfig.edge`, so the client can place its strip the way the desktop does. Add it as an optional field on the sessions message, not on `TabInfo`.
- `PaneInfo.title` already exists; confirm `AppControlFacade` populates it for every pane (it currently reads `PaneContainer.customTitle`, which is nil unless the user named the pane). Also populate a `pwdLabel`-style fallback the client can show when there's no custom title — reuse whatever the desktop's `PaneTitleBar` displays so the two agree. If the desktop derives it, extract that derivation into one shared helper rather than duplicating the rule.

- [ ] Tests: `hello` carries the configured leader key; `sessions` carries the configured edge; pane title falls back exactly as the desktop's title bar does.
- [ ] Red → implement → green, full suite, commit `feat: send edge, pane titles and leader key to remote clients`.

---

### Task 4: Leader-key shortcuts

**Files:** `Resources/remote/shortcuts.js`, `help.js`, `app.js`; `Tests/client/shortcuts.test.js`, `help.test.js`

Replace every `ctrl+shift+…` binding with a tmux-style leader: press the leader (from `hello.leaderKey`, default `ctrl+b`), then one key.

- `c` new tab · `x` close pane/tab · `1`…`9` tab N · `n`/`p` next/previous tab · `o` next pane · `,` palette · `f` file browser · `?` help.
- **Only the leader is ever intercepted.** Every other keystroke, including the leader's own sequence when it doesn't match a binding, goes to the terminal. Pressing the leader twice sends a literal leader through to the shell (tmux's rule) — that is how the user types `ctrl+b` in their own shell.
- The pending-leader state times out (~2s) and is cleared on blur, so a stray leader press can't swallow the next real keystroke.
- The help overlay is generated from the same table, and now shows `leader then <key>`, naming the actual configured leader.
- The iOS accessory row keeps its direct buttons for palette/files/help — a leader chord is impractical on a phone keyboard.

- [ ] Tests: leader then `,` opens the palette; leader twice emits a literal leader to the terminal; an unmatched key after the leader passes through untouched *and* clears pending state; the timeout clears pending; a non-leader keystroke is never intercepted; help rows match the binding table.
- [ ] Red → implement → green (`node --test 'Tests/client/*.test.js'`, `node --check`), commit `feat: tmux-style leader key replaces conflicting chords`.

---

### Task 5: Vertical tab strip and pane headers

**Files:** `Resources/remote/tabstrip.js`, `layout.js`, `app.js`, `index.html`; `Tests/client/tabstrip.test.js`, `layout.test.js`

- **Orientation:** when `sessions.edge` is `left` or `right`, the tab strip renders vertically on the side opposite the edge — mirroring the desktop, where the strip sits opposite the slide-in edge. `top`/`bottom` keep today's horizontal strip on the opposite side. Below the 700px breakpoint always fall back to the horizontal strip; a vertical strip on a phone wastes the width that matters.
- **Pane headers:** when a tab has more than one pane, each pane renders a header strip showing its title (custom name, else the desktop's fallback), matching the desktop's `PaneTitleBar`. The focused pane's header is visually distinct. Headers are part of the pane box, so `layoutToBoxes` must account for their height when estimating cols/rows.
- Single-pane tabs show no header, exactly like the desktop.

- [ ] Tests: `buildTabModel`/render places the strip per edge and falls back horizontal when narrow; a two-pane tab yields a header per pane with the right titles and exactly one marked focused; a one-pane tab yields none; box height accounts for the header.
- [ ] Red → implement → green, commit `feat: vertical tab strip and pane headers to match the desktop`.

---

### Task 6: Docs and end-to-end

**Files:** `README.md`, `scripts/remote-e2e.py`

- README: document `resize_policy` (all three values, why `hidden_only` is the default) and `leader_key`; replace the `ctrl+shift` table with the leader bindings; note the strip follows `edge`.
- E2E: assert `hello` carries a leader key and `sessions` carries an edge; assert the resize policy is honoured — attach with the panel hidden and confirm the pty takes the remote grid, then simulate the visible case and confirm it reverts. Drive panel visibility through the control CLI if it exposes it; if it does not, exercise `setRemoteGridSuppressed` at the Swift layer instead and say so.
- [ ] Full Swift suite + client tests + `python3 scripts/remote-e2e.py`; paste all summaries. Commit `docs: remote resize policy and leader-key bindings`.
