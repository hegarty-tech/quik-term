import Foundation
import QuikTermControl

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
    ///
    /// Routed through `QuikPaths` rather than resolving Application Support
    /// itself: an instance rooted elsewhere by `QUIKTERM_HOME` would
    /// otherwise rewrite the real user's `askpass.sh` and share their ssh
    /// ControlMaster namespace, inheriting live authenticated connections it
    /// has no business touching.
    static var supportDir: URL { QuikPaths.sshSupport() }

    static func ensureControlDir() throws -> String {
        try FileManager.default.createDirectory(
            at: supportDir, withIntermediateDirectories: true,
            attributes: [.posixPermissions: QuikPaths.directoryPermissions])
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
        // -- ends option parsing so a source path beginning with "-" can't be read as an scp flag.
        args.append("--")
        args += localPaths
        args.append("\(target):\(remoteDir)/")
        return args
    }

    /// scp preserves basenames, so the remote tool sees "report.pdf",
    /// not a UUID. Each file gets its own index-numbered subdir so two
    /// local files sharing a basename (e.g. two "Screenshot.png"s from
    /// different directories) can't collide on the remote side.
    static func remotePaths(localPaths: [String], remoteDir: String) -> [String] {
        localPaths.enumerated().map { i, path in
            "\(remoteDir)/\(i)/" + (path as NSString).lastPathComponent
        }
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
    public static func upload(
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

        // Each file gets its own "<remoteDir>/<i>" subdir so identical
        // basenames from different local directories can't clobber each
        // other on the remote side (see remotePaths).
        let subdirs = (0..<localPaths.count).map { "\(remoteDir)/\($0)" }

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
            // Uploads localPaths[i...] sequentially, one scp per file, so
            // each file lands in its own subdir. The first failure in this
            // pass calls fail(), which either retries the whole sequence
            // (mkdir + all scp) once with askpass, or completes .failure.
            func uploadNext(_ i: Int) {
                guard i < localPaths.count else {
                    return completion(.success(remotePaths(
                        localPaths: localPaths, remoteDir: remoteDir)))
                }
                runner("/usr/bin/scp",
                       scpArgs(dest: dest, controlPath: control, batch: batch,
                               localPaths: [localPaths[i]], remoteDir: subdirs[i]),
                       env) { code in
                    guard code == 0 else { return fail("scp", code) }
                    uploadNext(i + 1)
                }
            }
            runner("/usr/bin/ssh",
                   sshArgs(dest: dest, controlPath: control, batch: batch,
                           remoteCommand: ["mkdir", "-p"] + subdirs),
                   env) { code in
                guard code == 0 else { return fail("ssh mkdir", code) }
                uploadNext(0)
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
}
