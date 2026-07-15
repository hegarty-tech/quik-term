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
