import Darwin
import Foundation

/// A relay connection's file descriptor, closed only once **every dispatch
/// source registered on it has finished being cancelled**.
///
/// **The bug this exists to make impossible.** Both session types register two
/// sources on the accepted relay fd — a `DispatchSourceRead` always, and a
/// `DispatchSourceWrite` whenever a short write parks a remainder. Tearing the
/// relay down cancelled both and let the *read* source's cancel handler close
/// the fd. `cancel()` is asynchronous and the two sources' kevent
/// unregistrations are not ordered against each other, so the read source's
/// handler could run — and close the fd — while the write source was still
/// registered on that number. libdispatch's own documentation warns about
/// exactly this: a descriptor must not be closed until the cancellation handler
/// of every source using it has run, or the kernel event machinery ends up
/// pointing at a number some later `socket()`/`open()` has already been handed.
///
/// It is reachable on the ordinary path, not only under stress: a backlogged
/// relay short-writes, `EAGAIN` arms the write source, the relay then dies and
/// the read side's EOF tears everything down.
///
/// **Why a hold count rather than an ordering.** Chaining the cancels (cancel
/// the write source, and cancel the read source from *its* handler) would work
/// and would be one more ordering for a future reader to preserve by accident —
/// the same shape as the `closeTab`/`prune` ordering this codebase has already
/// been bitten by. A hold count cannot be got wrong by reordering anything: the
/// last holder to let go closes, whoever that turns out to be, and every source
/// lets go from its own cancel handler, which libdispatch runs only after that
/// source is unregistered.
///
/// Thread-safe: cancel handlers for sources on one session all land on that
/// session's serial queue, but `deinit` can release from anywhere.
final class RelayFileDescriptor {
    private let lock = NSLock()
    private var fd: Int32
    /// Starts at one: the session's own hold, released by `detachRelay`.
    private var count = 1

    init(_ fd: Int32) {
        self.fd = fd
    }

    /// How many holds are outstanding. Zero once the fd has been closed.
    var holders: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }

    /// Takes a hold, for a source about to be registered on this fd. Answers
    /// false — and takes nothing — if the fd is already closed, which is what
    /// keeps a source from being wired onto a dead number.
    @discardableResult
    func retain() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard count > 0 else { return false }
        count += 1
        return true
    }

    /// Drops a hold, closing the fd when it was the last one. Answers whether
    /// this call is what closed it, so a caller can record that it happened.
    /// Idempotent past zero: extra releases do nothing rather than double-close
    /// a number something else may already own.
    @discardableResult
    func release() -> Bool {
        lock.lock()
        guard count > 0 else { lock.unlock(); return false }
        count -= 1
        guard count == 0, fd >= 0 else { lock.unlock(); return false }
        let closing = fd
        fd = -1
        lock.unlock()
        Darwin.close(closing)
        return true
    }
}
