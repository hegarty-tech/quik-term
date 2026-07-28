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
}
