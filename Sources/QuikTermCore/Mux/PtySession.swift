import Foundation
import Darwin

public enum PtySessionError: Error {
    case forkpty(Int32)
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

        let shellPath = shell ?? ShellEnvironment.loginShell()
        // Login-shell convention: argv[0] is "-<name>".
        let argv0 = "-" + (shellPath as NSString).lastPathComponent

        // Build every C string the child needs *before* forking: strdup/malloc
        // are not async-signal-safe to call after fork() in a multithreaded
        // process, so nothing between forkpty() and execve() may allocate.
        let shellPathC = strdup(shellPath)
        let argvC: [UnsafeMutablePointer<CChar>?] = [strdup(argv0), nil]
        let envC: [UnsafeMutablePointer<CChar>?] =
            environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        let cwdC = cwd.map { strdup($0) }

        var master: Int32 = 0
        var ws = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        // forkpty combines openpt/grantpt/unlockpt/fork with login_tty() in
        // the child: setsid() + TIOCSCTTY + dup2 of the slave onto fd 0/1/2,
        // so the child reliably gets a controlling tty (unlike posix_spawn's
        // POSIX_SPAWN_SETSID + addopen, whose file actions run before SETSID
        // takes effect on this platform and never establish one).
        let pid = forkpty(&master, nil, nil, &ws)
        guard pid >= 0 else {
            let err = errno
            free(shellPathC)
            argvC.forEach { free($0) }
            envC.forEach { free($0) }
            cwdC.map { free($0) }
            throw PtySessionError.forkpty(err)
        }

        if pid == 0 {
            // Child: only async-signal-safe calls until execve/_exit.
            if let cwdC { _ = chdir(cwdC) }
            // Fd hygiene in place of POSIX_SPAWN_CLOEXEC_DEFAULT: close
            // everything the shell shouldn't inherit (other sessions' pty
            // masters, sockets, ...). login_tty already put the slave on
            // 0/1/2 and closed the raw master/slave fds above 2.
            var fd: Int32 = 3
            while fd < 1024 { close(fd); fd += 1 }
            execve(shellPathC, argvC, envC)
            _exit(127)
        }

        // Parent.
        self.masterFD = master
        self.childPID = pid
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)

        free(shellPathC)
        argvC.forEach { free($0) }
        envC.forEach { free($0) }
        cwdC.map { free($0) }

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
