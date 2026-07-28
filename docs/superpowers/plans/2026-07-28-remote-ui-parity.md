# Remote UI Parity Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Desktop-parity browser client for QuikTerm remote access — real splits, tab colours and names, command palette, file browser, help overlay — per `docs/superpowers/specs/2026-07-28-remote-ui-parity-design.md`.

**Architecture:** Protocol v2 multiplexes several panes over the existing single WebSocket via a one-byte stream-id prefix on binary frames. The `sessions` payload gains colour, pane titles, and a split-layout tree. Two new JSON APIs (palette, filesystem) ride the same socket. The client becomes native ES modules — no bundler, no npm.

**Tech Stack:** Swift 5.9 / macOS 14+ (Network, CryptoKit), XCTest, vendored xterm.js, native ES modules, `node --test` for DOM-free client units.

## Global Constraints

- No new SPM dependencies; no npm/bundler for the client.
- Swift tests are XCTest in `Tests/QuikTermTests`; run `swift test --filter <Class>` per task and the full suite before each commit, pasting the summary lines.
- After each commit run `graphify update .` (project rule).
- Protocol version is **2**; `hello {version: 2}`. Binary frames carry a **one-byte unsigned stream-id prefix in both directions**; remaining bytes are terminal data.
- Stream ids are per-connection, `0...15`. Duplicate, unknown, or out-of-range → `error {code:"protocol"}` + close.
- `TabColor` raw values: `red, orange, yellow, green, teal, blue, purple, pink`.
- Backpressure stays **per connection** (existing 8 MB lagging cap), not per stream.
- Grid clamp stays 1…1000 per axis.
- The existing per-session bookkeeping in `RemoteBroker` (writer ownership, grid handoff, exit fan-out, `ReplayGate`) keys on session identity and must keep working unchanged across multiple streams.
- Client files stay copied verbatim by `make app`; every module must pass `node --check`.
- Responsive breakpoint: **700px** viewport width.
- Existing behaviour must not regress: full suite green, `scripts/remote-e2e.py` passing.

---

### Task 1: Protocol v2 message types

**Files:**
- Modify: `Sources/QuikTermCore/Remote/RemoteMessages.swift`
- Test: `Tests/QuikTermTests/RemoteMessagesTests.swift`

**Interfaces produced** (consumed by Tasks 2, 3, 5, 6):

```swift
enum RemoteClientMessage: Equatable {
    case auth(token: String)
    case list
    case attach(target: String?, streamId: UInt8, cols: UInt16, rows: UInt16)
    case detach(streamId: UInt8)
    case resize(streamId: UInt8, cols: UInt16, rows: UInt16)
    case createTab(cwd: String?)
    case closeTab(target: String)
    case paletteList
    case paletteRun(kind: String, id: String?, streamId: UInt8?, name: String?)
    case fsList(path: String?)
    case fsCd(streamId: UInt8, path: String)
    case fsOpen(path: String)
}

enum RemoteServerMessage {
    case hello(version: Int)          // 2
    case authed
    case sessions([TabInfo])
    case attached(target: String, streamId: UInt8)
    case exited(streamId: UInt8)
    case palette(PalettePayload)
    case fsListing(FsListing)
    case error(code: String, message: String)
}
```

Add `PalettePayload` and `FsListing` as `Encodable` structs in this file:

```swift
struct PaletteEntryInfo: Encodable, Equatable {
    var id: String; var name: String; var detail: String
    var color: String?      // saved tabs only
}
struct PalettePayload: Encodable, Equatable {
    var commands: [PaletteEntryInfo]
    var savedTabs: [PaletteEntryInfo]
    var actions: [PaletteEntryInfo]
}
struct FsEntry: Encodable, Equatable { var name: String; var dir: Bool }
struct FsListing: Encodable, Equatable {
    var path: String; var parent: String?; var entries: [FsEntry]
}
```

Keep the existing grid clamp (1…1000) applied to `attach`/`resize`. Decode must return nil (never trap) on a missing `streamId`, and reject `streamId > 15` by returning nil so the caller can raise a protocol error.

- [ ] **Step 1: Write failing tests** — extend `RemoteMessagesTests` with: attach/detach/resize decode carrying `streamId`; `streamId: 16` decodes to nil; missing `streamId` decodes to nil; `hello` encodes version 2; `attached`/`exited` encode `streamId`; palette and fs message decode; `palette`/`fsListing` encode shape (sorted keys).
- [ ] **Step 2: Run** `swift test --filter RemoteMessagesTests` — expect compile failure.
- [ ] **Step 3: Implement** the enum changes and payload structs.
- [ ] **Step 4: Run** `swift test --filter RemoteMessagesTests` — expect pass.
- [ ] **Step 5: Full suite**, paste summary lines. Many call sites in `RemoteBroker` will now fail to compile — that is expected and is Task 3's job; if the suite cannot build, note it and hand the compile errors to Task 3 rather than fixing them here. **Commit only when the tree builds** — if it does not, merge Tasks 1–3 into a single commit at the end of Task 3.
- [ ] **Step 6: Commit** `feat: protocol v2 message types with stream ids`, then `graphify update .`.

---

### Task 2: Stream-prefixed binary framing

**Files:**
- Modify: `Sources/QuikTermCore/Remote/RemoteServer.swift`
- Test: `Tests/QuikTermTests/RemoteServerTests.swift`

**Interfaces produced:** `RemoteBroker.Connection.handleBinary(streamId:_:)` is called with the prefix stripped; `sendBinary` gains a `streamId` parameter and prepends it.

- [ ] **Step 1: Write failing tests** — a raw-socket client attaches two panes on streams 0 and 1, writes `echo A\n` prefixed with 0 and `echo B\n` prefixed with 1, and asserts each pane's echo returns on its own stream id. Also: an inbound binary frame with an empty payload (no prefix byte) is a protocol error that closes the connection.
- [ ] **Step 2: Run** `swift test --filter RemoteServerTests` — expect failure.
- [ ] **Step 3: Implement.** In `handleFrame`'s `.binary` case, require `payload.count >= 1`, take `payload[0]` as the stream id and pass `payload.dropFirst()` onward; an empty payload sends `error{code:"protocol"}` and closes. In the broker's `sendBinary` callback, prepend the stream's id before `WebSocketCodec.encodeFrame(.binary, …)`. Keep the outstanding-bytes accounting counting the full frame including the prefix.
- [ ] **Step 4: Run** the filter — expect pass.
- [ ] **Step 5: Full suite**, paste summary lines.
- [ ] **Step 6: Commit** `feat: stream-id prefixed binary frames`, then `graphify update .`.

---

### Task 3: Broker multi-stream attach

**Files:**
- Modify: `Sources/QuikTermCore/Remote/RemoteBroker.swift`
- Test: `Tests/QuikTermTests/RemoteBrokerTests.swift`

**Interfaces produced:** `Connection` holds `streams: [UInt8: Stream]` where

```swift
private struct Stream {
    let session: PtySession
    let sinkID: UUID
    let gate: ReplayGate
    var cols: UInt16
    var rows: UInt16
}
```

Rules:
- `attach` with an already-live `streamId` on this connection → `error{code:"protocol"}` + close (the client must `detach` first).
- `attach` beyond 16 live streams → `error{code:"protocol"}` + close.
- `detach`/`resize`/binary input for an unknown `streamId` → `error{code:"protocol"}` + close.
- `closed()` detaches **every** stream (restoring each session's local grid through the existing writer-ownership path).
- Session exit notifies only the stream(s) bound to that session, with `exited{streamId}`; the same session attached on two connections still fans out per the existing `sessionExited` path.
- The same session MAY be attached twice on one connection only via different stream ids; writer ownership remains per-connection as today (the most recent attach/resize wins).

- [ ] **Step 1: Write failing tests** — attach three streams on one connection and assert each receives only its own session's output; duplicate stream id closes with a protocol error; stream 16 closes; detach of one stream leaves the others live; `closed()` restores all local grids; a session exiting emits `exited` with the right `streamId` only.
- [ ] **Step 2: Run** `swift test --filter RemoteBrokerTests` — expect failure.
- [ ] **Step 3: Implement.** Generalise the single-attach fields into the `streams` dictionary. Preserve `ReplayGate` semantics **per stream** (each attach gets its own gate; the ack still precedes the replay, per `d3a2ecf`). Keep `attachments`/`lastAttacher` bookkeeping keyed by session as-is.
- [ ] **Step 4: Run** the filter three times — expect pass each time.
- [ ] **Step 5: Full suite**, paste summary lines.
- [ ] **Step 6: Commit** `feat: multi-stream attach in the remote broker`, then `graphify update .`.

---

### Task 4: Richer sessions payload

**Files:**
- Modify: `Sources/QuikTermControl/ControlProtocol.swift` (add fields)
- Modify: `Sources/QuikTermCore/Control/AppControlFacade.swift`
- Modify: `Sources/QuikTermCore/Control/AppFacade.swift` (protocol)
- Test: `Tests/QuikTermTests/RemoteSessionsPayloadTests.swift` (new)

**Interfaces produced:**

```swift
// ControlProtocol.swift — additive, all optional so the CLI is unaffected
public struct PaneInfo { … existing …; public var title: String? }
public struct TabInfo  { … existing …; public var color: String?
                                       public var layout: LayoutNode? }
public indirect enum LayoutNode: Codable, Equatable {
    case leaf(pane: String)
    case split(sideBySide: Bool, ratio: Double, first: LayoutNode, second: LayoutNode)
}
```

`AppControlFacade.listTabs()` fills `color` from `Tab.color?.rawValue`, `title` from `(pane as? PaneContainer)?.customTitle`, and `layout` by walking the live view tree: a `PaneSplitView` becomes `.split(sideBySide: split.isVertical, ratio: dividerPosition / totalExtent, …)`, a leaf becomes `.leaf(pane: paneIDs.id(for: view))`. Guard `totalExtent > 0` (fall back to 0.5).

Encode `LayoutNode` with an explicit single-key container (`{"leaf":{…}}` / `{"split":{…}}`) so the JS side is trivial — do **not** rely on Swift's default enum encoding.

- [ ] **Step 1: Write failing tests** — build a `TabManager` with a nested split (side-by-side containing a stacked split), assert the emitted `LayoutNode` tree shape, ratios within 0.01, leaf pane ids matching `listTabs()`; assert colour and custom pane title round-trip; assert a single-pane tab yields `.leaf`.
- [ ] **Step 2: Run** `swift test --filter RemoteSessionsPayloadTests` — expect failure.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the filter — expect pass.
- [ ] **Step 5: Full suite** (the CLI's `list` output gains optional fields — confirm `ControlRouterTests` and CLI golden output still pass), paste summary lines.
- [ ] **Step 6: Commit** `feat: colours, pane titles and split layout in sessions`, then `graphify update .`.

---

### Task 5: Palette API

**Files:**
- Modify: `Sources/QuikTermCore/Control/AppFacade.swift`, `AppControlFacade.swift`
- Modify: `Sources/QuikTermCore/Remote/RemoteBroker.swift`
- Test: `Tests/QuikTermTests/RemotePaletteTests.swift` (new)

**Interfaces produced** (added to `AppFacade`):

```swift
func paletteEntries() -> PalettePayload
func runPaletteCommand(id: String, pane: String?) -> ControlFailure?
func openSavedTab(id: String) -> ControlFailure?
func saveCurrentTab(name: String) -> ControlFailure?
func runPaletteAction(id: String) -> ControlFailure?   // v1: "reload-config" only
```

`paletteEntries()` reads the existing `CommandStore`/`SavedTabStore` instances already held by `AppDelegate` (thread them into `AppControlFacade`'s init — do not construct new stores). Saved-tab `detail` is the existing palette's directory summary; `color` is `SavedTab.color`.

Broker: `.paletteList` → `send(.palette(facade.paletteEntries()))`; `.paletteRun` dispatches by `kind`, mapping `streamId` → that stream's pane id for `kind:"command"`. Unknown kind or id → `error{code:"not_found"}`. All facade calls happen on the existing main hop.

- [ ] **Step 1: Write failing tests** — a fake facade returning two commands, one saved tab and one action; assert `palette-list` returns all three groups; `palette-run` of each kind reaches the right facade method with the right arguments; `command` with a `streamId` targets that stream's pane; unknown id → `not_found`; destructive actions (`quit`, `hide`, `edit-config`) are absent from `paletteEntries()`.
- [ ] **Step 2–4:** red, implement, green (`swift test --filter RemotePaletteTests`).
- [ ] **Step 5: Full suite**, paste summary lines. Add the `AppFacade` stubs to every existing conformance in `Tests/` (search `: AppFacade`).
- [ ] **Step 6: Commit** `feat: remote command palette API`, then `graphify update .`.

---

### Task 6: Filesystem API

**Files:**
- Modify: `Sources/QuikTermCore/Control/AppFacade.swift`, `AppControlFacade.swift`
- Modify: `Sources/QuikTermCore/Remote/RemoteBroker.swift`
- Test: `Tests/QuikTermTests/RemoteFilesTests.swift` (new)

**Interfaces produced:**

```swift
func listDirectory(path: String?) -> Result<FsListing, ControlFailure>
func changeDirectory(pane: String?, path: String) -> ControlFailure?
func openPath(_ path: String) -> ControlFailure?
```

- `listDirectory(nil)` uses the focused pane's `currentPwd`, else `NSHomeDirectory()`.
- Paths are canonicalised with `URL(fileURLWithPath:).resolvingSymlinksInPath().standardized`; a non-existent or unreadable path returns `.failure(.init(code: .notFound, message:))`, which the broker maps to `error{code:"fs"}` **without closing the connection**.
- Entries: directories first, then case-insensitive name order; hidden files included (the desktop tree shows them).
- `changeDirectory` types `cd <shell-quoted path>` + Return into the pane via the existing `run(pane:command:)` path, reusing `ForegroundCommand.quoted`.
- `openPath` calls the same opener the desktop uses (`AppOpener`, honouring `[open_with]`); thread the existing opener closure into the facade rather than duplicating its logic.

- [ ] **Step 1: Write failing tests** — a temp directory tree with files, dirs, a dotfile and a symlink: assert ordering (dirs first, case-insensitive), `parent` correctness at root vs nested, a missing path returns a failure whose broker mapping is `error{code:"fs"}` and the connection stays open (assert a subsequent `list` still answers), and `changeDirectory` produces a correctly quoted `cd` for a path containing a space and a quote.
- [ ] **Step 2–4:** red, implement, green (`swift test --filter RemoteFilesTests`).
- [ ] **Step 5: Full suite**, paste summary lines.
- [ ] **Step 6: Commit** `feat: remote filesystem browse API`, then `graphify update .`.

---

### Task 7: Client ES-module split (no behaviour change)

**Files:**
- Create: `Resources/remote/protocol.js`, `state.js`
- Modify: `Resources/remote/app.js`, `index.html`
- Create: `Tests/client/protocol.test.js`
- Modify: `Makefile` (copy `Tests/client` is NOT needed; only note the test command in the README task)

**Interfaces produced:**

```js
// protocol.js
export function connect({url, token, onMessage, onBinary, onStatus}) -> {
  send(obj), sendBinary(streamId, bytes), close()
}
// state.js
export function parseSessions(msg) -> {tabs:[{id,title,color,layout,panes:[{id,title,pwd,busy,focused}]}]}
```

This task is a pure refactor: the visible UI must behave exactly as today (flat strip, single attach), so a regression is obvious. `index.html` switches to `<script type="module" src="app.js">`. Move socket lifecycle, auth, reconnect/backoff, `authFailed` handling and the token-scrub into `protocol.js`; keep DOM work in `app.js`.

- [ ] **Step 1: Write failing test** — `Tests/client/protocol.test.js` under `node --test`: a fake socket object drives `connect()`; assert auth is sent on open, `onMessage` receives parsed JSON, `sendBinary(3, bytes)` produces a Uint8Array whose first byte is 3, and reconnect backoff doubles and caps.
- [ ] **Step 2: Run** `node --test Tests/client/` — expect failure.
- [ ] **Step 3: Implement** the module split.
- [ ] **Step 4: Run** `node --test Tests/client/` and `node --check` on every file in `Resources/remote/*.js` — expect pass.
- [ ] **Step 5: Verify no UI regression** — `make app`, launch, load the page with Playwright or curl the assets and confirm 200s; assert the tab strip still renders (the DOM check from the earlier session: `document.getElementById("tabs").children.length > 0`).
- [ ] **Step 6: Commit** `refactor: split remote client into ES modules`, then `graphify update .`.

---

### Task 8: Tab strip with colours, titles and per-tab grouping

**Files:**
- Create: `Resources/remote/tabstrip.js`
- Modify: `Resources/remote/app.js`, `index.html` (styles)

Fixes the reported defect: **one button per tab** (not per pane), labelled with the tab title only — never a raw `%N` id — with a left colour bar from `TabInfo.color` mapping to the macOS system colours (`red #FF3B30, orange #FF9500, yellow #FFCC00, green #34C759, teal #30B0C7, blue #007AFF, purple #AF52DE, pink #FF2D55`). A tab with more than one pane shows a small pane count. Active tab is visually distinct. `+` adds a tab; `×` closes with confirm.

- [ ] **Step 1** Write `Tests/client/tabstrip.test.js`: given a sessions model with two tabs (one with two panes), `buildTabModel()` returns two entries, the multi-pane one reporting `paneCount: 2`, and labels contain no `%`.
- [ ] **Step 2** Run `node --test Tests/client/` — fail.
- [ ] **Step 3** Implement `tabstrip.js` exporting `buildTabModel(sessions)` and `renderTabStrip(el, model, handlers)`.
- [ ] **Step 4** Run tests — pass. Visually verify via Playwright screenshot that labels show tab names and colour bars appear.
- [ ] **Step 5** Commit `feat: tab strip with colours and per-tab grouping`, `graphify update .`.

---

### Task 9: Layout engine

**Files:**
- Create: `Resources/remote/layout.js`
- Create: `Tests/client/layout.test.js`

**Interfaces produced:**

```js
export function layoutToBoxes(node, {width, height, collapseBelow = 700})
  -> [{paneId, flexPath:[…], sideBySide, ratio}]   // DOM-free description
export function renderLayout(container, node, {focusedPane, narrow}) -> Map<paneId, HTMLElement>
```

Wide: nested flex containers, `flex-grow` from `ratio`, 4px dividers, draggable (adjusting local flex only — never sending anything to the server). Narrow (`< 700px`): only the focused leaf renders full-size; `layoutToBoxes` still returns every pane so the caller can render a pane switcher.

- [ ] **Step 1** Write `layout.test.js` (DOM-free): a nested tree returns the panes in visual order with correct ratios; a single leaf returns one box; narrow mode marks exactly one box visible.
- [ ] **Step 2** Run — fail. **Step 3** Implement. **Step 4** Run — pass.
- [ ] **Step 5** Commit `feat: responsive split layout engine`, `graphify update .`.

---

### Task 10: Multi-pane terminals

**Files:**
- Create: `Resources/remote/panes.js`
- Modify: `Resources/remote/app.js`

One xterm per visible leaf, each with its own stream id (allocate 0…15 from a free list). On tab switch: detach all streams of the old tab, attach the new tab's visible panes, each with its own cols/rows from its box size. Focus follows click/tap; only the focused pane receives typed input; `onData` sends with that pane's stream id. `exited{streamId}` marks that terminal dead and triggers a re-render on the next `sessions` push. Reconnect re-attaches every previously visible pane.

- [ ] **Step 1** Write `Tests/client/panes.test.js` with a fake terminal factory and fake protocol: attaching a 2-pane tab allocates two distinct stream ids and sends two `attach` messages with per-pane cols/rows; switching tabs sends `detach` for both then attaches the new set; input routes to the focused stream only; freed ids are reused.
- [ ] **Step 2** Run — fail. **Step 3** Implement. **Step 4** Run — pass.
- [ ] **Step 5** Live check: with the app running, load the page, attach a tab that has a split, and confirm both terminals show content (Playwright: two `.xterm` elements, both non-empty).
- [ ] **Step 6** Commit `feat: multi-pane terminal rendering`, `graphify update .`.

---

### Task 11: Shortcuts and iOS accessory row

**Files:**
- Create: `Resources/remote/shortcuts.js`
- Modify: `Resources/remote/app.js`, `index.html`

Bindings exactly as the spec table (`ctrl+shift+` T/W/1..9/Tab/]/P/F/H). Handler runs before xterm sees the key and calls `preventDefault` only on a match. The iOS accessory row gains palette/files/help buttons alongside the existing esc/tab/ctrl/arrows.

- [ ] **Step 1** `Tests/client/shortcuts.test.js`: a synthetic event map asserts each chord dispatches the right action name and that unmatched keys pass through untouched.
- [ ] **Step 2** Run — fail. **Step 3** Implement. **Step 4** Run — pass.
- [ ] **Step 5** Commit `feat: browser-safe shortcut remap`, `graphify update .`.

---

### Task 12: Help overlay

**Files:** Create `Resources/remote/help.js`; modify `app.js`, `index.html`.

A static overlay listing the **web** bindings from Task 11 plus a short note that desktop `cmd+…` equivalents differ, dismissed by Esc or tapping outside. Content is generated from the same binding table `shortcuts.js` exports, so the two cannot drift.

- [ ] **Step 1** `Tests/client/help.test.js`: the rendered row set equals the binding table's entries.
- [ ] **Step 2–4** red / implement / green. **Step 5** Commit `feat: help overlay`, `graphify update .`.

---

### Task 13: Command palette overlay

**Files:** Create `Resources/remote/palette.js`; modify `app.js`, `index.html`.

Opens on `ctrl+shift+P`, requests `palette-list`, renders three grouped sections (Commands, Saved Tabs, Actions), filters as you type on name+detail, arrows/Enter to run, Esc to close. Running a command targets the focused pane's stream. "Save Tab As…" prompts for a name inline. Errors render in the overlay, not the terminal.

- [ ] **Step 1** `Tests/client/palette.test.js`: filtering matches name and detail case-insensitively; Enter on a filtered selection emits the right `palette-run`; save-tab requires a non-empty name.
- [ ] **Step 2–4** red / implement / green.
- [ ] **Step 5** Live check via Playwright: open the palette, confirm entries render.
- [ ] **Step 6** Commit `feat: remote command palette`, `graphify update .`.

---

### Task 14: File browser overlay

**Files:** Create `Resources/remote/files.js`; modify `app.js`, `index.html`.

Opens on `ctrl+shift+F` rooted at the focused pane's cwd via `fs-list`. Arrow/tap navigation, Enter on a folder sends `fs-cd` for the focused stream and closes, Enter on a file sends `fs-open`, `..`/cmd+up re-roots at parent, Esc closes. `error{code:"fs"}` renders inline and the overlay stays usable.

- [ ] **Step 1** `Tests/client/files.test.js`: listing renders dirs before files; Enter on a dir emits `fs-cd` with the focused stream id; Enter on a file emits `fs-open`; an `fs` error sets an inline message without closing.
- [ ] **Step 2–4** red / implement / green.
- [ ] **Step 5** Commit `feat: remote file browser`, `graphify update .`.

---

### Task 15: E2E, README, and HTTPS documentation

**Files:** Modify `scripts/remote-e2e.py`, `README.md`.

- [ ] **Step 1** Extend the E2E: attach **two** panes of one tab over one socket (streams 0 and 1) and assert each echoes independently on its own stream; assert `sessions` carries a `layout` with a `split` for a tab you split via the control CLI first; call `palette-list` and assert the three groups exist; call `fs-list` and assert ordering. Keep the existing attach-ack-before-replay ordering assertion, now per stream.
- [ ] **Step 2** Run `python3 scripts/remote-e2e.py` — all checks pass, files restored byte-for-byte.
- [ ] **Step 3** README: document the new browser UI (splits, colours, palette, file browser, help), the `ctrl+shift` binding table, and **make `tailscale serve` the recommended setup** — `bind = "127.0.0.1"` plus `tailscale serve --bg --https=443 http://127.0.0.1:7677`, noting it gives a real certificate, works beyond the LAN, and enables clipboard access. Keep the plain-LAN option documented with its plaintext caveat.
- [ ] **Step 4** Full suite + `node --test Tests/client/` + `node --check` on all client modules; paste summaries.
- [ ] **Step 5** Commit `docs: remote UI parity and HTTPS setup`, `graphify update .`.

---

## Self-Review

- **Spec coverage:** protocol v2 (T1–T3), richer sessions (T4), palette (T5, T13), filesystem (T6, T14), ES modules (T7), tab strip defect (T8), responsive splits (T9, T10), shortcuts (T11), help (T12), E2E + docs + HTTPS (T15).
- **Placeholders:** none; every task names its files, interfaces, and test assertions.
- **Type consistency:** `streamId: UInt8` throughout; `LayoutNode` encoding fixed explicitly in T4 and consumed in T9; `PalettePayload`/`FsListing` defined in T1 and used in T5/T6.
- **Known ordering risk:** T1 changes types that T2/T3 consume, so the tree may not build between them — T1 Step 5 says to fold the commit if so.
