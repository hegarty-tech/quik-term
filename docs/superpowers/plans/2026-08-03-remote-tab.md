# Remote Tab Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a tab that renders locally in ghostty but executes on a peer QuikTerm instance — a live mirror of one of the peer's tabs, splits and all.

**Architecture:** Ghostty already never touches the shell it displays: it runs `quikterm-relay`, which shuttles bytes over a unix socket to a `PtySession`. A remote tab substitutes what answers that socket — a `RemotePaneSession` holding a WebSocket to the peer, speaking the existing remote-access protocol. A pure differ (`RemoteTabMirror`) keeps the local split tree equal to the peer's `TabInfo` on every `sessions` push.

**Tech Stack:** Swift 5, XCTest, Network.framework (`NWConnection`, already used by `RemoteServer`), CryptoKit (already used by `WebSocketCodec`).

**Spec:** `docs/superpowers/specs/2026-08-03-remote-tab-design.md`

## Global Constraints

- **`swift test` runs SERIAL.** Never add `--parallel` — it reports "0 tests in 0 suites" on this machine, silently disabling the suite.
- **Never run `make app`, `make run`, or launch the app without asking.** QuikTerm is the user's daily driver. Gate on `pgrep -f "MacOS/QuikTerm$"` as a hard abort. Every task in this plan is verifiable with `swift build` + `swift test` alone.
- **No new config keys.** `resize_policy` is the home for the sizing decision.
- **All protocol additions are additive.** Unknown JSON fields and unknown `type` values must remain ignorable, so a mixed-version peer pair degrades rather than breaks.
- **Every new message taking a `target` MUST call `broker.isRemotelyAddressable(target)` before touching the facade**, and answer `error{code:"not_found"}` on rejection.
- **New message failures are recoverable**: `send(.error(...))` and keep the connection open. Never a protocol close.
- `target` convention (from `AppControlFacade.swift:221`): `@`-prefixed = tab, anything else = pane.
- Adding a method to `AppFacade` requires updating **5 test fakes**: `ControlRouterTests`, `RemoteServerTests`, `RemoteFilesTests`, `RemoteBrokerTests`, `RemotePaletteTests` — plus the real `AppControlFacade`.
- Commit messages end with:
  `Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>`

## File Structure

**Phase A — peer side (new protocol verbs; ships value to the browser client too)**

| File | Responsibility |
|---|---|
| `Sources/QuikTermCore/Remote/RemoteMessages.swift` (modify) | 3 new client messages, `gridPriority` field, bidirectional codec |
| `Sources/QuikTermCore/Remote/RemoteBroker.swift` (modify) | Handlers + priority-client tracking |
| `Sources/QuikTermCore/Control/AppFacade.swift` (modify) | `colorPane`/`colorTab`/`setSplitRatio` |
| `Sources/QuikTermCore/Control/AppControlFacade.swift` (modify) | Their implementations |

**Phase B — client side (all new, under `Sources/QuikTermCore/Peer/`)**

| File | Responsibility |
|---|---|
| `WebSocketClientCodec.swift` | Masked client frames + handshake request/verify |
| `PeerClient.swift` | `NWConnection`, handshake, auth, message I/O, reconnect backoff |
| `RemotePaneSession.swift` | Unix listener + mux ↔ peer byte translation |
| `RemoteTabMirror.swift` | Pure differ: two `MirrorState`s → `[MirrorOperation]` |
| `PeerStore.swift` | The peer list (JSON, `Bookmark` precedent) |
| `PeerTokenStore.swift` | **Moved** from `Browser/` |
| `RemoteTabController.swift` | Owns one mirrored tab: client + sessions + mirror application |

---

# Phase A — Peer-side protocol

## Task 1: Bidirectional message codec

The client needs to *encode* `RemoteClientMessage` and *decode* `RemoteServerMessage`; today each type only does the server's half. Pure, no I/O — do it first so every later task has it.

**Files:**
- Modify: `Sources/QuikTermCore/Remote/RemoteMessages.swift`
- Test: `Tests/QuikTermTests/RemoteMessageCodecTests.swift` (create)

**Interfaces:**
- Produces: `RemoteClientMessage.encoded() -> String`, `RemoteServerMessage.decode(_ text: String) -> RemoteServerMessage?`
- Consumes: nothing

- [ ] **Step 1: Write the failing round-trip test**

Create `Tests/QuikTermTests/RemoteMessageCodecTests.swift`:

```swift
import XCTest
import QuikTermControl
@testable import QuikTermCore

final class RemoteMessageCodecTests: XCTestCase {
    /// Every client message must survive encode → decode unchanged, so the
    /// peer client and the browser client can never drift apart.
    func testClientMessagesRoundTrip() {
        let cases: [RemoteClientMessage] = [
            .auth(token: "abc"),
            .list,
            .attach(target: "%1", streamId: 3, cols: 80, rows: 24),
            .detach(streamId: 3),
            .resize(streamId: 0, cols: 120, rows: 40),
            .createTab(cwd: "/tmp"),
            .closeTab(target: "@1"),
            .split(streamId: 2, sideBySide: true),
        ]
        for message in cases {
            XCTAssertEqual(RemoteClientMessage.decode(message.encoded()), message,
                           "round trip failed for \(message)")
        }
    }

    func testServerMessagesDecode() {
        let tabs = [TabInfo(id: "@1", position: 1, title: "t", active: true,
                            panes: [PaneInfo(id: "%1", name: nil, pwd: nil,
                                             busy: false, focused: true,
                                             width: 80, height: 24)])]
        let encoded = RemoteServerMessage.sessions(tabs, edge: "top").encoded()
        guard case .sessions(let decoded, let edge)? =
                RemoteServerMessage.decode(encoded) else {
            return XCTFail("sessions did not decode")
        }
        XCTAssertEqual(decoded, tabs)
        XCTAssertEqual(edge, "top")
    }

    func testServerAttachedAndExitedDecode() {
        guard case .attached(let target, let streamId)? = RemoteServerMessage
            .decode(RemoteServerMessage.attached(target: "%2", streamId: 5).encoded())
        else { return XCTFail("attached did not decode") }
        XCTAssertEqual(target, "%2")
        XCTAssertEqual(streamId, 5)

        guard case .exited(let exitedStream)? = RemoteServerMessage
            .decode(RemoteServerMessage.exited(streamId: 5).encoded())
        else { return XCTFail("exited did not decode") }
        XCTAssertEqual(exitedStream, 5)
    }

    /// An unknown type is nil, not a crash — a newer peer may send messages
    /// this build has never heard of.
    func testUnknownServerTypeIsNil() {
        XCTAssertNil(RemoteServerMessage.decode(#"{"type":"from-the-future"}"#))
    }
}
```

- [ ] **Step 2: Run it and watch it fail**

Run: `swift test --filter RemoteMessageCodecTests`
Expected: FAIL — `value of type 'RemoteClientMessage' has no member 'encoded'`.

- [ ] **Step 3: Add `RemoteClientMessage.encoded()`**

In `RemoteMessages.swift`, inside `enum RemoteClientMessage`, after `decode`:

```swift
    /// The mirror of `decode`. Exists so the peer client (`Peer/PeerClient`)
    /// and the browser client speak byte-identical wire messages — one
    /// encoder means a protocol change cannot land on one and not the other.
    func encoded() -> String {
        var raw = Raw(type: "")
        switch self {
        case .auth(let token):
            raw.type = "auth"; raw.token = token
        case .list:
            raw.type = "list"
        case .attach(let target, let streamId, let cols, let rows):
            raw.type = "attach"; raw.target = target
            raw.streamId = Int(streamId); raw.cols = cols; raw.rows = rows
        case .detach(let streamId):
            raw.type = "detach"; raw.streamId = Int(streamId)
        case .resize(let streamId, let cols, let rows):
            raw.type = "resize"; raw.streamId = Int(streamId)
            raw.cols = cols; raw.rows = rows
        case .createTab(let cwd):
            raw.type = "create-tab"; raw.cwd = cwd
        case .closeTab(let target):
            raw.type = "close-tab"; raw.target = target
        case .paletteList:
            raw.type = "palette-list"
        case .paletteRun(let kind, let id, let streamId, let name):
            raw.type = "palette-run"; raw.kind = kind; raw.id = id
            raw.streamId = streamId.map(Int.init); raw.name = name
        case .fsList(let path):
            raw.type = "fs-list"; raw.path = path
        case .fsCd(let streamId, let path):
            raw.type = "fs-cd"; raw.streamId = Int(streamId); raw.path = path
        case .fsOpen(let path):
            raw.type = "fs-open"; raw.path = path
        case .split(let streamId, let sideBySide):
            raw.type = "split"; raw.streamId = Int(streamId)
            raw.sideBySide = sideBySide
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(raw) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
```

`Raw` must become `Encodable` too, and needs a memberwise init with defaults. Change its declaration:

```swift
    private struct Raw: Codable {
        var type: String
        var token: String?
        var target: String?
        var streamId: Int?
        var cols: UInt16?
        var rows: UInt16?
        var cwd: String?
        var kind: String?
        var id: String?
        var name: String?
        var path: String?
        var sideBySide: Bool?
    }
```

- [ ] **Step 4: Add `RemoteServerMessage.decode`**

In `enum RemoteServerMessage`, make `Raw` `Codable` (change `private struct Raw: Encodable` to `private struct Raw: Codable`) and add:

```swift
    /// The mirror of `encoded()`, for the peer client. Unknown types answer
    /// nil rather than throwing: a newer peer may send a message this build
    /// has never heard of, and ignoring it is the additive-protocol
    /// contract, not an error.
    static func decode(_ text: String) -> RemoteServerMessage? {
        guard let raw = try? JSONDecoder()
            .decode(Raw.self, from: Data(text.utf8)) else { return nil }
        switch raw.type {
        case "hello":
            return .hello(version: raw.version ?? 0, leaderKey: raw.leaderKey ?? "")
        case "authed": return .authed
        case "sessions": return .sessions(raw.tabs ?? [], edge: raw.edge)
        case "attached":
            guard let target = raw.target, let streamId = raw.streamId else { return nil }
            return .attached(target: target, streamId: streamId)
        case "exited":
            guard let streamId = raw.streamId else { return nil }
            return .exited(streamId: streamId)
        case "palette":
            return .palette(PalettePayload(commands: raw.commands ?? [],
                                           savedTabs: raw.savedTabs ?? [],
                                           actions: raw.actions ?? []))
        case "fs-listing":
            guard let path = raw.path else { return nil }
            return .fsListing(FsListing(path: path, parent: raw.parent,
                                        entries: raw.entries ?? []))
        case "error":
            return .error(code: raw.code ?? "", message: raw.message ?? "")
        default: return nil
        }
    }
```

`PaletteEntryInfo`, `FsEntry`, `FsListing` and `PalettePayload` are currently `Encodable`; change each to `Codable`. `PaletteEntryInfo.browser` is deliberately absent from `CodingKeys` — keep it that way and give it its default on decode (it already has `= false`).

Add `Equatable` to `RemoteServerMessage` so the tests can compare: `enum RemoteServerMessage: Equatable`.

- [ ] **Step 5: Run the tests**

Run: `swift test --filter RemoteMessageCodecTests`
Expected: PASS (4 tests).

- [ ] **Step 6: Run the whole suite for regressions**

Run: `swift test`
Expected: PASS. The `Encodable` → `Codable` widening is source-compatible.

- [ ] **Step 7: Commit**

```bash
git add Sources/QuikTermCore/Remote/RemoteMessages.swift \
        Tests/QuikTermTests/RemoteMessageCodecTests.swift
git commit -m "feat(remote): make the wire messages bidirectional

The peer client needs to encode client messages and decode server ones.
One codec for both directions means a protocol change cannot land on the
browser client and not the native one.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: `rename` message

The facade methods already exist (`namePane`, `titleTab`), so this is decode + guard + dispatch.

**Files:**
- Modify: `Sources/QuikTermCore/Remote/RemoteMessages.swift`, `Sources/QuikTermCore/Remote/RemoteBroker.swift`
- Test: `Tests/QuikTermTests/RemoteMutationTests.swift` (create)

**Interfaces:**
- Consumes: `RemoteClientMessage.encoded()` (Task 1)
- Produces: `case rename(target: String, name: String)` on `RemoteClientMessage`

- [ ] **Step 1: Write the failing tests**

Create `Tests/QuikTermTests/RemoteMutationTests.swift`. Copy the fake-facade pattern from `RemoteBrokerTests.swift` — read that file's `RemoteFakeFacade` first and mirror its structure, recording calls instead of acting:

```swift
import XCTest
import QuikTermControl
@testable import QuikTermCore

final class RemoteMutationTests: XCTestCase {
    func testRenameDecodes() {
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"name":"build","target":"%1","type":"rename"}"#),
            .rename(target: "%1", name: "build"))
    }

    func testRenameRoundTrips() {
        let message = RemoteClientMessage.rename(target: "@1", name: "work")
        XCTAssertEqual(RemoteClientMessage.decode(message.encoded()), message)
    }

    /// A missing required field is nil, which the connection turns into a
    /// protocol error — same as every other message.
    func testRenameWithoutNameIsNil() {
        XCTAssertNil(RemoteClientMessage.decode(#"{"target":"%1","type":"rename"}"#))
    }
}
```

- [ ] **Step 2: Run it and watch it fail**

Run: `swift test --filter RemoteMutationTests`
Expected: FAIL — `type 'RemoteClientMessage' has no member 'rename'`.

- [ ] **Step 3: Add the case**

In `RemoteMessages.swift`, add to the enum:

```swift
    case rename(target: String, name: String)
```

In `decode`, before `default`:

```swift
        case "rename":
            guard let target = raw.target, let name = raw.name else { return nil }
            return .rename(target: target, name: name)
```

In `encoded()`, before the closing brace of the switch:

```swift
        case .rename(let target, let name):
            raw.type = "rename"; raw.target = target; raw.name = name
```

- [ ] **Step 4: Run the codec tests**

Run: `swift test --filter RemoteMutationTests`
Expected: PASS (3 tests). The build will still fail on `RemoteBroker`'s non-exhaustive switch — that is the next step.

- [ ] **Step 5: Add the broker handler**

In `RemoteBroker.swift`, in the `Connection` message switch (alongside `case .closeTab`), add:

```swift
            case .rename(let target, let name):
                handleRename(target: target, name: name)
```

And add the method next to `handleSplit`:

```swift
        /// Renames a pane or tab on behalf of a client. `@`-prefixed targets
        /// are tabs, anything else a pane — the convention `close(target:)`
        /// already follows.
        ///
        /// The `isRemotelyAddressable` guard is not optional: `target`
        /// arrives as a raw string, so without it a client could rename a
        /// browser tab it was never shown in `sessions`. Same lesson the
        /// filter at `remoteVisibleTabs` records.
        private func handleRename(target: String, name: String) {
            guard let broker else { return }
            guard broker.isRemotelyAddressable(target) else {
                send(.error(code: "not_found", message: "no such tab or pane"))
                return
            }
            let failure = target.hasPrefix("@")
                ? broker.facade.titleTab(target, title: name)
                : broker.facade.namePane(target, name: name)
            if let failure {
                send(.error(code: failure.code.rawValue, message: failure.message))
            } else {
                broker.broadcastSessions()
            }
        }
```

- [ ] **Step 6: Add the broker behaviour tests**

Append to `RemoteMutationTests.swift` a test using the same harness `RemoteBrokerTests` uses to drive a `Connection` (read `RemoteBrokerTests.swift`'s `authGood()` helper and reuse its shape). Assert three things:

```swift
    func testRenamePaneReachesTheFacade() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.rename(target: "%1", name: "build").encoded())
        XCTAssertEqual(facade.namedPanes.last?.pane, "%1")
        XCTAssertEqual(facade.namedPanes.last?.name, "build")
        _ = broker
    }

    func testRenameTabReachesTitleTab() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.rename(target: "@1", name: "work").encoded())
        XCTAssertEqual(facade.titledTabs.last?.tab, "@1")
        XCTAssertEqual(facade.titledTabs.last?.title, "work")
        _ = broker
    }

    /// An unaddressable target must be refused without reaching the facade,
    /// and must NOT close the connection.
    func testRenameOfAnUnaddressableTargetIsRefused() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.rename(target: "@browser", name: "x").encoded())
        XCTAssertTrue(facade.namedPanes.isEmpty)
        XCTAssertTrue(facade.titledTabs.isEmpty)
        XCTAssertTrue(client.isOpen, "a bad target is recoverable, not a close")
        _ = broker
    }
```

Write `authedBrokerAndClient()` in this file following `RemoteBrokerTests`' existing setup, and extend the local fake facade with `var namedPanes: [(pane: String?, name: String)]` and `var titledTabs: [(tab: String, title: String)]` recorded by `namePane`/`titleTab`.

- [ ] **Step 7: Run and verify**

Run: `swift test --filter RemoteMutationTests`
Expected: PASS (6 tests).

- [ ] **Step 8: Full suite**

Run: `swift test`
Expected: PASS.

- [ ] **Step 9: Commit**

```bash
git add Sources/QuikTermCore/Remote/ Tests/QuikTermTests/RemoteMutationTests.swift
git commit -m "feat(remote): add the rename message

Lets a client rename a pane or tab. Guarded by isRemotelyAddressable so a
raw target string cannot reach a browser tab the client was never shown.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: `set-color` message and facade methods

Unlike `rename`, this needs new facade methods — colours live on `PaneContainer.color` and `Tab.color` with nothing on `AppFacade`.

**Files:**
- Modify: `Sources/QuikTermCore/Control/AppFacade.swift`, `Sources/QuikTermCore/Control/AppControlFacade.swift`, `Sources/QuikTermCore/Remote/RemoteMessages.swift`, `Sources/QuikTermCore/Remote/RemoteBroker.swift`
- Modify (fakes): `Tests/QuikTermTests/{ControlRouterTests,RemoteServerTests,RemoteFilesTests,RemoteBrokerTests,RemotePaletteTests}.swift`
- Test: `Tests/QuikTermTests/RemoteMutationTests.swift`

**Interfaces:**
- Consumes: Task 1's codec, Task 2's guard pattern
- Produces: `case setColor(target: String, color: String?)`; `AppFacade.colorPane(_:color:)`, `AppFacade.colorTab(_:color:)`

- [ ] **Step 1: Write the failing tests**

Append to `RemoteMutationTests.swift`:

```swift
    func testSetColorRoundTrips() {
        let message = RemoteClientMessage.setColor(target: "%1", color: "teal")
        XCTAssertEqual(RemoteClientMessage.decode(message.encoded()), message)
    }

    /// A null colour clears it — that is how the desktop's colour menu
    /// offers "none", so the wire must be able to say it.
    func testSetColorAcceptsNull() {
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"target":"%1","type":"set-color"}"#),
            .setColor(target: "%1", color: nil))
    }

    func testSetColorReachesTheFacade() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.setColor(target: "%1", color: "teal").encoded())
        XCTAssertEqual(facade.coloredPanes.last?.color, "teal")
        _ = broker
    }

    /// An unknown colour name is a stale/なbogus value, not a wire violation:
    /// not_found, connection stays open, facade untouched.
    func testUnknownColorIsRefused() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.setColor(target: "%1", color: "octarine").encoded())
        XCTAssertTrue(facade.coloredPanes.isEmpty)
        XCTAssertTrue(client.isOpen)
        _ = broker
    }
```

Remove the stray non-ASCII character if you copy that comment verbatim — it should read "a stale/bogus value".

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter RemoteMutationTests`
Expected: FAIL — no member `setColor`.

- [ ] **Step 3: Add the message**

`RemoteMessages.swift` — add the case, plus a `color` field on `Raw`:

```swift
    case setColor(target: String, color: String?)
```

```swift
        var color: String?   // in Raw
```

In `decode`:

```swift
        case "set-color":
            guard let target = raw.target else { return nil }
            return .setColor(target: target, color: raw.color)
```

In `encoded()`:

```swift
        case .setColor(let target, let color):
            raw.type = "set-color"; raw.target = target; raw.color = color
```

- [ ] **Step 4: Add the facade methods**

In `AppFacade.swift`, after `titleTab`:

```swift
    /// Sets or clears a pane's accent colour. `color` is a `TabColor` raw
    /// value; nil clears. An unrecognised name is `notFound` — validated at
    /// the facade so every caller (CLI, remote, peer) gets one rule.
    func colorPane(_ pane: String?, color: String?) -> ControlFailure?
    /// The same for a tab.
    func colorTab(_ tab: String, color: String?) -> ControlFailure?
```

In `AppControlFacade.swift`, after `titleTab`:

```swift
    func colorPane(_ pane: String?, color: String?) -> ControlFailure? {
        guard let resolved = Self.parseColor(color) else {
            return ControlFailure(code: .notFound, message: "no colour \(color ?? "")")
        }
        switch resolvePane(pane) {
        case .failure(let failure): return failure
        case .success(let target):
            guard let container = target as? PaneContainer else {
                return ControlFailure(code: .notFound, message: "pane has no title bar")
            }
            container.color = resolved
            persist()
            return nil
        }
    }

    func colorTab(_ tab: String, color: String?) -> ControlFailure? {
        guard let resolved = Self.parseColor(color) else {
            return ControlFailure(code: .notFound, message: "no colour \(color ?? "")")
        }
        guard let target = tabIDs.object(for: tab) else { return notFound(tab) }
        target.color = resolved
        persist()
        return nil
    }

    /// `.some(nil)` means "clear it"; `nil` means the name was not a
    /// `TabColor`. Two different nils, so the callers above can tell an
    /// intentional clear from a bad value.
    private static func parseColor(_ name: String?) -> TabColor?? {
        guard let name else { return .some(nil) }
        guard let color = TabColor(rawValue: name) else { return nil }
        return .some(color)
    }
```

Then add both methods to all **5 test fakes**, recording into `var coloredPanes: [(pane: String?, color: String?)]` and `var coloredTabs: [(tab: String, color: String?)]` in the `RemoteMutationTests` fake, and returning `nil` in the others.

- [ ] **Step 5: Add the broker handler**

In the message switch:

```swift
            case .setColor(let target, let color):
                handleSetColor(target: target, color: color)
```

```swift
        /// Colour validation lives in the facade (one rule for CLI, browser
        /// and peer alike), so this only guards addressability and reports.
        private func handleSetColor(target: String, color: String?) {
            guard let broker else { return }
            guard broker.isRemotelyAddressable(target) else {
                send(.error(code: "not_found", message: "no such tab or pane"))
                return
            }
            let failure = target.hasPrefix("@")
                ? broker.facade.colorTab(target, color: color)
                : broker.facade.colorPane(target, color: color)
            if let failure {
                send(.error(code: failure.code.rawValue, message: failure.message))
            } else {
                broker.broadcastSessions()
            }
        }
```

- [ ] **Step 6: Run and verify**

Run: `swift test --filter RemoteMutationTests`
Expected: PASS.

- [ ] **Step 7: Full suite**

Run: `swift test`
Expected: PASS — all 5 fakes now conform.

- [ ] **Step 8: Commit**

```bash
git add Sources/ Tests/
git commit -m "feat(remote): add the set-color message

Colour was reachable from the desktop menu only. colorPane/colorTab put
it on AppFacade so the CLI, the browser and a peer share one rule,
including which names are valid.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: `set-ratio` message and facade method

**Files:**
- Modify: `Sources/QuikTermCore/Control/AppFacade.swift`, `Sources/QuikTermCore/Control/AppControlFacade.swift`, `Sources/QuikTermCore/Remote/RemoteMessages.swift`, `Sources/QuikTermCore/Remote/RemoteBroker.swift`, all 5 fakes
- Test: `Tests/QuikTermTests/RemoteMutationTests.swift`

**Interfaces:**
- Produces: `case setRatio(target: String, ratio: Double)`; `AppFacade.setSplitRatio(pane:ratio:)`

**Addressing rule (from the spec):** a split node has no id, so `target` is a **pane** id and `ratio` is *that pane's own share* of its immediate parent split. When the pane is the parent's second child the stored value is `1 - ratio`, because `LayoutNode.ratio` is defined as the leading child's share. Clamped to `0.05...0.95`, matching `TabManager.swift:351`. An unsplit pane (or an `@` target) answers `not_found`.

- [ ] **Step 1: Write the failing tests**

Append to `RemoteMutationTests.swift`:

```swift
    func testSetRatioRoundTrips() {
        let message = RemoteClientMessage.setRatio(target: "%1", ratio: 0.4)
        XCTAssertEqual(RemoteClientMessage.decode(message.encoded()), message)
    }

    func testSetRatioReachesTheFacade() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.setRatio(target: "%1", ratio: 0.4).encoded())
        XCTAssertEqual(facade.ratioCalls.last?.pane, "%1")
        XCTAssertEqual(facade.ratioCalls.last?.ratio ?? 0, 0.4, accuracy: 0.0001)
        _ = broker
    }

    /// A tab target has no parent split by construction.
    func testSetRatioOnATabTargetIsRefused() throws {
        let (broker, facade, client) = try authedBrokerAndClient()
        client.sendText(RemoteClientMessage.setRatio(target: "@1", ratio: 0.4).encoded())
        XCTAssertTrue(facade.ratioCalls.isEmpty)
        XCTAssertTrue(client.isOpen)
        _ = broker
    }
```

And a pure clamping test that does not need the broker:

```swift
    func testRatioIsClampedAtBothEnds() {
        XCTAssertEqual(AppControlFacade.clampRatio(-1), 0.05, accuracy: 0.0001)
        XCTAssertEqual(AppControlFacade.clampRatio(0.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(AppControlFacade.clampRatio(9), 0.95, accuracy: 0.0001)
    }
```

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter RemoteMutationTests`
Expected: FAIL — no member `setRatio`.

- [ ] **Step 3: Add the message**

`RemoteMessages.swift` — add `var ratio: Double?` to `Raw`, then:

```swift
    case setRatio(target: String, ratio: Double)
```

```swift
        case "set-ratio":
            guard let target = raw.target, let ratio = raw.ratio else { return nil }
            return .setRatio(target: target, ratio: ratio)
```

```swift
        case .setRatio(let target, let ratio):
            raw.type = "set-ratio"; raw.target = target; raw.ratio = ratio
```

- [ ] **Step 4: Add the facade method**

`AppFacade.swift`:

```swift
    /// Sets the split ratio of the split that *directly contains* `pane`,
    /// where `ratio` is that pane's own share. A split node has no id, so a
    /// pane it contains is how the wire names it; every pane has at most one
    /// parent split, so this is unambiguous even when nested. A pane with no
    /// parent split answers `notFound`.
    func setSplitRatio(pane: String, ratio: Double) -> ControlFailure?
```

`AppControlFacade.swift` — the read path derives `ratio` as `dividerPosition / extent` (`:157`); this is that in reverse:

```swift
    /// Shared with the read path's clamp at `TabManager.swift:351`: a
    /// divider outside this range hides a pane entirely, which no wire
    /// message should be able to do.
    static func clampRatio(_ ratio: Double) -> Double { min(max(ratio, 0.05), 0.95) }

    func setSplitRatio(pane: String, ratio: Double) -> ControlFailure? {
        guard let view = paneIDs.object(for: pane) else { return notFound(pane) }
        guard let split = view.superview as? PaneSplitView else {
            return ControlFailure(code: .notFound, message: "pane \(pane) is not split")
        }
        // `LayoutNode.ratio` is the LEADING child's share, so a request
        // naming the trailing pane is the complement of what gets stored.
        let leading = split.subviews.first === view
        let share = Self.clampRatio(leading ? ratio : 1 - ratio)
        let extent = split.isVertical ? split.bounds.width : split.bounds.height
        guard extent > 0 else {
            return ControlFailure(code: .notFound, message: "pane \(pane) has no size yet")
        }
        split.dividerPosition = CGFloat(share) * extent
        persist()
        return nil
    }
```

Verify `PaneSplitView`'s actual property names (`isVertical`, `dividerPosition`, `subviews` ordering) against `Sources/QuikTermCore/Tabs/` before writing this — `TabManager.swift:56` reads exactly these, so mirror what it does.

Add the method to all 5 fakes, recording `var ratioCalls: [(pane: String, ratio: Double)]` in the `RemoteMutationTests` fake.

- [ ] **Step 5: Add the broker handler**

```swift
            case .setRatio(let target, let ratio):
                handleSetRatio(target: target, ratio: ratio)
```

```swift
        /// Pane targets only — a tab has no parent split, so an `@` target
        /// is refused here rather than reaching a facade that would have to
        /// invent a meaning for it.
        private func handleSetRatio(target: String, ratio: Double) {
            guard let broker else { return }
            guard !target.hasPrefix("@") else {
                send(.error(code: "not_found", message: "set-ratio needs a pane"))
                return
            }
            guard broker.isRemotelyAddressable(target) else {
                send(.error(code: "not_found", message: "no such tab or pane"))
                return
            }
            if let failure = broker.facade.setSplitRatio(pane: target, ratio: ratio) {
                send(.error(code: failure.code.rawValue, message: failure.message))
            } else {
                broker.broadcastSessions()
            }
        }
```

- [ ] **Step 6: Run and verify**

Run: `swift test --filter RemoteMutationTests`
Expected: PASS.

- [ ] **Step 7: Full suite**

Run: `swift test`
Expected: PASS.

- [ ] **Step 8: Commit**

```bash
git add Sources/ Tests/
git commit -m "feat(remote): add the set-ratio message

Addresses a split by a pane it contains, since split nodes have no id.
The trailing pane's share is stored as its complement, because
LayoutNode.ratio is defined as the leading child's.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 5: `gridPriority` on attach

Implements "the local pane always requests its own size" without touching `PtySession`.

**Files:**
- Modify: `Sources/QuikTermCore/Remote/RemoteMessages.swift`, `Sources/QuikTermCore/Remote/RemoteBroker.swift`
- Test: `Tests/QuikTermTests/RemoteGridPriorityTests.swift` (create)

**Interfaces:**
- Consumes: Task 1's codec
- Produces: `.attach(target:streamId:cols:rows:gridPriority:)` — **note the signature change**; every existing `.attach` construction and pattern-match must gain the parameter.

**Policy interaction (from the spec):**
- `remote_wins` — priority irrelevant, the remote already wins.
- `hidden_only` — a priority client **bypasses** suppression.
- `local_wins` — priority is **ignored**; that setting means the desktop always wins.

- [ ] **Step 1: Write the failing tests**

Create `Tests/QuikTermTests/RemoteGridPriorityTests.swift`. Model the setup on `PtySessionWinsizeTests.swift` plus the broker harness:

```swift
import XCTest
import QuikTermControl
@testable import QuikTermCore

final class RemoteGridPriorityTests: XCTestCase {
    /// The default hidden_only policy suppresses a plain client while the
    /// panel is visible — the behaviour that protects whoever is at the
    /// peer's desk. Unchanged by this feature.
    func testPlainClientIsStillSuppressedWhenThePanelIsVisible() throws {
        let (broker, session, client) = try brokerWithSession(policy: .hiddenOnly)
        broker.setRemoteGridSuppressed(true)   // panel on screen
        client.sendText(RemoteClientMessage.attach(target: "%1", streamId: 0,
                                                   cols: 200, rows: 60,
                                                   gridPriority: false).encoded())
        XCTAssertNotEqual(session.gridForTesting().cols, 200)
    }

    func testPriorityClientBypassesHiddenOnlySuppression() throws {
        let (broker, session, client) = try brokerWithSession(policy: .hiddenOnly)
        broker.setRemoteGridSuppressed(true)
        client.sendText(RemoteClientMessage.attach(target: "%1", streamId: 0,
                                                   cols: 200, rows: 60,
                                                   gridPriority: true).encoded())
        XCTAssertEqual(session.gridForTesting().cols, 200)
        XCTAssertEqual(session.gridForTesting().rows, 60)
    }

    /// local_wins means the desktop always wins, and must keep meaning it.
    func testLocalWinsIgnoresPriority() throws {
        let (broker, session, client) = try brokerWithSession(policy: .localWins)
        broker.setRemoteGridSuppressed(true)
        client.sendText(RemoteClientMessage.attach(target: "%1", streamId: 0,
                                                   cols: 200, rows: 60,
                                                   gridPriority: true).encoded())
        XCTAssertNotEqual(session.gridForTesting().cols, 200)
    }

    /// Detaching the last priority client hands suppression back.
    func testSuppressionReturnsWhenThePriorityClientDetaches() throws {
        let (broker, session, client) = try brokerWithSession(policy: .hiddenOnly)
        broker.setRemoteGridSuppressed(true)
        client.sendText(RemoteClientMessage.attach(target: "%1", streamId: 0,
                                                   cols: 200, rows: 60,
                                                   gridPriority: true).encoded())
        XCTAssertEqual(session.gridForTesting().cols, 200)
        client.sendText(RemoteClientMessage.detach(streamId: 0).encoded())
        XCTAssertNotEqual(session.gridForTesting().cols, 200)
    }

    /// Omitting the field is today's behaviour — the additive-protocol
    /// contract, so an older client keeps working against a new peer.
    func testMissingFieldDecodesAsNonPriority() {
        let decoded = RemoteClientMessage.decode(
            #"{"cols":80,"rows":24,"streamId":0,"target":"%1","type":"attach"}"#)
        XCTAssertEqual(decoded, .attach(target: "%1", streamId: 0, cols: 80,
                                        rows: 24, gridPriority: false))
    }
}
```

Write `brokerWithSession(policy:)` in this file, returning a broker, a real `PtySession` (use `/bin/cat` as `PtySession(shell:cwd:environment:)` does in `PtySessionRelayTests`), and an authed fake client.

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter RemoteGridPriorityTests`
Expected: FAIL — extra argument `gridPriority`.

- [ ] **Step 3: Add the field**

`RemoteMessages.swift` — add `var gridPriority: String?` to `Raw`, change the case:

```swift
    case attach(target: String?, streamId: UInt8, cols: UInt16, rows: UInt16,
                gridPriority: Bool)
```

In `decode`:

```swift
        case "attach":
            guard let streamId = streamId(raw.streamId),
                  let cols = raw.cols, let rows = raw.rows else { return nil }
            // A string, not a bool, so later builds can add priority tiers
            // without another field. Anything unrecognised (including
            // absent) is today's behaviour.
            return .attach(target: raw.target, streamId: streamId,
                           cols: clampGrid(cols), rows: clampGrid(rows),
                           gridPriority: raw.gridPriority == "client")
```

In `encoded()`:

```swift
        case .attach(let target, let streamId, let cols, let rows, let gridPriority):
            raw.type = "attach"; raw.target = target
            raw.streamId = Int(streamId); raw.cols = cols; raw.rows = rows
            raw.gridPriority = gridPriority ? "client" : nil
```

- [ ] **Step 4: Thread it through the broker**

In `RemoteBroker.Stream`, add `let gridPriority: Bool` and set it in `attach`. Track priority per session — add to `RemoteBroker`:

```swift
    /// Sessions with at least one priority client attached, by
    /// `ObjectIdentifier`. A priority client's grid is never suppressed
    /// under `hidden_only`; `local_wins` still overrides it, because that
    /// setting means the desktop always wins and must keep meaning it.
    private var priorityCounts: [ObjectIdentifier: Int] = [:]

    fileprivate func setPriority(_ on: Bool, for session: PtySession) {
        let key = ObjectIdentifier(session)
        priorityCounts[key] = max(0, (priorityCounts[key] ?? 0) + (on ? 1 : -1))
        if priorityCounts[key] == 0 { priorityCounts[key] = nil }
        applySuppression(to: session)
    }

    fileprivate func applySuppression(to session: PtySession) {
        let hasPriority = priorityCounts[ObjectIdentifier(session)] != nil
        // `remoteGridSuppressed` is only ever true under hidden_only with the
        // panel visible; local_wins suppresses through a different path, so
        // exempting priority here cannot weaken it.
        session.setRemoteGridSuppressed(remoteGridSuppressed && !hasPriority)
    }
```

Replace the existing `attachment.session?.setRemoteGridSuppressed(suppressed)` and the `session.setRemoteGridSuppressed(remoteGridSuppressed)` at `:274` with `applySuppression(to:)`. Call `setPriority(true, for:)` on a priority attach and `setPriority(false, for:)` in `detachTracking`.

Confirm how `local_wins` reaches `PtySession` before writing this — if it also routes through `remoteGridSuppressed`, the priority exemption must additionally check the policy, and `RemoteBroker` needs the `ResizePolicy` passed in. The `testLocalWinsIgnoresPriority` test is what pins this down; make it pass honestly rather than by weakening the assertion.

- [ ] **Step 5: Fix every other `.attach` site**

Run: `swift build 2>&1 | grep -c error`
Then fix each reported site (tests and `Resources/remote/*.js` are unaffected — the JS omits the field and gets `false`).

- [ ] **Step 6: Run and verify**

Run: `swift test --filter RemoteGridPriorityTests`
Expected: PASS (5 tests).

- [ ] **Step 7: Full suite**

Run: `swift test`
Expected: PASS.

- [ ] **Step 8: Commit**

```bash
git add Sources/ Tests/
git commit -m "feat(remote): let a client claim grid priority on attach

A native peer pane is a full-size desktop pane, not a phone, so it asks to
own the grid. hidden_only yields to it; local_wins does not.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

# Phase B — Client side

## Task 6: WebSocket client framing

`WebSocketCodec.encodeFrame` never masks (server frames must not be). RFC 6455 §5.1 requires **client** frames to be masked, so the client needs its own encoder. The existing `WebSocketFrameDecoder` already handles unmasked frames, so it is reused as-is.

**Files:**
- Create: `Sources/QuikTermCore/Peer/WebSocketClientCodec.swift`
- Test: `Tests/QuikTermTests/WebSocketClientCodecTests.swift`

**Interfaces:**
- Produces: `WebSocketClientCodec.handshakeRequest(host:path:key:) -> Data`, `.acceptsHandshake(_ response: Data, key: String) -> Bool`, `.randomKey() -> String`, `.encodeMasked(_:_:mask:) -> Data`

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import QuikTermCore

final class WebSocketClientCodecTests: XCTestCase {
    /// A masked frame must decode, through our own server-side decoder, to
    /// exactly the bytes that went in — the two halves of this app's
    /// WebSocket implementation meeting in the middle.
    func testMaskedFrameDecodesThroughTheServerDecoder() {
        let payload = Data("hello peer".utf8)
        let frame = WebSocketClientCodec.encodeMasked(.text, payload,
                                                      mask: [0x01, 0x02, 0x03, 0x04])
        let frames = WebSocketFrameDecoder().feed(frame)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?.payload, payload)
        XCTAssertEqual(frames.first?.opcode, .text)
    }

    /// The mask bit must actually be set, and the payload must not appear in
    /// the clear — a decoder that tolerates both would hide a missing mask.
    func testMaskedFrameSetsTheMaskBitAndObscuresThePayload() {
        let payload = Data("secret".utf8)
        let frame = WebSocketClientCodec.encodeMasked(.binary, payload,
                                                      mask: [0xAA, 0xBB, 0xCC, 0xDD])
        XCTAssertEqual(frame[1] & 0x80, 0x80, "client frames must set the mask bit")
        XCTAssertFalse(frame.range(of: payload) != nil,
                       "payload must not appear unmasked on the wire")
    }

    func testLargePayloadUsesExtendedLength() {
        let payload = Data(repeating: 0x41, count: 70_000)
        let frame = WebSocketClientCodec.encodeMasked(.binary, payload,
                                                      mask: [1, 2, 3, 4])
        XCTAssertEqual(frame[1] & 0x7F, 127)
        XCTAssertEqual(WebSocketFrameDecoder().feed(frame).first?.payload, payload)
    }

    func testHandshakeRequestHasTheRequiredHeaders() {
        let request = String(decoding: WebSocketClientCodec.handshakeRequest(
            host: "studio:7677", path: "/ws", key: "dGhlIHNhbXBsZSBub25jZQ=="),
                             as: UTF8.self)
        XCTAssertTrue(request.hasPrefix("GET /ws HTTP/1.1\r\n"))
        XCTAssertTrue(request.contains("Host: studio:7677\r\n"))
        XCTAssertTrue(request.contains("Upgrade: websocket\r\n"))
        XCTAssertTrue(request.contains("Sec-WebSocket-Version: 13\r\n"))
        XCTAssertTrue(request.hasSuffix("\r\n\r\n"))
    }

    /// Verified against our own server's acceptKey, so the two can never
    /// disagree about the handshake.
    func testAcceptsAWellFormedResponse() {
        let key = "dGhlIHNhbXBsZSBub25jZQ=="
        let response = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\n"
            + "Sec-WebSocket-Accept: \(WebSocketCodec.acceptKey(key))\r\n\r\n"
        XCTAssertTrue(WebSocketClientCodec.acceptsHandshake(Data(response.utf8), key: key))
    }

    func testRejectsAWrongAcceptKey() {
        let response = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Sec-WebSocket-Accept: wrong\r\n\r\n"
        XCTAssertFalse(WebSocketClientCodec.acceptsHandshake(Data(response.utf8),
                                                             key: "dGhlIHNhbXBsZSBub25jZQ=="))
    }

    func testRejectsANon101Status() {
        let key = "dGhlIHNhbXBsZSBub25jZQ=="
        let response = "HTTP/1.1 401 Unauthorized\r\n"
            + "Sec-WebSocket-Accept: \(WebSocketCodec.acceptKey(key))\r\n\r\n"
        XCTAssertFalse(WebSocketClientCodec.acceptsHandshake(Data(response.utf8), key: key))
    }

    func testRandomKeyIsSixteenBytesBase64() {
        let key = WebSocketClientCodec.randomKey()
        XCTAssertEqual(Data(base64Encoded: key)?.count, 16)
        XCTAssertNotEqual(key, WebSocketClientCodec.randomKey())
    }
}
```

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter WebSocketClientCodecTests`
Expected: FAIL — cannot find `WebSocketClientCodec`.

- [ ] **Step 3: Implement**

Create `Sources/QuikTermCore/Peer/WebSocketClientCodec.swift`:

```swift
import Foundation
import Security

/// The client half of this app's WebSocket implementation. `WebSocketCodec`
/// is the server half and deliberately never masks (RFC 6455 §5.1 forbids
/// it for server frames); §5.1 equally *requires* it for client frames, so
/// the two cannot share an encoder. Framing is verified against
/// `WebSocketFrameDecoder` in tests, which is what keeps them honest.
enum WebSocketClientCodec {
    /// 16 random bytes, base64 — RFC 6455 §4.1. `SecRandomCopyBytes`
    /// matches how `RemoteAuth` mints its token.
    static func randomKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
    }

    static func randomMask() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes
    }

    static func handshakeRequest(host: String, path: String, key: String) -> Data {
        Data(("GET \(path) HTTP/1.1\r\n"
            + "Host: \(host)\r\n"
            + "Upgrade: websocket\r\n"
            + "Connection: Upgrade\r\n"
            + "Sec-WebSocket-Key: \(key)\r\n"
            + "Sec-WebSocket-Version: 13\r\n\r\n").utf8)
    }

    /// Status line must be 101 *and* the accept key must match. Checking
    /// only the key would accept a 200 from an unrelated HTTP server that
    /// happened to echo the header.
    static func acceptsHandshake(_ response: Data, key: String) -> Bool {
        let text = String(decoding: response, as: UTF8.self)
        guard let statusLine = text.split(separator: "\r\n").first,
              statusLine.contains(" 101") else { return false }
        return text.range(of: "Sec-WebSocket-Accept: \(WebSocketCodec.acceptKey(key))",
                          options: .caseInsensitive) != nil
    }

    static func encodeMasked(_ opcode: WSOpcode, _ payload: Data,
                             mask: [UInt8] = randomMask()) -> Data {
        precondition(mask.count == 4)
        var out = Data([0x80 | opcode.rawValue])
        switch payload.count {
        case ..<126:
            out.append(0x80 | UInt8(payload.count))
        case ..<65536:
            out.append(0x80 | 126)
            var be = UInt16(payload.count).bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        default:
            out.append(0x80 | 127)
            var be = UInt64(payload.count).bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        out.append(contentsOf: mask)
        var masked = payload
        for i in masked.indices {
            masked[i] ^= mask[(i - masked.startIndex) % 4]
        }
        out.append(masked)
        return out
    }
}
```

`WSOpcode` and `WebSocketFrameDecoder` are currently internal to the module — no access-level change is needed since `Peer/` is in the same target.

- [ ] **Step 4: Run and verify**

Run: `swift test --filter WebSocketClientCodecTests`
Expected: PASS (8 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Peer/WebSocketClientCodec.swift \
        Tests/QuikTermTests/WebSocketClientCodecTests.swift
git commit -m "feat(peer): add client-side WebSocket framing

Client frames must be masked; server frames must not be. The tests verify
the new encoder against our own server decoder, so the halves cannot drift.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 7: `RemoteTabMirror` — the pure differ

The heart of the feature, and entirely free of sockets, ghostty and the main thread.

**Files:**
- Create: `Sources/QuikTermCore/Peer/RemoteTabMirror.swift`
- Test: `Tests/QuikTermTests/RemoteTabMirrorTests.swift`

**Interfaces:**
- Produces: `MirrorState`, `PaneStyle`, `MirrorOperation`, `RemoteTabMirror.plan(current:desired:) -> [MirrorOperation]`, `MirrorState.init(tab: TabInfo)`
- Consumed by: Task 10

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
import QuikTermControl
@testable import QuikTermCore

final class RemoteTabMirrorTests: XCTestCase {
    private func state(_ ids: [String], layout: LayoutNode? = nil,
                       styles: [String: PaneStyle] = [:],
                       tabTitle: String? = nil,
                       tabColor: String? = nil) -> MirrorState {
        MirrorState(paneIDs: Set(ids), layout: layout, paneStyles: styles,
                    tabTitle: tabTitle, tabColor: tabColor)
    }

    func testIdenticalStatesPlanNothing() {
        let s = state(["%1"], layout: .leaf(pane: "%1"))
        XCTAssertTrue(RemoteTabMirror.plan(current: s, desired: s).isEmpty)
    }

    func testANewPeerPaneIsCreatedBeforeTheReshape() {
        let current = state(["%1"], layout: .leaf(pane: "%1"))
        let desired = state(["%1", "%2"],
                            layout: .split(sideBySide: true, ratio: 0.5,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%2")))
        let ops = RemoteTabMirror.plan(current: current, desired: desired)
        guard let createIndex = ops.firstIndex(of: .createPane("%2")),
              let reshapeIndex = ops.firstIndex(where: {
                  if case .reshape = $0 { return true } else { return false } })
        else { return XCTFail("expected a create and a reshape, got \(ops)") }
        XCTAssertLessThan(createIndex, reshapeIndex,
                          "a pane must exist before the tree referencing it is built")
    }

    /// Removal must follow the reshape: tearing a pane down while the old
    /// tree still references it would orphan the view.
    func testAVanishedPaneIsRemovedAfterTheReshape() {
        let current = state(["%1", "%2"],
                            layout: .split(sideBySide: true, ratio: 0.5,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%2")))
        let desired = state(["%1"], layout: .leaf(pane: "%1"))
        let ops = RemoteTabMirror.plan(current: current, desired: desired)
        guard let removeIndex = ops.firstIndex(of: .removePane("%2")),
              let reshapeIndex = ops.firstIndex(where: {
                  if case .reshape = $0 { return true } else { return false } })
        else { return XCTFail("expected a remove and a reshape, got \(ops)") }
        XCTAssertLessThan(reshapeIndex, removeIndex)
    }

    func testARatioChangeAlonePlansOnlyAReshape() {
        let current = state(["%1", "%2"],
                            layout: .split(sideBySide: true, ratio: 0.5,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%2")))
        let desired = state(["%1", "%2"],
                            layout: .split(sideBySide: true, ratio: 0.7,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%2")))
        XCTAssertEqual(RemoteTabMirror.plan(current: current, desired: desired),
                       [.reshape(desired.layout!)])
    }

    func testAPaneTitleChangePlansARetitle() {
        let current = state(["%1"], layout: .leaf(pane: "%1"),
                            styles: ["%1": PaneStyle(title: "old", color: nil)])
        let desired = state(["%1"], layout: .leaf(pane: "%1"),
                            styles: ["%1": PaneStyle(title: "new", color: "teal")])
        XCTAssertEqual(RemoteTabMirror.plan(current: current, desired: desired),
                       [.retitlePane(id: "%1", title: "new", color: "teal")])
    }

    func testATabTitleOrColourChangePlansARetitleTab() {
        let current = state(["%1"], layout: .leaf(pane: "%1"), tabTitle: "a")
        let desired = state(["%1"], layout: .leaf(pane: "%1"),
                            tabTitle: "b", tabColor: "red")
        XCTAssertEqual(RemoteTabMirror.plan(current: current, desired: desired),
                       [.retitleTab(title: "b", color: "red")])
    }

    /// A new pane must not also generate a retitle — its style is applied
    /// when it is built, and a duplicate would make the plan's length depend
    /// on ordering rather than on what actually changed.
    func testANewPaneDoesNotAlsoPlanARetitle() {
        let current = state(["%1"], layout: .leaf(pane: "%1"))
        let desired = state(["%1", "%2"],
                            layout: .split(sideBySide: false, ratio: 0.5,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%2")),
                            styles: ["%2": PaneStyle(title: "new", color: nil)])
        let ops = RemoteTabMirror.plan(current: current, desired: desired)
        XCTAssertFalse(ops.contains { if case .retitlePane(let id, _, _) = $0 {
            return id == "%2" } else { return false } })
    }

    func testMirrorStateReadsATabInfo() {
        let tab = TabInfo(
            id: "@1", position: 1, title: "build", active: true,
            panes: [PaneInfo(id: "%1", name: nil, pwd: nil, busy: false,
                             focused: true, width: 80, height: 24,
                             title: "src", color: "blue")],
            color: "red", layout: .leaf(pane: "%1"))
        let s = MirrorState(tab: tab)
        XCTAssertEqual(s.paneIDs, ["%1"])
        XCTAssertEqual(s.layout, .leaf(pane: "%1"))
        XCTAssertEqual(s.paneStyles["%1"], PaneStyle(title: "src", color: "blue"))
        XCTAssertEqual(s.tabTitle, "build")
        XCTAssertEqual(s.tabColor, "red")
    }

    /// A tab with no layout is a single unsplit pane; the mirror must not
    /// need a special case for it downstream.
    func testATabWithoutALayoutBecomesASingleLeaf() {
        let tab = TabInfo(id: "@1", position: 1, title: "t", active: true,
                          panes: [PaneInfo(id: "%9", name: nil, pwd: nil,
                                           busy: false, focused: true,
                                           width: 80, height: 24)])
        XCTAssertEqual(MirrorState(tab: tab).layout, .leaf(pane: "%9"))
    }
}
```

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter RemoteTabMirrorTests`
Expected: FAIL — cannot find `MirrorState`.

- [ ] **Step 3: Implement**

Create `Sources/QuikTermCore/Peer/RemoteTabMirror.swift`:

```swift
import Foundation
import QuikTermControl

/// A pane's appearance as the peer reports it.
struct PaneStyle: Equatable {
    var title: String?
    var color: String?
}

/// What a mirrored tab looks like — used for both sides of the diff, so a
/// test can build a "desired" state as easily as the code reads one off a
/// `TabInfo`.
struct MirrorState: Equatable {
    var paneIDs: Set<String>
    var layout: LayoutNode?
    var paneStyles: [String: PaneStyle]
    var tabTitle: String?
    var tabColor: String?

    init(paneIDs: Set<String>, layout: LayoutNode?,
         paneStyles: [String: PaneStyle],
         tabTitle: String?, tabColor: String?) {
        self.paneIDs = paneIDs
        self.layout = layout
        self.paneStyles = paneStyles
        self.tabTitle = tabTitle
        self.tabColor = tabColor
    }

    /// `TabInfo.layout` is nil for an unsplit tab. Normalising that to a
    /// single `.leaf` here means nothing downstream needs the special case.
    init(tab: TabInfo) {
        paneIDs = Set(tab.panes.map(\.id))
        layout = tab.layout ?? tab.panes.first.map { .leaf(pane: $0.id) }
        paneStyles = Dictionary(uniqueKeysWithValues: tab.panes.map {
            ($0.id, PaneStyle(title: $0.title, color: $0.color))
        })
        tabTitle = tab.title
        tabColor = tab.color
    }
}

enum MirrorOperation: Equatable {
    case createPane(String)
    case removePane(String)
    case reshape(LayoutNode)
    case retitlePane(id: String, title: String?, color: String?)
    case retitleTab(title: String?, color: String?)
}

/// Turns "what the peer says its tab looks like" into the ordered edits that
/// make the local tab match. Pure: no views, no sockets, no main thread —
/// which is why the ordering rules below are testable at all.
enum RemoteTabMirror {
    /// Order is load-bearing:
    ///
    /// 1. **create** before **reshape** — the tree names panes that must
    ///    already exist.
    /// 2. **reshape** before **remove** — removing while the old tree still
    ///    references a pane orphans its view.
    /// 3. **retitle** last, and never for a pane created in this same plan:
    ///    a new pane is built with its style already applied, so emitting
    ///    both would make the plan's length depend on ordering rather than
    ///    on what changed.
    static func plan(current: MirrorState, desired: MirrorState) -> [MirrorOperation] {
        var ops: [MirrorOperation] = []

        let added = desired.paneIDs.subtracting(current.paneIDs).sorted()
        let removed = current.paneIDs.subtracting(desired.paneIDs).sorted()

        ops += added.map { .createPane($0) }

        if current.layout != desired.layout, let layout = desired.layout {
            ops.append(.reshape(layout))
        }

        ops += removed.map { .removePane($0) }

        for id in desired.paneIDs.subtracting(added).sorted() {
            let new = desired.paneStyles[id] ?? PaneStyle()
            guard current.paneStyles[id] ?? PaneStyle() != new else { continue }
            ops.append(.retitlePane(id: id, title: new.title, color: new.color))
        }

        if current.tabTitle != desired.tabTitle || current.tabColor != desired.tabColor {
            ops.append(.retitleTab(title: desired.tabTitle, color: desired.tabColor))
        }
        return ops
    }
}
```

`PaneStyle` needs a zero-argument default for the `?? PaneStyle()` above — add `init(title: String? = nil, color: String? = nil)`.

- [ ] **Step 4: Run and verify**

Run: `swift test --filter RemoteTabMirrorTests`
Expected: PASS (9 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Peer/RemoteTabMirror.swift \
        Tests/QuikTermTests/RemoteTabMirrorTests.swift
git commit -m "feat(peer): add the mirror differ

Pure function from two tab states to ordered edits. Create before reshape,
reshape before remove, retitle last -- each rule has a test that fails if
the order is swapped.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 8: `RemotePaneSession` — the socket shim

**Files:**
- Create: `Sources/QuikTermCore/Peer/RemotePaneSession.swift`
- Test: `Tests/QuikTermTests/RemotePaneSessionTests.swift`

**Interfaces:**
- Produces: `RemotePaneSession(streamId:)`, `.socketPath: String`, `.streamId: UInt8`, `.onOutbound: ((Data) -> Void)?`, `.onResize: ((UInt16, UInt16) -> Void)?`, `.onRelayClosed: (() -> Void)?`, `.deliver(_ data: Data)`, `.close()`, `.isRelayConnectedForTesting: Bool`
- Consumes: `MuxFrameCodec`, `MuxFrameDecoder`, `UnixSocketAddress` (all in `QuikTermMuxShared`)

Model the listener/accept/read plumbing directly on `PtySession.startRelayListener`/`acceptRelay`/`drainRelay` (`PtySession.swift:337-430`) — same socket, same framing, same non-blocking write buffering. The difference is only what sits behind it.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import QuikTermCore
@testable import QuikTermMuxShared

final class RemotePaneSessionTests: XCTestCase {
    /// Same helper as PtySessionRelayTests: a bounded receive timeout so a
    /// regression fails this test instead of hanging the suite in read(2).
    private func connect(_ path: String) -> Int32 {
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard var addr = UnixSocketAddress.make(path: path) else {
            XCTFail("socket path too long: \(path)")
            return sock
        }
        let rc = UnixSocketAddress.withSockaddr(&addr) {
            Darwin.connect(sock, $0, UnixSocketAddress.size)
        }
        XCTAssertEqual(rc, 0, "connect to \(path)")
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        return sock
    }

    private func wait(_ timeout: TimeInterval = 5,
                      until condition: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { usleep(20_000) }
    }

    func testRelayBytesBecomeOutboundBytes() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let outbound = Locked(Data())
        session.onOutbound = { data in outbound.with { $0.append(data) } }

        let sock = connect(session.socketPath)
        defer { close(sock) }
        let frame = MuxFrameCodec.encode(.data(Data("typed\n".utf8)))
        frame.withUnsafeBytes { _ = write(sock, $0.baseAddress, $0.count) }

        wait { String(decoding: outbound.value, as: UTF8.self).contains("typed") }
        XCTAssertTrue(String(decoding: outbound.value, as: UTF8.self).contains("typed"))
    }

    func testDeliveredBytesReachTheRelayAsDataFrames() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let sock = connect(session.socketPath)
        defer { close(sock) }
        // Give accept() a moment before writing to the relay side.
        wait { session.isRelayConnectedForTesting }

        session.deliver(Data("from peer\n".utf8))

        var buf = [UInt8](repeating: 0, count: 4096)
        let decoder = MuxFrameDecoder()
        var seen = Data()
        let deadline = Date().addingTimeInterval(5)
        while !String(decoding: seen, as: UTF8.self).contains("from peer"),
              Date() < deadline {
            let n = read(sock, &buf, buf.count)
            guard n > 0 else { continue }
            for f in decoder.feed(Data(buf[0..<n])) {
                if case .data(let d) = f { seen.append(d) }
            }
        }
        XCTAssertTrue(String(decoding: seen, as: UTF8.self).contains("from peer"))
    }

    func testWinsizeFramesBecomeResizeCallbacks() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let grid = Locked<(UInt16, UInt16)?>(nil)
        session.onResize = { cols, rows in grid.set((cols, rows)) }

        let sock = connect(session.socketPath)
        defer { close(sock) }
        let frame = MuxFrameCodec.encode(.winsize(cols: 150, rows: 42))
        frame.withUnsafeBytes { _ = write(sock, $0.baseAddress, $0.count) }

        wait { grid.value != nil }
        XCTAssertEqual(grid.value?.0, 150)
        XCTAssertEqual(grid.value?.1, 42)
    }

    /// The relay socket closing must be observable, so the controller can
    /// send `detach` — and must NOT be reported as terminal output.
    func testRelayDisconnectFiresOnRelayClosed() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let closed = Locked(false)
        session.onRelayClosed = { closed.set(true) }
        let sock = connect(session.socketPath)
        wait { session.isRelayConnectedForTesting }
        close(sock)
        wait { closed.value }
        XCTAssertTrue(closed.value)
    }

    /// close() must unlink the socket: a stale entry would leak one file per
    /// mirrored pane for the life of the process.
    func testCloseUnlinksTheSocket() throws {
        let session = try RemotePaneSession(streamId: 0)
        let path = session.socketPath
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        session.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }
}

/// Minimal lock box so callbacks arriving on the session queue can be read
/// from the test thread without a data race.
final class Locked<T> {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ value: T) { lock.lock(); stored = value; lock.unlock() }
}

extension Locked where T == Data {
    func mutate(_ body: (inout Data, Data) -> Void) { }
}
```

Replace that placeholder `mutate` extension with a real one when writing the file:

```swift
extension Locked {
    func with(_ body: (inout T) -> Void) {
        lock.lock(); body(&stored); lock.unlock()
    }
}
```

and use `outbound.with { $0.append(data) }` in the first test. (`lock`/`stored` need to be `fileprivate` for that, or put `with` on the class itself — prefer the latter.)

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter RemotePaneSessionTests`
Expected: FAIL — cannot find `RemotePaneSession`.

- [ ] **Step 3: Implement**

Create `Sources/QuikTermCore/Peer/RemotePaneSession.swift`. Read `PtySession.swift:337-430` first and mirror its listener, accept, drain and buffered-write structure exactly; the class below is that structure with the pty replaced by callbacks:

```swift
import Foundation
import Darwin
import QuikTermMuxShared

/// What answers `quikterm-relay`'s socket for a *mirrored* pane. Where
/// `PtySession` has a forkpty'd shell behind the socket, this has a
/// WebSocket to a peer — but the relay cannot tell, because both speak the
/// same mux framing over the same unix socket. That is the whole trick: the
/// ghostty surface is unmodified.
///
/// Deliberately NOT a `PtySession` subclass and sharing no protocol with it.
/// The only thing the pane factory needs from either is `socketPath`.
final class RemotePaneSession {
    let streamId: UInt8
    let socketPath: String

    /// Bytes the user typed, for the client to send as a binary frame.
    var onOutbound: ((Data) -> Void)?
    /// Ghostty's grid changed; the client sends `resize`.
    var onResize: ((UInt16, UInt16) -> Void)?
    /// The relay went away (pane closed locally). The controller sends
    /// `detach` — never `close-tab`: closing a mirror must not kill the
    /// peer's shell.
    var onRelayClosed: (() -> Void)?

    private let queue = DispatchQueue(label: "quikterm.remote-pane")
    private var listenFD: Int32 = -1
    private var relayFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var relaySource: DispatchSourceRead?
    private var decoder = MuxFrameDecoder()
    private var pendingWrite = Data()
    private var writeSource: DispatchSourceWrite?
    private var closed = false

    /// Same cap and reasoning as `PtySession.relayPendingCap`.
    private static let pendingCap = 4 << 20

    init(streamId: UInt8) throws {
        self.streamId = streamId
        let id = String(format: "%08x", UInt32.random(in: .min ... .max))
        self.socketPath = NSTemporaryDirectory() + "qtpeer-\(id).sock"
        try startListener()
    }

    var isRelayConnectedForTesting: Bool { queue.sync { relayFD >= 0 } }

    /// Peer bytes → ghostty.
    func deliver(_ data: Data) {
        queue.async { [self] in
            guard !closed, relayFD >= 0 else { return }
            enqueue(MuxFrameCodec.encode(.data(data)))
        }
    }

    func close() {
        queue.sync { [self] in
            guard !closed else { return }
            closed = true
            acceptSource?.cancel(); acceptSource = nil
            relaySource?.cancel(); relaySource = nil
            writeSource?.cancel(); writeSource = nil
            if relayFD >= 0 { Darwin.close(relayFD); relayFD = -1 }
            if listenFD >= 0 { Darwin.close(listenFD); listenFD = -1 }
            unlink(socketPath)
        }
    }

    deinit { close() }

    // Implement startListener/accept/drain/enqueue by mirroring
    // PtySession.startRelayListener, acceptRelay, drainRelay and the relay
    // write-buffering path. Key points:
    //   - unlink(socketPath) before bind, so a stale socket cannot fail it
    //   - fcntl O_NONBLOCK on the accepted fd, as PtySession does
    //   - drain: decoder.feed -> .data => onOutbound, .winsize => onResize
    //   - a 0-byte read or POLLHUP => onRelayClosed, dispatched to main
}
```

Fill in the four private methods against `PtySession`'s versions. Do not invent new socket handling — the existing code already solves short writes, `EAGAIN`, and the pending cap.

- [ ] **Step 4: Run and verify**

Run: `swift test --filter RemotePaneSessionTests`
Expected: PASS (5 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Peer/RemotePaneSession.swift \
        Tests/QuikTermTests/RemotePaneSessionTests.swift
git commit -m "feat(peer): add the relay-facing pane session

Answers quikterm-relay's socket with peer bytes instead of a pty's. The
relay cannot tell the difference, so the ghostty surface is unmodified.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 9: `PeerClient` — connection, handshake, auth, backoff

**Files:**
- Create: `Sources/QuikTermCore/Peer/PeerClient.swift`
- Test: `Tests/QuikTermTests/PeerClientTests.swift`

**Interfaces:**
- Produces: `PeerClient(origin:token:scheduler:)`, `.onMessage: ((RemoteServerMessage) -> Void)?`, `.onBinary: ((UInt8, Data) -> Void)?`, `.onStateChange: ((PeerClient.State) -> Void)?`, `.send(_ message: RemoteClientMessage)`, `.sendBinary(streamId:_:)`, `.start()`, `.stop()`, `.isLive: Bool`, `PeerClient.State` = `.connecting | .live | .retrying(after: TimeInterval) | .refused(String)`
- Also produces `protocol PeerSending { func send(_:); func sendBinary(streamId:_:) }`, which `PeerClient` conforms to — Task 11's controller depends on the protocol so it can be tested without a socket.
- Consumes: Tasks 1 and 6

Test against a **real loopback `RemoteServer`** rather than a mock — `RemoteServerTests` already stands one up, so reuse that harness. It exercises the handshake, masking and auth end to end and catches exactly the mistakes a mock would paper over.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
import QuikTermControl
@testable import QuikTermCore

final class PeerClientTests: XCTestCase {
    /// Stands up a real RemoteServer on an ephemeral port and points a
    /// PeerClient at it. A mocked peer would not exercise masking, the
    /// handshake, or auth -- the three things most likely to be wrong.
    private func liveServer() throws -> (RemoteServer, UInt16, String) { /* see below */ }

    func testConnectsAuthenticatesAndReceivesSessions() throws {
        let (server, port, token) = try liveServer()
        defer { server.stop() }
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)", token: token)
        let tabs = Locked<[TabInfo]>([])
        client.onMessage = { if case .sessions(let t, _) = $0 { tabs.set(t) } }
        client.start()
        defer { client.stop() }
        wait(for: 5) { !tabs.value.isEmpty }
        XCTAssertFalse(tabs.value.isEmpty, "an authed client is pushed sessions")
    }

    func testGoesLiveOnlyAfterAuthed() throws {
        let (server, port, token) = try liveServer()
        defer { server.stop() }
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)", token: token)
        let states = Locked<[String]>([])
        client.onStateChange = { states.with { $0.append("\($0.isEmpty ? "" : "")\($1)") } }
        client.start()
        defer { client.stop() }
        wait(for: 5) { states.value.contains { $0.contains("live") } }
        XCTAssertEqual(states.value.first { $0.contains("connecting") } != nil, true)
    }

    /// A wrong token must NOT retry: RemoteAuth allows 3 failures per 300s
    /// per host, so backoff against a rotated token locks you out of your
    /// own Mac for five minutes at a time.
    func testABadTokenRefusesWithoutRetrying() throws {
        let (server, port, _) = try liveServer()
        defer { server.stop() }
        let scheduler = ManualScheduler()
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)",
                                token: "definitely-wrong", scheduler: scheduler)
        let refused = Locked(false)
        client.onStateChange = { if case .refused = $0 { refused.set(true) } }
        client.start()
        defer { client.stop() }
        wait(for: 5) { refused.value }
        XCTAssertTrue(refused.value)
        XCTAssertEqual(scheduler.scheduledCount, 0, "auth failure must not schedule a retry")
    }

    /// A dead peer retries with growing delays, capped.
    func testTransportFailureBacksOffAndCaps() {
        let scheduler = ManualScheduler()
        let client = PeerClient(origin: "ws://127.0.0.1:1",   // nothing listening
                                token: "t", scheduler: scheduler)
        client.start()
        defer { client.stop() }
        wait(for: 5) { scheduler.scheduledCount >= 1 }
        XCTAssertEqual(scheduler.delays.first ?? 0, 1, accuracy: 0.001)
        for _ in 0..<8 { scheduler.fireNext() }
        XCTAssertLessThanOrEqual(scheduler.delays.last ?? 0, 30)
        XCTAssertGreaterThan(scheduler.delays.last ?? 0, scheduler.delays.first ?? 0)
    }

    func testBinaryFramesAreRoutedByStreamId() throws {
        let (server, port, token) = try liveServer()
        defer { server.stop() }
        let client = PeerClient(origin: "ws://127.0.0.1:\(port)", token: token)
        let got = Locked<(UInt8, Data)?>(nil)
        client.onBinary = { id, data in got.set((id, data)) }
        client.start()
        defer { client.stop() }
        wait(for: 5) { client.isLive }
        client.send(.attach(target: "%1", streamId: 3, cols: 80, rows: 24,
                            gridPriority: true))
        client.sendBinary(streamId: 3, Data("echo hi\n".utf8))
        wait(for: 5) { got.value != nil }
        XCTAssertEqual(got.value?.0, 3)
    }

    private func wait(for timeout: TimeInterval, until c: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !c(), Date() < deadline { usleep(20_000) }
    }
}

/// Manual clock, so backoff is asserted rather than slept through.
final class ManualScheduler: ControlScheduling {
    private(set) var delays: [Double] = []
    private var pending: [() -> Void] = []
    var scheduledCount: Int { delays.count }
    func after(_ seconds: Double, _ work: @escaping () -> Void) {
        delays.append(seconds)
        pending.append(work)
    }
    func fireNext() {
        guard !pending.isEmpty else { return }
        pending.removeFirst()()
    }
}
```

Write `liveServer()` by copying `RemoteServerTests.setUpWithError`'s server construction (read that file), returning the server, its `boundPort`, and the token its `RemoteAuth` minted. Fix the `onStateChange` closure in `testGoesLiveOnlyAfterAuthed` to simply append `"\(state)"` — the version above is garbled; write it as:

```swift
        client.onStateChange = { state in states.with { $0.append("\(state)") } }
```

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter PeerClientTests`
Expected: FAIL — cannot find `PeerClient`.

- [ ] **Step 3: Implement**

Create `Sources/QuikTermCore/Peer/PeerClient.swift` using `NWConnection` (the same framework `RemoteServer` uses). Structure:

```swift
import Foundation
import Network

/// One WebSocket to one peer QuikTerm. Shared by every mirrored tab from
/// that peer -- streams, not connections, are per-pane, so a peer with two
/// mirrored tabs still holds one socket.
final class PeerClient {
    enum State: Equatable {
        case connecting
        case live
        case retrying(after: TimeInterval)
        /// Terminal: the peer answered and said no. Never retried.
        case refused(String)
    }

    var onMessage: ((RemoteServerMessage) -> Void)?
    var onBinary: ((UInt8, Data) -> Void)?
    var onStateChange: ((State) -> Void)?

    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private let useTLS: Bool
    private let path: String
    private let token: String
    private let scheduler: ControlScheduling
    private let queue = DispatchQueue(label: "quikterm.peer-client")

    private var connection: NWConnection?
    private var handshakeKey = ""
    private var handshakeBuffer = Data()
    private var upgraded = false
    private var decoder = WebSocketFrameDecoder()
    private var attempt = 0
    private var stopped = false

    /// 1s doubling to a 30s cap. The cap matters more than the curve: a
    /// laptop lid closed overnight should reconnect within half a minute of
    /// opening, not after an hour of exponential growth.
    private static let baseDelay: TimeInterval = 1
    private static let maxDelay: TimeInterval = 30

    // init parses `origin` ("ws://host:port" / "wss://host:port"), defaulting
    // the port to 7677 for ws and 443 for wss, and the path to "/ws".
    //
    // start()  -> connect, send handshakeRequest, buffer until "\r\n\r\n",
    //             verify with acceptsHandshake, then send .auth(token:).
    // On `.authed`  -> attempt = 0, state = .live
    // On `.error(code: "auth", ...)` or a 401 -> state = .refused, NO retry.
    // On transport failure -> state = .retrying(after: delay), scheduler.after
    //   with min(baseDelay * pow(2, attempt), maxDelay), attempt += 1.
    //
    // Text frames  -> RemoteServerMessage.decode -> onMessage
    // Binary frames -> first byte is the stream id -> onBinary(id, rest)
    // send(_:)      -> encodeMasked(.text, message.encoded())
    // sendBinary    -> encodeMasked(.binary, [streamId] + data)
}
```

Write the bodies out fully. Two details that are easy to get wrong:

- **The handshake response and the first WebSocket frames can arrive in one TCP read.** Buffer, find `\r\n\r\n`, verify the prefix, then feed *the remainder* to the frame decoder — dropping it loses the `hello` frame.
- **`WebSocketFrameDecoder.failed`** must be checked after every `feed`; when set, tear the connection down and go to `.retrying`.

`ControlScheduling` (`AppFacade.swift:84`) is the existing time seam; default the parameter to a real implementation that wraps `queue.asyncAfter`.

- [ ] **Step 4: Run and verify**

Run: `swift test --filter PeerClientTests`
Expected: PASS (5 tests).

- [ ] **Step 5: Full suite**

Run: `swift test`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add Sources/QuikTermCore/Peer/PeerClient.swift \
        Tests/QuikTermTests/PeerClientTests.swift
git commit -m "feat(peer): add the peer WebSocket client

One connection per peer, streams per pane. Backs off on transport failure
and refuses outright on a bad token -- RemoteAuth's 3-strike cooldown makes
blind retry a self-inflicted lockout.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 10: `PeerStore`, and moving `PeerTokenStore`

**Files:**
- Move: `Sources/QuikTermCore/Browser/PeerTokenStore.swift` → `Sources/QuikTermCore/Peer/PeerTokenStore.swift`
- Create: `Sources/QuikTermCore/Peer/PeerStore.swift`
- Test: `Tests/QuikTermTests/PeerStoreTests.swift`

**Interfaces:**
- Produces: `struct Peer: Codable, Equatable { var id: UUID; var name: String; var origin: String }`, `PeerStore.load() -> [Peer]`, `.save(_:)`, `.add(name:origin:) -> Peer`, `.remove(id:)`

Follow `Bookmark.swift` / `SavedTabStore.swift` exactly — read both first. JSON under `QuikPaths.applicationSupport`, deliberately **not** `config.toml`, because `writeConfigBack()` does not preserve comments.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import QuikTermCore

final class PeerStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("peerstore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testAddThenLoadRoundTrips() {
        let store = PeerStore(url: dir.appendingPathComponent("peers.json"))
        let peer = store.add(name: "studio", origin: "ws://studio:7677")
        XCTAssertEqual(store.load(), [peer])
    }

    func testRemoveDropsThePeer() {
        let store = PeerStore(url: dir.appendingPathComponent("peers.json"))
        let peer = store.add(name: "studio", origin: "ws://studio:7677")
        store.remove(id: peer.id)
        XCTAssertTrue(store.load().isEmpty)
    }

    /// A missing file is an empty list, not a crash -- first launch.
    func testMissingFileLoadsEmpty() {
        XCTAssertTrue(PeerStore(url: dir.appendingPathComponent("nope.json")).load().isEmpty)
    }

    /// A corrupt file must not take the app down on launch.
    func testCorruptFileLoadsEmpty() throws {
        let url = dir.appendingPathComponent("peers.json")
        try Data("{{{not json".utf8).write(to: url)
        XCTAssertTrue(PeerStore(url: url).load().isEmpty)
    }

    /// The token never belongs in this file -- it lives in the Keychain.
    func testPeerHasNoTokenField() throws {
        let store = PeerStore(url: dir.appendingPathComponent("peers.json"))
        _ = store.add(name: "studio", origin: "ws://studio:7677")
        let raw = try String(contentsOf: dir.appendingPathComponent("peers.json"),
                             encoding: .utf8)
        XCTAssertFalse(raw.lowercased().contains("token"))
    }
}
```

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter PeerStoreTests`
Expected: FAIL — cannot find `PeerStore`.

- [ ] **Step 3: Move `PeerTokenStore` and add `PeerStore`**

```bash
git mv Sources/QuikTermCore/Browser/PeerTokenStore.swift \
       Sources/QuikTermCore/Peer/PeerTokenStore.swift
```

No code change is needed in the moved file — same module, same access levels. Then write `PeerStore.swift` mirroring `SavedTabStore.swift`'s load/save/atomic-write shape.

- [ ] **Step 4: Run and verify**

Run: `swift test --filter PeerStoreTests`
Expected: PASS (5 tests).

- [ ] **Step 5: Full suite**

Run: `swift test`
Expected: PASS — the move is source-neutral.

- [ ] **Step 6: Commit**

```bash
git add -A Sources/QuikTermCore Tests/QuikTermTests/PeerStoreTests.swift
git commit -m "feat(peer): add PeerStore and move PeerTokenStore out of Browser

Two features share the token store now, so Browser/ is no longer an honest
home for it. Peers are JSON, not config.toml, for the same reason bookmarks
are: writeConfigBack does not preserve comments.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 11: `RemoteTabController` — wiring a mirrored tab together

Owns one mirrored tab: a `PeerClient` reference, a `RemotePaneSession` per pane, and the application of `RemoteTabMirror` plans.

**Files:**
- Create: `Sources/QuikTermCore/Peer/RemoteTabController.swift`
- Test: `Tests/QuikTermTests/RemoteTabControllerTests.swift`

**Interfaces:**
- Consumes: `PeerClient` (Task 9), `RemotePaneSession` (Task 8), `RemoteTabMirror` (Task 7)
- Produces: `RemoteTabController(client:peerTabID:paneFactory:)`, `.apply(_ tabs: [TabInfo])`, `.streamID(forPeerPane:) -> UInt8?`, `.close()`

Test it with a **fake pane factory** that records calls — no ghostty, no views. That keeps the controller's logic (stream allocation, attach/detach, plan application) testable in isolation.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
import QuikTermControl
@testable import QuikTermCore

final class RemoteTabControllerTests: XCTestCase {
    private func tab(_ paneIDs: [String], layout: LayoutNode? = nil,
                     title: String = "t") -> TabInfo {
        TabInfo(id: "@1", position: 1, title: title, active: true,
                panes: paneIDs.map {
                    PaneInfo(id: $0, name: nil, pwd: nil, busy: false,
                             focused: false, width: 80, height: 24)
                },
                layout: layout)
    }

    func testFirstApplyCreatesAPaneAndAttachesAStream() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        XCTAssertEqual(harness.factory.created, ["%1"])
        XCTAssertEqual(harness.sentAttachTargets(), ["%1"])
    }

    /// Every attach from a native mirror claims grid priority -- that is the
    /// whole point of the field.
    func testAttachClaimsGridPriority() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        guard case .attach(_, _, _, _, let priority)? = harness.sentAttaches().first else {
            return XCTFail("no attach sent")
        }
        XCTAssertTrue(priority)
    }

    func testASecondPaneOnThePeerGetsItsOwnStream() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.apply([tab(["%1", "%2"],
                                      layout: .split(sideBySide: true, ratio: 0.5,
                                                     first: .leaf(pane: "%1"),
                                                     second: .leaf(pane: "%2")))])
        XCTAssertEqual(harness.factory.created, ["%1", "%2"])
        XCTAssertEqual(Set(harness.sentAttachTargets()), ["%1", "%2"])
        XCTAssertNotEqual(harness.controller.streamID(forPeerPane: "%1"),
                          harness.controller.streamID(forPeerPane: "%2"))
    }

    /// A pane that vanishes on the peer is detached, not closed -- close-tab
    /// would kill a shell the peer's owner may still want.
    func testAVanishedPaneIsDetachedNotClosed() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1", "%2"],
                                      layout: .split(sideBySide: true, ratio: 0.5,
                                                     first: .leaf(pane: "%1"),
                                                     second: .leaf(pane: "%2")))])
        harness.controller.apply([tab(["%1"])])
        XCTAssertEqual(harness.sentDetachCount(), 1)
        XCTAssertEqual(harness.sentCloseTabCount(), 0)
    }

    /// The mirrored tab disappearing from the push is the peer closing it.
    func testTheMirroredTabVanishingReportsGone() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        var gone = false
        harness.controller.onPeerTabGone = { gone = true }
        harness.controller.apply([])
        XCTAssertTrue(gone)
    }

    /// Streams are 0...15 per connection; the 17th pane must fail loudly.
    func testExceedingTheStreamCapIsReported() throws {
        let harness = try Harness()
        let many = (1...17).map { "%\($0)" }
        harness.controller.apply([tab(many)])
        XCTAssertEqual(harness.controller.streamExhaustedPanes.count, 1)
    }

    /// Closing the mirror detaches every stream and never sends close-tab.
    func testCloseDetachesEveryStream() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1", "%2"],
                                      layout: .split(sideBySide: true, ratio: 0.5,
                                                     first: .leaf(pane: "%1"),
                                                     second: .leaf(pane: "%2")))])
        harness.controller.close()
        XCTAssertEqual(harness.sentDetachCount(), 2)
        XCTAssertEqual(harness.sentCloseTabCount(), 0)
    }
}
```

Write a `Harness` in this file holding a recording fake in place of `PeerClient` (extract a small `PeerSending` protocol — `send(_:)`, `sendBinary(streamId:_:)` — that both `PeerClient` and the fake conform to, so the controller depends on the protocol) and a `FakePaneFactory` recording `created: [String]`.

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter RemoteTabControllerTests`
Expected: FAIL — cannot find `RemoteTabController`.

- [ ] **Step 3: Implement**

Create `RemoteTabController.swift`. Responsibilities, in order:

1. Hold `peerTabID`, a `[String: UInt8]` peer-pane → stream map, and a `[UInt8: RemotePaneSession]`.
2. `apply(_ tabs:)` — find `peerTabID`; if absent, fire `onPeerTabGone` and return. Else build `MirrorState(tab:)`, `RemoteTabMirror.plan(current:desired:)`, apply each operation, then store the new state as `current`.
3. `.createPane(id)` — allocate the lowest free stream id in `0..<16` (record into `streamExhaustedPanes` and skip if none), make a `RemotePaneSession(streamId:)`, wire `onOutbound` → `client.sendBinary`, `onResize` → `client.send(.resize(...))`, `onRelayClosed` → `client.send(.detach(...))`, hand its `socketPath` to `paneFactory`, then `client.send(.attach(target: id, streamId:, cols:, rows:, gridPriority: true))`.
4. `.removePane(id)` — `client.send(.detach(streamId:))`, `session.close()`, free the stream id, tell the factory to tear the view down.
5. `.reshape`, `.retitlePane`, `.retitleTab` — forward to the factory/tab callbacks.
6. `close()` — detach every stream, close every session. **Never** `close-tab`.

- [ ] **Step 4: Run and verify**

Run: `swift test --filter RemoteTabControllerTests`
Expected: PASS (7 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Peer/RemoteTabController.swift \
        Tests/QuikTermTests/RemoteTabControllerTests.swift
git commit -m "feat(peer): add the mirrored-tab controller

Allocates a stream per peer pane, applies mirror plans, and detaches --
never closes -- when a pane or the whole mirror goes away.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 12: Hide mirrored tabs from this Mac's own remotes

**Files:**
- Modify: `Sources/QuikTermControl/ControlProtocol.swift`, `Sources/QuikTermCore/Remote/RemoteBroker.swift`
- Test: `Tests/QuikTermTests/RemoteMutationTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
    /// A mirrored tab must never reach this Mac's own remote clients. Without
    /// the filter, this machine would relay another machine's shells to
    /// anything holding THIS machine's token -- laundering the peer's
    /// credentials through a Mac its owner never authorised.
    func testMirroredTabsAreFilteredFromSessions() {
        let tabs = [
            TabInfo(id: "@1", position: 1, title: "local", active: true, panes: []),
            TabInfo(id: "@2", position: 2, title: "mirror", active: false,
                    panes: [], kind: TabInfo.remoteKind),
        ]
        XCTAssertEqual(RemoteBroker.remoteVisibleTabs(tabs).map(\.id), ["@1"])
    }
```

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter testMirroredTabsAreFilteredFromSessions`
Expected: FAIL — no member `remoteKind`.

- [ ] **Step 3: Implement**

`ControlProtocol.swift`, beside `browserKind`:

```swift
    /// `"remote"` for a tab mirroring a peer QuikTerm. Filtered out of the
    /// remote payload for the same reason as `browserKind`, plus one of its
    /// own: relaying it would hand another machine's shells to anything
    /// holding this machine's token.
    public static let remoteKind = "remote"
```

`RemoteBroker.swift:103`:

```swift
        tabs.filter { $0.kind != TabInfo.browserKind && $0.kind != TabInfo.remoteKind }
```

Check `isRemotelyAddressable` (`:141`) and the browser-id guards at `:167`/`:172` — each keys on `browserKind` and needs the mirrored kind treated the same way. Grep for `browserKind` and handle every site.

- [ ] **Step 4: Run and verify**

Run: `swift test --filter RemoteMutationTests`
Expected: PASS.

- [ ] **Step 5: Full suite, then commit**

Run: `swift test`

```bash
git add Sources/ Tests/
git commit -m "feat(remote): hide mirrored tabs from this Mac's remotes

Relaying a peer's shells to anything holding this Mac's token would
launder credentials the peer's owner never granted here.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 13: Pane factory, `muxSession` consumers, and tab construction

Where the mirror finally meets the app. **No new tests are practical for the AppKit wiring** — the logic under it is covered by Tasks 7-11. What *is* testable here is the `foregroundProcessID` rule, so that gets a test.

**Files:**
- Modify: `Sources/QuikTermCore/Ghostty/GhosttySurfaceView.swift`, `Sources/QuikTermCore/App/AppDelegate.swift`, `Sources/QuikTermCore/Control/AppControlFacade.swift`
- Test: `Tests/QuikTermTests/RemotePaneSurfaceTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import QuikTermCore

final class RemotePaneSurfaceTests: XCTestCase {
    /// A mirrored pane has no local process. Falling through to
    /// ghostty_surface_foreground_pid would report the RELAY helper, making
    /// foregroundCommand read "quikterm-relay", feeding the AI-activity
    /// monitor a process that is never busy, and pointing the ssh-paste
    /// heuristic at something that is never ssh.
    func testAMirroredPaneReportsNoForegroundProcess() throws {
        let view = GhosttySurfaceView(runtime: nil, workingDirectory: nil,
                                      command: nil, environment: [:])
        view.remoteSession = try RemotePaneSession(streamId: 0)
        defer { view.remoteSession?.close() }
        XCTAssertNil(view.foregroundProcessID)
        XCTAssertNil(view.foregroundCommand)
    }
}
```

Check `GhosttySurfaceView.init`'s real signature and whether it tolerates a nil runtime; if it does not, add a test-only initialiser rather than weakening production code.

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter RemotePaneSurfaceTests`
Expected: FAIL — no member `remoteSession`.

- [ ] **Step 3: Add `remoteSession` and fix the five consumers**

`GhosttySurfaceView.swift`, beside `muxSession`:

```swift
    /// The peer-backed session behind a mirrored pane. Mutually exclusive
    /// with `muxSession`: a pane is either local or a mirror.
    public var remoteSession: RemotePaneSession?
```

`deinit` — the local rule is inverted for mirrors:

```swift
        // Local panes: closing the tab must kill the shell (see above).
        // Mirrored panes: the exact opposite. The shell belongs to the peer
        // and closing your view of it must no more kill it than closing the
        // browser client does.
        muxSession?.terminate()
        remoteSession?.close()
```

`foregroundProcessID`:

```swift
    public var foregroundProcessID: pid_t? {
        if let muxSession { return muxSession.foregroundPID }
        // A mirrored pane has no local process; the relay helper is not an
        // answer to this question. See RemotePaneSurfaceTests.
        if remoteSession != nil { return nil }
        guard let surface else { return nil }
        ...
    }
```

`AppControlFacade.muxSession(target:)` already returns `.failure` when `paneSurface?.muxSession` is nil — verify that is the path a mirrored pane takes and that the message names the reason.

- [ ] **Step 4: Build the mirrored tab in `AppDelegate`**

Extend the `TabManager` view factory to take an optional pre-made socket path. The local path is unchanged; the mirror path skips `PtySession` and uses the controller's `RemotePaneSession.socketPath` for `QUIKTERM_MUX_SOCKET`, then sets `surfaceView.remoteSession` instead of `muxSession`. Mark the tab `kind = TabInfo.remoteKind` and title it `peer · peerTabTitle`.

- [ ] **Step 5: Run and verify**

Run: `swift test --filter RemotePaneSurfaceTests`
Expected: PASS.

- [ ] **Step 6: Full suite**

Run: `swift test`
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add Sources/ Tests/
git commit -m "feat(peer): render mirrored panes in ghostty surfaces

muxSession stays nil (already a supported state) and remoteSession holds
the peer. deinit detaches instead of terminating, and foregroundProcessID
answers nil rather than naming the relay helper.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 14: Local edits drive the peer

**Files:**
- Modify: `Sources/QuikTermCore/Peer/RemoteTabController.swift`, `Sources/QuikTermCore/App/AppDelegate.swift`, `Sources/QuikTermCore/Tabs/PaneContainer.swift`
- Test: `Tests/QuikTermTests/RemoteTabControllerTests.swift`

Every local edit sends a message and **waits for the resulting `sessions` push** rather than acting optimistically. One writer, no flicker.

- [ ] **Step 1: Write the failing tests**

Append to `RemoteTabControllerTests.swift`:

```swift
    func testLocalSplitSendsSplitAndDoesNotBuildOptimistically() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.factory.created.removeAll()
        harness.controller.requestSplit(peerPane: "%1", sideBySide: true)
        XCTAssertEqual(harness.sentSplits(), [(streamId: 0, sideBySide: true)].map(\.streamId))
        XCTAssertTrue(harness.factory.created.isEmpty,
                      "the pane appears when the peer says so, not before")
    }

    func testLocalPaneCloseSendsCloseTabWithThePaneID() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.requestClose(peerPane: "%1")
        XCTAssertEqual(harness.sentCloseTabTargets(), ["%1"])
    }

    func testLocalRenameSendsRename() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.requestRename(target: "%1", name: "build")
        XCTAssertEqual(harness.sentRenames().last?.name, "build")
    }

    func testLocalColourSendsSetColor() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.requestColor(target: "%1", color: "teal")
        XCTAssertEqual(harness.sentColors().last?.color, "teal")
    }

    func testLocalRatioDragSendsSetRatio() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.requestRatio(peerPane: "%1", ratio: 0.3)
        XCTAssertEqual(harness.sentRatios().last?.ratio ?? 0, 0.3, accuracy: 0.0001)
    }
```

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter RemoteTabControllerTests`
Expected: FAIL — no member `requestSplit`.

- [ ] **Step 3: Implement the request methods**

Each is a guard plus one `client.send`. `requestClose` uses `.closeTab(target:)` with the **pane** id — `facade.close` branches on the `@` prefix, so a pane id closes a pane.

- [ ] **Step 4: Wire the UI**

In `AppDelegate`, route ⌘D/⌘⇧D, ⌘W, rename, colour and divider-drag-end for a mirrored tab to the controller instead of the local `TabManager`. Ratio goes on **drag end only** — a stream of `set-ratio` during a drag each provokes a `sessions` broadcast that reconciles the divider out from under the cursor (the `resizeHandle.onDragEnd` precedent at `AppDelegate.swift:167`).

- [ ] **Step 5: Run, full suite, commit**

Run: `swift test`

```bash
git add Sources/ Tests/
git commit -m "feat(peer): drive the peer from local edits

Split, close, rename, colour and divider drags become wire messages. Each
waits for the peer's sessions push rather than building optimistically, so
there is exactly one writer of the local tree.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 15: Status line, and restore on relaunch

**Files:**
- Modify: `Sources/QuikTermCore/Peer/RemoteTabController.swift`, `Sources/QuikTermCore/Session/SessionStore.swift`, `Sources/QuikTermCore/App/AppDelegate.swift`
- Test: `Tests/QuikTermTests/RemoteTabRestoreTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import QuikTermCore

final class RemoteTabRestoreTests: XCTestCase {
    func testAMirroredTabRoundTripsThroughTheSessionStore() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("session-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = SessionStore(url: url)
        var state = store.load()
        state.tabs = [TabSession(cwd: "/", name: "studio · build",
                                 peerID: "3B1F…", peerTabID: "@3")]
        store.saveNow(state)
        XCTAssertEqual(SessionStore(url: url).load().tabs, state.tabs)
    }

    /// Old session files must decode unchanged — the same additive-field
    /// contract `browserURL` follows.
    func testASessionFileWithoutPeerFieldsStillDecodes() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("session-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"tabs":[{"cwd":"/tmp"}],"activeTabIndex":0}"#.utf8).write(to: url)
        let loaded = SessionStore(url: url).load()
        XCTAssertEqual(loaded.tabs.first?.cwd, "/tmp")
        XCTAssertNil(loaded.tabs.first?.peerID)
    }

    /// Peer pane ids are not stable across a peer relaunch, so restore
    /// matches by id only. Matching by title instead would silently attach
    /// you to a different shell that happens to share a name.
    func testAMissingPeerTabLandsInTheGoneState() throws {
        let harness = try Harness()   // reuse RemoteTabControllerTests' harness
        var gone = false
        harness.controller.onPeerTabGone = { gone = true }
        harness.controller.apply([])   // peer no longer has @1
        XCTAssertTrue(gone)
    }
}
```

The second test duplicates Task 11's coverage deliberately — it pins the *restore* reason for the behaviour, which is a different requirement from the *live* one. If sharing the harness across files is awkward, move `Harness` into its own `Tests/QuikTermTests/PeerTestSupport.swift` as part of this task.

- [ ] **Step 2: Run and watch it fail**

Run: `swift test --filter RemoteTabRestoreTests`
Expected: FAIL — `TabSession` has no `peerID` argument.

- [ ] **Step 3: Implement**

`TabSession` is a **struct, not an enum** — browser tabs were added as an
optional field (`browserURL`, `SessionStore.swift:146`), not a case, and
mirrored tabs follow that precedent exactly:

```swift
    /// Set for a tab mirroring a peer QuikTerm: which peer, and which of its
    /// tabs. Never a token — that is re-fetched from the Keychain on load,
    /// the same rule `browserURL` records. Nil for terminal and browser tabs,
    /// and absent in files written before mirrored tabs, so old sessions
    /// decode unchanged.
    public var peerID: String?
    public var peerTabID: String?
```

Add both to the memberwise `init` with `= nil` defaults, so every existing
call site keeps compiling.

On launch, reconnect the peer and re-attach by `peerTabID`; when the peer
no longer has that tab, show the "no longer on <peer>" state rather than
matching by title.

- [ ] **Step 4: Add the status line**

Render `PeerClient.State` into the pane: `.connecting`/`.retrying` → a dim overlay line over preserved scrollback; `.refused` → the reason, no spinner; `.live` → nothing.

- [ ] **Step 5: Run, full suite, commit**

Run: `swift test`

```bash
git add Sources/ Tests/
git commit -m "feat(peer): restore mirrored tabs and show connection state

Restore matches the peer tab by id only -- a title match could silently
attach you to a different shell. Reconnects show over preserved scrollback.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 16: Entry point — peer and tab pickers

**Files:**
- Modify: `Sources/QuikTermCore/Commands/CommandPaletteView.swift`, `Sources/QuikTermCore/App/AppDelegate.swift`
- Create: `Sources/QuikTermCore/Peer/PeerPickerView.swift`

- [ ] **Step 1: Add the palette action**

"Add Remote Tab" in the **desktop** palette only. It must NOT appear in `AppControlFacade.paletteEntries()` — that list is what a remote client can run, and it is deliberately short (Quit, Hide Panel and Edit Config are already excluded for the same reason).

- [ ] **Step 2: Peer picker**

Lists `PeerStore.load()`, plus "Add peer…" (name + origin; the token is pasted once and goes to `KeychainPeerTokenStore`).

- [ ] **Step 3: Tab picker**

Connect, `list`, show the peer's tabs with "New tab" on top (`create-tab`, then mirror whichever tab the following `sessions` push added).

- [ ] **Step 4: Verify by hand — ASK FIRST**

This is the first step in the plan that needs a running app. **Ask the user before building or launching**, and follow the swap order in the project's operational notes. Do not run `make app` unprompted.

- [ ] **Step 5: Commit**

```bash
git add Sources/
git commit -m "feat(peer): add the remote-tab picker

Desktop-only palette action, deliberately absent from the remote palette.

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Task 17: Documentation

**Files:**
- Modify: `README.md`, `CHANGELOG.md`

- [ ] **Step 1: README**

Add a "Remote tabs" section after "Remote access". Cover: what it is, that it needs QuikTerm on both ends, the peer/token setup, the 16-pane cap, and the `gridPriority` consequence — attaching a mirror reflows the peer's panes under `hidden_only`, and `local_wins` is how the peer's owner refuses.

- [ ] **Step 2: CHANGELOG**

Add an Unreleased entry naming the four protocol additions, since a mixed-version peer pair degrades in ways worth documenting.

- [ ] **Step 3: Commit**

```bash
git add README.md CHANGELOG.md
git commit -m "docs: remote tabs

Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>"
```

---

## Self-review notes

**Spec coverage.** Every spec section maps to a task: the seam and `muxSession` table → 8, 13; mirror model → 7, 11; hiding → 12; reconciliation and the one-writer rule → 7, 11, 14; the four protocol additions → 1-5; new facade methods → 3, 4; peers and credentials → 10, 16; error handling → 9 (backoff, refusal), 11 (stream cap, tab gone), 15 (status line, restore); testing → distributed. The spec's "Deferred" list is not implemented, by design.

**Known gaps, deliberately left to the implementer.** Task 8's four private socket methods and Task 9's `PeerClient` bodies are described precisely but not transcribed, because both must mirror existing code (`PtySession.swift:337-430`, `RemoteServer`'s `NWConnection` usage) that the implementer should read rather than have paraphrased — a paraphrase of the short-write and `EAGAIN` handling is exactly where a subtle bug would enter. Tasks 13-16 are AppKit wiring whose testable logic was pulled forward into Tasks 7-11 on purpose.

**Two errors to fix on contact:** Task 3's Step 1 contains a stray non-ASCII character in a comment, and Task 9's `testGoesLiveOnlyAfterAuthed` closure is garbled — both are flagged inline with their corrections.

**Corrections applied during self-review**, listed because they were places
the plan had drifted from the real codebase:

- `TabSession` is a **struct**, not an enum. Browser tabs were added as an
  optional field, so mirrored tabs are too (Task 15). An earlier draft
  invented a `.remote` case that could not have compiled.
- `SessionStore` exposes `saveNow(_:)`, not `save(_:)`.
- `RemotePaneSession.onOutbound` was declared with two different signatures
  in the interface block and the implementation; it is `((Data) -> Void)?`.
- Task 11's controller depends on a `PeerSending` protocol rather than
  `PeerClient` directly, so its tests need no socket. That protocol is
  produced by Task 9 and is now named there.

**Verify-before-writing markers.** Three tasks tell the implementer to read
existing code before writing rather than trusting a paraphrase: Task 4
(`PaneSplitView`'s real property names), Task 5 (how `local_wins` reaches
`PtySession` — the `testLocalWinsIgnoresPriority` test must pass honestly,
not by weakening its assertion), and Task 13 (`GhosttySurfaceView.init`'s
real signature and whether it tolerates a nil runtime).
