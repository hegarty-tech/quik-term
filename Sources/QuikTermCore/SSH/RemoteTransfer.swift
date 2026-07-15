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
        // -- ends option parsing so a source path beginning with "-" can't be read as an scp flag.
        args.append("--")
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
}
