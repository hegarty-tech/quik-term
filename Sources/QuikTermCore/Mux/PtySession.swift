import Foundation
import Darwin
import QuikTermMuxShared

public enum PtySessionError: Error {
    case forkpty(Int32)
    case listener(Int32)
    case socketPathTooLong(String)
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
    /// Scratch for `drainMaster`/`drainRelay`, which both run on `queue`
    /// (serial), so sharing is race-free. Allocated once: a fresh
    /// `[UInt8](repeating:count:)` per read is a 64 KB malloc + zero-fill
    /// thousands of times a second under heavy output, usually to hold a
    /// few dozen bytes. Stale bytes past a read's `n` are never looked at —
    /// every consumer slices `[0..<n]`.
    private var readScratch = [UInt8](repeating: 0, count: 1 << 16)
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
    /// Bytes queued for `relayFD` that the kernel hasn't accepted yet
    /// (short/`EAGAIN` write on the now-non-blocking relay fd). Drained by
    /// `relayWriteSource` as the fd becomes writable again.
    private var relayPendingWrite = Data()
    private var relayWriteSource: DispatchSourceWrite?
    /// Who is allowed to close `relayFD`, and when. See `RelayFileDescriptor`:
    /// the read source is not the owner, because the write source can still be
    /// registered on that number when the read source's cancel handler runs.
    private var relayFDOwner: RelayFileDescriptor?
    /// How far a relay may lag before it's dropped rather than buffered
    /// forever — a relay this far behind means ghostty is gone or wedged.
    private static let relayPendingCap = 4 << 20 // 4 MB

    // MARK: - Master (pty) write buffering

    /// Bytes queued for `masterFD` that the kernel hasn't accepted yet.
    /// The pty master is non-blocking (see `init`), so a short/`EAGAIN`
    /// write is normal whenever the foreground process isn't draining its
    /// stdin, and the remainder waits here. Confined to `queue`.
    private var masterPendingWrite = Data()
    private var masterWriteSource: DispatchSourceWrite?
    /// Same cap as the relay: past this, the foreground process has not
    /// read stdin for a very long time and buffering further would grow
    /// without bound, so new input is dropped (with a warning) instead.
    private static let masterPendingCap = 4 << 20 // 4 MB

    // MARK: - Foreground-pgid cache

    /// `foregroundPID` is polled from the **main thread** on several
    /// timers (AI-activity, session-save heartbeat) and once per pane on
    /// every `listTabs()`. It must therefore never touch `queue`: a
    /// `queue.sync` from main would park the whole app behind whatever the
    /// session queue is doing. Instead the session queue refreshes this
    /// cache and main only reads it under a short lock.
    private let cacheLock = NSLock()
    private var cachedForegroundPID: pid_t?
    private var cachedTerminated = false
    /// Coalesces refresh requests so a burst of `foregroundPID` reads
    /// enqueues at most one pending refresh onto `queue`.
    private var foregroundRefreshQueued = false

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
        // Unique by construction, not by luck — see `uniqueName`. A single
        // random number here meant two live panes could draw the same path, and
        // the second one's `unlink`-before-`bind` would then delete the first
        // one's live socket. Local panes are the *more* exposed of the two: a
        // long-running window opens far more of them than it does mirrors.
        let id = UnixSocketAddress.uniqueName(prefix: "qtmux")
        self.id = id
        self.socketPath = NSTemporaryDirectory() + id + ".sock"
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
        // Non-blocking, for the same reason the relay fd is: a pty master
        // write blocks once the slave's input queue fills, which happens
        // whenever the foreground process isn't reading stdin (`sleep 60`,
        // a build, a busy TUI). A blocking write would park this session's
        // serial queue — and with it every `queue.sync` caller — and, since
        // the parked queue also isn't running `drainMaster`, the child
        // would in turn block writing to a full master output buffer: a
        // genuine two-sided deadlock. See `flushMasterPending`.
        let masterFlags = fcntl(master, F_GETFL, 0)
        _ = fcntl(master, F_SETFL, masterFlags | O_NONBLOCK)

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

        // Seed the foreground-pgid cache so the first main-thread read
        // isn't guaranteed to be nil (the child takes the controlling tty
        // asynchronously, so it may still be nil for a moment either way).
        queue.async { [weak self] in self?.refreshForegroundPID() }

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
        let n = read(masterFD, &readScratch, readScratch.count)
        guard n > 0 else { return } // EIO after child exit: exitSource handles it
        let data = Data(readScratch[0..<n])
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
        cacheLock.lock()
        cachedTerminated = true
        cachedForegroundPID = nil
        cacheLock.unlock()
        masterWriteSource?.cancel()
        masterWriteSource = nil
        masterPendingWrite.removeAll()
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
        closeRelayListener()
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
        // Length-checked: `NSTemporaryDirectory()` can be long enough to
        // overflow sun_path in sandboxed/managed environments, and the raw
        // copyMemory traps rather than failing.
        guard var addr = UnixSocketAddress.make(path: socketPath) else {
            close(fd)
            throw PtySessionError.socketPathTooLong(socketPath)
        }
        let bound = UnixSocketAddress.withSockaddr(&addr) {
            Darwin.bind(fd, $0, UnixSocketAddress.size)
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
        // Non-blocking so a relay that stops reading can never wedge this
        // session's queue (and transitively `queue.sync` callers, e.g. the
        // grid setters) inside a blocking write(); see `flushRelayPending`.
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        // A pane gets one relay; a stale one (ghostty re-spawn) is replaced.
        detachRelay()
        relayFD = fd
        let owner = RelayFileDescriptor(fd)
        relayFDOwner = owner
        relayDecoder = MuxFrameDecoder()
        // Replay everything emitted before this relay connected — without
        // this, any relay that attaches after the shell has already
        // produced output (normally the very first prompt) sees nothing
        // until the next write, i.e. a flaky blank pane.
        if !ring.contents.isEmpty {
            writeToRelay(MuxFrameCodec.encode(.data(ring.contents)))
        }
        // The replay above can fail outright (e.g. the relay vanished the
        // instant it connected → EPIPE, or the cap) and already ran
        // `detachRelay()` — which closed `fd` (see below) and reset
        // `relayFD`. Nothing left to wire up in that case; wiring up a
        // read source on the now-closed `fd` would be a use-after-close.
        guard relayFD == fd, owner.retain() else { return }
        sinks[relaySinkID] = { [weak self] data in
            self?.writeToRelay(MuxFrameCodec.encode(.data(data)))
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.drainRelay() }
        // The hold, not the close: `relayWriteSource` can still be registered
        // on this fd when this handler runs. See `RelayFileDescriptor`.
        source.setCancelHandler { owner.release() }
        source.resume()
        relaySource = source
    }

    /// Runs on `queue` (the read source's event handler). Must not call
    /// `setLocalGrid` — that does a raw `queue.sync` and would deadlock
    /// against itself here; apply the local-grid effect inline instead.
    private func drainRelay() {
        let n = read(relayFD, &readScratch, readScratch.count)
        if n == 0 {
            detachRelay() // true EOF: the relay closed its end
            return
        }
        if n < 0 {
            let err = errno
            if err == EINTR || err == EAGAIN || err == EWOULDBLOCK {
                return // transient; the next readable event will retry
            }
            detachRelay() // unrecoverable read error
            return
        }
        for frame in relayDecoder.feed(Data(readScratch[0..<n])) {
            switch frame {
            case .data(let payload):
                writeToMaster(payload) // buffered; never blocks this queue
            case .winsize(let cols, let rows):
                localGrid = (cols, rows)
                applyEffectiveGrid()
            }
        }
    }

    private func writeToRelay(_ data: Data) {
        guard relayFD >= 0 else { return }
        relayPendingWrite.append(data)
        if relayPendingWrite.count > Self.relayPendingCap {
            // Buffering further would grow without bound; a relay this far
            // behind means ghostty is gone or wedged — give up on it.
            detachRelay()
            return
        }
        flushRelayPending()
    }

    /// Drains as much of `relayPendingWrite` as the kernel currently
    /// accepts. `relayFD` is non-blocking, so a short write is normal, not
    /// an error: the unwritten remainder stays at the front of the buffer
    /// (a length-prefixed frame is never half-abandoned) and a
    /// `DispatchSourceWrite` is armed to resume once the fd is writable.
    private func flushRelayPending() {
        guard relayFD >= 0 else { return }
        while !relayPendingWrite.isEmpty {
            let n = relayPendingWrite.withUnsafeBytes { raw in
                Darwin.write(relayFD, raw.baseAddress, raw.count)
            }
            if n > 0 {
                relayPendingWrite.removeFirst(n)
                continue
            }
            if n < 0 {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK {
                    armRelayWriteSource()
                    return
                }
            }
            // Unrecoverable: drop the relay rather than spin on a broken fd.
            detachRelay()
            return
        }
        // Fully flushed — an armed write source would otherwise keep
        // firing (the fd stays writable) and spin the queue for nothing.
        relayWriteSource?.cancel()
        relayWriteSource = nil
    }

    private func armRelayWriteSource() {
        guard relayWriteSource == nil, relayFD >= 0,
              let owner = relayFDOwner, owner.retain() else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: relayFD, queue: queue)
        source.setEventHandler { [weak self] in self?.flushRelayPending() }
        // **This hold is the fix.** Without it `relaySource`'s cancel handler
        // closed the fd while this source could still be registered on that
        // number — see `RelayFileDescriptor`. It also covers the ordinary
        // "fully flushed" cancel in `flushRelayPending`, where the relay lives
        // on: the read side still holds one, so nothing closes.
        source.setCancelHandler { owner.release() }
        source.resume()
        relayWriteSource = source
    }

    private func detachRelay() {
        sinks.removeValue(forKey: relaySinkID)
        relayWriteSource?.cancel()
        relayWriteSource = nil
        relayPendingWrite.removeAll()
        relaySource?.cancel()
        relaySource = nil
        // The session's own hold. The fd closes on whichever release is last —
        // this one when no read source was ever wired up (the ring replay in
        // `acceptRelay` can fail before one is), or a source's cancel handler
        // otherwise. There is no ordering to get right; see
        // `RelayFileDescriptor`.
        relayFDOwner?.release()
        relayFDOwner = nil
        relayFD = -1
    }

    /// Stops answering this pane's socket and removes the file, **without
    /// touching the shell**. Idempotent, and callable from any thread.
    ///
    /// Exists for one caller: quitting. Nothing else removes these, so every
    /// ordinary quit left one `qtmux-*.sock` per pane behind in the temp
    /// directory — `deinit` is not guaranteed to run at exit, and AppKit tears
    /// the process down before ARC gets round to the pane tree. Deliberately
    /// **not** `terminate()`: hanging the shells up here would fire `onExit`
    /// into an app that is already mid-teardown, and the process exiting hangs
    /// them up anyway.
    public func releaseSocket() {
        onQueue { closeRelayListener() }
    }

    /// Torn down from `finish()`. Cancels the accept source, detaches any
    /// live relay connection, and removes the socket file. `queue` only.
    func closeRelayListener() {
        detachRelay()
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
        unlink(socketPath)
    }

    /// Remote input (and test input). Never blocks the caller: the bytes
    /// are handed to the session queue, which buffers whatever the pty
    /// won't take right now.
    public func write(_ data: Data) {
        queue.async { [self] in writeToMaster(data) }
    }

    // MARK: - Master writes

    /// Queues `data` for the pty master. Must run on `queue`.
    ///
    /// Mirrors `writeToRelay`: append, cap-check, then flush as much as the
    /// kernel currently accepts.
    private func writeToMaster(_ data: Data) {
        guard !terminated, !data.isEmpty else { return }
        if masterPendingWrite.count + data.count > Self.masterPendingCap {
            // The foreground process has not drained its stdin for a very
            // long time (or is wedged). Drop this input rather than grow
            // the buffer without bound — dropping the newest keeps the
            // already-queued input in order.
            NSLog("QuikTerm: pty session %@ input backlog at cap (%d bytes); dropping %d bytes",
                  id, masterPendingWrite.count, data.count)
            return
        }
        masterPendingWrite.append(data)
        flushMasterPending()
    }

    /// Drains as much of `masterPendingWrite` as the kernel accepts right
    /// now. `masterFD` is non-blocking, so a short write is normal, not an
    /// error: the unwritten remainder stays at the *front* of the buffer
    /// (never abandoned — that used to silently truncate input on EINTR)
    /// and a `DispatchSourceWrite` resumes the drain once the pty has room
    /// again, i.e. once the foreground process reads its stdin.
    private func flushMasterPending() {
        guard !terminated else { return }
        while !masterPendingWrite.isEmpty {
            let n = masterPendingWrite.withUnsafeBytes { raw in
                Darwin.write(masterFD, raw.baseAddress, raw.count)
            }
            if n > 0 {
                masterPendingWrite.removeFirst(n)
                continue
            }
            if n < 0 {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK {
                    armMasterWriteSource()
                    return
                }
            }
            // Unrecoverable (EIO once the child is gone, ...): drop the
            // backlog rather than spin on a dead fd. The exit source
            // handles the actual teardown.
            masterPendingWrite.removeAll()
            masterWriteSource?.cancel()
            masterWriteSource = nil
            return
        }
        // Fully flushed — a still-armed source would fire continuously
        // (the pty is writable again) and spin the queue for nothing.
        masterWriteSource?.cancel()
        masterWriteSource = nil
    }

    private func armMasterWriteSource() {
        guard masterWriteSource == nil, !terminated else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: masterFD, queue: queue)
        source.setEventHandler { [weak self] in self?.flushMasterPending() }
        // No cancel-handler close: readSource owns closing masterFD, so
        // it's only ever closed once (see init).
        source.resume()
        masterWriteSource = source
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

    /// The pty's foreground process group, or nil once the session is torn
    /// down.
    ///
    /// Polled from the **main thread** on a 1.5s AI-activity timer, a 5s
    /// session-save heartbeat, `applicationWillTerminate`, the file
    /// browser, and once per pane on every `listTabs()` (which the remote
    /// server drives on every tab change and every OSC 7 pwd report). It
    /// must therefore never touch `queue`: any `queue.sync` from main
    /// would block the whole app for as long as the session queue is busy.
    /// Read the cache instead and ask the queue to refresh it for next
    /// time — a pgid that is at most one poll stale is exactly what every
    /// caller already tolerates.
    public var foregroundPID: pid_t? {
        cacheLock.lock()
        let terminated = cachedTerminated
        let cached = cachedForegroundPID
        let needsRefresh = !terminated && !foregroundRefreshQueued
        if needsRefresh { foregroundRefreshQueued = true }
        cacheLock.unlock()
        if needsRefresh {
            queue.async { [weak self] in self?.refreshForegroundPID() }
        }
        // A terminated session reports nil regardless of what was cached.
        return terminated ? nil : cached
    }

    /// Refreshes the cached foreground pgid. Must run on `queue`.
    ///
    /// The `terminated` guard matters: after `finish()`, the read source's
    /// cancel handler closes `masterFD` asynchronously and the fd number
    /// can be recycled by a later session's `forkpty()`, so reading it
    /// post-teardown could silently report a *different* pane's foreground
    /// pgid as this dead pane's.
    private func refreshForegroundPID() {
        var value: pid_t?
        if !terminated {
            let pgid = tcgetpgrp(masterFD)
            value = pgid > 0 ? pgid : nil
        }
        cacheLock.lock()
        foregroundRefreshQueued = false
        if !cachedTerminated { cachedForegroundPID = value }
        cacheLock.unlock()
    }

    /// Writes `data` only if the shell itself is the pane's foreground
    /// process group — i.e. nothing is running in it.
    ///
    /// Used for the redraw nudge a remote client needs on attach: the ring
    /// replays bytes captured at whatever width the pane had when they were
    /// written, so padding and wraps land wrong in a client of a different
    /// size, and only a fresh draw at the current width fixes it. A shell at
    /// a prompt treats ^L as "redraw"; a program in the foreground would
    /// treat it as a keystroke, so this must not fire then.
    ///
    /// The idleness test deliberately reads `tcgetpgrp` here on `queue`
    /// rather than consulting `foregroundPID`: that property is a cache which
    /// is allowed to be one poll stale, and a stale "idle" would put these
    /// bytes inside whatever is actually running. Deciding and writing in the
    /// same queue hop also means nothing can start between the two.
    public func writeIfForegroundIdle(_ data: Data) {
        queue.async { [self] in
            guard !terminated else { return }
            let pgid = tcgetpgrp(masterFD)
            guard pgid > 0, pgid == childPID else { return }
            writeToMaster(data)
        }
    }

    // MARK: - Winsize policy (remote wins while attached, unless suppressed)

    private var localGrid: (cols: UInt16, rows: UInt16) = (80, 24)
    private var remoteGrid: (cols: UInt16, rows: UInt16)?
    /// While true the remote grid is remembered but not applied — the pty
    /// follows the local grid. Set by `RemoteBroker` from the `[remote]
    /// resize_policy`: with the default `hidden_only` this is true whenever
    /// the panel is on-screen, so a remote client attaching from elsewhere
    /// cannot reflow the panes the user is looking at.
    private var remoteGridSuppressed = false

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

    /// Must not be called from queue-confined contexts (sink callbacks,
    /// relay handling) — they queue.sync.
    ///
    /// Panel shown/hidden under the `resize_policy` (see
    /// `remoteGridSuppressed`). Always re-applies, even when the flag is
    /// unchanged, so the pty snaps to the winning grid on the transition
    /// itself rather than waiting for the next resize from either side.
    public func setRemoteGridSuppressed(_ suppressed: Bool) {
        queue.sync {
            remoteGridSuppressed = suppressed
            applyEffectiveGrid()
        }
    }

    /// Remote wins while attached (spec: tmux-style) unless suppressed by
    /// the resize policy, in which case the remote grid is remembered but
    /// the local one is programmed. TIOCSWINSZ makes the kernel deliver
    /// SIGWINCH to the foreground process group. Must run on `queue`.
    private func applyEffectiveGrid() {
        guard !terminated else { return }
        let grid = (remoteGridSuppressed ? nil : remoteGrid) ?? localGrid
        var ws = winsize(ws_row: grid.rows, ws_col: grid.cols, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(masterFD, TIOCSWINSZ, &ws)
    }

    /// Test hook: bytes still queued for the pty master because the
    /// foreground process hasn't drained its stdin.
    func pendingMasterBytesForTesting() -> Int {
        queue.sync { masterPendingWrite.count }
    }

    /// Test hook: puts the pty into raw (non-canonical) mode, which is
    /// what every TUI — vim, a pager, an interactive REPL — does.
    ///
    /// It has to be a hook because raw mode is the *only* state in which
    /// this session's key hazard is reachable: with a canonical slave the
    /// line discipline silently discards input past TTYHOG (~1 KB) and the
    /// master write never blocks, but with a raw slave the write blocks
    /// (measured: EAGAIN after 1022 bytes) as soon as the foreground
    /// process stops reading. That is the case a blocking `masterFD` would
    /// hang the app on, so it is the case the tests must set up.
    func setRawModeForTesting() {
        queue.sync {
            var attrs = Darwin.termios()
            guard tcgetattr(masterFD, &attrs) == 0 else { return }
            cfmakeraw(&attrs)
            _ = tcsetattr(masterFD, TCSANOW, &attrs)
        }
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
