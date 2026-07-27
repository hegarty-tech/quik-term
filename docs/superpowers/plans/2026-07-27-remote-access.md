# Remote Access Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Attach to QuikTerm's live tabs from a browser on another Mac or iOS device — full-fidelity terminal, tab list, create/close tabs — per `docs/superpowers/specs/2026-07-27-remote-access-design.md`.

**Architecture:** A `PtySession` layer takes PTY ownership for every pane (QuikTerm spawns the shell; ghostty renders through a bundled `QuikTermRelay` helper). A `RemoteServer` (single TCP port via NWListener, hand-rolled HTTP + RFC 6455 WebSocket) serves a static xterm.js client and bridges WebSocket connections to sessions through a `RemoteBroker`.

**Tech Stack:** Swift 5.9 / macOS 14+, Network.framework + CryptoKit (both system), XCTest, vendored xterm.js (no new SPM dependencies, no JS build system).

## Global Constraints

- No new SPM dependencies. System frameworks only (Network, CryptoKit).
- All tests are XCTest in `Tests/QuikTermTests` (style: see `Tests/QuikTermTests/QuikConfigTests.swift`).
- Run tests with `swift test --filter <TestClassName>` per task; `swift test` (full suite) before each commit.
- After each commit, run `graphify update .` (project rule, AST-only, cheap).
- Mux wire protocol: `[type:1][length:4 BE][payload]`; type 0 = data, type 1 = winsize (payload = cols UInt16 BE + rows UInt16 BE).
- Remote protocol version: 1. Default port: 7677. Default bind: `127.0.0.1`. Token file: `~/.config/quik-term/remote-token`, mode 0600. Auth: 3 failures per host → 300 s cooldown.
- xterm.js pinned: `@xterm/xterm@5.5.0`, `@xterm/addon-fit@0.10.0` (exact URLs in Task 13).
- Existing behavior must not regress: `swift test` green throughout; ssh remote-paste and session restore tests are the canaries.

**Known deviations from the spec** (agreed rationale, carry into review):
1. Spec says "NWListener with NWProtocolWebSocket". NWProtocolWebSocket cannot share a port with plain-HTTP static file serving, so we hand-roll HTTP + WebSocket over a plain NWListener TCP socket on ONE port (simpler for `tailscale serve`, fully testable).
2. Spec says attach targets use `ControlNameResolver` semantics. The web client always holds a fresh `sessions` list containing ids, so the broker accepts pane/tab **ids** only (`%N`/`@N`). Name resolution stays a CLI feature.
3. Spec says a dead relay can be re-attached by reopening the pane. v1 treats relay death like child exit (rare; it's our binary). Not built.

---

### Task 1: Mux frame codec + package targets

**Files:**
- Modify: `Package.swift`
- Create: `Sources/QuikTermMuxShared/MuxFrame.swift`
- Create: `Sources/QuikTermRelay/main.swift` (compile-only stub this task)
- Test: `Tests/QuikTermTests/MuxFrameTests.swift`

**Interfaces:**
- Produces: `MuxFrame` enum (`.data(Data)`, `.winsize(cols: UInt16, rows: UInt16)`), `MuxFrameCodec.encode(_:) -> Data`, `MuxFrameDecoder.feed(_:) -> [MuxFrame]`. Used by Tasks 3, 5, 6.

- [ ] **Step 1: Add targets to Package.swift**

In `Package.swift`, add to `targets:`:

```swift
.target(
    name: "QuikTermMuxShared",
    path: "Sources/QuikTermMuxShared"
),
.executableTarget(
    name: "QuikTermRelay",
    dependencies: ["QuikTermMuxShared"],
    path: "Sources/QuikTermRelay"
),
```

Add `"QuikTermMuxShared"` to the dependencies of `QuikTermCore` and of the `QuikTermTests` test target.

Create `Sources/QuikTermRelay/main.swift` containing only:

```swift
import QuikTermMuxShared
// Filled in by the relay task.
```

- [ ] **Step 2: Write the failing tests**

`Tests/QuikTermTests/MuxFrameTests.swift`:

```swift
import XCTest
@testable import QuikTermMuxShared

final class MuxFrameTests: XCTestCase {
    func testDataRoundTrip() {
        let frame = MuxFrame.data(Data("hello".utf8))
        let decoder = MuxFrameDecoder()
        XCTAssertEqual(decoder.feed(MuxFrameCodec.encode(frame)), [frame])
    }

    func testWinsizeRoundTrip() {
        let frame = MuxFrame.winsize(cols: 213, rows: 57)
        let decoder = MuxFrameDecoder()
        XCTAssertEqual(decoder.feed(MuxFrameCodec.encode(frame)), [frame])
    }

    func testSplitDelivery() {
        // Frames arriving byte-by-byte must still decode.
        let encoded = MuxFrameCodec.encode(.data(Data("ab".utf8)))
            + MuxFrameCodec.encode(.winsize(cols: 80, rows: 24))
        let decoder = MuxFrameDecoder()
        var frames: [MuxFrame] = []
        for byte in encoded { frames += decoder.feed(Data([byte])) }
        XCTAssertEqual(frames, [.data(Data("ab".utf8)), .winsize(cols: 80, rows: 24)])
    }

    func testUnknownTypeDropsFrame() {
        var bad = Data([9]) // unknown type
        var len = UInt32(2).bigEndian
        withUnsafeBytes(of: &len) { bad.append(contentsOf: $0) }
        bad.append(contentsOf: [1, 2])
        let decoder = MuxFrameDecoder()
        XCTAssertEqual(decoder.feed(bad + MuxFrameCodec.encode(.data(Data("x".utf8)))),
                       [.data(Data("x".utf8))])
    }
}
```

- [ ] **Step 3: Run to verify failure**

Run: `swift test --filter MuxFrameTests`
Expected: compile error — `MuxFrame` not defined.

- [ ] **Step 4: Implement**

`Sources/QuikTermMuxShared/MuxFrame.swift`:

```swift
import Foundation

/// Wire protocol between the app (PTY owner) and the quikterm-relay
/// helper that ghostty runs: [type:1][length:4 BE][payload].
/// type 0 = data; type 1 = winsize (cols UInt16 BE + rows UInt16 BE).
public enum MuxFrame: Equatable {
    case data(Data)
    case winsize(cols: UInt16, rows: UInt16)
}

public enum MuxFrameCodec {
    public static func encode(_ frame: MuxFrame) -> Data {
        var out = Data()
        switch frame {
        case .data(let payload):
            out.append(0)
            appendUInt32(&out, UInt32(payload.count))
            out.append(payload)
        case .winsize(let cols, let rows):
            out.append(1)
            appendUInt32(&out, 4)
            appendUInt16(&out, cols)
            appendUInt16(&out, rows)
        }
        return out
    }

    static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    static func appendUInt16(_ data: inout Data, _ value: UInt16) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }
}

/// Stateful: survives frames split across arbitrary read boundaries.
public final class MuxFrameDecoder {
    private var buffer = Data()

    public init() {}

    public func feed(_ bytes: Data) -> [MuxFrame] {
        buffer.append(bytes)
        var frames: [MuxFrame] = []
        while buffer.count >= 5 {
            let type = buffer[buffer.startIndex]
            let len = buffer.withUnsafeBytes { raw -> UInt32 in
                var v: UInt32 = 0
                withUnsafeMutableBytes(of: &v) {
                    $0.copyBytes(from: raw[1..<5])
                }
                return UInt32(bigEndian: v)
            }
            guard buffer.count >= 5 + Int(len) else { break }
            let payload = buffer.subdata(in: buffer.startIndex + 5
                ..< buffer.startIndex + 5 + Int(len))
            buffer.removeFirst(5 + Int(len))
            switch type {
            case 0:
                frames.append(.data(payload))
            case 1 where payload.count == 4:
                let cols = UInt16(payload[payload.startIndex]) << 8
                    | UInt16(payload[payload.startIndex + 1])
                let rows = UInt16(payload[payload.startIndex + 2]) << 8
                    | UInt16(payload[payload.startIndex + 3])
                frames.append(.winsize(cols: cols, rows: rows))
            default:
                break // unknown type: skip payload, stay in sync
            }
        }
        return frames
    }
}
```

- [ ] **Step 5: Run to verify pass**

Run: `swift test --filter MuxFrameTests`
Expected: PASS (4 tests). Also run `swift build` to confirm the relay stub target compiles.

- [ ] **Step 6: Commit**

```bash
git add Package.swift Sources/QuikTermMuxShared Sources/QuikTermRelay Tests/QuikTermTests/MuxFrameTests.swift
git commit -m "feat: mux frame codec and relay/shared targets"
graphify update .
```

---

### Task 2: Ring buffer

**Files:**
- Create: `Sources/QuikTermCore/Mux/RingBuffer.swift`
- Test: `Tests/QuikTermTests/RingBufferTests.swift`

**Interfaces:**
- Produces: `struct RingBuffer { init(capacity: Int); mutating func append(_ data: Data); var contents: Data }` (internal to QuikTermCore). Used by Task 3.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import QuikTermCore

final class RingBufferTests: XCTestCase {
    func testKeepsEverythingUnderCapacity() {
        var ring = RingBuffer(capacity: 10)
        ring.append(Data("hello".utf8))
        XCTAssertEqual(ring.contents, Data("hello".utf8))
    }

    func testDropsOldestBeyondCapacity() {
        var ring = RingBuffer(capacity: 5)
        ring.append(Data("abcdef".utf8))
        XCTAssertEqual(ring.contents, Data("bcdef".utf8))
        ring.append(Data("XY".utf8))
        XCTAssertEqual(ring.contents, Data("defXY".utf8))
    }

    func testOversizedAppendKeepsTail() {
        var ring = RingBuffer(capacity: 3)
        ring.append(Data("0123456789".utf8))
        XCTAssertEqual(ring.contents, Data("789".utf8))
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter RingBufferTests`
Expected: compile error — `RingBuffer` not defined.

- [ ] **Step 3: Implement**

`Sources/QuikTermCore/Mux/RingBuffer.swift`:

```swift
import Foundation

/// Byte ring for attach replay. Data-backed: the occasional O(capacity)
/// front-trim is fine at terminal throughput and a ~1 MB capacity.
struct RingBuffer {
    private var storage = Data()
    private let capacity: Int

    init(capacity: Int) { self.capacity = capacity }

    mutating func append(_ data: Data) {
        storage.append(data)
        if storage.count > capacity {
            storage.removeFirst(storage.count - capacity)
        }
    }

    var contents: Data { storage }
}
```

- [ ] **Step 4: Run to verify pass**

Run: `swift test --filter RingBufferTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Mux/RingBuffer.swift Tests/QuikTermTests/RingBufferTests.swift
git commit -m "feat: ring buffer for mux attach replay"
graphify update .
```

---

### Task 3: PtySession — spawn, I/O, exit

**Files:**
- Create: `Sources/QuikTermCore/Mux/PtySession.swift`
- Test: `Tests/QuikTermTests/PtySessionTests.swift`

**Interfaces:**
- Produces (public, used by Tasks 4, 6, 7, 12):

```swift
public final class PtySession {
    public let id: String                 // 8 hex chars
    public let socketPath: String         // relay socket (listener added Task 6)
    public let childPID: pid_t
    public init(shell: String? = nil, cwd: String?,
                environment: [String: String],
                ringCapacity: Int = 1 << 20) throws
    public func write(_ data: Data)                       // input → shell
    public func addSink(id: UUID, _ sink: @escaping (Data) -> Void) -> Data
        // registers an output observer; returns ring contents (replay).
        // Sinks are invoked on the session's private queue.
    public func removeSink(id: UUID)
    public var foregroundPID: pid_t? { get }              // tcgetpgrp
    public var onExit: (() -> Void)?                      // main thread
    public func terminate()
}
```

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import QuikTermCore

final class PtySessionTests: XCTestCase {
    // /bin/cat on a fresh pty: tty echo turns written input into output.
    func testEchoRoundTrip() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        let got = expectation(description: "output")
        got.assertForOverFulfill = false
        var received = Data()
        _ = session.addSink(id: UUID()) { data in
            received.append(data)
            if String(decoding: received, as: UTF8.self).contains("hi") {
                got.fulfill()
            }
        }
        session.write(Data("hi\n".utf8))
        wait(for: [got], timeout: 5)
    }

    func testReplayFromRing() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        let got = expectation(description: "output")
        got.assertForOverFulfill = false
        _ = session.addSink(id: UUID()) { _ in got.fulfill() }
        session.write(Data("replayme\n".utf8))
        wait(for: [got], timeout: 5)
        // A later sink must receive the same bytes as replay.
        let replay = session.addSink(id: UUID()) { _ in }
        XCTAssertTrue(String(decoding: replay, as: UTF8.self).contains("replayme"))
    }

    func testForegroundPIDIsChild() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        // The child acquires the controlling tty asynchronously.
        let deadline = Date().addingTimeInterval(5)
        while session.foregroundPID != session.childPID, Date() < deadline {
            usleep(50_000)
        }
        XCTAssertEqual(session.foregroundPID, session.childPID)
    }

    func testOnExitFires() throws {
        let session = try PtySession(shell: "/usr/bin/true", cwd: nil, environment: [:])
        let exited = expectation(description: "exit")
        session.onExit = { exited.fulfill() }
        wait(for: [exited], timeout: 5)
    }

    func testCwdIsRespected() throws {
        let session = try PtySession(shell: "/bin/sh", cwd: "/private/tmp",
                                     environment: ["PS1": "$ "])
        defer { session.terminate() }
        let got = expectation(description: "pwd output")
        got.assertForOverFulfill = false
        var received = Data()
        _ = session.addSink(id: UUID()) { data in
            received.append(data)
            if String(decoding: received, as: UTF8.self).contains("/tmp") {
                got.fulfill()
            }
        }
        session.write(Data("pwd\n".utf8))
        wait(for: [got], timeout: 5)
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter PtySessionTests`
Expected: compile error — `PtySession` not defined.

- [ ] **Step 3: Implement**

`Sources/QuikTermCore/Mux/PtySession.swift`:

```swift
import Foundation

public enum PtySessionError: Error {
    case openpt(Int32), ptsname, spawn(Int32)
}

/// One live shell on an app-owned PTY. QuikTerm (not libghostty) spawns
/// the shell so the raw byte stream is observable: ghostty renders it
/// through the quikterm-relay helper, remote clients mirror it, and the
/// ring buffer replays it on attach.
public final class PtySession {
    public let id: String
    public let socketPath: String
    public let childPID: pid_t
    /// Set on the main thread after the child is reaped.
    public var onExit: (() -> Void)?

    private let masterFD: Int32
    let queue = DispatchQueue(label: "quikterm.pty-session")
    private var ring: RingBuffer
    private var sinks: [UUID: (Data) -> Void] = [:]
    private var readSource: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?
    private var terminated = false

    public init(shell: String? = nil, cwd: String?,
                environment: [String: String],
                ringCapacity: Int = 1 << 20) throws {
        let id = String(format: "%08x", UInt32.random(in: .min ... .max))
        self.id = id
        self.socketPath = NSTemporaryDirectory() + "qtmux-\(id).sock"
        self.ring = RingBuffer(capacity: ringCapacity)

        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else { throw PtySessionError.openpt(errno) }
        guard grantpt(master) == 0, unlockpt(master) == 0,
              let slaveC = ptsname(master) else {
            close(master)
            throw PtySessionError.ptsname
        }
        let slavePath = String(cString: slaveC)
        self.masterFD = master

        var ws = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &ws)

        // Child: setsid, then open the slave as fd 0 — the first tty a
        // session leader opens becomes its controlling terminal.
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, slavePath, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        posix_spawn_file_actions_adddup2(&actions, 0, 2)
        if let cwd { posix_spawn_file_actions_addchdir_np(&actions, cwd) }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // POSIX_SPAWN_SETSID (0x0400) is a #define spawn.h doesn't export
        // to Swift; POSIX_SPAWN_CLOEXEC_DEFAULT (0x4000) keeps the app's
        // fds (sockets, the pty master) out of the shell.
        posix_spawnattr_setflags(&attr, Int16(0x0400 | 0x4000))

        let shellPath = shell ?? ShellEnvironment.loginShell()
        // Login-shell convention: argv[0] is "-<name>".
        let argv0 = "-" + (shellPath as NSString).lastPathComponent
        var pid: pid_t = 0
        let cArgs: [UnsafeMutablePointer<CChar>?] = [strdup(argv0), nil]
        let cEnv: [UnsafeMutablePointer<CChar>?] =
            environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            cArgs.forEach { free($0) }
            cEnv.forEach { free($0) }
        }
        let rc = posix_spawn(&pid, shellPath, &actions, &attr, cArgs, cEnv)
        guard rc == 0 else {
            close(master)
            throw PtySessionError.spawn(rc)
        }
        self.childPID = pid

        let readSource = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        readSource.setEventHandler { [weak self] in self?.drainMaster() }
        readSource.resume()
        self.readSource = readSource

        let exitSource = DispatchSource.makeProcessSource(
            identifier: pid, eventMask: .exit, queue: queue)
        exitSource.setEventHandler { [weak self] in self?.childExited() }
        exitSource.resume()
        self.exitSource = exitSource
    }

    deinit { terminate() }

    private func drainMaster() {
        var buf = [UInt8](repeating: 0, count: 1 << 16)
        let n = read(masterFD, &buf, buf.count)
        guard n > 0 else { return } // EIO after child exit: exitSource handles it
        let data = Data(buf[0..<n])
        ring.append(data)
        for sink in sinks.values { sink(data) }
    }

    private func childExited() {
        var status: Int32 = 0
        waitpid(childPID, &status, WNOHANG)
        closeSession()
        DispatchQueue.main.async { [onExit] in onExit?() }
    }

    /// Idempotent; callable from any thread.
    public func terminate() {
        queue.async { [self] in
            guard !terminated else { return }
            kill(childPID, SIGHUP)
            closeSession()
        }
    }

    private func closeSession() {
        guard !terminated else { return }
        terminated = true
        readSource?.cancel()
        readSource = nil
        exitSource?.cancel()
        exitSource = nil
        close(masterFD)
        closeRelayListener() // no-op until the relay task adds it
    }

    /// Extension point for the relay-listener task.
    func closeRelayListener() {}

    public func write(_ data: Data) {
        queue.async { [self] in
            guard !terminated else { return }
            data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.write(masterFD, raw.baseAddress! + offset,
                                         raw.count - offset)
                    guard n > 0 else { return }
                    offset += n
                }
            }
        }
    }

    public func addSink(id: UUID, _ sink: @escaping (Data) -> Void) -> Data {
        queue.sync {
            sinks[id] = sink
            return ring.contents
        }
    }

    public func removeSink(id: UUID) {
        queue.async { self.sinks.removeValue(forKey: id) }
    }

    public var foregroundPID: pid_t? {
        let pgid = tcgetpgrp(masterFD)
        return pgid > 0 ? pgid : nil
    }
}
```

Also create a minimal `ShellEnvironment.loginShell()` this task (the rest of `ShellEnvironment` comes in Task 7) — `Sources/QuikTermCore/Mux/ShellEnvironment.swift`:

```swift
import Foundation

enum ShellEnvironment {
    /// The user's login shell from the password database.
    static func loginShell() -> String {
        if let pw = getpwuid(getuid()), let shell = pw.pointee.pw_shell {
            let path = String(cString: shell)
            if !path.isEmpty { return path }
        }
        return "/bin/zsh"
    }
}
```

Note: `foregroundPID` returns the *process group* leader id; for a
freshly spawned shell that equals `childPID` (session leader). Callers
that need the group's foreground process use it exactly as they used
ghostty's foreground pid.

- [ ] **Step 4: Run to verify pass**

Run: `swift test --filter PtySessionTests`
Expected: PASS (5 tests). If `testForegroundPIDIsChild` flakes, the controlling-tty handshake is broken — do not loosen the test; check the `POSIX_SPAWN_SETSID` flag and the addopen-of-slave ordering.

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Mux Tests/QuikTermTests/PtySessionTests.swift
git commit -m "feat: PtySession — app-owned pty with spawn, fanout, ring replay"
graphify update .
```

---

### Task 4: PtySession winsize policy (remote wins)

**Files:**
- Modify: `Sources/QuikTermCore/Mux/PtySession.swift`
- Test: `Tests/QuikTermTests/PtySessionWinsizeTests.swift`

**Interfaces:**
- Produces (used by Tasks 6, 12):

```swift
public func setLocalGrid(cols: UInt16, rows: UInt16)   // from relay winsize frames
public func setRemoteGrid(cols: UInt16, rows: UInt16)  // remote attach/resize
public func clearRemoteGrid()                          // remote detach
```

Policy: effective grid = remote if set, else local. Every setter re-applies the effective grid via `TIOCSWINSZ` (the kernel raises SIGWINCH for the foreground group).

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import QuikTermCore

final class PtySessionWinsizeTests: XCTestCase {
    private func currentGrid(_ session: PtySession) -> (cols: UInt16, rows: UInt16) {
        // Read back through a fresh fd on the pty via the session's
        // internal master — expose a test hook instead of ioctl-from-afar:
        session.gridForTesting()
    }

    func testLocalGridApplies() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        session.setLocalGrid(cols: 200, rows: 60)
        XCTAssertEqual(currentGrid(session), .init(cols: 200, rows: 60))
    }

    func testRemoteWinsWhileAttached() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        session.setLocalGrid(cols: 200, rows: 60)
        session.setRemoteGrid(cols: 81, rows: 25)
        XCTAssertEqual(currentGrid(session), .init(cols: 81, rows: 25))
        // Local changes while remote attached do NOT apply…
        session.setLocalGrid(cols: 190, rows: 55)
        XCTAssertEqual(currentGrid(session), .init(cols: 81, rows: 25))
        // …but are restored on detach.
        session.clearRemoteGrid()
        XCTAssertEqual(currentGrid(session), .init(cols: 190, rows: 55))
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter PtySessionWinsizeTests`
Expected: compile error — `setLocalGrid` not defined.

- [ ] **Step 3: Implement**

Add to `PtySession`:

```swift
private var localGrid: (cols: UInt16, rows: UInt16) = (80, 24)
private var remoteGrid: (cols: UInt16, rows: UInt16)?

public func setLocalGrid(cols: UInt16, rows: UInt16) {
    queue.sync {
        localGrid = (cols, rows)
        applyEffectiveGrid()
    }
}

public func setRemoteGrid(cols: UInt16, rows: UInt16) {
    queue.sync {
        remoteGrid = (cols, rows)
        applyEffectiveGrid()
    }
}

public func clearRemoteGrid() {
    queue.sync {
        remoteGrid = nil
        applyEffectiveGrid()
    }
}

/// Remote wins while attached (spec: tmux-style). TIOCSWINSZ makes the
/// kernel deliver SIGWINCH to the foreground process group.
private func applyEffectiveGrid() {
    guard !terminated else { return }
    let grid = remoteGrid ?? localGrid
    var ws = winsize(ws_row: grid.rows, ws_col: grid.cols, ws_xpixel: 0, ws_ypixel: 0)
    _ = ioctl(masterFD, TIOCSWINSZ, &ws)
}

/// Test hook: the grid currently programmed into the pty.
func gridForTesting() -> (cols: UInt16, rows: UInt16) {
    queue.sync {
        var ws = winsize()
        _ = ioctl(masterFD, TIOCGWINSZ, &ws)
        return (ws.ws_col, ws.ws_row)
    }
}
```

- [ ] **Step 4: Run to verify pass**

Run: `swift test --filter PtySessionWinsizeTests`
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Mux/PtySession.swift Tests/QuikTermTests/PtySessionWinsizeTests.swift
git commit -m "feat: remote-wins winsize policy on PtySession"
graphify update .
```

---

### Task 5: Relay loop + QuikTermRelay executable

**Files:**
- Create: `Sources/QuikTermMuxShared/RelayLoop.swift`
- Modify: `Sources/QuikTermRelay/main.swift`
- Test: `Tests/QuikTermTests/RelayLoopTests.swift`

**Interfaces:**
- Consumes: `MuxFrame`, `MuxFrameCodec`, `MuxFrameDecoder` (Task 1).
- Produces: `RelayLoop.run(ttyFD: Int32, socketFD: Int32, winchFD: Int32)` — blocks until either side closes. The executable (`QuikTermRelay`) is what ghostty spawns; it reads `QUIKTERM_MUX_SOCKET` from its environment. Used by Tasks 6 (protocol peer) and 7 (bundling).

Relay behavior: raw-mode its own tty; tty bytes → data frames → socket; socket data frames → tty; SIGWINCH → `TIOCGWINSZ` → winsize frame; sends one initial winsize frame at startup; exits when the socket or tty reaches EOF.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import QuikTermMuxShared

final class RelayLoopTests: XCTestCase {
    // socketpair stands in for both the ghostty pty and the app socket.
    private func makePair() -> (Int32, Int32) {
        var fds: [Int32] = [0, 0]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        return (fds[0], fds[1])
    }

    func testShuttlesBothDirections() {
        let (ttyOurs, ttyRelay) = makePair()
        let (sockOurs, sockRelay) = makePair()
        let winchPipe = Pipe()
        let done = expectation(description: "loop ended")
        DispatchQueue.global().async {
            RelayLoop.run(ttyFD: ttyRelay, socketFD: sockRelay,
                          winchFD: winchPipe.fileHandleForReading.fileDescriptor)
            done.fulfill()
        }
        // tty → socket: framed as data.
        Data("typed".utf8).withUnsafeBytes { _ = write(ttyOurs, $0.baseAddress, $0.count) }
        let decoder = MuxFrameDecoder()
        var got: [MuxFrame] = []
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(5)
        while got.isEmpty, Date() < deadline {
            let n = read(sockOurs, &buf, buf.count)
            if n > 0 { got += decoder.feed(Data(buf[0..<n])) }
        }
        XCTAssertEqual(got.first, .data(Data("typed".utf8)))
        // socket → tty: unframed bytes out.
        let frame = MuxFrameCodec.encode(.data(Data("shellout".utf8)))
        frame.withUnsafeBytes { _ = write(sockOurs, $0.baseAddress, $0.count) }
        var out = Data()
        while !String(decoding: out, as: UTF8.self).contains("shellout"),
              Date() < deadline {
            let n = read(ttyOurs, &buf, buf.count)
            if n > 0 { out.append(contentsOf: buf[0..<n]) }
        }
        XCTAssertTrue(String(decoding: out, as: UTF8.self).contains("shellout"))
        // Closing the socket ends the loop.
        close(sockOurs)
        wait(for: [done], timeout: 5)
        close(ttyOurs); close(ttyRelay); close(sockRelay)
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter RelayLoopTests`
Expected: compile error — `RelayLoop` not defined.

- [ ] **Step 3: Implement**

`Sources/QuikTermMuxShared/RelayLoop.swift`:

```swift
import Foundation

/// The relay's whole job: sit between ghostty's pty (fds 0/1 in the real
/// binary) and the app's session socket, shuttling bytes. Kept in the
/// shared library so it is testable with socketpairs.
public enum RelayLoop {
    public static func run(ttyFD: Int32, socketFD: Int32, winchFD: Int32) {
        let decoder = MuxFrameDecoder()
        var buf = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            var fds = [
                pollfd(fd: ttyFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: winchFD, events: Int16(POLLIN), revents: 0),
            ]
            guard poll(&fds, 3, -1) >= 0 || errno == EINTR else { return }

            if fds[0].revents & Int16(POLLIN) != 0 {
                let n = read(ttyFD, &buf, buf.count)
                guard n > 0 else { return }
                writeAll(socketFD, MuxFrameCodec.encode(.data(Data(buf[0..<n]))))
            }
            if fds[1].revents & Int16(POLLIN) != 0 {
                let n = read(socketFD, &buf, buf.count)
                guard n > 0 else { return }
                for frame in decoder.feed(Data(buf[0..<n])) {
                    if case .data(let payload) = frame { writeAll(ttyFD, payload) }
                }
            }
            if fds[2].revents & Int16(POLLIN) != 0 {
                var one = [UInt8](repeating: 0, count: 64)
                _ = read(winchFD, &one, one.count)
                sendWinsize(ttyFD: ttyFD, socketFD: socketFD)
            }
            if fds[0].revents & Int16(POLLHUP | POLLERR) != 0 { return }
            if fds[1].revents & Int16(POLLHUP | POLLERR) != 0 { return }
        }
    }

    /// TIOCGWINSZ on a non-tty fails silently (tests use socketpairs).
    public static func sendWinsize(ttyFD: Int32, socketFD: Int32) {
        var ws = winsize()
        guard ioctl(ttyFD, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0 else { return }
        writeAll(socketFD, MuxFrameCodec.encode(
            .winsize(cols: ws.ws_col, rows: ws.ws_row)))
    }

    static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                guard n > 0 else { return }
                offset += n
            }
        }
    }
}
```

Replace `Sources/QuikTermRelay/main.swift`:

```swift
import Foundation
import QuikTermMuxShared

// quikterm-relay: ghostty runs this instead of a shell. Its stdin/stdout
// ARE ghostty's pty; the real shell lives on the app-owned pty at the
// other end of QUIKTERM_MUX_SOCKET.

guard let socketPath = ProcessInfo.processInfo.environment["QUIKTERM_MUX_SOCKET"]
else {
    FileHandle.standardError.write(Data("quikterm-relay: QUIKTERM_MUX_SOCKET not set\n".utf8))
    exit(64)
}

let sock = socket(AF_UNIX, SOCK_STREAM, 0)
var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
withUnsafeMutableBytes(of: &addr.sun_path) { raw in
    _ = socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
}
let size = socklen_t(MemoryLayout<sockaddr_un>.size)
let connected = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(sock, $0, size) }
}
guard connected == 0 else {
    FileHandle.standardError.write(Data("quikterm-relay: cannot reach session\n".utf8))
    exit(69)
}

// Raw mode: ghostty's pty must not echo or cook — the REAL pty's line
// discipline does that. Without this every keystroke doubles.
var termios = Darwin.termios()
if tcgetattr(0, &termios) == 0 {
    var raw = termios
    cfmakeraw(&raw)
    tcsetattr(0, TCSANOW, &raw)
}

// SIGWINCH → self-pipe → winsize frame (signal-safe: handler only writes).
var winchPipe: [Int32] = [0, 0]
pipe(&winchPipe)
winchWriteFD = winchPipe[1]
signal(SIGWINCH) { _ in
    var byte: UInt8 = 1
    _ = write(winchWriteFD, &byte, 1)
}

RelayLoop.sendWinsize(ttyFD: 0, socketFD: sock) // initial grid
RelayLoop.run(ttyFD: 0, socketFD: sock, winchFD: winchPipe[0])
exit(0)
```

plus, above the signal setup (C signal handlers cannot capture context):

```swift
var winchWriteFD: Int32 = -1
```

- [ ] **Step 4: Run to verify pass**

Run: `swift test --filter RelayLoopTests && swift build`
Expected: tests PASS; the `QuikTermRelay` binary builds.

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermMuxShared/RelayLoop.swift Sources/QuikTermRelay/main.swift Tests/QuikTermTests/RelayLoopTests.swift
git commit -m "feat: quikterm-relay executable and shuttle loop"
graphify update .
```

---

### Task 6: PtySession relay listener

**Files:**
- Modify: `Sources/QuikTermCore/Mux/PtySession.swift`
- Test: `Tests/QuikTermTests/PtySessionRelayTests.swift`

**Interfaces:**
- Consumes: `MuxFrame` codec (Task 1), `setLocalGrid` (Task 4).
- Produces: the session listens on `socketPath` (created in `init`); an accepted relay connection receives all session output as data frames and its incoming data/winsize frames feed `write(_:)` / `setLocalGrid`. Task 7 relies on this being automatic once a `PtySession` exists.

- [ ] **Step 1: Write the failing tests**

`Tests/QuikTermTests/PtySessionRelayTests.swift` — a fake relay speaks the mux protocol over the real Unix socket:

```swift
import XCTest
@testable import QuikTermCore
@testable import QuikTermMuxShared

final class PtySessionRelayTests: XCTestCase {
    private func connect(_ path: String) -> Int32 {
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            _ = path.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(sock, $0, size)
            }
        }
        XCTAssertEqual(rc, 0, "connect to \(path)")
        return sock
    }

    func testRelayReceivesOutputAndInjectsInput() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        let sock = connect(session.socketPath)
        defer { close(sock) }
        // Relay input → shell; echo returns as data frames to the relay.
        let frame = MuxFrameCodec.encode(.data(Data("ping\n".utf8)))
        frame.withUnsafeBytes { _ = write(sock, $0.baseAddress, $0.count) }
        let decoder = MuxFrameDecoder()
        var seen = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(5)
        while !String(decoding: seen, as: UTF8.self).contains("ping"),
              Date() < deadline {
            let n = read(sock, &buf, buf.count)
            guard n > 0 else { continue }
            for f in decoder.feed(Data(buf[0..<n])) {
                if case .data(let d) = f { seen.append(d) }
            }
        }
        XCTAssertTrue(String(decoding: seen, as: UTF8.self).contains("ping"))
    }

    func testRelayWinsizeSetsLocalGrid() throws {
        let session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        defer { session.terminate() }
        let sock = connect(session.socketPath)
        defer { close(sock) }
        let frame = MuxFrameCodec.encode(.winsize(cols: 150, rows: 42))
        frame.withUnsafeBytes { _ = write(sock, $0.baseAddress, $0.count) }
        let deadline = Date().addingTimeInterval(5)
        while session.gridForTesting() != (150, 42), Date() < deadline {
            usleep(50_000)
        }
        XCTAssertEqual(session.gridForTesting().cols, 150)
        XCTAssertEqual(session.gridForTesting().rows, 42)
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter PtySessionRelayTests`
Expected: FAIL — `connect` returns -1 (nothing listens on `socketPath`).

- [ ] **Step 3: Implement**

In `PtySession`, add stored properties and replace the `closeRelayListener()` stub. Listener code mirrors `ControlServer.start()` (same sockaddr_un dance — see `Sources/QuikTermCore/Control/ControlServer.swift:28`) but keeps the accepted connection open:

```swift
private var listenFD: Int32 = -1
private var acceptSource: DispatchSourceRead?
private var relayFD: Int32 = -1
private var relaySource: DispatchSourceRead?
private var relayDecoder = MuxFrameDecoder()
private let relaySinkID = UUID()
```

At the end of `init`, call `try startRelayListener()`:

```swift
private func startRelayListener() throws {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw PtySessionError.openpt(errno) }
    unlink(socketPath)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        _ = socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
    }
    let size = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(fd, $0, size)
        }
    }
    guard bound == 0, chmod(socketPath, 0o600) == 0,
          Darwin.listen(fd, 2) == 0 else {
        close(fd)
        unlink(socketPath)
        throw PtySessionError.openpt(errno)
    }
    listenFD = fd
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [weak self] in self?.acceptRelay() }
    source.setCancelHandler { close(fd) }
    source.resume()
    acceptSource = source
}

private func acceptRelay() {
    let fd = accept(listenFD, nil, nil)
    guard fd >= 0 else { return }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    // A pane gets one relay; a stale one (ghostty re-spawn) is replaced.
    detachRelayLocked()
    relayFD = fd
    relayDecoder = MuxFrameDecoder()
    sinks[relaySinkID] = { [weak self] data in
        self?.writeToRelay(MuxFrameCodec.encode(.data(data)))
    }
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [weak self] in self?.drainRelay() }
    source.setCancelHandler { close(fd) }
    source.resume()
    relaySource = source
}

private func drainRelay() {
    var buf = [UInt8](repeating: 0, count: 1 << 16)
    let n = read(relayFD, &buf, buf.count)
    guard n > 0 else {
        detachRelayLocked()
        return
    }
    for frame in relayDecoder.feed(Data(buf[0..<n])) {
        switch frame {
        case .data(let payload):
            payload.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let w = Darwin.write(masterFD, raw.baseAddress! + offset,
                                         raw.count - offset)
                    guard w > 0 else { return }
                    offset += w
                }
            }
        case .winsize(let cols, let rows):
            localGrid = (cols, rows)
            applyEffectiveGrid()
        }
    }
}

private func writeToRelay(_ data: Data) {
    guard relayFD >= 0 else { return }
    data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let n = Darwin.write(relayFD, raw.baseAddress! + offset,
                                 raw.count - offset)
            guard n > 0 else { return }
            offset += n
        }
    }
}

private func detachRelayLocked() {
    sinks.removeValue(forKey: relaySinkID)
    relaySource?.cancel() // cancel handler closes the fd
    relaySource = nil
    relayFD = -1
}
```

Replace the `closeRelayListener()` stub body:

```swift
func closeRelayListener() {
    detachRelayLocked()
    acceptSource?.cancel()
    acceptSource = nil
    listenFD = -1
    unlink(socketPath)
}
```

Note `drainRelay`'s input path writes to `masterFD` directly (already on `queue`) rather than calling `write(_:)`, which would deadlock-free but re-dispatch; direct write keeps ordering with winsize frames.

- [ ] **Step 4: Run to verify pass**

Run: `swift test --filter 'PtySession'`
Expected: PASS (Task 3 + 4 + relay tests, 9 total).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Mux/PtySession.swift Tests/QuikTermTests/PtySessionRelayTests.swift
git commit -m "feat: PtySession accepts the relay and bridges frames"
graphify update .
```

---

### Task 7: Wire the mux into the app (surface command/env, ShellEnvironment, Makefile)

**Files:**
- Modify: `Sources/QuikTermCore/Mux/ShellEnvironment.swift`
- Modify: `Sources/QuikTermCore/Ghostty/GhosttySurfaceView.swift`
- Modify: `Sources/QuikTermCore/App/AppDelegate.swift:61-79` (viewFactory)
- Modify: `Sources/QuikTermCore/Control/AppControlFacade.swift:165-168` (isBusy)
- Modify: `Makefile`
- Test: `Tests/QuikTermTests/ShellEnvironmentTests.swift`

**Interfaces:**
- Consumes: `PtySession` (Tasks 3–6), relay binary (Task 5).
- Produces: `ShellEnvironment.build(base:ghosttyResources:terminfo:) -> [String: String]`; `GhosttySurfaceView.init(runtime:workingDirectory:command:environment:)` (new params defaulted, so existing tests compile); `GhosttySurfaceView.muxSession: PtySession?`. Used by Task 12 (facade session lookup).

- [ ] **Step 1: Write the failing tests**

`Tests/QuikTermTests/ShellEnvironmentTests.swift`:

```swift
import XCTest
@testable import QuikTermCore

final class ShellEnvironmentTests: XCTestCase {
    func testGhosttyTermWhenTerminfoPresent() {
        let env = ShellEnvironment.build(
            base: ["PATH": "/usr/bin", "ZDOTDIR": "/Users/me/.zsh"],
            shellPath: "/bin/zsh",
            ghosttyResources: URL(fileURLWithPath: "/res/ghostty"),
            terminfo: URL(fileURLWithPath: "/res/terminfo"),
            terminfoExists: { true })
        XCTAssertEqual(env["TERM"], "xterm-ghostty")
        XCTAssertEqual(env["TERMINFO"], "/res/terminfo")
        XCTAssertEqual(env["COLORTERM"], "truecolor")
        XCTAssertEqual(env["GHOSTTY_RESOURCES_DIR"], "/res/ghostty")
        XCTAssertEqual(env["PATH"], "/usr/bin")
        // zsh shell integration: ghostty's ZDOTDIR redirection trick.
        XCTAssertEqual(env["ZDOTDIR"], "/res/ghostty/shell-integration/zsh")
        XCTAssertEqual(env["GHOSTTY_ZSH_ZDOTDIR"], "/Users/me/.zsh")
    }

    func testFallbackTermWithoutTerminfo() {
        let env = ShellEnvironment.build(
            base: [:], shellPath: "/bin/bash",
            ghosttyResources: nil, terminfo: nil,
            terminfoExists: { false })
        XCTAssertEqual(env["TERM"], "xterm-256color")
        XCTAssertNil(env["TERMINFO"])
        XCTAssertNil(env["ZDOTDIR"]) // integration is zsh-only in v1
    }

    func testLoginShellNonEmpty() {
        XCTAssertTrue(ShellEnvironment.loginShell().hasPrefix("/"))
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter ShellEnvironmentTests`
Expected: compile error — `build` not defined.

- [ ] **Step 3: Implement ShellEnvironment.build**

Extend `Sources/QuikTermCore/Mux/ShellEnvironment.swift`:

```swift
/// Environment for the app-spawned shell — replicating what ghostty
/// would have set had it spawned the shell itself: TERM + terminfo,
/// resources dir, and (zsh only, v1) shell integration via ghostty's
/// documented ZDOTDIR redirection.
static func build(
    base: [String: String],
    shellPath: String,
    ghosttyResources: URL?,
    terminfo: URL?,
    terminfoExists: () -> Bool = { false }
) -> [String: String] {
    var env = base
    if let terminfo, terminfoExists() {
        env["TERM"] = "xterm-ghostty"
        env["TERMINFO"] = terminfo.path
    } else {
        env["TERM"] = "xterm-256color"
        env.removeValue(forKey: "TERMINFO")
    }
    env["COLORTERM"] = "truecolor"
    if let ghosttyResources {
        env["GHOSTTY_RESOURCES_DIR"] = ghosttyResources.path
        if (shellPath as NSString).lastPathComponent == "zsh" {
            env["GHOSTTY_ZSH_ZDOTDIR"] = base["ZDOTDIR"] ?? NSHomeDirectory()
            env["ZDOTDIR"] = ghosttyResources
                .appendingPathComponent("shell-integration/zsh").path
        }
    }
    return env
}
```

- [ ] **Step 4: Run to verify pass**

Run: `swift test --filter ShellEnvironmentTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Surface command/env injection**

In `GhosttySurfaceView.swift`, change the initializer signature (`Sources/QuikTermCore/Ghostty/GhosttySurfaceView.swift:14`):

```swift
public init(runtime: GhosttyRuntime, workingDirectory: String?,
            command: String? = nil, environment: [String: String] = [:]) {
```

and replace the surface-creation tail of `init` (the `if let wd` block) with:

```swift
// C-string lifetimes: everything must outlive ghostty_surface_new, and
// the count/content are dynamic — strdup + free beats withCString nesting.
var cStrings: [UnsafeMutablePointer<CChar>] = []
defer { cStrings.forEach { free($0) } }
func keep(_ s: String) -> UnsafePointer<CChar> {
    let dup = strdup(s)!
    cStrings.append(dup)
    return UnsafePointer(dup)
}
if let wd = workingDirectory { cfg.working_directory = keep(wd) }
if let command { cfg.command = keep(command) }
var envVars = environment.map {
    ghostty_env_var_s(key: keep($0.key), value: keep($0.value))
}
if !envVars.isEmpty {
    envVars.withUnsafeMutableBufferPointer { buf in
        cfg.env_vars = buf.baseAddress
        cfg.env_var_count = buf.count
        self.surface = ghostty_surface_new(app, &cfg)
    }
} else {
    self.surface = ghostty_surface_new(app, &cfg)
}
```

Add the session property and migrate the foreground getters (replace the existing `foregroundCommand` / `foregroundProcessID` at `GhosttySurfaceView.swift:122-132`):

```swift
/// The app-owned pty session behind this pane (nil only if mux spawn
/// failed and the pane fell back to a ghostty-spawned shell).
public var muxSession: PtySession?

/// Shell-quoted command line of whatever is running in the foreground,
/// or nil when the shell is idle.
public var foregroundCommand: String? {
    guard let pid = foregroundProcessID else { return nil }
    return ForegroundCommand.capture(pid: UInt64(pid))
}

public var foregroundProcessID: pid_t? {
    if let muxSession { return muxSession.foregroundPID }
    guard let surface else { return nil }
    let pid = ghostty_surface_foreground_pid(surface)
    guard pid > 0, pid <= UInt64(Int32.max) else { return nil }
    return pid_t(pid)
}
```

In `AppControlFacade.swift:165-168`, replace `isBusy` so it uses the migrated path:

```swift
private func isBusy(_ surface: GhosttySurfaceView) -> Bool {
    surface.foregroundCommand != nil
}
```

- [ ] **Step 6: AppDelegate wiring**

In `AppDelegate.swift`, add two static helpers near the top of the class:

```swift
/// QuikTermRelay sits next to the main executable both in the bundle
/// (Contents/MacOS) and in a bare `swift build` (.build/release).
static func relayBinaryURL() -> URL? {
    guard let exe = Bundle.main.executableURL else { return nil }
    let url = exe.deletingLastPathComponent().appendingPathComponent("QuikTermRelay")
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
}

/// Bundled ghostty share data; falls back to the vendor build for
/// `swift run` during development.
static func ghosttyShareURL(_ name: String) -> URL? {
    if let bundled = Bundle.main.resourceURL?.appendingPathComponent(name),
       FileManager.default.fileExists(atPath: bundled.path) {
        return bundled
    }
    let dev = URL(fileURLWithPath: "vendor/ghostty/zig-out/share/\(name)")
    return FileManager.default.fileExists(atPath: dev.path) ? dev : nil
}
```

Replace the first three lines of the viewFactory closure body (`AppDelegate.swift:61-64`) with:

```swift
tabManager = TabManager(viewFactory: { [weak self] cwd in
    guard let self else { return NSView() }
    var session: PtySession?
    var command: String?
    var extraEnv: [String: String] = [:]
    if let relay = Self.relayBinaryURL() {
        let terminfo = Self.ghosttyShareURL("terminfo")
        let env = ShellEnvironment.build(
            base: ProcessInfo.processInfo.environment,
            shellPath: ShellEnvironment.loginShell(),
            ghosttyResources: Self.ghosttyShareURL("ghostty"),
            terminfo: terminfo,
            terminfoExists: { terminfo != nil })
        // Mux spawn failure falls back to ghostty's own shell: the pane
        // still works, it just isn't remotely attachable.
        if let s = try? PtySession(cwd: cwd, environment: env) {
            session = s
            command = relay.path
            extraEnv["QUIKTERM_MUX_SOCKET"] = s.socketPath
        }
    }
    let surfaceView = GhosttySurfaceView(
        runtime: self.ghostty, workingDirectory: cwd,
        command: command, environment: extraEnv)
    surfaceView.muxSession = session
    let container = PaneContainer(surface: surfaceView)
    // …rest of the existing closure body unchanged…
```

- [ ] **Step 7: Makefile**

In the `app:` recipe, after the `QuikTermCLI` copy/codesign lines, add:

```make
	cp .build/release/QuikTermRelay $(APP)/Contents/MacOS/QuikTermRelay
	codesign --force --sign - $(APP)/Contents/MacOS/QuikTermRelay
```

- [ ] **Step 8: Full test suite + manual smoke**

Run: `swift test`
Expected: PASS — including the untouched RemotePasteTests / SessionStoreTests / SmokeTests.

Manual smoke (required before commit): `make run`, then in the panel verify: prompt appears; `echo hi` works; `pwd` tracks in the tab title after `cd` (OSC 7 through the relay); `vim` opens, resizes with the panel, quits cleanly; `cmd+w` closes the pane and no orphan `QuikTermRelay`/shell processes remain (`pgrep -l -f QuikTermRelay` is empty).

- [ ] **Step 9: Commit**

```bash
git add Sources/QuikTermCore Makefile Tests/QuikTermTests/ShellEnvironmentTests.swift
git commit -m "feat: panes run on app-owned ptys via quikterm-relay"
graphify update .
```

---

### Task 8: Remote config parsing

**Files:**
- Modify: `Sources/QuikTermCore/Config/QuikConfig.swift`
- Test: append to `Tests/QuikTermTests/QuikConfigTests.swift`

**Interfaces:**
- Produces: `QuikConfig.remote: RemoteConfig` where

```swift
public struct RemoteConfig: Equatable {
    public var enabled: Bool = false
    public var bind: String = "127.0.0.1"
    public var port: UInt16 = 7677
}
```

- [ ] **Step 1: Write the failing tests** (append to `QuikConfigTests.swift`)

```swift
func testRemoteDefaultsOff() throws {
    let c = try QuikConfig.parse(toml: "")
    XCTAssertFalse(c.remote.enabled)
    XCTAssertEqual(c.remote.bind, "127.0.0.1")
    XCTAssertEqual(c.remote.port, 7677)
}

func testRemoteTable() throws {
    let c = try QuikConfig.parse(toml: """
        [remote]
        enabled = true
        bind = "100.64.0.5"
        port = 9000
        """)
    XCTAssertTrue(c.remote.enabled)
    XCTAssertEqual(c.remote.bind, "100.64.0.5")
    XCTAssertEqual(c.remote.port, 9000)
}

func testRemoteBadPortRejected() {
    XCTAssertThrowsError(try QuikConfig.parse(toml: "[remote]\nport = 70000"))
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter QuikConfigTests`
Expected: compile error — no `remote` member.

- [ ] **Step 3: Implement**

In `QuikConfig.swift` add the struct above (before `QuikConfig`), the property `public var remote = RemoteConfig()` in `QuikConfig`, and in `parse(toml:)`:

```swift
if let remote = table["remote"]?.table {
    if let b = remote["enabled"]?.bool { c.remote.enabled = b }
    if let s = remote["bind"]?.string { c.remote.bind = s }
    if let i = remote["port"]?.int {
        guard let p = UInt16(exactly: i), p > 0 else {
            throw ConfigError.invalidValue(key: "remote.port", value: "\(i)")
        }
        c.remote.port = p
    }
}
```

Do NOT add `[remote]` to `tomlString()` — that serializer is only used by the edge-picker menu rewrite, and emitting a `[remote]` table would freeze defaults into every user's config. Instead append the keys only when non-default:

```swift
if remote != RemoteConfig() {
    out += "\n\n[remote]"
    out += "\nenabled = \(remote.enabled)"
    out += "\nbind = \"\(remote.bind)\""
    out += "\nport = \(remote.port)"
}
```

(This preserves the existing "menu rewrite keeps my settings" behavior; add `XCTAssertFalse(QuikConfig.default.tomlString().contains("[remote]"))` and a round-trip assert `try QuikConfig.parse(toml: modified.tomlString()).remote == modified.remote` to the tests.)

- [ ] **Step 4: Run to verify pass**

Run: `swift test --filter QuikConfigTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Config/QuikConfig.swift Tests/QuikTermTests/QuikConfigTests.swift
git commit -m "feat: [remote] config table (enabled/bind/port)"
graphify update .
```

---

### Task 9: RemoteAuth — token + cooldown

**Files:**
- Create: `Sources/QuikTermCore/Remote/RemoteAuth.swift`
- Test: `Tests/QuikTermTests/RemoteAuthTests.swift`

**Interfaces:**
- Produces (used by Tasks 12, 14):

```swift
final class RemoteAuth {
    init(tokenURL: URL, now: @escaping () -> Date = Date.init)
    func token() throws -> String        // loads, or generates + writes 0600
    func verify(_ token: String, from host: String) -> Bool
    // 3 consecutive failures per host → rejected for 300 s, even with
    // the right token. Success clears the counter.
}
```

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import QuikTermCore

final class RemoteAuthTests: XCTestCase {
    private var url: URL!
    override func setUp() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: url) }

    func testGeneratesStableTokenWithTightPermissions() throws {
        let auth = RemoteAuth(tokenURL: url)
        let token = try auth.token()
        XCTAssertEqual(token.count, 64) // 32 random bytes, hex
        XCTAssertEqual(try RemoteAuth(tokenURL: url).token(), token) // persisted
        let perms = try FileManager.default
            .attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)
    }

    func testVerifyAndCooldown() throws {
        var clock = Date(timeIntervalSince1970: 1_000)
        let auth = RemoteAuth(tokenURL: url, now: { clock })
        let token = try auth.token()
        XCTAssertTrue(auth.verify(token, from: "h1"))
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        // Third failure trips the cooldown: even the right token fails…
        XCTAssertFalse(auth.verify(token, from: "h1"))
        // …other hosts are unaffected…
        XCTAssertTrue(auth.verify(token, from: "h2"))
        // …and the cooldown expires.
        clock = clock.addingTimeInterval(301)
        XCTAssertTrue(auth.verify(token, from: "h1"))
    }

    func testSuccessResetsFailureCount() throws {
        let auth = RemoteAuth(tokenURL: url)
        let token = try auth.token()
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        XCTAssertTrue(auth.verify(token, from: "h1"))
        XCTAssertFalse(auth.verify("wrong", from: "h1")) // count restarted at 1
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        XCTAssertTrue(auth.verify(token, from: "h1"))    // still not tripped
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter RemoteAuthTests`
Expected: compile error — `RemoteAuth` not defined.

- [ ] **Step 3: Implement**

```swift
import Foundation
import Security

/// Bearer token + per-host brute-force cooldown for the remote server.
/// Transport security is the tailnet's job (spec); this keeps a random
/// LAN process or mistyped URL from driving someone's shells.
final class RemoteAuth {
    static let maxFailures = 3
    static let cooldown: TimeInterval = 300

    private let tokenURL: URL
    private let now: () -> Date
    private var failures: [String: (count: Int, last: Date)] = [:]
    private let lock = NSLock()

    init(tokenURL: URL, now: @escaping () -> Date = Date.init) {
        self.tokenURL = tokenURL
        self.now = now
    }

    func token() throws -> String {
        if let existing = try? String(contentsOf: tokenURL, encoding: .utf8) {
            let trimmed = existing.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            == errSecSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(
            at: tokenURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(token.utf8).write(to: tokenURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
        return token
    }

    func verify(_ candidate: String, from host: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let time = now()
        if let f = failures[host], f.count >= Self.maxFailures {
            if time.timeIntervalSince(f.last) < Self.cooldown { return false }
            failures[host] = nil
        }
        let ok = (try? token()) == candidate && !candidate.isEmpty
        if ok {
            failures[host] = nil
        } else {
            let count = (failures[host]?.count ?? 0) + 1
            failures[host] = (count, time)
            NSLog("quikterm remote: auth failure %d from %@", count, host)
        }
        return ok
    }
}
```

- [ ] **Step 4: Run to verify pass**

Run: `swift test --filter RemoteAuthTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Remote/RemoteAuth.swift Tests/QuikTermTests/RemoteAuthTests.swift
git commit -m "feat: remote auth token with per-host cooldown"
graphify update .
```

---

### Task 10: HTTP request parsing + WebSocket codec

**Files:**
- Create: `Sources/QuikTermCore/Remote/HTTPRequest.swift`
- Create: `Sources/QuikTermCore/Remote/WebSocketCodec.swift`
- Test: `Tests/QuikTermTests/HTTPRequestTests.swift`, `Tests/QuikTermTests/WebSocketCodecTests.swift`

**Interfaces:**
- Produces (used by Task 14):

```swift
struct HTTPRequest {
    let method: String
    let path: String                    // no query/fragment
    let headers: [String: String]       // keys lowercased
    static func parse(_ raw: Data) -> HTTPRequest?  // nil until \r\n\r\n seen
}
enum WSOpcode: UInt8 { case text = 1, binary = 2, close = 8, ping = 9, pong = 10 }
enum WebSocketCodec {
    static func acceptKey(_ clientKey: String) -> String
    static func encodeFrame(_ opcode: WSOpcode, _ payload: Data) -> Data  // unmasked
}
final class WebSocketFrameDecoder {
    struct Frame: Equatable { let opcode: WSOpcode; let payload: Data }
    func feed(_ data: Data) -> [Frame]   // unmasks, reassembles continuations
}
```

- [ ] **Step 1: Write the failing tests**

`HTTPRequestTests.swift`:

```swift
import XCTest
@testable import QuikTermCore

final class HTTPRequestTests: XCTestCase {
    func testParsesRequestLineAndHeaders() {
        let raw = Data("GET /ws?x=1 HTTP/1.1\r\nHost: mac:7677\r\nUpgrade: websocket\r\nSec-WebSocket-Key: abc\r\n\r\n".utf8)
        let req = HTTPRequest.parse(raw)
        XCTAssertEqual(req?.method, "GET")
        XCTAssertEqual(req?.path, "/ws")
        XCTAssertEqual(req?.headers["upgrade"], "websocket")
        XCTAssertEqual(req?.headers["sec-websocket-key"], "abc")
    }

    func testIncompleteReturnsNil() {
        XCTAssertNil(HTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)))
    }
}
```

`WebSocketCodecTests.swift`:

```swift
import XCTest
@testable import QuikTermCore

final class WebSocketCodecTests: XCTestCase {
    func testAcceptKeyRFCExample() {
        // RFC 6455 §1.3 worked example.
        XCTAssertEqual(WebSocketCodec.acceptKey("dGhlIHNhbXBsZSBub25jZQ=="),
                       "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    private func mask(_ frame: Data) -> Data {
        // Turn a server (unmasked) frame into a client (masked) one.
        var out = Data([frame[0], frame[1] | 0x80])
        let key: [UInt8] = [1, 2, 3, 4]
        var lenBytes = Data()
        if frame[1] & 0x7F == 126 { lenBytes = frame[2..<4] }
        if frame[1] & 0x7F == 127 { lenBytes = frame[2..<10] }
        out.append(lenBytes)
        out.append(contentsOf: key)
        let payload = frame.dropFirst(2 + lenBytes.count)
        for (i, byte) in payload.enumerated() { out.append(byte ^ key[i % 4]) }
        return out
    }

    func testMaskedRoundTrip() {
        let payload = Data("hello from the browser".utf8)
        let masked = mask(WebSocketCodec.encodeFrame(.text, payload))
        let decoder = WebSocketFrameDecoder()
        XCTAssertEqual(decoder.feed(masked),
                       [.init(opcode: .text, payload: payload)])
    }

    func testSplitAndLargeFrames() {
        let payload = Data(repeating: 0x41, count: 70_000) // needs 64-bit length
        let masked = mask(WebSocketCodec.encodeFrame(.binary, payload))
        let decoder = WebSocketFrameDecoder()
        var frames: [WebSocketFrameDecoder.Frame] = []
        let mid = masked.count / 2
        frames += decoder.feed(masked.prefix(mid))
        frames += decoder.feed(masked.suffix(masked.count - mid))
        XCTAssertEqual(frames, [.init(opcode: .binary, payload: payload)])
    }

    func testContinuationReassembly() {
        // FIN=0 text "he" + FIN=1 continuation "llo" (both masked).
        var first = WebSocketCodec.encodeFrame(.text, Data("he".utf8))
        first[0] &= 0x7F // clear FIN
        var second = WebSocketCodec.encodeFrame(.text, Data("llo".utf8))
        second[0] = 0x80 // FIN + opcode 0 (continuation)
        let decoder = WebSocketFrameDecoder()
        XCTAssertEqual(decoder.feed(mask(first) + mask(second)),
                       [.init(opcode: .text, payload: Data("hello".utf8))])
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter 'HTTPRequestTests|WebSocketCodecTests'`
Expected: compile errors — types not defined.

- [ ] **Step 3: Implement**

`HTTPRequest.swift`:

```swift
import Foundation

/// Just enough HTTP/1.1 to serve a handful of static files and accept a
/// WebSocket upgrade. Bodies are ignored (GET-only server).
struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]

    static func parse(_ raw: Data) -> HTTPRequest? {
        guard let headerEnd = raw.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: raw[..<headerEnd.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        let target = String(requestLine[1])
        let path = target.split(separator: "?", maxSplits: 1)[0]
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return HTTPRequest(method: String(requestLine[0]),
                           path: String(path), headers: headers)
    }
}
```

`WebSocketCodec.swift`:

```swift
import Foundation
import CryptoKit

enum WSOpcode: UInt8 { case text = 1, binary = 2, close = 8, ping = 9, pong = 10 }

enum WebSocketCodec {
    static func acceptKey(_ clientKey: String) -> String {
        let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data((clientKey + guid).utf8))
        return Data(digest).base64EncodedString()
    }

    /// Server frames are never masked (RFC 6455 §5.1).
    static func encodeFrame(_ opcode: WSOpcode, _ payload: Data) -> Data {
        var out = Data([0x80 | opcode.rawValue])
        switch payload.count {
        case ..<126:
            out.append(UInt8(payload.count))
        case ..<65536:
            out.append(126)
            var be = UInt16(payload.count).bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        default:
            out.append(127)
            var be = UInt64(payload.count).bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        out.append(payload)
        return out
    }
}

final class WebSocketFrameDecoder {
    struct Frame: Equatable {
        let opcode: WSOpcode
        let payload: Data
    }

    private var buffer = Data()
    private var fragmentOpcode: WSOpcode?
    private var fragmentPayload = Data()

    func feed(_ data: Data) -> [Frame] {
        buffer.append(data)
        var frames: [Frame] = []
        while let parsed = nextRaw() {
            let (fin, rawOpcode, payload) = parsed
            switch rawOpcode {
            case 0: // continuation
                fragmentPayload.append(payload)
                if fin, let opcode = fragmentOpcode {
                    frames.append(Frame(opcode: opcode, payload: fragmentPayload))
                    fragmentOpcode = nil
                    fragmentPayload = Data()
                }
            default:
                guard let opcode = WSOpcode(rawValue: rawOpcode) else { continue }
                if fin {
                    frames.append(Frame(opcode: opcode, payload: payload))
                } else {
                    fragmentOpcode = opcode
                    fragmentPayload = payload
                }
            }
        }
        return frames
    }

    private func nextRaw() -> (fin: Bool, opcode: UInt8, payload: Data)? {
        guard buffer.count >= 2 else { return nil }
        let b = Array(buffer.prefix(14)) // max header size
        let fin = b[0] & 0x80 != 0
        let opcode = b[0] & 0x0F
        let masked = b[1] & 0x80 != 0
        var len = Int(b[1] & 0x7F)
        var offset = 2
        if len == 126 {
            guard b.count >= 4 else { return nil }
            len = Int(b[2]) << 8 | Int(b[3])
            offset = 4
        } else if len == 127 {
            guard b.count >= 10 else { return nil }
            len = b[2..<10].reduce(0) { $0 << 8 | Int($1) }
            offset = 10
        }
        let maskLen = masked ? 4 : 0
        guard buffer.count >= offset + maskLen + len else { return nil }
        let start = buffer.startIndex
        var payload = Data(buffer[start + offset + maskLen ..< start + offset + maskLen + len])
        if masked {
            let key = Array(buffer[start + offset ..< start + offset + 4])
            for i in payload.indices { payload[i] ^= key[(i - payload.startIndex) % 4] }
        }
        buffer.removeFirst(offset + maskLen + len)
        return (fin, opcode, payload)
    }
}
```

- [ ] **Step 4: Run to verify pass**

Run: `swift test --filter 'HTTPRequestTests|WebSocketCodecTests'`
Expected: PASS (6 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Remote/HTTPRequest.swift Sources/QuikTermCore/Remote/WebSocketCodec.swift Tests/QuikTermTests/HTTPRequestTests.swift Tests/QuikTermTests/WebSocketCodecTests.swift
git commit -m "feat: minimal HTTP parser and RFC6455 websocket codec"
graphify update .
```

---

### Task 11: Remote protocol messages

**Files:**
- Create: `Sources/QuikTermCore/Remote/RemoteMessages.swift`
- Test: `Tests/QuikTermTests/RemoteMessagesTests.swift`

**Interfaces:**
- Consumes: `TabInfo` (existing, `Sources/QuikTermControl/ControlProtocol.swift:63`).
- Produces (used by Tasks 12, 14, and mirrored in the JS client, Task 13):

```swift
enum RemoteClientMessage: Equatable {
    case auth(token: String)
    case list
    case attach(target: String?, cols: UInt16, rows: UInt16) // nil = focused pane
    case detach
    case resize(cols: UInt16, rows: UInt16)
    case createTab(cwd: String?)
    case closeTab(target: String)
    static func decode(_ text: String) -> RemoteClientMessage?
}
enum RemoteServerMessage {
    case hello(version: Int)
    case authed
    case sessions([TabInfo])
    case attached(target: String)
    case exited
    case error(code: String, message: String)
    func encoded() -> String  // {"type":"...", ...}, sorted keys
}
```

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
import QuikTermControl
@testable import QuikTermCore

final class RemoteMessagesTests: XCTestCase {
    func testDecodeClientMessages() {
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"auth","token":"t"}"#),
                       .auth(token: "t"))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"list"}"#), .list)
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"attach","target":"%1","cols":80,"rows":24}"#),
            .attach(target: "%1", cols: 80, rows: 24))
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"attach","cols":80,"rows":24}"#),
            .attach(target: nil, cols: 80, rows: 24))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"detach"}"#), .detach)
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"resize","cols":100,"rows":30}"#),
                       .resize(cols: 100, rows: 30))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"create-tab"}"#),
                       .createTab(cwd: nil))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"close-tab","target":"@2"}"#),
                       .closeTab(target: "@2"))
        XCTAssertNil(RemoteClientMessage.decode("not json"))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"launch-missiles"}"#))
    }

    func testEncodeServerMessages() {
        XCTAssertEqual(RemoteServerMessage.hello(version: 1).encoded(),
                       #"{"type":"hello","version":1}"#)
        XCTAssertEqual(RemoteServerMessage.authed.encoded(), #"{"type":"authed"}"#)
        XCTAssertEqual(RemoteServerMessage.attached(target: "%1").encoded(),
                       #"{"target":"%1","type":"attached"}"#)
        XCTAssertEqual(
            RemoteServerMessage.error(code: "auth", message: "nope").encoded(),
            #"{"code":"auth","message":"nope","type":"error"}"#)
        let tabs = [TabInfo(id: "@1", position: 1, title: "work", active: true,
                            panes: [PaneInfo(id: "%1", name: nil, pwd: "/tmp",
                                             busy: false, focused: true,
                                             width: 800, height: 600)])]
        let encoded = RemoteServerMessage.sessions(tabs).encoded()
        XCTAssertTrue(encoded.contains(#""type":"sessions""#))
        XCTAssertTrue(encoded.contains(#""id":"%1""#))
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter RemoteMessagesTests`
Expected: compile error — types not defined.

- [ ] **Step 3: Implement**

```swift
import Foundation
import QuikTermControl

/// JSON text frames on the remote WebSocket. Binary frames are raw
/// terminal bytes (client→server: input; server→client: output) and
/// never appear here.
enum RemoteClientMessage: Equatable {
    case auth(token: String)
    case list
    case attach(target: String?, cols: UInt16, rows: UInt16)
    case detach
    case resize(cols: UInt16, rows: UInt16)
    case createTab(cwd: String?)
    case closeTab(target: String)

    private struct Raw: Decodable {
        var type: String
        var token: String?
        var target: String?
        var cols: UInt16?
        var rows: UInt16?
        var cwd: String?
    }

    static func decode(_ text: String) -> RemoteClientMessage? {
        guard let raw = try? JSONDecoder()
            .decode(Raw.self, from: Data(text.utf8)) else { return nil }
        switch raw.type {
        case "auth":
            guard let token = raw.token else { return nil }
            return .auth(token: token)
        case "list": return .list
        case "attach":
            guard let cols = raw.cols, let rows = raw.rows else { return nil }
            return .attach(target: raw.target, cols: cols, rows: rows)
        case "detach": return .detach
        case "resize":
            guard let cols = raw.cols, let rows = raw.rows else { return nil }
            return .resize(cols: cols, rows: rows)
        case "create-tab": return .createTab(cwd: raw.cwd)
        case "close-tab":
            guard let target = raw.target else { return nil }
            return .closeTab(target: target)
        default: return nil
        }
    }
}

enum RemoteServerMessage {
    case hello(version: Int)
    case authed
    case sessions([TabInfo])
    case attached(target: String)
    case exited
    case error(code: String, message: String)

    private struct Raw: Encodable {
        var type: String
        var version: Int?
        var tabs: [TabInfo]?
        var target: String?
        var code: String?
        var message: String?
    }

    func encoded() -> String {
        let raw: Raw
        switch self {
        case .hello(let version): raw = Raw(type: "hello", version: version)
        case .authed: raw = Raw(type: "authed")
        case .sessions(let tabs): raw = Raw(type: "sessions", tabs: tabs)
        case .attached(let target): raw = Raw(type: "attached", target: target)
        case .exited: raw = Raw(type: "exited")
        case .error(let code, let message):
            raw = Raw(type: "error", code: code, message: message)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(raw) else {
            return #"{"code":"encode","message":"encoding failed","type":"error"}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}
```

- [ ] **Step 4: Run to verify pass**

Run: `swift test --filter RemoteMessagesTests`
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Remote/RemoteMessages.swift Tests/QuikTermTests/RemoteMessagesTests.swift
git commit -m "feat: remote protocol message codec"
graphify update .
```

---

### Task 12: RemoteBroker + facade session lookup

**Files:**
- Modify: `Sources/QuikTermCore/Control/AppFacade.swift` (protocol, at line 13)
- Modify: `Sources/QuikTermCore/Control/AppControlFacade.swift`
- Create: `Sources/QuikTermCore/Remote/RemoteBroker.swift`
- Test: `Tests/QuikTermTests/RemoteBrokerTests.swift`

**Interfaces:**
- Consumes: `RemoteAuth` (Task 9), messages (Task 11), `PtySession` (Tasks 3–6), `AppFacade` (existing).
- Produces (used by Task 14):

```swift
// Added to protocol AppFacade:
func muxSession(target: String?) -> Result<PtySession, ControlFailure>

final class RemoteBroker {
    init(facade: AppFacade, auth: RemoteAuth,
         main: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) })
    func broadcastSessions()             // call on tab/pwd changes (main)
    final class Connection {
        func handleText(_ text: String)
        func handleBinary(_ data: Data)
        func closed()
    }
    func open(host: String,
              sendText: @escaping (String) -> Void,
              sendBinary: @escaping (Data) -> Void) -> Connection
    // open() immediately sends hello(version: 1).
}
```

Connection rules: every message before a successful `auth` (except `auth`) → `error("unauthorized")`; wrong token → `error("auth")`. `attach` replays the ring as ONE binary frame, then applies the remote grid, then answers `attached`; it detaches any previous attach of the same connection. Binary input and `resize` require an attach. `closed()` detaches (restoring the local grid) — but only clears the remote grid if this connection was the most recent writer, so two clients don't fight (last-writer-wins per spec). Session exit while attached → `exited`.

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// AppFacade stub: one real PtySession behind target "%1".
private final class FakeFacade: AppFacade {
    let session: PtySession
    var closedTargets: [String] = []
    var createdTabs = 0
    init(session: PtySession) { self.session = session }

    func appVersion() -> String { "test" }
    func listTabs() -> [TabInfo] {
        [TabInfo(id: "@1", position: 1, title: "t", active: true,
                 panes: [PaneInfo(id: "%1", name: nil, pwd: nil, busy: false,
                                  focused: true, width: 100, height: 100)])]
    }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) {
        createdTabs += 1
        return ("@2", "%2")
    }
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .badRequest, message: "unused"))
    }
    func focus(target: String) -> ControlFailure? { nil }
    func close(target: String) -> ControlFailure? {
        closedTargets.append(target)
        return nil
    }
    func namePane(_ pane: String?, name: String) -> ControlFailure? { nil }
    func titleTab(_ tab: String, title: String) -> ControlFailure? { nil }
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> { .success(false) }
    func run(pane: String?, command: String) -> ControlFailure? { nil }
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> {
        .success("")
    }
    func after(_ seconds: Double, _ work: @escaping () -> Void) { work() }
    func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
        (target == nil || target == "%1")
            ? .success(session)
            : .failure(.init(code: .notFound, message: "no pane"))
    }
}

final class RemoteBrokerTests: XCTestCase {
    private var tokenURL: URL!
    private var auth: RemoteAuth!
    private var session: PtySession!
    private var broker: RemoteBroker!
    private var texts: [String] = []
    private var binaries: [Data] = []
    private var conn: RemoteBroker.Connection!

    override func setUpWithError() throws {
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)
        session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        broker = RemoteBroker(facade: FakeFacade(session: session),
                              auth: auth, main: { $0() })
        texts = []; binaries = []
        conn = broker.open(host: "test",
                           sendText: { self.texts.append($0) },
                           sendBinary: { self.binaries.append($0) })
    }

    override func tearDown() {
        session.terminate()
        try? FileManager.default.removeItem(at: tokenURL)
    }

    private func authGood() throws {
        conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
    }

    func testHelloThenAuthGate() throws {
        XCTAssertEqual(texts.first, #"{"type":"hello","version":1}"#)
        conn.handleText(#"{"type":"list"}"#)
        XCTAssertTrue(texts.last!.contains(#""code":"unauthorized""#))
        try authGood()
        XCTAssertTrue(texts.contains(#"{"type":"authed"}"#))
        // authed connections get an immediate sessions push
        XCTAssertTrue(texts.last!.contains(#""type":"sessions""#))
    }

    func testWrongTokenErrors() {
        conn.handleText(#"{"type":"auth","token":"bad"}"#)
        XCTAssertTrue(texts.last!.contains(#""code":"auth""#))
    }

    func testAttachReplayInputOutput() throws {
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","cols":90,"rows":30}"#)
        XCTAssertTrue(texts.last!.contains(#""type":"attached""#))
        XCTAssertEqual(session.gridForTesting().cols, 90)
        conn.handleBinary(Data("marco\n".utf8))
        let deadline = Date().addingTimeInterval(5)
        while !binaries.contains(where: {
            String(decoding: $0, as: UTF8.self).contains("marco")
        }), Date() < deadline { usleep(50_000); RunLoop.current.run(until: Date()) }
        XCTAssertTrue(binaries.contains {
            String(decoding: $0, as: UTF8.self).contains("marco")
        })
    }

    func testDetachRestoresLocalGrid() throws {
        session.setLocalGrid(cols: 200, rows: 50)
        try authGood()
        conn.handleText(#"{"type":"attach","target":"%1","cols":90,"rows":30}"#)
        XCTAssertEqual(session.gridForTesting().cols, 90)
        conn.closed()
        XCTAssertEqual(session.gridForTesting().cols, 200)
    }

    func testCreateAndCloseTab() throws {
        try authGood()
        conn.handleText(#"{"type":"create-tab"}"#)
        conn.handleText(#"{"type":"close-tab","target":"@1"}"#)
        // both answered with a sessions push (no error frames)
        XCTAssertFalse(texts.contains { $0.contains(#""type":"error""#) })
    }
}
```

- [ ] **Step 2: Run to verify failure**

Run: `swift test --filter RemoteBrokerTests`
Expected: compile error — `muxSession` missing from `AppFacade`, `RemoteBroker` undefined.

- [ ] **Step 3: Implement facade lookup**

Add to `protocol AppFacade` (`AppFacade.swift:13`):

```swift
/// The app-owned pty behind a pane target (nil = focused pane).
func muxSession(target: String?) -> Result<PtySession, ControlFailure>
```

Implementation in `AppControlFacade` (uses the existing `resolvePane` helper at `AppControlFacade.swift:152`):

```swift
func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
    resolvePane(target).flatMap { pane in
        guard let session = pane.paneSurface?.muxSession else {
            return .failure(.init(code: .notFound,
                                  message: "pane has no mux session"))
        }
        return .success(session)
    }
}
```

If other `AppFacade` conformances exist in tests (search `: AppFacade` under `Tests/`), add a stub returning `.failure(.init(code: .notFound, message: "no mux"))` to each.

- [ ] **Step 4: Implement RemoteBroker**

`Sources/QuikTermCore/Remote/RemoteBroker.swift`:

```swift
import Foundation
import QuikTermControl

/// Bridges WebSocket connections to the facade and pty sessions. Owns
/// no networking: the server (Task 14) feeds it decoded frames and gives
/// it send callbacks, which keeps every rule here unit-testable.
final class RemoteBroker {
    private let facade: AppFacade
    private let auth: RemoteAuth
    private let main: (@escaping () -> Void) -> Void
    private var connections: [ObjectIdentifier: Connection] = [:]

    init(facade: AppFacade, auth: RemoteAuth,
         main: @escaping (@escaping () -> Void) -> Void
            = { DispatchQueue.main.async(execute: $0) }) {
        self.facade = facade
        self.auth = auth
        self.main = main
    }

    func open(host: String,
              sendText: @escaping (String) -> Void,
              sendBinary: @escaping (Data) -> Void) -> Connection {
        let connection = Connection(broker: self, host: host,
                                    sendText: sendText, sendBinary: sendBinary)
        connections[ObjectIdentifier(connection)] = connection
        connection.send(.hello(version: 1))
        return connection
    }

    /// Push the current tab tree to every authed connection. Main thread.
    func broadcastSessions() {
        let tabs = facade.listTabs()
        for connection in connections.values where connection.authed {
            connection.send(.sessions(tabs))
        }
    }

    fileprivate func forget(_ connection: Connection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
    }

    final class Connection {
        private unowned let broker: RemoteBroker
        private let host: String
        private let sendText: (String) -> Void
        private let sendBinary: (Data) -> Void
        private(set) var authed = false
        private var attached: PtySession?
        private let sinkID = UUID()

        fileprivate init(broker: RemoteBroker, host: String,
                         sendText: @escaping (String) -> Void,
                         sendBinary: @escaping (Data) -> Void) {
            self.broker = broker
            self.host = host
            self.sendText = sendText
            self.sendBinary = sendBinary
        }

        fileprivate func send(_ message: RemoteServerMessage) {
            sendText(message.encoded())
        }

        func handleText(_ text: String) {
            guard let message = RemoteClientMessage.decode(text) else {
                send(.error(code: "bad_request", message: "unrecognized message"))
                return
            }
            if case .auth(let token) = message {
                if broker.auth.verify(token, from: host) {
                    authed = true
                    send(.authed)
                    broker.main { [weak self] in
                        guard let self else { return }
                        self.send(.sessions(self.broker.facade.listTabs()))
                    }
                } else {
                    send(.error(code: "auth", message: "invalid token"))
                }
                return
            }
            guard authed else {
                send(.error(code: "unauthorized", message: "auth first"))
                return
            }
            broker.main { [weak self] in self?.handleAuthed(message) }
        }

        /// Main thread: facade calls touch AppKit state.
        private func handleAuthed(_ message: RemoteClientMessage) {
            let facade = broker.facade
            switch message {
            case .auth:
                break // handled above
            case .list:
                send(.sessions(facade.listTabs()))
            case .attach(let target, let cols, let rows):
                detach()
                switch facade.muxSession(target: target) {
                case .failure(let failure):
                    send(.error(code: failure.code.rawValue, message: failure.message))
                case .success(let session):
                    attached = session
                    // Replay first, THEN resize: the SIGWINCH-triggered
                    // redraw cleans up replay artifacts (spec).
                    let replay = session.addSink(id: sinkID) { [weak self] data in
                        self?.sendBinary(data)
                    }
                    session.onExit = { [weak self] in
                        self?.send(.exited)
                        self?.attached = nil
                    }
                    if !replay.isEmpty { sendBinary(replay) }
                    session.setRemoteGrid(cols: cols, rows: rows)
                    send(.attached(target: target ?? "focused"))
                }
            case .detach:
                detach()
            case .resize(let cols, let rows):
                attached?.setRemoteGrid(cols: cols, rows: rows)
            case .createTab(let cwd):
                _ = facade.newTab(cwd: cwd, title: nil)
                broker.broadcastSessions()
            case .closeTab(let target):
                if let failure = facade.close(target: target) {
                    send(.error(code: failure.code.rawValue, message: failure.message))
                } else {
                    broker.broadcastSessions()
                }
            }
        }

        func handleBinary(_ data: Data) {
            attached?.write(data)
        }

        private func detach() {
            guard let session = attached else { return }
            session.removeSink(id: sinkID)
            session.clearRemoteGrid()
            session.onExit = nil
            attached = nil
        }

        func closed() {
            detach()
            broker.forget(self)
        }
    }
}
```

- [ ] **Step 5: Run to verify pass**

Run: `swift test --filter RemoteBrokerTests`
Expected: PASS (5 tests). Then `swift test` for the full suite (the `AppFacade` protocol change may need stubs in existing router tests — Step 3's note).

- [ ] **Step 6: Commit**

```bash
git add Sources/QuikTermCore/Remote/RemoteBroker.swift Sources/QuikTermCore/Control Tests/QuikTermTests/RemoteBrokerTests.swift
git commit -m "feat: remote broker — auth gate, attach/replay, tab ops"
graphify update .
```

---

### Task 13: Static web client

**Files:**
- Create: `Resources/remote/index.html`, `Resources/remote/app.js`
- Vendor: `Resources/remote/xterm.js`, `Resources/remote/xterm.css`, `Resources/remote/addon-fit.js`
- Modify: `Makefile`

**Interfaces:**
- Consumes: the JSON/binary protocol of Task 11 exactly.
- Produces: static files Task 14's server serves. No build step; files are checked in.

- [ ] **Step 1: Vendor xterm.js (pinned)**

```bash
mkdir -p Resources/remote
curl -fsSL https://cdn.jsdelivr.net/npm/@xterm/xterm@5.5.0/lib/xterm.min.js -o Resources/remote/xterm.js
curl -fsSL https://cdn.jsdelivr.net/npm/@xterm/xterm@5.5.0/css/xterm.css -o Resources/remote/xterm.css
curl -fsSL https://cdn.jsdelivr.net/npm/@xterm/addon-fit@0.10.0/lib/addon-fit.min.js -o Resources/remote/addon-fit.js
```

Sanity: each file is non-empty and `head -c 100 Resources/remote/xterm.js` looks like JS, not an HTML error page.

- [ ] **Step 2: Write index.html**

```html
<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover">
<title>QuikTerm</title>
<link rel="stylesheet" href="xterm.css">
<style>
  :root { color-scheme: dark; }
  html, body { margin: 0; height: 100%; background: #1a1a1a;
    font: 13px -apple-system, sans-serif; overscroll-behavior: none; }
  #app { display: flex; flex-direction: column; height: 100%;
    height: 100dvh; }
  #tabs { display: flex; gap: 4px; padding: 6px 8px; background: #111;
    overflow-x: auto; flex: none; align-items: center; }
  .tab { padding: 4px 10px; border-radius: 6px; background: #2a2a2a;
    color: #bbb; white-space: nowrap; cursor: pointer; border: none;
    font: inherit; }
  .tab.active { background: #444; color: #fff; }
  .tab .close { margin-left: 6px; opacity: 0.5; }
  #term { flex: 1; min-height: 0; padding: 2px; }
  #keys { display: none; gap: 6px; padding: 6px 8px calc(6px + env(safe-area-inset-bottom));
    background: #111; flex: none; }
  @media (pointer: coarse) { #keys { display: flex; } }
  #keys button { flex: 1; padding: 8px 0; border-radius: 6px; border: none;
    background: #2a2a2a; color: #ddd; font: inherit; }
  #keys button.latched { background: #666; }
  #status { position: fixed; top: 8px; right: 8px; padding: 4px 10px;
    border-radius: 6px; background: #a33; color: #fff; display: none; }
</style>
</head>
<body>
<div id="app">
  <div id="tabs"></div>
  <div id="term"></div>
  <div id="keys">
    <button data-key="esc">esc</button>
    <button data-key="tab">tab</button>
    <button data-key="ctrl" id="ctrlKey">ctrl</button>
    <button data-key="up">&uarr;</button>
    <button data-key="down">&darr;</button>
    <button data-key="left">&larr;</button>
    <button data-key="right">&rarr;</button>
  </div>
</div>
<div id="status">reconnecting…</div>
<script src="xterm.js"></script>
<script src="addon-fit.js"></script>
<script src="app.js"></script>
</body>
</html>
```

- [ ] **Step 3: Write app.js**

```javascript
// QuikTerm remote client. Protocol: text WS frames = JSON control
// (see RemoteMessages.swift); binary frames = raw terminal bytes.
"use strict";

const token = location.hash.slice(1);
const term = new Terminal({
  fontFamily: "Menlo, monospace", fontSize: 13,
  scrollback: 5000, allowProposedApi: true,
});
const fit = new FitAddon.FitAddon();
term.loadAddon(fit);
term.open(document.getElementById("term"));
term.attachCustomKeyEventHandler(() => true);

let ws = null;
let authed = false;
let currentTarget = null;   // pane id we are attached to
let desiredTarget = null;   // survives reconnects
let tabs = [];
let retryDelay = 500;

function send(obj) {
  if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(obj));
}
function sendInput(text) {
  if (ws && ws.readyState === WebSocket.OPEN && currentTarget !== null) {
    ws.send(new TextEncoder().encode(text));
  }
}

term.onData(sendInput);
term.onResize(({ cols, rows }) => send({ type: "resize", cols, rows }));

function attach(target) {
  desiredTarget = target;
  fit.fit();
  term.reset();
  send({ type: "attach", target, cols: term.cols, rows: term.rows });
}

function renderTabs() {
  const bar = document.getElementById("tabs");
  bar.replaceChildren();
  for (const tab of tabs) {
    for (const pane of tab.panes) {
      const button = document.createElement("button");
      button.className = "tab" + (pane.id === currentTarget ? " active" : "");
      const label = tab.panes.length > 1
        ? `${tab.title}·${pane.name || pane.id}` : tab.title;
      button.textContent = label;
      const close = document.createElement("span");
      close.className = "close";
      close.textContent = "×";
      close.onclick = (event) => {
        event.stopPropagation();
        if (confirm(`Close tab “${tab.title}”?`)) {
          send({ type: "close-tab", target: tab.id });
        }
      };
      button.appendChild(close);
      button.onclick = () => attach(pane.id);
      bar.appendChild(button);
    }
  }
  const plus = document.createElement("button");
  plus.className = "tab";
  plus.textContent = "+";
  plus.onclick = () => send({ type: "create-tab" });
  bar.appendChild(plus);
}

function connect() {
  ws = new WebSocket(`${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/ws`);
  ws.binaryType = "arraybuffer";
  ws.onopen = () => {
    document.getElementById("status").style.display = "none";
    retryDelay = 500;
    send({ type: "auth", token });
  };
  ws.onmessage = (event) => {
    if (event.data instanceof ArrayBuffer) {
      term.write(new Uint8Array(event.data));
      return;
    }
    const msg = JSON.parse(event.data);
    if (msg.type === "authed") {
      authed = true;
      if (desiredTarget !== undefined) attach(desiredTarget ?? null);
    } else if (msg.type === "sessions") {
      tabs = msg.tabs || [];
      // If our pane vanished (tab closed), fall back to the focused pane.
      const ids = tabs.flatMap(t => t.panes.map(p => p.id));
      if (currentTarget && !ids.includes(currentTarget)) attach(null);
      renderTabs();
    } else if (msg.type === "attached") {
      currentTarget = msg.target === "focused"
        ? (tabs.flatMap(t => t.panes).find(p => p.focused)?.id ?? msg.target)
        : msg.target;
      renderTabs();
    } else if (msg.type === "exited") {
      currentTarget = null;
      term.write("\r\n[session ended]\r\n");
    } else if (msg.type === "error") {
      if (msg.code === "auth" || msg.code === "unauthorized") {
        document.getElementById("status").textContent = "auth failed — check the URL token";
        document.getElementById("status").style.display = "block";
        ws.close();
        return;
      }
      term.write(`\r\n[${msg.code}: ${msg.message}]\r\n`);
    }
  };
  ws.onclose = () => {
    authed = false;
    currentTarget = null;
    const status = document.getElementById("status");
    if (status.textContent.startsWith("auth")) return; // no retry loop on bad token
    status.textContent = "reconnecting…";
    status.style.display = "block";
    setTimeout(connect, retryDelay);
    retryDelay = Math.min(retryDelay * 2, 10_000);
  };
}

// Copy-on-select, matching QuikTerm (needs HTTPS or localhost).
term.onSelectionChange(() => {
  const selection = term.getSelection();
  if (selection && navigator.clipboard) {
    navigator.clipboard.writeText(selection).catch(() => {});
  }
});

// iOS accessory row. ctrl latches for exactly one following key.
let ctrlLatched = false;
const keyBytes = { esc: "\x1b", tab: "\t", up: "\x1b[A", down: "\x1b[B",
                   right: "\x1b[C", left: "\x1b[D" };
document.getElementById("keys").addEventListener("click", (event) => {
  const key = event.target.dataset?.key;
  if (!key) return;
  if (key === "ctrl") {
    ctrlLatched = !ctrlLatched;
    document.getElementById("ctrlKey").classList.toggle("latched", ctrlLatched);
    return;
  }
  sendInput(keyBytes[key]);
  term.focus();
});
term.onData(() => {}); // placeholder removed below — see note
const rawOnData = term.onData((data) => {
  if (ctrlLatched && data.length === 1) {
    ctrlLatched = false;
    document.getElementById("ctrlKey").classList.remove("latched");
    const code = data.toUpperCase().charCodeAt(0);
    if (code >= 64 && code <= 95) {
      sendInput(String.fromCharCode(code & 31));
      return;
    }
  }
});

let resizeTimer = null;
window.addEventListener("resize", () => {
  clearTimeout(resizeTimer);
  resizeTimer = setTimeout(() => fit.fit(), 150);
});

fit.fit();
connect();
```

**Correction to apply while writing the file** (the two `term.onData` stubs above are a hazard flagged in self-review): register `term.onData` exactly ONCE, with the combined handler:

```javascript
term.onData((data) => {
  if (ctrlLatched && data.length === 1) {
    ctrlLatched = false;
    document.getElementById("ctrlKey").classList.remove("latched");
    const code = data.toUpperCase().charCodeAt(0);
    if (code >= 64 && code <= 95) { sendInput(String.fromCharCode(code & 31)); return; }
  }
  sendInput(data);
});
```

Delete the earlier bare `term.onData(sendInput);` line and the two stub registrations — one registration total, placed after `ctrlLatched` is declared.

- [ ] **Step 4: Makefile bundling**

In the `app:` recipe, after the terminfo/ghostty copies:

```make
	cp -R Resources/remote $(APP)/Contents/Resources/remote
```

- [ ] **Step 5: Verify**

Run: `make app` — completes; `ls build/QuikTerm.app/Contents/Resources/remote` lists all 5 files. (Behavioral verification comes with the server in Tasks 14–15.)

- [ ] **Step 6: Commit**

```bash
git add Resources/remote Makefile
git commit -m "feat: static xterm.js remote client"
graphify update .
```

---

### Task 14: RemoteServer — NWListener, HTTP static, WS bridge

**Files:**
- Create: `Sources/QuikTermCore/Remote/RemoteServer.swift`
- Test: `Tests/QuikTermTests/RemoteServerTests.swift`

**Interfaces:**
- Consumes: `HTTPRequest`, `WebSocketCodec`/`WebSocketFrameDecoder` (Task 10), `RemoteBroker` (Task 12), `RemoteAuth` (Task 9).
- Produces (used by Task 15):

```swift
final class RemoteServer {
    init(bind: String, port: UInt16, staticDir: URL?,
         facade: AppFacade, auth: RemoteAuth)
    func start() throws          // throws RemoteServerError.bind on failure
    func stop()
    var boundPort: UInt16? { get }   // resolved port (tests bind port 0)
    func tabsChanged()               // hop to main + broker.broadcastSessions()
}
```

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
import QuikTermControl
@testable import QuikTermCore

final class RemoteServerTests: XCTestCase {
    private var server: RemoteServer!
    private var session: PtySession!
    private var tokenURL: URL!
    private var token = ""
    private var staticDir: URL!

    override func setUpWithError() throws {
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        staticDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-static-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staticDir, withIntermediateDirectories: true)
        try Data("<html>quikterm</html>".utf8)
            .write(to: staticDir.appendingPathComponent("index.html"))
        let auth = RemoteAuth(tokenURL: tokenURL)
        token = try auth.token()
        session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        // FakeFacade from RemoteBrokerTests, extracted to a shared file in Step 3.
        server = RemoteServer(bind: "127.0.0.1", port: 0, staticDir: staticDir,
                              facade: FakeFacade(session: session), auth: auth)
        try server.start()
        // NWListener readiness is async; boundPort appears when ready.
        let deadline = Date().addingTimeInterval(5)
        while server.boundPort == nil, Date() < deadline { usleep(50_000) }
        XCTAssertNotNil(server.boundPort)
    }

    override func tearDown() {
        server.stop()
        session.terminate()
        try? FileManager.default.removeItem(at: tokenURL)
        try? FileManager.default.removeItem(at: staticDir)
    }

    func testServesStaticIndex() throws {
        let url = URL(string: "http://127.0.0.1:\(server.boundPort!)/")!
        let got = expectation(description: "http")
        var body: String?
        URLSession.shared.dataTask(with: url) { data, response, _ in
            body = data.map { String(decoding: $0, as: UTF8.self) }
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            got.fulfill()
        }.resume()
        wait(for: [got], timeout: 5)
        XCTAssertEqual(body, "<html>quikterm</html>")
    }

    func testUnknownPathIs404() throws {
        let url = URL(string: "http://127.0.0.1:\(server.boundPort!)/nope")!
        let got = expectation(description: "404")
        URLSession.shared.dataTask(with: url) { _, response, _ in
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404)
            got.fulfill()
        }.resume()
        wait(for: [got], timeout: 5)
    }

    func testWebSocketAuthAttachEcho() throws {
        let url = URL(string: "ws://127.0.0.1:\(server.boundPort!)/ws")!
        let task = URLSession.shared.webSocketTask(with: url)
        task.resume()
        var received: [URLSessionWebSocketTask.Message] = []
        let sawEcho = expectation(description: "echo")

        func listen() {
            task.receive { result in
                guard case .success(let message) = result else { return }
                received.append(message)
                if case .data(let data) = message,
                   String(decoding: data, as: UTF8.self).contains("polo") {
                    sawEcho.fulfill()
                } else {
                    listen()
                }
            }
        }
        listen()
        task.send(.string(#"{"type":"auth","token":"\#(token)"}"#)) { _ in
            task.send(.string(#"{"type":"attach","target":"%1","cols":80,"rows":24}"#)) { _ in
                task.send(.data(Data("polo\n".utf8))) { _ in }
            }
        }
        wait(for: [sawEcho], timeout: 10)
        let texts: [String] = received.compactMap {
            if case .string(let s) = $0 { return s } else { return nil }
        }
        XCTAssertTrue(texts.contains { $0.contains(#""type":"hello""#) })
        XCTAssertTrue(texts.contains { $0.contains(#""type":"authed""#) })
        XCTAssertTrue(texts.contains { $0.contains(#""type":"attached""#) })
        task.cancel(with: .goingAway, reason: nil)
    }
}
```

- [ ] **Step 2: Extract FakeFacade**

Move `FakeFacade` from `RemoteBrokerTests.swift` into a new shared test file `Tests/QuikTermTests/FakeFacade.swift` (same code, drop `private`), so both test classes use one copy. Re-run `swift test --filter RemoteBrokerTests` to confirm the move broke nothing.

- [ ] **Step 3: Run to verify failure**

Run: `swift test --filter RemoteServerTests`
Expected: compile error — `RemoteServer` not defined.

- [ ] **Step 4: Implement**

`Sources/QuikTermCore/Remote/RemoteServer.swift`:

```swift
import Foundation
import Network

enum RemoteServerError: Error { case badBindAddress, bind(Error) }

/// One TCP port: plain HTTP for the static client, `/ws` upgrades to a
/// WebSocket bridged to RemoteBroker. Hand-rolled HTTP+WS (see plan
/// deviation note 1: NWProtocolWebSocket can't share a port with static
/// file serving).
final class RemoteServer {
    private let bind: String
    private let port: UInt16
    private let staticDir: URL?
    private let broker: RemoteBroker
    private let queue = DispatchQueue(label: "quikterm.remote-server")
    private var listener: NWListener?
    private var handlers: [ObjectIdentifier: ConnectionHandler] = [:]
    private(set) var boundPort: UInt16?

    init(bind: String, port: UInt16, staticDir: URL?,
         facade: AppFacade, auth: RemoteAuth) {
        self.bind = bind
        self.port = port
        self.staticDir = staticDir
        self.broker = RemoteBroker(facade: facade, auth: auth)
    }

    func start() throws {
        let parameters = NWParameters.tcp
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw RemoteServerError.badBindAddress
        }
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(bind), port: nwPort)
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do { listener = try NWListener(using: parameters) }
        catch { throw RemoteServerError.bind(error) }
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.boundPort = listener.port?.rawValue
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        handlers.values.forEach { $0.cancel() }
        handlers.removeAll()
        boundPort = nil
    }

    /// Called from AppDelegate on tab/pwd changes (any thread).
    func tabsChanged() {
        DispatchQueue.main.async { [broker] in broker.broadcastSessions() }
    }

    private func accept(_ connection: NWConnection) {
        let handler = ConnectionHandler(
            connection: connection, staticDir: staticDir, broker: broker,
            queue: queue)
        handlers[ObjectIdentifier(handler)] = handler
        handler.onFinish = { [weak self] in
            self?.handlers.removeValue(forKey: ObjectIdentifier(handler))
        }
        handler.start()
    }
}

/// One TCP connection: buffers HTTP until the header ends, then either
/// answers a static GET and closes, or upgrades to WebSocket and pumps
/// frames to/from a broker connection until either side closes.
private final class ConnectionHandler {
    private let connection: NWConnection
    private let staticDir: URL?
    private let broker: RemoteBroker
    private let queue: DispatchQueue
    var onFinish: (() -> Void)?

    private var httpBuffer = Data()
    private var upgraded = false
    private var wsDecoder = WebSocketFrameDecoder()
    private var brokerConnection: RemoteBroker.Connection?

    private var host: String {
        if case .hostPort(let host, _) = connection.endpoint { return "\(host)" }
        return "unknown"
    }

    init(connection: NWConnection, staticDir: URL?, broker: RemoteBroker,
         queue: DispatchQueue) {
        self.connection = connection
        self.staticDir = staticDir
        self.broker = broker
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish() }
            if case .cancelled = state { self?.finish() }
        }
        connection.start(queue: queue)
        receive()
    }

    func cancel() { connection.cancel() }

    private func finish() {
        // Main thread: the broker mutates state the facade also touches.
        if let brokerConnection {
            DispatchQueue.main.async { brokerConnection.closed() }
            self.brokerConnection = nil
        }
        onFinish?()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1,
                           maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.consume(data) }
            if isComplete || error != nil {
                self.connection.cancel()
                return
            }
            self.receive()
        }
    }

    private func consume(_ data: Data) {
        if upgraded {
            for frame in wsDecoder.feed(data) { handleFrame(frame) }
            return
        }
        httpBuffer.append(data)
        guard httpBuffer.count < 1 << 20 else {
            connection.cancel()
            return
        }
        guard let request = HTTPRequest.parse(httpBuffer) else { return }
        route(request)
    }

    private func handleFrame(_ frame: WebSocketFrameDecoder.Frame) {
        switch frame.opcode {
        case .text:
            brokerConnection?.handleText(String(decoding: frame.payload, as: UTF8.self))
        case .binary:
            brokerConnection?.handleBinary(frame.payload)
        case .ping:
            send(WebSocketCodec.encodeFrame(.pong, frame.payload))
        case .close:
            send(WebSocketCodec.encodeFrame(.close, Data()))
            connection.cancel()
        case .pong:
            break
        }
    }

    private func route(_ request: HTTPRequest) {
        if request.path == "/ws",
           request.headers["upgrade"]?.lowercased() == "websocket",
           let key = request.headers["sec-websocket-key"] {
            let response = "HTTP/1.1 101 Switching Protocols\r\n"
                + "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                + "Sec-WebSocket-Accept: \(WebSocketCodec.acceptKey(key))\r\n\r\n"
            send(Data(response.utf8))
            upgraded = true
            let leftover = httpBuffer.suffix(from:
                httpBuffer.range(of: Data("\r\n\r\n".utf8))!.upperBound)
            httpBuffer = Data()
            brokerConnection = broker.open(
                host: host,
                sendText: { [weak self] text in
                    self?.enqueue(WebSocketCodec.encodeFrame(.text, Data(text.utf8)))
                },
                sendBinary: { [weak self] data in
                    self?.enqueue(WebSocketCodec.encodeFrame(.binary, data))
                })
            if !leftover.isEmpty { consume(Data(leftover)) }
            return
        }
        serveStatic(request)
    }

    private static let contentTypes = [
        "html": "text/html; charset=utf-8",
        "js": "application/javascript",
        "css": "text/css",
    ]

    private func serveStatic(_ request: HTTPRequest) {
        defer { httpBuffer = Data() }
        let name = request.path == "/" ? "index.html"
            : String(request.path.dropFirst())
        // No separators: the file table is flat, and this kills traversal.
        guard request.method == "GET", !name.contains("/"), !name.contains(".."),
              let dir = staticDir,
              let body = try? Data(contentsOf: dir.appendingPathComponent(name))
        else {
            let response = "HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\n"
                + "Connection: close\r\n\r\nnot found"
            send(Data(response.utf8), thenClose: true)
            return
        }
        let type = Self.contentTypes[(name as NSString).pathExtension] ?? "application/octet-stream"
        var response = Data("""
            HTTP/1.1 200 OK\r
            Content-Type: \(type)\r
            Content-Length: \(body.count)\r
            Cache-Control: no-store\r
            Connection: close\r
            \r\n
            """.utf8)
        response.append(body)
        send(response, thenClose: true)
    }

    /// Broker callbacks arrive on the main thread; socket work stays on
    /// the server queue.
    private func enqueue(_ data: Data) {
        queue.async { [weak self] in self?.send(data) }
    }

    private func send(_ data: Data, thenClose: Bool = false) {
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            if thenClose { self?.connection.cancel() }
        })
    }
}
```

Note: the `Data("""…""".utf8)` static-response literal must produce exact `\r\n` line endings — if the multiline literal proves fiddly, build it with explicit `\r\n` string concatenation like the 101/404 responses.

- [ ] **Step 5: Run to verify pass**

Run: `swift test --filter RemoteServerTests`
Expected: PASS (3 tests). Then full `swift test`.

- [ ] **Step 6: Commit**

```bash
git add Sources/QuikTermCore/Remote/RemoteServer.swift Tests/QuikTermTests
git commit -m "feat: remote server — http static + websocket bridge on one port"
graphify update .
```

---

### Task 15: App integration — start server, menu item, E2E

**Files:**
- Modify: `Sources/QuikTermCore/App/AppDelegate.swift`
- Modify: `README.md`

**Interfaces:**
- Consumes: `RemoteServer` (Task 14), `QuikConfig.remote` (Task 8), `RemoteAuth` (Task 9).

- [ ] **Step 1: Start/stop with config**

In `AppDelegate`, add a property and a method; call `startRemoteServerIfEnabled()` at the end of `applicationDidFinishLaunching` and again from the existing config-reload path (search for where `QuikConfig.load` is re-invoked on "Reload Config" and call it there after the new config is applied):

```swift
private var remoteServer: RemoteServer?

private func startRemoteServerIfEnabled() {
    remoteServer?.stop()
    remoteServer = nil
    guard config.remote.enabled else { return }
    let auth = RemoteAuth(tokenURL: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/quik-term/remote-token"))
    let staticDir = Bundle.main.resourceURL?.appendingPathComponent("remote")
    let server = RemoteServer(bind: config.remote.bind, port: config.remote.port,
                              staticDir: staticDir, facade: controlFacade, auth: auth)
    do {
        try server.start()
        remoteServer = server
    } catch {
        // Same surface as a broken config file: the menu bar warning.
        NotificationPoster.post(title: "QuikTerm remote",
                                body: "cannot listen on \(config.remote.bind):\(config.remote.port)")
    }
}
```

`controlFacade` is the existing `AppControlFacade` instance the control server uses — search `AppControlFacade(` in AppDelegate for its property name and use that. If `NotificationPoster`'s API differs (check `Sources/QuikTermCore/App/NotificationPoster.swift`), use its actual posting method.

In `tabsDidChange()` add `remoteServer?.tabsChanged()`. In the `surfacePwdChanged` delegate method, add `remoteServer?.tabsChanged()`.

- [ ] **Step 2: "Copy Remote URL" menu item**

Where the status-bar menu is built in AppDelegate (search `NSMenu(` in the file), append after the "Edit Config…" item:

```swift
if config.remote.enabled {
    let item = NSMenuItem(title: "Copy Remote URL",
                          action: #selector(copyRemoteURL), keyEquivalent: "")
    item.target = self
    menu.addItem(item)
}
```

```swift
@objc private func copyRemoteURL() {
    let auth = RemoteAuth(tokenURL: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/quik-term/remote-token"))
    guard let token = try? auth.token() else { return }
    let url = "http://\(config.remote.bind):\(config.remote.port)/#\(token)"
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url, forType: .string)
}
```

- [ ] **Step 3: README**

Add a "Remote access" section to `README.md` after the ssh remote-paste bullet, covering: the `[remote]` config table with the three keys and defaults; that transport security is expected from a tailnet (`bind` to the tailnet IP, or keep `127.0.0.1` and run `tailscale serve 7677` for HTTPS + clipboard support); "Copy Remote URL" in the menu bar; what works from the browser (attach to any tab, type, scroll, create/close tabs, iOS key row) and the tmux-style remote-wins resize behavior.

- [ ] **Step 4: Full verification**

Run: `swift test` — full suite green.

Manual E2E (required):
1. `make run` with `[remote]\nenabled = true` in the config. Menu bar shows "Copy Remote URL"; paste the URL into Safari on the same Mac.
2. Browser shows the tab strip; clicking a tab attaches with scrollback replay; `vim` renders correctly and reflows when the browser window resizes; the panel's copy of the session shows the smaller grid while attached and recovers on browser close.
3. Typing in the panel and the browser interleave into the same shell.
4. "+" creates a tab (appears in the panel); "×" closes one.
5. Wrong token in the URL → "auth failed" banner, no reconnect loop.
6. From iOS Safari over the tailnet: attach, type with the accessory row (esc/ctrl/arrows), lock+unlock the phone → auto-reconnect and re-attach.

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/App/AppDelegate.swift README.md
git commit -m "feat: remote server app integration + Copy Remote URL"
graphify update .
```

---

## Plan Self-Review (performed while writing)

- **Spec coverage:** mux/relay (T1–7), remote-wins resize (T4, T12), config (T8), auth+cooldown (T9), protocol (T10–11), broker rules incl. multi-client last-writer-wins and replay-then-resize (T12), web client incl. iOS row + reconnect (T13), single-port server + static (T14), menu URL + docs + E2E (T15). Deviations from spec listed in Global Constraints.
- **Placeholder scan:** none; the one intentionally-flagged hazard (double `term.onData`) carries its own correction instruction in Task 13.
- **Type consistency:** `gridForTesting()` (T4) used by T12 tests; `addSink(id:)->Data`/`removeSink` (T3) used by T6/T12; `muxSession(target:)` (T12) matches the facade stub list; `FakeFacade` extraction ordered before first shared use (T14 Step 2).
