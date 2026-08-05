import Foundation

/// Length-checked construction of `sockaddr_un` from a filesystem path.
///
/// `sun_path` is a fixed 104-byte array on Darwin, and the natural Swift
/// spelling of the fill —
/// `withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyMemory(from: pathBytes) }`
/// — **traps** (not fails) when the source is larger than the destination.
/// A long `$TMPDIR` (sandboxed/managed environments hand out deep
/// per-session temp directories) is enough to hit that, so every site that
/// builds a `sockaddr_un` must bounds-check first. This helper exists so
/// the check can't be forgotten by the next copy of the construct.
public enum UnixSocketAddress {
    /// Room for the path itself: `sun_path` capacity minus the NUL.
    public static let maxPathLength = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    /// A `sockaddr_un` addressing `path`, or `nil` when `path` is too long
    /// to fit in `sun_path`. Callers map `nil` onto their own error type.
    public static func make(path: String) -> sockaddr_un? {
        guard path.utf8.count <= maxPathLength else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        return addr
    }

    /// `socklen_t` to pass alongside a `make(path:)` result.
    public static var size: socklen_t { socklen_t(MemoryLayout<sockaddr_un>.size) }

    /// Runs `body` with `addr` reinterpreted as a `sockaddr *`, the shape
    /// `bind`/`connect` want.
    public static func withSockaddr<T>(_ addr: inout sockaddr_un,
                                       _ body: (UnsafePointer<sockaddr>) -> T) -> T {
        withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1, body)
        }
    }

    private static let nameLock = NSLock()
    private static var nameSequence: UInt64 = 0

    /// A socket filename (no directory, no extension) that **no other live
    /// session on this machine can already be using**.
    ///
    /// **Why not just a random number, which is what this replaces.** Both
    /// session types put their socket in the per-user temp directory and
    /// `unlink` the path unconditionally before `bind` — that unlink is
    /// required, because a crash leaves a stale socket file behind and `bind`
    /// answers `EADDRINUSE` for one. A name that is only 32 bits of randomness
    /// makes those two facts add up to data loss: two *live* sessions that draw
    /// the same number (a birthday collision, so roughly one run in 2^16 by the
    /// time a run has opened 300 panes) means the second one unlinks the first
    /// one's **live** socket before binding its own, and whichever closes first
    /// deletes the other's path. The visible result is a pane whose relay can
    /// never reconnect, with no error logged anywhere.
    ///
    /// So the name is unique *by construction* rather than by luck:
    ///
    /// - the **process id** separates two QuikTerms running at once (a second
    ///   instance under `QUIKTERM_HOME`, or the test process alongside the app),
    ///   and they share one temp directory because they are the same user;
    /// - a **monotonic sequence** separates every session within one process,
    ///   which is the collision that actually happens;
    /// - eight hex digits of **randomness** are kept on the end so the path is
    ///   still unguessable, which is worth having even in a `0700` directory.
    ///
    /// The only file that can ever already exist at such a path therefore
    /// belongs to a *dead* process whose pid has since been recycled — which is
    /// exactly the case the unlink is for, and never a socket anything is
    /// listening on.
    public static func uniqueName(prefix: String) -> String {
        nameLock.lock()
        nameSequence &+= 1
        let sequence = nameSequence
        nameLock.unlock()
        return String(format: "%@-%d-%llx-%08x", prefix, getpid(), sequence,
                      UInt32.random(in: .min ... .max))
    }
}
