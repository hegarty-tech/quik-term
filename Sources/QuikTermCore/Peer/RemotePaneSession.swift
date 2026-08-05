import Foundation
import Darwin
import QuikTermMuxShared

enum RemotePaneSessionError: Error {
    case listener(Int32)
    case socketPathTooLong(String)
}

/// What answers `quikterm-relay`'s socket for a *mirrored* pane. Where
/// `PtySession` has a forkpty'd shell behind the socket, this has a
/// WebSocket to a peer — but the relay cannot tell, because both speak the
/// same mux framing over the same unix socket. That is the whole trick: the
/// ghostty surface is unmodified.
///
/// Deliberately NOT a `PtySession` subclass and sharing no protocol with it.
/// The only thing the pane factory needs from either is `socketPath`.
///
/// Every socket mechanism below is `PtySession`'s, for `PtySession`'s
/// reasons: `unlink` before `bind`, a non-blocking accepted fd, short/EAGAIN
/// writes parked in a pending buffer drained by a `DispatchSourceWrite`, a
/// hard cap past which the relay is dropped rather than buffered forever,
/// and fds closed only from a source's cancel handler (never alongside
/// `cancel()`, which races kevent unregistration and can double-close a fd
/// number something else has already reused).
final class RemotePaneSession {
    let streamId: UInt8
    let socketPath: String

    /// Bytes the user typed, for the client to send as a binary frame.
    /// Fires on `queue`.
    var onOutbound: ((Data) -> Void)? {
        get { onQueue { _onOutbound } }
        set { onQueue { _onOutbound = newValue } }
    }
    /// Ghostty's grid changed; the client sends `resize`. Fires on `queue`.
    var onResize: ((UInt16, UInt16) -> Void)? {
        get { onQueue { _onResize } }
        set { onQueue { _onResize = newValue } }
    }
    /// The relay went away (pane closed locally). The controller sends
    /// `detach` — never `close-tab`: closing a mirror must not kill the
    /// peer's shell, any more than closing a browser tab kills the server.
    /// Fires on `queue`; `close()` is safe to call from it (see `onQueue`).
    var onRelayClosed: (() -> Void)? {
        get { onQueue { _onRelayClosed } }
        set { onQueue { _onRelayClosed = newValue } }
    }

    /// Callback storage is confined to `queue` like `PtySession._onExit`:
    /// assignment happens on the main thread while the queue is reading
    /// these from a socket event, and an unsynchronised closure property
    /// would be a genuine data race, not a theoretical one.
    private var _onOutbound: ((Data) -> Void)?
    private var _onResize: ((UInt16, UInt16) -> Void)?
    private var _onRelayClosed: (() -> Void)?

    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()

    private let queue = DispatchQueue(label: "quikterm.remote-pane")
    private var listenFD: Int32 = -1
    private var relayFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var relaySource: DispatchSourceRead?
    private var decoder = MuxFrameDecoder()
    /// Scratch for `drainRelay` (runs on `queue`, serial). Same reasoning
    /// as `PtySession.readScratch`: allocated once instead of a 64 KB
    /// malloc + zero-fill per read; consumers only ever see `[0..<n]`.
    private var readScratch = [UInt8](repeating: 0, count: 1 << 16)
    private var pendingWrite = Data()
    private var writeSource: DispatchSourceWrite?
    /// Who is allowed to close `relayFD`, and when. See `RelayFileDescriptor`:
    /// the read source is not the owner, because the write source can still be
    /// registered on that number when the read source's cancel handler runs.
    private var relayFDOwner: RelayFileDescriptor?
    private var closed = false
    /// Bytes from the peer that arrived before a relay was attached, plus
    /// recent history. See `deliver` for why this exists.
    private var backlog: RingBuffer

    /// Same cap and reasoning as `PtySession.relayPendingCap`.
    private static let pendingCap = 4 << 20 // 4 MB

    init(streamId: UInt8, backlogCapacity: Int = 1 << 20) throws {
        self.streamId = streamId
        // Unique by construction, not by luck — see `uniqueName`. A single
        // random number here meant two live mirrored panes could draw the same
        // path, and the second one's `unlink`-before-`bind` would then delete
        // the first one's live socket.
        self.socketPath =
            NSTemporaryDirectory() + UnixSocketAddress.uniqueName(prefix: "qtpeer") + ".sock"
        self.backlog = RingBuffer(capacity: backlogCapacity)
        // All stored properties are set; `self` may now be referenced. Tag
        // this instance's own queue with its identity so `onQueue` can tell
        // "already on *my* queue" from "on some other session's queue" —
        // queueKey is one static key shared by every instance.
        queue.setSpecific(key: RemotePaneSession.queueKey, value: ObjectIdentifier(self))
        do {
            try startListener()
        } catch {
            close()
            throw error
        }
    }

    deinit { close() }

    /// Runs `body` synchronously on `queue`, inline when already on this
    /// instance's own queue. That reentrancy is load-bearing twice over:
    /// `onRelayClosed` fires from `queue` and its handler may well call
    /// `close()`, and the last strong reference can be released from inside
    /// a queue block, running `deinit` (and hence `close()`) on `queue`.
    /// A plain `queue.sync` in either case deadlocks the session forever.
    @discardableResult
    private func onQueue<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: RemotePaneSession.queueKey) == ObjectIdentifier(self) {
            return body()
        }
        return queue.sync(execute: body)
    }

    var isRelayConnectedForTesting: Bool { onQueue { relayFD >= 0 } }

    /// How many things are still allowed to be registered on the relay fd —
    /// the session's own hold plus one per live dispatch source. Exists so a
    /// test can pin that the *write* source takes one, which is the whole of
    /// the fix in `RelayFileDescriptor`.
    var relayFDHoldersForTesting: Int { onQueue { relayFDOwner?.holders ?? 0 } }

    /// Reports each relay-teardown step as it happens: `"read-source"` and
    /// `"write-source"` when those sources' cancel handlers run, and
    /// `"closed"` when the fd is actually closed.
    ///
    /// **Test-only, and nil in production.** The property it exists to pin —
    /// the fd is closed only *after* every source registered on it has
    /// reported its own cancellation — is not observable any other way, and an
    /// always-on log would grow an entry per relay for the life of the pane.
    /// Fires on `queue`, like every other callback here.
    var onRelayTeardownStep: ((String) -> Void)? {
        get { onQueue { _onRelayTeardownStep } }
        set { onQueue { _onRelayTeardownStep = newValue } }
    }

    private var _onRelayTeardownStep: ((String) -> Void)?

    /// `queue` only — every caller is a cancel handler, which libdispatch
    /// submits to the source's target queue.
    private func note(_ step: String) {
        _onRelayTeardownStep?(step)
    }

    /// Peer bytes → ghostty.
    ///
    /// Bytes delivered before the relay connects are *not* dropped: the
    /// peer's attach snapshot routinely wins the race against ghostty
    /// spawning its helper (a WebSocket round trip is faster than process
    /// spawn + surface init), and dropping it leaves a blank mirrored pane
    /// until the peer's shell next emits something. `PtySession` solves the
    /// same problem for a local shell's first prompt by replaying its ring
    /// on accept; `backlog` is that ring.
    func deliver(_ data: Data) {
        guard !data.isEmpty else { return }
        // `weak` so a delivery in flight can't keep the session alive (and
        // can't run `deinit` on `queue` by being the last reference).
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.backlog.append(data)
            guard self.relayFD >= 0 else { return } // replayed on accept
            self.writeToRelay(MuxFrameCodec.encode(.data(data)))
        }
    }

    /// Detach, not terminate: there is no local process to kill — the shell
    /// lives on the peer, and it must survive this exactly as a web server
    /// survives closing a browser tab. Idempotent and callable from any
    /// thread, including from `deinit` and from inside a callback.
    ///
    /// Does not fire `onRelayClosed`: that reports the *relay* going away so
    /// the controller can send `detach`. Closing here is the controller's
    /// own action, and re-reporting it would produce a duplicate detach.
    func close() {
        onQueue { [self] in
            guard !closed else { return }
            closed = true
            detachRelay(notify: false)
            acceptSource?.cancel()
            acceptSource = nil
            // The cancel handler closes listenFD; closing it here too would
            // be a double close of a fd number another thread may already
            // have been handed. Just forget it.
            listenFD = -1
            unlink(socketPath)
        }
    }

    // MARK: - Listener

    /// Binds and listens on `socketPath` for the quikterm-relay helper.
    /// Byte-for-byte `PtySession.startRelayListener`'s sequence.
    private func startListener() throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw RemotePaneSessionError.listener(errno) }
        // A stale socket file (previous run, crash) would otherwise fail the
        // bind with EADDRINUSE.
        unlink(socketPath)
        // Length-checked: `NSTemporaryDirectory()` can be long enough to
        // overflow sun_path in sandboxed/managed environments, and the raw
        // copyMemory traps rather than failing.
        guard var addr = UnixSocketAddress.make(path: socketPath) else {
            Darwin.close(fd)
            throw RemotePaneSessionError.socketPathTooLong(socketPath)
        }
        let bound = UnixSocketAddress.withSockaddr(&addr) {
            Darwin.bind(fd, $0, UnixSocketAddress.size)
        }
        guard bound == 0, chmod(socketPath, 0o600) == 0,
              Darwin.listen(fd, 2) == 0 else {
            let err = errno
            Darwin.close(fd)
            unlink(socketPath)
            throw RemotePaneSessionError.listener(err)
        }
        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptRelay() }
        // Capture `fd` by value, not `self`: closing only from the cancel
        // handler is what keeps libdispatch's kevent unregistration from
        // racing a fd number a later socket() reuses.
        source.setCancelHandler { Darwin.close(fd) }
        // Assigned before `resume()`, not after. `startListener` runs on the
        // *caller's* thread (from `init`) while the source's handler runs on
        // `queue`, so a relay that connects the instant the source is live
        // races this assignment: `acceptRelay` — and worse, a `close()` from
        // that same queue — would see `acceptSource` still nil and leak the
        // listener source. `relaySource` in `acceptRelay` needs no such care:
        // it is both assigned and read on `queue`, which is serial.
        acceptSource = source
        source.resume()
    }

    private func acceptRelay() {
        guard !closed, listenFD >= 0 else { return }
        let fd = accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        // Non-blocking so a relay that stops reading can never wedge this
        // session's queue (and transitively every `onQueue` caller) inside a
        // blocking write(); see `flushPending`.
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        // A pane gets one relay; a stale one (ghostty re-spawn) is replaced.
        // `notify: false` — a replacement is not a detach: a live relay took
        // the old one's place, and telling the controller otherwise would
        // detach the mirror we just reconnected.
        detachRelay(notify: false)
        relayFD = fd
        let owner = RelayFileDescriptor(fd)
        relayFDOwner = owner
        decoder = MuxFrameDecoder()
        if !backlog.contents.isEmpty {
            writeToRelay(MuxFrameCodec.encode(.data(backlog.contents)))
        }
        // The replay above can fail outright (the relay vanished the instant
        // it connected → EPIPE, or the cap) and already ran `detachRelay`,
        // which closed `fd`. Wiring a read source onto it now would be a
        // use-after-close.
        guard relayFD == fd, owner.retain() else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.drainRelay() }
        // The hold, not the close: the write source can still be registered on
        // this fd when this handler runs. See `RelayFileDescriptor`.
        source.setCancelHandler { [weak self] in
            self?.note("read-source")
            if owner.release() { self?.note("closed") }
        }
        source.resume()
        relaySource = source
    }

    /// Runs on `queue` (the read source's event handler).
    private func drainRelay() {
        guard relayFD >= 0 else { return }
        let n = read(relayFD, &readScratch, readScratch.count)
        if n == 0 {
            detachRelay(notify: true) // true EOF: the relay closed its end
            return
        }
        if n < 0 {
            let err = errno
            if err == EINTR || err == EAGAIN || err == EWOULDBLOCK {
                return // transient; the next readable event will retry
            }
            detachRelay(notify: true) // unrecoverable read error
            return
        }
        for frame in decoder.feed(Data(readScratch[0..<n])) {
            switch frame {
            case .data(let payload):
                guard !payload.isEmpty else { continue }
                _onOutbound?(payload)
            case .winsize(let cols, let rows):
                _onResize?(cols, rows)
            }
        }
    }

    // MARK: - Relay writes

    private func writeToRelay(_ data: Data) {
        guard relayFD >= 0 else { return }
        pendingWrite.append(data)
        if pendingWrite.count > Self.pendingCap {
            // Buffering further would grow without bound; a relay this far
            // behind means ghostty is gone or wedged — give up on it and
            // let the controller detach.
            detachRelay(notify: true)
            return
        }
        flushPending()
    }

    /// Drains as much of `pendingWrite` as the kernel currently accepts.
    /// `relayFD` is non-blocking, so a short write is normal, not an error:
    /// the unwritten remainder stays at the front of the buffer (a
    /// length-prefixed frame is never half-abandoned) and a
    /// `DispatchSourceWrite` resumes it once the fd is writable.
    private func flushPending() {
        guard relayFD >= 0 else { return }
        while !pendingWrite.isEmpty {
            let n = pendingWrite.withUnsafeBytes { raw in
                Darwin.write(relayFD, raw.baseAddress, raw.count)
            }
            if n > 0 {
                pendingWrite.removeFirst(n)
                continue
            }
            if n < 0 {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK {
                    armWriteSource()
                    return
                }
            }
            // Unrecoverable: drop the relay rather than spin on a broken fd.
            detachRelay(notify: true)
            return
        }
        // Fully flushed — an armed write source would otherwise keep firing
        // (the fd stays writable) and spin the queue for nothing.
        writeSource?.cancel()
        writeSource = nil
    }

    private func armWriteSource() {
        guard writeSource == nil, relayFD >= 0,
              let owner = relayFDOwner, owner.retain() else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: relayFD, queue: queue)
        source.setEventHandler { [weak self] in self?.flushPending() }
        // **This hold is the fix.** Without it the read source's cancel handler
        // closed the fd while this source could still be registered on that
        // number — see `RelayFileDescriptor`. Note that this source is also
        // cancelled on the ordinary "fully flushed" path in `flushPending`,
        // where the relay lives on: the hold count is what makes that the same
        // code with no special case, since the read side still holds one.
        source.setCancelHandler { [weak self] in
            self?.note("write-source")
            if owner.release() { self?.note("closed") }
        }
        source.resume()
        writeSource = source
    }

    /// Tears down the relay connection. `notify` distinguishes "the relay
    /// went away on its own" (EOF, dead fd, hopeless backlog → the
    /// controller should detach from the peer) from "we replaced or closed
    /// it deliberately" (nothing to report).
    private func detachRelay(notify: Bool) {
        let hadRelay = relayFD >= 0
        writeSource?.cancel()
        writeSource = nil
        pendingWrite.removeAll()
        relaySource?.cancel()
        relaySource = nil
        // The session's own hold. The fd closes on whichever release is last —
        // this one when no source was ever wired up (the backlog replay in
        // `acceptRelay` can fail before one is), or a source's cancel handler
        // otherwise. There is no ordering to get right; see
        // `RelayFileDescriptor`.
        if relayFDOwner?.release() == true { note("closed") }
        relayFDOwner = nil
        relayFD = -1
        guard notify, hadRelay else { return }
        // Fires on `queue`; `close()` from the handler runs inline via
        // `onQueue` rather than deadlocking.
        _onRelayClosed?()
    }
}
