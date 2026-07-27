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

    private static let queueKey = DispatchSpecificKey<Void>()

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
        queue.setSpecific(key: PtySession.queueKey, value: ())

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

    deinit {
        // Do not call `terminate()` here: it dispatches `queue.async { [self] in ... }`,
        // an *escaping* closure capturing self. Scheduled from deinit, that retain
        // outlives dealloc and crashes ("deallocated with non-zero retain count").
        // A non-escaping `queue.sync` avoids that — it runs to completion before
        // deinit returns, so no self-reference survives past this call. But if the
        // last strong reference was released *from inside* a block already running
        // on `queue` (e.g. terminate()'s own async block finishing), deinit runs
        // synchronously on that same serial queue; `queue.sync` in that case would
        // be a reentrant dispatch onto the queue it's already executing on, which
        // GCD detects as a deadlock and traps. Detect that case and run inline.
        if DispatchQueue.getSpecific(key: PtySession.queueKey) != nil {
            guard !terminated else { return }
            kill(childPID, SIGHUP)
            closeSession()
        } else {
            queue.sync {
                guard !terminated else { return }
                kill(childPID, SIGHUP)
                closeSession()
            }
        }
    }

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
