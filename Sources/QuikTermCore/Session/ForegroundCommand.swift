import Foundation

/// Captures the command line of a terminal's foreground process so it can
/// be relaunched after a restart (tmux-resurrect style).
enum ForegroundCommand {
    static let shells: Set<String> = [
        "zsh", "bash", "fish", "sh", "dash", "tcsh", "csh", "ksh", "nu", "pwsh",
    ]

    /// Shell-quoted command line for `pid`, or nil when the process is
    /// just an idle shell or the lookup fails.
    static func capture(pid: UInt64) -> String? {
        guard pid > 0, pid <= UInt64(Int32.max),
              let argv = argv(of: pid_t(pid)),
              let executable = argv.first else { return nil }
        var name = (executable as NSString).lastPathComponent
        if name.hasPrefix("-") { name.removeFirst() } // login shells: "-zsh"
        guard !shells.contains(name) else { return nil }
        return argv.map(quoted).joined(separator: " ")
    }

    /// Full argv of a process via KERN_PROCARGS2. Layout: argc (int32),
    /// exec path, NUL padding, then NUL-separated argv.
    static func argv(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }

        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        guard argc > 0 else { return nil }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 } // exec path
        while index < size, buffer[index] == 0 { index += 1 } // padding

        var args: [String] = []
        var start = index
        while index < size, args.count < argc {
            if buffer[index] == 0 {
                args.append(String(decoding: buffer[start..<index], as: UTF8.self))
                start = index + 1
            }
            index += 1
        }
        return args.isEmpty ? nil : args
    }

    static func quoted(_ arg: String) -> String {
        if arg.isEmpty { return "''" }
        let plain = arg.allSatisfy {
            $0.isLetter || $0.isNumber || "-_./=:@%+,~".contains($0)
        }
        if plain { return arg }
        return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
