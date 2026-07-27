import Foundation
import Darwin
import QuikTermMuxShared

public enum PtySessionError: Error {
    case forkpty(Int32)
    case listener(Int32)
}

/// One live shell on an app-owned PTY. QuikTerm (not libghostty) spawns
/// the shell so the raw byte stream is observable: ghostty renders it
/// through the quikterm-relay helper, remote clients mirror it, and the
/// ring buffer replays it on attach.
public final class PtySession {
    public let id: String
    public let socketPath: String
    public let childPID: pid_t

    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()

    private let masterFD: Int32
    let queue = DispatchQueue(label: "quikterm.pty-session")
    private var ring: RingBuffer
    private var sinks: [UUID: (Data) -> Void] = [:]
    private var readSource: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?
    private var terminated = false
    /// Backing storage for `onExit`, confined to `queue` (via `onQueue`)
    /// so assignment from the main thread never races `finish()`'s read.
    private var _onExit: (() -> Void)?

    // MARK: - Relay listener

    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var relayFD: Int32 = -1
    private var relaySource: DispatchSourceRead?
    private var relayDecoder = MuxFrameDecoder()
    private let relaySinkID = UUID()

    /// Called on the main thread once the child has been reaped. If the
    /// child already exited by the time this is set, it fires immediately
    /// (on main) instead of being silently dropped.
    public var onExit: (() -> Void)? {
        get { onQueue { _onExit } }
        set {
            onQueue {
                _onExit = newValue
                if terminated, let callback = newValue {
                    DispatchQueue.main.async { callback() }
                }
            }
        }
    }

    public init(shell: String? = nil, cwd: String?,
                environment: [String: String],
                ringCapacity: Int = 1 << 20) throws {
        let id = String(format: "%08x", UInt32.random(in: .min ... .max))
        self.id = id
        self.socketPath = NSTemporaryDirectory() + "qtmux-\(id).sock"
        self.ring = RingBuffer(capacity: ringCapacity)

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
        // libdispatch requires the fd backing a read source to stay open
        // until cancellation has actually completed — closing it right
        // after calling `.cancel()` races kevent unregistration and can
        // collide with a fd number a later forkpty() reuses. Close only
        // from the cancel handler, and capture `master` by value (not
        // `self`/`self.masterFD`) so this closure can't create a
        // self -> readSource -> closure -> self retain cycle.
        readSource.setCancelHandler { close(master) }
        readSource.resume()
        self.readSource = readSource

        let exitSource = DispatchSource.makeProcessSource(
            identifier: pid, eventMask: .exit, queue: queue)
        exitSource.setEventHandler { [weak self] in self?.childExited() }
        exitSource.resume()
        self.exitSource = exitSource

        // All stored properties are set; `self` may now be referenced.
        // Tag this instance's own queue with its identity so `onQueue`
        // (used by deinit/terminate/the onExit accessor) can tell "already
        // running on *my* queue" apart from "running on some other
        // session's queue" — queueKey is a single static key shared by
        // every PtySession, so a plain non-nil check would match ANY
        // session's queue, not just this one.
        queue.setSpecific(key: PtySession.queueKey, value: ObjectIdentifier(self))

        // forkpty already succeeded and the child is running by this point,
        // so a failure to stand up the relay listener must not leak it:
        // tear the session down (same path as terminate()/deinit) before
        // rethrowing.
        do {
            try startRelayListener()
        } catch {
            terminate()
            throw error
        }
    }

    deinit {
        onQueue { finish(sendHangup: true) }
    }

    /// Runs `body` synchronously on `queue`. If already executing on this
    /// instance's own queue, runs inline instead of dispatching — avoiding
    /// both an escaping-closure-from-deinit ARC hazard (see `deinit`) and a
    /// reentrant `queue.sync` deadlock (e.g. when the last strong reference
    /// to self is released from within a block already running on `queue`,
    /// deinit executes synchronously on that same serial queue).
    @discardableResult
    private func onQueue<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: PtySession.queueKey) == ObjectIdentifier(self) {
            return body()
        }
        return queue.sync(execute: body)
    }

    private func drainMaster() {
        var buf = [UInt8](repeating: 0, count: 1 << 16)
        let n = read(masterFD, &buf, buf.count)
        guard n > 0 else { return } // EIO after child exit: exitSource handles it
        let data = Data(buf[0..<n])
        ring.append(data)
        for sink in sinks.values { sink(data) }
    }

    /// The exit source's event handler: the child exited on its own
    /// (kqueue only delivers this after it has, so a non-blocking reap here
    /// is safe and immediate). Reap first, then hand off to `finish` for
    /// the shared teardown — `sendHangup: false` since there's no need to
    /// signal or wait for a child that has already exited.
    private func childExited() {
        var status: Int32 = 0
        waitpid(childPID, &status, WNOHANG)
        finish(sendHangup: false)
    }

    /// Idempotent; callable from any thread.
    public func terminate() {
        onQueue { finish(sendHangup: true) }
    }

    /// Must run on `queue` (via `onQueue`). Tears down the session exactly
    /// once: guarantees the child is reaped so it never becomes a zombie,
    /// cancels both dispatch sources (the read source's cancel handler
    /// closes the fd), and fires `onExit` exactly once.
    ///
    /// `sendHangup: true` (terminate()/deinit) means the child may still be
    /// alive: send SIGHUP, then reap it on a detached global queue rather
    /// than blocking here — `onQueue` may be running this synchronously on
    /// an arbitrary caller thread (including the main thread, from
    /// terminate() or a deinit triggered by dropping the last reference),
    /// and this session's own private `queue` shouldn't stall either. The
    /// detached task captures only the pid (not `self`), so the reap still
    /// happens even if this PtySession has already deallocated by the time
    /// the child actually exits — no zombie regardless of ordering. The
    /// task itself is bounded (see `reapAfterHangup`): a child that
    /// ignores/traps SIGHUP is escalated to SIGKILL rather than parking
    /// that global-queue worker thread forever.
    /// `sendHangup: false` (childExited()) means the exit source already
    /// told us the child exited and childExited() already reaped it
    /// (non-blocking, since kqueue only delivers that event after the
    /// child has in fact exited), so no signal/reap is needed here.
    private func finish(sendHangup: Bool) {
        guard !terminated else { return }
        terminated = true
        if sendHangup {
            let pidToReap = childPID
            kill(pidToReap, SIGHUP)
            DispatchQueue.global().async {
                PtySession.reapAfterHangup(pidToReap)
            }
        }
        exitSource?.cancel()
        exitSource = nil
        readSource?.cancel()
        readSource = nil
        closeRelayListener() // no-op until the relay task adds it
        if let callback = _onExit {
            DispatchQueue.main.async { callback() }
        }
    }

    /// Reaps `pid` after it was already sent SIGHUP, escalating to SIGKILL
    /// if it hasn't exited within ~2s. Self-independent (a `static` func
    /// taking only the pid) so it never depends on any `PtySession`
    /// instance surviving until the child actually exits.
    ///
    /// A plain blocking `waitpid` here would be unbounded: a child that
    /// ignores or traps SIGHUP (e.g. one running a SIGHUP-trapping
    /// foreground job) would never exit, permanently parking whichever
    /// `DispatchQueue.global()` worker thread ran this task — and with
    /// enough closed panes against hung children, that can exhaust the
    /// global concurrent queue's worker pool and stall unrelated
    /// global-queue work app-wide. Poll non-blocking instead, so the
    /// worker is only held while actively checking, and escalate to
    /// SIGKILL (unignorable — the final wait returns promptly) once the
    /// grace period elapses. This also matches real terminal-emulator
    /// semantics: closing a pane should actually end the session, not
    /// leave a permanently-unkillable orphan behind it.
    private static func reapAfterHangup(_ pid: pid_t) {
        let pollInterval: useconds_t = 50_000 // 50ms
        let maxPolls = 40 // ~2s total grace period
        for _ in 0..<maxPolls {
            var status: Int32 = 0
            let result = waitpid(pid, &status, WNOHANG)
            if result != 0 { return } // exited (or already reaped/no such child)
            usleep(pollInterval)
        }
        kill(pid, SIGKILL)
        var status: Int32 = 0
        waitpid(pid, &status, 0) // SIGKILL can't be ignored/trapped: returns promptly
    }

    // MARK: - Relay listener

    /// Binds and listens on `socketPath` for the quikterm-relay helper to
    /// connect. Mirrors `ControlServer.start()`'s sockaddr_un dance but
    /// keeps the accepted connection open (bidirectional frame stream)
    /// instead of one-shot request/response.
    private func startRelayListener() throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PtySessionError.listener(errno) }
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
            let err = errno
            close(fd)
            unlink(socketPath)
            throw PtySessionError.listener(err)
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

    /// Runs on `queue` (the read source's event handler). Must not call
    /// `setLocalGrid` — that does a raw `queue.sync` and would deadlock
    /// against itself here; apply the local-grid effect inline instead.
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

    /// Torn down from `finish()`. Cancels the accept source, detaches any
    /// live relay connection, and removes the socket file.
    func closeRelayListener() {
        detachRelayLocked()
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
        unlink(socketPath)
    }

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

    // MARK: - Winsize policy (remote wins while attached)

    private var localGrid: (cols: UInt16, rows: UInt16) = (80, 24)
    private var remoteGrid: (cols: UInt16, rows: UInt16)?

    /// Must not be called from queue-confined contexts (sink callbacks,
    /// relay handling) — they queue.sync.
    ///
    /// From relay winsize frames (local terminal resize).
    public func setLocalGrid(cols: UInt16, rows: UInt16) {
        queue.sync {
            localGrid = (cols, rows)
            applyEffectiveGrid()
        }
    }

    /// Must not be called from queue-confined contexts (sink callbacks,
    /// relay handling) — they queue.sync.
    ///
    /// Remote attach/resize.
    public func setRemoteGrid(cols: UInt16, rows: UInt16) {
        queue.sync {
            remoteGrid = (cols, rows)
            applyEffectiveGrid()
        }
    }

    /// Must not be called from queue-confined contexts (sink callbacks,
    /// relay handling) — they queue.sync.
    ///
    /// Remote detach.
    public func clearRemoteGrid() {
        queue.sync {
            remoteGrid = nil
            applyEffectiveGrid()
        }
    }

    /// Remote wins while attached (spec: tmux-style). TIOCSWINSZ makes the
    /// kernel deliver SIGWINCH to the foreground process group. Must run on
    /// `queue`.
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
}
