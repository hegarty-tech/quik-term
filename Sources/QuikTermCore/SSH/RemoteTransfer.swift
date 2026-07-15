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
}
