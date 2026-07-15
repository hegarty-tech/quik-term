# SSH Remote Paste Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a pane's foreground process is `ssh`, pasted/dropped files and images are scp'd to the remote host and the **remote** path is typed instead of the local one.

**Architecture:** Three units integrated at the existing `ClipboardPaste` choke point: `SSHDestination` (detect ssh in the ancestor chain, parse its argv), `RemoteTransfer` (scp with a QuikTerm-owned ControlMaster socket + `SSH_ASKPASS` password dialog), and `RemotePaste` (async coordinator that substitutes remote paths, with local-path fallback and notifications). Wire-up touches `GhosttyRuntime.read_clipboard_cb` and `GhosttySurfaceView.performDragOperation`.

**Tech Stack:** Swift 5.9 SwiftPM, AppKit, sysctl/libproc (existing helpers), `/usr/bin/ssh` + `/usr/bin/scp` subprocesses, XCTest.

**Spec:** `docs/superpowers/specs/2026-07-14-ssh-remote-paste-design.md`

## Global Constraints

- macOS 14+ (`Package.swift` platform floor); Swift 5.9; **no new package dependencies**.
- Use `/usr/bin/ssh` and `/usr/bin/scp` (system OpenSSH), never `$PATH` lookup.
- Control sockets + askpass live in `~/Library/Application Support/QuikTerm/ssh/` (mode 0700).
- Remote files land in `/tmp/quikterm-<uuid>/<original-basename>` on the remote.
- Every failure path falls back to today's behavior: paste the local path, post a notification via `GhosttyRuntimeDelegate.surfaceNotification`.
- Match the repo's comment style: explain *why*, doc-comment every non-obvious decl.
- Run tests with `swift test --filter <Class>`; full suite `swift test`.
- After each code task's commit, the final task runs `graphify update .` once (project rule; AST-only).
- Repo pattern for testability: pure functions over injected data (see `ForegroundCommand`, `AIProcess.names`, `ClipboardPaste`); process/AppKit edges stay thin.

---

### Task 1: `SSHDestination` argv parsing

**Files:**
- Create: `Sources/QuikTermCore/SSH/SSHDestination.swift`
- Test: `Tests/QuikTermTests/SSHDestinationTests.swift`

**Interfaces:**
- Consumes: nothing (pure).
- Produces: `struct SSHDestination: Equatable { var destination: String; var port: String?; var login: String? }` and `static func parse(argv: [String]) -> SSHDestination?`. Task 2 extends this file; Tasks 4–6 consume the struct.

- [ ] **Step 1: Write the failing tests**

```swift
// Tests/QuikTermTests/SSHDestinationTests.swift
import XCTest
@testable import QuikTermCore

final class SSHDestinationTests: XCTestCase {
    func testPlainHost() {
        XCTAssertEqual(SSHDestination.parse(argv: ["ssh", "devbox"]),
                       SSHDestination(destination: "devbox", port: nil, login: nil))
    }

    func testUserAtHost() {
        XCTAssertEqual(SSHDestination.parse(argv: ["ssh", "bill@10.0.0.5"])?.destination,
                       "bill@10.0.0.5")
    }

    func testSeparatePortAndLogin() {
        let d = SSHDestination.parse(argv: ["ssh", "-p", "2222", "-l", "bill", "devbox"])
        XCTAssertEqual(d, SSHDestination(destination: "devbox", port: "2222", login: "bill"))
    }

    func testInlinePortValue() {
        XCTAssertEqual(SSHDestination.parse(argv: ["ssh", "-p2222", "devbox"])?.port, "2222")
    }

    func testBooleanFlagsSkipped() {
        // -A and -t take no value; host must not be eaten as their value.
        XCTAssertEqual(SSHDestination.parse(argv: ["ssh", "-A", "-t", "devbox"])?.destination,
                       "devbox")
    }

    func testValueFlagConsumesItsValue() {
        // "-i key" — "key" must not be mistaken for the destination.
        let d = SSHDestination.parse(argv: ["ssh", "-i", "~/.ssh/id_ed25519", "devbox"])
        XCTAssertEqual(d?.destination, "devbox")
    }

    func testRemoteCommandIgnored() {
        // Everything after the destination is the remote command.
        let d = SSHDestination.parse(argv: ["ssh", "devbox", "tmux", "attach"])
        XCTAssertEqual(d, SSHDestination(destination: "devbox", port: nil, login: nil))
    }

    func testJumpHostOptionPassesThrough() {
        // -J takes a value; destination is still found. (The -J value itself
        // is not replayed — scp resolves ProxyJump from ~/.ssh/config.)
        XCTAssertEqual(SSHDestination.parse(argv: ["ssh", "-J", "bastion", "inner"])?.destination,
                       "inner")
    }

    func testNoDestinationReturnsNil() {
        XCTAssertNil(SSHDestination.parse(argv: ["ssh", "-p", "2222"]))
        XCTAssertNil(SSHDestination.parse(argv: ["ssh"]))
    }

    func testURIFormUnsupported() {
        XCTAssertNil(SSHDestination.parse(argv: ["ssh", "ssh://bill@devbox:22"]))
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter SSHDestinationTests`
Expected: FAIL — `cannot find 'SSHDestination' in scope`.

- [ ] **Step 3: Write the implementation**

```swift
// Sources/QuikTermCore/SSH/SSHDestination.swift
import Foundation

/// An ssh invocation's destination, recovered from its argv, plus the
/// options scp/ssh need to reach the same host. Config aliases pass
/// through untouched — scp reads the same ~/.ssh/config.
struct SSHDestination: Equatable {
    var destination: String  // [user@]host or ~/.ssh/config alias
    var port: String?        // -p value
    var login: String?       // -l value

    /// ssh flags that consume a following value (OpenSSH 9.x manpage).
    /// Anything else starting with "-" is boolean and skipped whole, so
    /// bundled booleans ("-4At") work; a bundled trailing value flag
    /// ("-4p2222") is rare enough to ignore.
    static let valueFlags: Set<String> = [
        "-b", "-c", "-D", "-E", "-e", "-F", "-I", "-i", "-J", "-L",
        "-l", "-m", "-O", "-o", "-p", "-Q", "-R", "-S", "-W", "-w",
    ]

    /// Parses ssh's argv into a destination, or nil when none is found
    /// or the form is one we don't replay (ssh:// URIs).
    static func parse(argv: [String]) -> SSHDestination? {
        var port: String?
        var login: String?
        var i = 1
        while i < argv.count {
            let arg = argv[i]
            if arg.hasPrefix("-"), arg.count >= 2 {
                let flag = String(arg.prefix(2))
                if valueFlags.contains(flag) {
                    let value: String?
                    if arg.count > 2 {          // inline: -p2222
                        value = String(arg.dropFirst(2))
                        i += 1
                    } else {                    // separate: -p 2222
                        value = i + 1 < argv.count ? argv[i + 1] : nil
                        i += 2
                    }
                    if flag == "-p" { port = value }
                    if flag == "-l" { login = value }
                } else {
                    i += 1
                }
                continue
            }
            // First non-option argument is the destination; anything after
            // it is a remote command (still a session on that host).
            guard !arg.contains("://") else { return nil }
            return SSHDestination(destination: arg, port: port, login: login)
        }
        return nil
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter SSHDestinationTests`
Expected: PASS (10 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/SSH/SSHDestination.swift Tests/QuikTermTests/SSHDestinationTests.swift
git commit -m "feat: parse ssh argv into an SSHDestination"
```

---

### Task 2: ssh detection walk up the process tree

**Files:**
- Modify: `Sources/QuikTermCore/SSH/SSHDestination.swift` (append extension)
- Test: `Tests/QuikTermTests/SSHDestinationTests.swift` (append)

**Interfaces:**
- Consumes: `AIProcess.info(of:)` (`Sources/QuikTermCore/AI/AIActivityMonitor.swift:78`, internal, same module — returns `Info { ppid: pid_t, comm: String }`), `ForegroundCommand.argv(of:)` (`Sources/QuikTermCore/Session/ForegroundCommand.swift:24`), `ForegroundCommand.shells`.
- Produces: `static func detect(startingAt pid: pid_t, info: (pid_t) -> (ppid: pid_t, comm: String)?, argv: (pid_t) -> [String]?) -> SSHDestination?` with real-process defaults. Task 6 consumes it.

- [ ] **Step 1: Write the failing tests**

Append to `Tests/QuikTermTests/SSHDestinationTests.swift`:

```swift
final class SSHDetectTests: XCTestCase {
    /// Fake process table: pid → (ppid, comm), pid → argv.
    private func detect(start: pid_t,
                        tree: [pid_t: (pid_t, String)],
                        argvs: [pid_t: [String]]) -> SSHDestination? {
        SSHDestination.detect(startingAt: start,
                              info: { tree[$0] },
                              argv: { argvs[$0] })
    }

    func testForegroundIsSSH() {
        let d = detect(start: 300,
                       tree: [300: (200, "ssh"), 200: (1, "zsh")],
                       argvs: [300: ["ssh", "devbox"]])
        XCTAssertEqual(d?.destination, "devbox")
    }

    func testSSHIsAncestorOfForeground() {
        // e.g. ssh spawned a local ProxyCommand child that is foreground.
        let d = detect(start: 400,
                       tree: [400: (300, "nc"), 300: (200, "ssh"), 200: (1, "zsh")],
                       argvs: [300: ["ssh", "-p", "2222", "devbox"]])
        XCTAssertEqual(d?.port, "2222")
    }

    func testStopsAtShell() {
        // An idle shell (or anything non-ssh above it) is not a session.
        XCTAssertNil(detect(start: 200,
                            tree: [200: (1, "zsh")],
                            argvs: [:]))
    }

    func testNonSSHForegroundIsNil() {
        XCTAssertNil(detect(start: 300,
                            tree: [300: (200, "vim"), 200: (1, "zsh")],
                            argvs: [300: ["vim", "notes.md"]]))
    }

    func testUnknownPidIsNil() {
        XCTAssertNil(detect(start: 999, tree: [:], argvs: [:]))
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter SSHDetectTests`
Expected: FAIL — `type 'SSHDestination' has no member 'detect'`.

- [ ] **Step 3: Write the implementation**

Append to `Sources/QuikTermCore/SSH/SSHDestination.swift`:

```swift
extension SSHDestination {
    /// Walks up the process tree from `pid` looking for an ssh client,
    /// stopping at the pane's shell — the same bounded walk as
    /// `AIProcess.aiCLI`. When the pane is inside an ssh session, the
    /// *local* foreground process is ssh itself (the remote program is
    /// invisible to the local process table).
    static func detect(
        startingAt pid: pid_t,
        info: (pid_t) -> (ppid: pid_t, comm: String)? = {
            AIProcess.info(of: $0).map { ($0.ppid, $0.comm) }
        },
        argv: (pid_t) -> [String]? = ForegroundCommand.argv(of:)
    ) -> SSHDestination? {
        var current = pid
        for _ in 0..<6 {
            guard current > 1, let info = info(current) else { return nil }
            if info.comm == "ssh" {
                return parse(argv: argv(current) ?? [])
            }
            if ForegroundCommand.shells.contains(info.comm) { return nil }
            current = info.ppid
        }
        return nil
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter SSHDetectTests`
Expected: PASS (5 tests). Also run `swift test --filter SSHDestinationTests` — still PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/SSH/SSHDestination.swift Tests/QuikTermTests/SSHDestinationTests.swift
git commit -m "feat: detect an ssh session in the pane's process tree"
```

---

### Task 3: `ClipboardPaste` refactor — expose items, local paths, substitution

**Files:**
- Modify: `Sources/QuikTermCore/Ghostty/ClipboardPaste.swift:59-80` (split `pasteText` into `resolve` + `joined`; add `localPaths`, `substituting`)
- Test: `Tests/QuikTermTests/ClipboardPasteTests.swift` (append)

**Interfaces:**
- Consumes: existing `ClipboardPaste.Item`, `joined(_:)`, `pngData`, `writeTempPNG`.
- Produces (used by Task 6):
  - `static func resolve(from pasteboard: NSPasteboard, writeImage: (Data) -> String? = writeTempPNG) -> [Item]` — all items, including the materialized-image fallback item.
  - `static func localPaths(_ items: [Item]) -> [String]` — transferable paths in join order.
  - `static func substituting(_ items: [Item], remotePaths: [String]) -> [Item]` — same items with each transferable path replaced in order.
  - `pasteText(from:writeImage:)` keeps its exact signature and behavior (existing tests must not change).

- [ ] **Step 1: Write the failing tests**

Append to `Tests/QuikTermTests/ClipboardPasteTests.swift`:

```swift
final class ClipboardPasteRemoteHelpersTests: XCTestCase {
    func testLocalPathsPrefersFileURLThenImage() {
        let items = [
            ClipboardPaste.Item(fileURLPath: "/a/report.pdf", imagePath: nil, string: nil),
            ClipboardPaste.Item(fileURLPath: nil, imagePath: "/tmp/p.png", string: nil),
            ClipboardPaste.Item(fileURLPath: nil, imagePath: nil, string: "hello"),
        ]
        XCTAssertEqual(ClipboardPaste.localPaths(items), ["/a/report.pdf", "/tmp/p.png"])
    }

    func testSubstitutingReplacesInOrderAndSkipsText() {
        let items = [
            ClipboardPaste.Item(fileURLPath: "/a/report.pdf", imagePath: nil, string: nil),
            ClipboardPaste.Item(fileURLPath: nil, imagePath: nil, string: "hello"),
            ClipboardPaste.Item(fileURLPath: nil, imagePath: "/tmp/p.png", string: nil),
        ]
        let out = ClipboardPaste.substituting(
            items, remotePaths: ["/tmp/qt/report.pdf", "/tmp/qt/p.png"])
        XCTAssertEqual(ClipboardPaste.joined(out),
                       "'/tmp/qt/report.pdf' hello '/tmp/qt/p.png'")
    }

    func testResolveMatchesPasteTextForImageFallback() {
        // An image-only pasteboard: resolve() must contain exactly the
        // materialized image item, and joined(resolve()) == pasteText().
        let pb = NSPasteboard(name: NSPasteboard.Name("qt-test-resolve"))
        pb.clearContents()
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
            .representation(using: .png, properties: [:])!
        pb.setData(png, forType: .png)

        let items = ClipboardPaste.resolve(from: pb, writeImage: { _ in "/tmp/fake.png" })
        XCTAssertEqual(ClipboardPaste.localPaths(items), ["/tmp/fake.png"])
        XCTAssertEqual(ClipboardPaste.joined(items),
                       ClipboardPaste.pasteText(from: pb, writeImage: { _ in "/tmp/fake.png" }))
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter ClipboardPasteRemoteHelpersTests`
Expected: FAIL — `type 'ClipboardPaste' has no member 'localPaths'` (and `resolve`, `substituting`).

- [ ] **Step 3: Refactor `pasteText` and add helpers**

In `Sources/QuikTermCore/Ghostty/ClipboardPaste.swift`, replace the body of `pasteText(from:writeImage:)` (lines 59–80) with:

```swift
    /// Reads `pasteboard` into the text to inject. File URLs and plain
    /// strings are preferred; only when neither is present is an image
    /// materialized via `writeImage` (injected for testing). Returns nil
    /// when there is nothing paste-worthy.
    static func pasteText(
        from pasteboard: NSPasteboard,
        writeImage: (Data) -> String? = writeTempPNG
    ) -> String? {
        joined(resolve(from: pasteboard, writeImage: writeImage))
    }

    /// Resolves every pasteboard item, including the materialized-image
    /// fallback (only attempted when no file/text item joined — same
    /// precedence `pasteText` always had). Exposed separately so the ssh
    /// remote-paste path can transfer the local paths before joining.
    static func resolve(
        from pasteboard: NSPasteboard,
        writeImage: (Data) -> String? = writeTempPNG
    ) -> [Item] {
        var items = (pasteboard.pasteboardItems ?? []).map { item in
            Item(
                fileURLPath: item.propertyList(forType: .fileURL)
                    .flatMap { NSURL(pasteboardPropertyList: $0, ofType: .fileURL) as URL? }
                    .flatMap { $0.isFileURL ? $0.path : nil },
                imagePath: nil,
                string: item.string(forType: .string))
        }
        if joined(items) == nil,
           let data = pngData(png: pasteboard.data(forType: .png),
                              tiff: pasteboard.data(forType: .tiff)),
           let path = writeImage(data) {
            items.append(Item(fileURLPath: nil, imagePath: path, string: nil))
        }
        return items
    }

    /// The transferable local paths, in the order `joined` emits them
    /// (fileURLPath wins over imagePath — mirror that here).
    static func localPaths(_ items: [Item]) -> [String] {
        items.compactMap { $0.fileURLPath ?? $0.imagePath }
    }

    /// The same items with each transferable path replaced, in order, by
    /// the corresponding entry of `remotePaths`. Text items pass through.
    static func substituting(_ items: [Item], remotePaths: [String]) -> [Item] {
        var remaining = remotePaths[...]
        return items.map { item in
            var item = item
            if item.fileURLPath != nil, let r = remaining.popFirst() {
                item.fileURLPath = r
            } else if item.imagePath != nil, let r = remaining.popFirst() {
                item.imagePath = r
            }
            return item
        }
    }
```

- [ ] **Step 4: Run the full clipboard suite to verify no regression**

Run: `swift test --filter ClipboardPaste`
Expected: PASS — all pre-existing `ClipboardPasteTests` plus the 3 new tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/Ghostty/ClipboardPaste.swift Tests/QuikTermTests/ClipboardPasteTests.swift
git commit -m "refactor: expose ClipboardPaste items for remote-path substitution"
```

---

### Task 4: `RemoteTransfer` — argument builders, askpass, remote paths

**Files:**
- Create: `Sources/QuikTermCore/SSH/RemoteTransfer.swift`
- Test: `Tests/QuikTermTests/RemoteTransferTests.swift`

**Interfaces:**
- Consumes: `SSHDestination` (Task 1).
- Produces (Task 5 appends `upload` to this file; these are its building blocks):
  - `enum RemoteTransfer` with `struct Failure: Error, Equatable { var message: String }`
  - `static func sshArgs(dest: SSHDestination, controlPath: String, batch: Bool, remoteCommand: [String]) -> [String]`
  - `static func scpArgs(dest: SSHDestination, controlPath: String, batch: Bool, localPaths: [String], remoteDir: String) -> [String]`
  - `static func remotePaths(localPaths: [String], remoteDir: String) -> [String]`
  - `static func ensureAskpass() throws -> String` and `static func ensureControlDir() throws -> String`

- [ ] **Step 1: Write the failing tests**

```swift
// Tests/QuikTermTests/RemoteTransferTests.swift
import XCTest
@testable import QuikTermCore

final class RemoteTransferArgsTests: XCTestCase {
    private let dest = SSHDestination(destination: "devbox", port: "2222", login: "bill")

    func testSSHArgs() {
        let args = RemoteTransfer.sshArgs(dest: dest, controlPath: "/cp", batch: true,
                                          remoteCommand: ["mkdir", "-p", "/tmp/qt"])
        XCTAssertEqual(args, [
            "-o", "ControlMaster=auto", "-o", "ControlPath=/cp/%C",
            "-o", "ControlPersist=10m", "-o", "ConnectTimeout=10",
            "-o", "BatchMode=yes",
            "-p", "2222", "-l", "bill", "devbox", "mkdir", "-p", "/tmp/qt",
        ])
    }

    func testSCPArgsUsesCapitalPAndLoginPrefix() {
        let args = RemoteTransfer.scpArgs(dest: dest, controlPath: "/cp", batch: false,
                                          localPaths: ["/a/x.png"], remoteDir: "/tmp/qt")
        XCTAssertEqual(args, [
            "-r",
            "-o", "ControlMaster=auto", "-o", "ControlPath=/cp/%C",
            "-o", "ControlPersist=10m", "-o", "ConnectTimeout=10",
            "-P", "2222",
            "/a/x.png", "bill@devbox:/tmp/qt/",
        ])
    }

    func testSCPLoginNotDuplicatedWhenDestinationHasUser() {
        let d = SSHDestination(destination: "bill@devbox", port: nil, login: "bill")
        let args = RemoteTransfer.scpArgs(dest: d, controlPath: "/cp", batch: true,
                                          localPaths: ["/a/x.png"], remoteDir: "/tmp/qt")
        XCTAssertEqual(args.last, "bill@devbox:/tmp/qt/")
    }

    func testRemotePathsPreserveBasenames() {
        XCTAssertEqual(
            RemoteTransfer.remotePaths(localPaths: ["/a/report.pdf", "/b/dir"],
                                       remoteDir: "/tmp/qt"),
            ["/tmp/qt/report.pdf", "/tmp/qt/dir"])
    }

    func testEnsureAskpassWritesExecutableScript() throws {
        let path = try RemoteTransfer.ensureAskpass()
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: path, isDirectory: &isDir))
        XCTAssertFalse(isDir.boolValue)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: path))
        let content = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertTrue(content.contains("osascript"))
        XCTAssertTrue(content.contains("hidden answer"))
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter RemoteTransferArgsTests`
Expected: FAIL — `cannot find 'RemoteTransfer' in scope`.

- [ ] **Step 3: Write the implementation**

```swift
// Sources/QuikTermCore/SSH/RemoteTransfer.swift
import Foundation

/// Copies pasted/dropped files to an ssh session's remote host so the
/// remote program can read them (a pty can only carry text, never file
/// bytes — see ClipboardPaste). Uses the system OpenSSH with a
/// QuikTerm-owned ControlMaster socket, so at most one authentication
/// per host per ControlPersist window; passwords go through a native
/// dialog via SSH_ASKPASS.
enum RemoteTransfer {
    struct Failure: Error, Equatable {
        var message: String
    }

    /// QuikTerm-private home for control sockets and the askpass helper.
    /// 0700 because control sockets grant connection access.
    static var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory,
                                 in: .userDomainMask)[0]
            .appendingPathComponent("QuikTerm/ssh", isDirectory: true)
    }

    static func ensureControlDir() throws -> String {
        try FileManager.default.createDirectory(
            at: supportDir, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        return supportDir.path
    }

    /// Multiplexing + timeout options shared by every ssh/scp call.
    /// %C hashes host/port/user into a socket name short enough for
    /// sockaddr_un.
    static func commonOptions(controlPath: String) -> [String] {
        ["-o", "ControlMaster=auto",
         "-o", "ControlPath=\(controlPath)/%C",
         "-o", "ControlPersist=10m",
         "-o", "ConnectTimeout=10"]
    }

    static func sshArgs(dest: SSHDestination, controlPath: String,
                        batch: Bool, remoteCommand: [String]) -> [String] {
        var args = commonOptions(controlPath: controlPath)
        if batch { args += ["-o", "BatchMode=yes"] }
        if let p = dest.port { args += ["-p", p] }
        if let l = dest.login { args += ["-l", l] }
        args.append(dest.destination)
        args += remoteCommand
        return args
    }

    static func scpArgs(dest: SSHDestination, controlPath: String, batch: Bool,
                        localPaths: [String], remoteDir: String) -> [String] {
        var args = ["-r"] + commonOptions(controlPath: controlPath)
        if batch { args += ["-o", "BatchMode=yes"] }
        if let p = dest.port { args += ["-P", p] }  // scp spells port -P
        var target = dest.destination
        if let l = dest.login, !target.contains("@") { target = "\(l)@\(target)" }
        args += localPaths
        args.append("\(target):\(remoteDir)/")
        return args
    }

    /// scp preserves basenames, so the remote tool sees "report.pdf",
    /// not a UUID.
    static func remotePaths(localPaths: [String], remoteDir: String) -> [String] {
        localPaths.map { remoteDir + "/" + ($0 as NSString).lastPathComponent }
    }

    /// SSH_ASKPASS helper: osascript joins the -e lines into one script,
    /// so `result` flows from the dialog into `text returned`.
    static let askpassScript = """
    #!/bin/sh
    /usr/bin/osascript \
      -e 'display dialog "QuikTerm: SSH password for remote paste" \
    default answer "" with hidden answer with title "QuikTerm" with icon caution' \
      -e 'text returned of result' 2>/dev/null
    """

    /// Materializes the askpass script (idempotent) and returns its path.
    static func ensureAskpass() throws -> String {
        _ = try ensureControlDir()
        let url = supportDir.appendingPathComponent("askpass.sh")
        try askpassScript.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter RemoteTransferArgsTests`
Expected: PASS (5 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/SSH/RemoteTransfer.swift Tests/QuikTermTests/RemoteTransferTests.swift
git commit -m "feat: RemoteTransfer scp/ssh argument builders and askpass helper"
```

---

### Task 5: `RemoteTransfer.upload` — mkdir, scp, askpass retry

**Files:**
- Modify: `Sources/QuikTermCore/SSH/RemoteTransfer.swift` (append)
- Test: `Tests/QuikTermTests/RemoteTransferTests.swift` (append)

**Interfaces:**
- Consumes: Task 4's builders.
- Produces (Task 6 consumes):
  - `typealias Runner = (_ tool: String, _ args: [String], _ extraEnv: [String: String], _ done: @escaping (Int32) -> Void) -> Void`
  - `static func upload(localPaths: [String], to dest: SSHDestination, runner: @escaping Runner = run, completion: @escaping (Result<[String], Failure>) -> Void)` — completion on the caller's queue for fakes; the real `run` completes on main.

- [ ] **Step 1: Write the failing tests**

Append to `Tests/QuikTermTests/RemoteTransferTests.swift`:

```swift
final class RemoteTransferUploadTests: XCTestCase {
    private let dest = SSHDestination(destination: "devbox", port: nil, login: nil)

    /// Records each invocation and replies with scripted exit codes.
    private final class FakeRunner {
        var calls: [(tool: String, args: [String], env: [String: String])] = []
        var codes: [Int32]
        init(codes: [Int32]) { self.codes = codes }
        func run(_ tool: String, _ args: [String], _ env: [String: String],
                 _ done: @escaping (Int32) -> Void) {
            calls.append((tool, args, env))
            done(codes.removeFirst())
        }
    }

    func testHappyPathBatch() {
        let fake = FakeRunner(codes: [0, 0])  // mkdir ok, scp ok
        var result: Result<[String], RemoteTransfer.Failure>?
        RemoteTransfer.upload(localPaths: ["/a/x.png"], to: dest,
                              runner: fake.run) { result = $0 }
        XCTAssertEqual(fake.calls.count, 2)
        XCTAssertEqual(fake.calls[0].tool, "/usr/bin/ssh")
        XCTAssertTrue(fake.calls[0].args.contains("BatchMode=yes"))
        XCTAssertTrue(fake.calls[0].env.isEmpty)
        XCTAssertEqual(fake.calls[1].tool, "/usr/bin/scp")
        guard case .success(let paths)? = result else {
            return XCTFail("expected success, got \(String(describing: result))")
        }
        XCTAssertEqual(paths.count, 1)
        XCTAssertTrue(paths[0].hasPrefix("/tmp/quikterm-"))
        XCTAssertTrue(paths[0].hasSuffix("/x.png"))
    }

    func testBatchAuthFailureRetriesWithAskpass() {
        let fake = FakeRunner(codes: [255, 0, 0])  // batch mkdir fails → retry
        var result: Result<[String], RemoteTransfer.Failure>?
        RemoteTransfer.upload(localPaths: ["/a/x.png"], to: dest,
                              runner: fake.run) { result = $0 }
        XCTAssertEqual(fake.calls.count, 3)
        // Retry drops BatchMode and gains the askpass environment.
        XCTAssertFalse(fake.calls[1].args.contains("BatchMode=yes"))
        XCTAssertNotNil(fake.calls[1].env["SSH_ASKPASS"])
        XCTAssertEqual(fake.calls[1].env["SSH_ASKPASS_REQUIRE"], "force")
        guard case .success? = result else { return XCTFail("expected success") }
    }

    func testBothAttemptsFailingIsFailure() {
        let fake = FakeRunner(codes: [255, 255])  // batch mkdir, askpass mkdir
        var result: Result<[String], RemoteTransfer.Failure>?
        RemoteTransfer.upload(localPaths: ["/a/x.png"], to: dest,
                              runner: fake.run) { result = $0 }
        guard case .failure? = result else { return XCTFail("expected failure") }
    }

    func testSCPFailureAfterRetryIsFailure() {
        let fake = FakeRunner(codes: [0, 1])  // mkdir ok, scp fails (batch)…
        // …then retry: mkdir ok, scp fails again.
        fake.codes += [0, 1]
        var result: Result<[String], RemoteTransfer.Failure>?
        RemoteTransfer.upload(localPaths: ["/a/x.png"], to: dest,
                              runner: fake.run) { result = $0 }
        XCTAssertEqual(fake.calls.count, 4)
        guard case .failure? = result else { return XCTFail("expected failure") }
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter RemoteTransferUploadTests`
Expected: FAIL — `type 'RemoteTransfer' has no member 'upload'`.

- [ ] **Step 3: Write the implementation**

Append inside `enum RemoteTransfer`:

```swift
    /// Executes a tool with extra environment merged over the current one,
    /// reporting the exit status. Injected so upload logic tests without
    /// spawning processes.
    typealias Runner = (_ tool: String, _ args: [String],
                        _ extraEnv: [String: String],
                        _ done: @escaping (Int32) -> Void) -> Void

    /// Uploads `localPaths` into a fresh /tmp/quikterm-<uuid>/ on the
    /// remote and completes with the corresponding remote paths. First
    /// attempt is BatchMode (never blocks on auth); on failure it retries
    /// once with the askpass dialog. Any second failure completes
    /// .failure — the caller falls back to pasting local paths.
    static func upload(
        localPaths: [String], to dest: SSHDestination,
        runner: @escaping Runner = run,
        completion: @escaping (Result<[String], Failure>) -> Void
    ) {
        let remoteDir = "/tmp/quikterm-" + UUID().uuidString
        let control: String
        let askpass: String
        do {
            control = try ensureControlDir()
            askpass = try ensureAskpass()
        } catch {
            completion(.failure(Failure(message: "setup failed: \(error)")))
            return
        }

        func attempt(batch: Bool, orRetry retry: Bool) {
            // SSH_ASKPASS_REQUIRE=force (OpenSSH ≥ 8.4) makes ssh use the
            // dialog even though it has no tty of its own.
            let env = batch ? [:] : ["SSH_ASKPASS": askpass,
                                     "SSH_ASKPASS_REQUIRE": "force",
                                     "DISPLAY": ":0"]
            func fail(_ stage: String, _ code: Int32) {
                if retry {
                    attempt(batch: false, orRetry: false)
                } else {
                    completion(.failure(Failure(
                        message: "\(stage) exited \(code)")))
                }
            }
            runner("/usr/bin/ssh",
                   sshArgs(dest: dest, controlPath: control, batch: batch,
                           remoteCommand: ["mkdir", "-p", remoteDir]),
                   env) { code in
                guard code == 0 else { return fail("ssh mkdir", code) }
                runner("/usr/bin/scp",
                       scpArgs(dest: dest, controlPath: control, batch: batch,
                               localPaths: localPaths, remoteDir: remoteDir),
                       env) { code in
                    guard code == 0 else { return fail("scp", code) }
                    completion(.success(remotePaths(
                        localPaths: localPaths, remoteDir: remoteDir)))
                }
            }
        }
        attempt(batch: true, orRetry: true)
    }

    /// The real runner: silent subprocess, exit status delivered on main.
    static func run(_ tool: String, _ args: [String],
                    _ extraEnv: [String: String],
                    _ done: @escaping (Int32) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            p.environment = ProcessInfo.processInfo.environment
                .merging(extraEnv) { _, new in new }
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do {
                try p.run()
                p.waitUntilExit()
                let status = p.terminationStatus
                DispatchQueue.main.async { done(status) }
            } catch {
                DispatchQueue.main.async { done(-1) }
            }
        }
    }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter RemoteTransfer`
Expected: PASS — all `RemoteTransferArgsTests` + 4 `RemoteTransferUploadTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/SSH/RemoteTransfer.swift Tests/QuikTermTests/RemoteTransferTests.swift
git commit -m "feat: RemoteTransfer.upload with BatchMode-then-askpass retry"
```

---

### Task 6: `RemotePaste` coordinator

**Files:**
- Create: `Sources/QuikTermCore/SSH/RemotePaste.swift`
- Test: `Tests/QuikTermTests/RemotePasteTests.swift`

**Interfaces:**
- Consumes: `ClipboardPaste.Item/joined/localPaths/substituting` (Task 3), `SSHDestination.detect` (Task 2), `RemoteTransfer.upload/Failure` (Task 5).
- Produces (Task 7 consumes):

```swift
enum RemotePaste {
    static func finalText(
        items: [ClipboardPaste.Item],
        localText: String,
        foregroundPid: pid_t?,
        detect: (pid_t) -> SSHDestination?,
        transfer: @escaping ([String], SSHDestination,
                             @escaping (Result<[String], RemoteTransfer.Failure>) -> Void) -> Void,
        notify: @escaping (_ title: String, _ body: String) -> Void,
        completion: @escaping (String) -> Void)
}
```

- [ ] **Step 1: Write the failing tests**

```swift
// Tests/QuikTermTests/RemotePasteTests.swift
import XCTest
@testable import QuikTermCore

final class RemotePasteTests: XCTestCase {
    private let fileItem = ClipboardPaste.Item(
        fileURLPath: "/a/report.pdf", imagePath: nil, string: nil)
    private let devbox = SSHDestination(destination: "devbox", port: nil, login: nil)

    private func run(
        items: [ClipboardPaste.Item],
        detect: SSHDestination?,
        transferResult: Result<[String], RemoteTransfer.Failure>?,
        notify: @escaping (String, String) -> Void = { _, _ in }
    ) -> String? {
        var out: String?
        RemotePaste.finalText(
            items: items,
            localText: ClipboardPaste.joined(items) ?? "",
            foregroundPid: 42,
            detect: { _ in detect },
            transfer: { _, _, done in
                guard let transferResult else { return XCTFail("unexpected transfer") }
                done(transferResult)
            },
            notify: notify,
            completion: { out = $0 })
        return out
    }

    func testNoSSHPassesLocalTextThrough() {
        XCTAssertEqual(run(items: [fileItem], detect: nil, transferResult: nil),
                       "'/a/report.pdf'")
    }

    func testTextOnlyItemsSkipTransferEvenOverSSH() {
        let text = ClipboardPaste.Item(fileURLPath: nil, imagePath: nil, string: "hi")
        XCTAssertEqual(run(items: [text], detect: devbox, transferResult: nil), "hi")
    }

    func testSuccessSubstitutesRemotePaths() {
        XCTAssertEqual(
            run(items: [fileItem], detect: devbox,
                transferResult: .success(["/tmp/qt/report.pdf"])),
            "'/tmp/qt/report.pdf'")
    }

    func testFailureFallsBackAndNotifies() {
        var notified: (String, String)?
        let out = run(items: [fileItem], detect: devbox,
                      transferResult: .failure(.init(message: "scp exited 255")),
                      notify: { notified = ($0, $1) })
        XCTAssertEqual(out, "'/a/report.pdf'")
        XCTAssertNotNil(notified)
        XCTAssertTrue(notified!.1.contains("scp exited 255"))
    }

    func testNilPidPassesLocalTextThrough() {
        var out: String?
        RemotePaste.finalText(
            items: [fileItem], localText: "'/a/report.pdf'", foregroundPid: nil,
            detect: { _ in XCTFail("detect must not run"); return nil },
            transfer: { _, _, _ in XCTFail("transfer must not run") },
            notify: { _, _ in },
            completion: { out = $0 })
        XCTAssertEqual(out, "'/a/report.pdf'")
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter RemotePasteTests`
Expected: FAIL — `cannot find 'RemotePaste' in scope`.

- [ ] **Step 3: Write the implementation**

```swift
// Sources/QuikTermCore/SSH/RemotePaste.swift
import Foundation

/// Decides what a paste/drop should type when the pane may be an ssh
/// session: transfers file/image paths to the remote host and completes
/// with remote paths, or falls back to the local text on any failure.
/// Every dependency is injected so the decision logic tests without
/// processes, pasteboards, or a live surface.
enum RemotePaste {
    /// Completes exactly once, synchronously when no transfer is needed.
    /// A transfer running longer than 2 seconds posts a progress notice
    /// via `notify` (spec: nothing is typed until the transfer lands).
    static func finalText(
        items: [ClipboardPaste.Item],
        localText: String,
        foregroundPid: pid_t?,
        detect: (pid_t) -> SSHDestination? = { SSHDestination.detect(startingAt: $0) },
        transfer: @escaping ([String], SSHDestination,
                             @escaping (Result<[String], RemoteTransfer.Failure>) -> Void) -> Void
            = { RemoteTransfer.upload(localPaths: $0, to: $1, completion: $2) },
        notify: @escaping (_ title: String, _ body: String) -> Void,
        completion: @escaping (String) -> Void
    ) {
        let paths = ClipboardPaste.localPaths(items)
        guard !paths.isEmpty, let pid = foregroundPid,
              let dest = detect(pid) else {
            completion(localText)
            return
        }

        let progress = DispatchWorkItem {
            notify("QuikTerm", "Copying to \(dest.destination)…")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: progress)

        transfer(paths, dest) { result in
            progress.cancel()
            switch result {
            case .success(let remote):
                completion(ClipboardPaste.joined(
                    ClipboardPaste.substituting(items, remotePaths: remote))
                    ?? localText)
            case .failure(let error):
                notify("Couldn't copy to \(dest.destination)",
                       "\(error.message) — pasted the local path instead")
                completion(localText)
            }
        }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter RemotePasteTests`
Expected: PASS (5 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/QuikTermCore/SSH/RemotePaste.swift Tests/QuikTermTests/RemotePasteTests.swift
git commit -m "feat: RemotePaste coordinator with local-path fallback"
```

---

### Task 7: Wire-up, end-to-end verification, docs

**Files:**
- Modify: `Sources/QuikTermCore/Ghostty/GhosttySurfaceView.swift:638-645` (`performDragOperation`) and append a helper to the drag-drop extension
- Modify: `Sources/QuikTermCore/Ghostty/GhosttyRuntime.swift:53-65` (`read_clipboard_cb`)
- Modify: `README.md` (feature note + ControlMaster config tip)

**Interfaces:**
- Consumes: `RemotePaste.finalText` (Task 6), `ClipboardPaste.resolve/joined` (Task 3), existing `foregroundProcessID` (`GhosttySurfaceView.swift:125`), `sendText` (`GhosttySurfaceView.swift:293`), `surfaceNotification` delegate (`GhosttyRuntime.swift:14`).
- Produces: user-visible feature; no new API consumed by later tasks.

- [ ] **Step 1: Add the view-level convenience to `GhosttySurfaceView`**

Append inside the drag-and-drop extension (after `performDragOperation`):

```swift
    /// Runs the remote-paste decision for this pane: detects an ssh
    /// foreground session, transfers file/image items, and completes
    /// (always on main) with the text to inject — remote paths on
    /// success, the local text otherwise. Failure/progress notices go
    /// through the runtime delegate's notification path.
    func remotePasteText(items: [ClipboardPaste.Item], localText: String,
                         completion: @escaping (String) -> Void) {
        RemotePaste.finalText(
            items: items,
            localText: localText,
            foregroundPid: foregroundProcessID,
            notify: { [weak self] title, body in
                guard let self else { return }
                self.runtime?.delegate?.surfaceNotification(
                    self, title: title, body: body)
            },
            completion: completion)
    }
```

- [ ] **Step 2: Route drag-and-drop through it**

Replace `performDragOperation` (`GhosttySurfaceView.swift:638-645`) with:

```swift
    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let items = ClipboardPaste.resolve(from: sender.draggingPasteboard)
        guard let localText = ClipboardPaste.joined(items) else { return false }
        // Defer to the next tick: mutating terminal state inside the drag
        // callback can reenter AppKit's drag session. Nothing is typed
        // until a remote transfer (if any) finishes.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.remotePasteText(items: items, localText: localText) { [weak self] text in
                self?.sendText(text)
            }
        }
        return true
    }
```

- [ ] **Step 3: Route ⌘V paste through it**

Replace `read_clipboard_cb` (`GhosttyRuntime.swift:53-65`) with:

```swift
        runtime.read_clipboard_cb = { userdata, location, state in
            guard let userdata, location == GHOSTTY_CLIPBOARD_STANDARD else { return false }
            let view = Unmanaged<GhosttySurfaceView>.fromOpaque(userdata).takeUnretainedValue()
            guard view.surface != nil else { return false }
            // Resolve text, file URLs, or a materialized image path from the
            // pasteboard. Nil means nothing paste-worthy, so return false and
            // let the paste binding fall through instead of pasting "".
            let items = ClipboardPaste.resolve(from: .general)
            guard let localText = ClipboardPaste.joined(items) else { return false }
            // May complete asynchronously (ssh remote transfer): libghostty
            // holds the request open until complete_clipboard_request runs.
            // Guard the surface again at completion — the pane can close
            // while scp is in flight.
            view.remotePasteText(items: items, localText: localText) { [weak view] text in
                guard let view, let surface = view.surface else { return }
                text.withCString { ptr in
                    ghostty_surface_complete_clipboard_request(surface, ptr, state, false)
                }
            }
            return true
        }
```

- [ ] **Step 4: Build and run the full test suite**

Run: `swift build && swift test`
Expected: build succeeds; all tests PASS (including the pre-existing suites).

- [ ] **Step 5: Manual end-to-end verification**

1. `swift run` (or the usual app launch), open a pane.
2. `ssh <a reachable host with key auth>` and run `claude` (or just `cat > /dev/null`).
3. Take a screenshot to the clipboard (⌃⇧⌘4), ⌘V into the pane.
   Expected: a `/tmp/quikterm-<uuid>/paste-<uuid>.png` path is typed; on the remote, `ls` that path — the file exists.
4. Drag a file from Finder onto the pane. Expected: remote path typed, file present remotely, original basename preserved.
5. Second paste to the same host: near-instant (ControlMaster reuse — verify a socket exists in `~/Library/Application Support/QuikTerm/ssh/`).
6. In a pane with **no** ssh (local shell), ⌘V an image. Expected: unchanged v1 behavior (local temp path).
7. `ssh` to an unreachable host (e.g. `ssh 10.255.255.1` — let it hang), paste an image. Expected: after the ~10s ConnectTimeout ×2 attempts, local path is pasted and a failure notification appears.

- [ ] **Step 6: Update README**

Add to the features section of `README.md` (match its existing tone):

```markdown
- **Remote paste over ssh** — pasting an image or dropping a file into a
  pane whose foreground process is `ssh` copies it to the remote host
  (scp, with QuikTerm-managed connection sharing) and types the *remote*
  path, so remote CLIs like Claude Code can read it. Password prompts
  appear as a native dialog; key/agent auth is silent. Tip: enabling
  `ControlMaster auto` in `~/.ssh/config` lets QuikTerm reuse your own
  session's connection, making even the first paste prompt-free.
```

- [ ] **Step 7: Refresh the knowledge graph and commit**

```bash
graphify update .
git add Sources/QuikTermCore/Ghostty/GhosttySurfaceView.swift \
        Sources/QuikTermCore/Ghostty/GhosttyRuntime.swift \
        README.md graphify-out
git commit -m "feat: paste images and files into remote ssh sessions via scp"
```

---

## Deviations / notes for implementers

- `AIProcess` is `internal` in `Sources/QuikTermCore/AI/AIActivityMonitor.swift` — same module, no access change needed.
- The batch→askpass retry fires on *any* first failure, not only auth (exit codes don't distinguish reliably). On a dead host this costs one extra ~10s attempt before fallback; `ConnectTimeout=10` bounds it.
- Spec's "partial success = failure": guaranteed structurally — one `scp` invocation carries all paths, so it either exits 0 or the whole attempt fails.
- Do not use `Date.now`-style timing in tests; the 2-second progress notice is fire-and-cancel via `DispatchWorkItem` and is not unit-tested (manual step 5 covers UX).
