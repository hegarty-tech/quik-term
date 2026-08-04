import Foundation

/// The `0..<RemoteBroker.maxStreams` stream ids of **one peer connection**.
///
/// Split out of `RemoteTabController` because the ids are a property of the
/// connection, not of a tab, and one `PeerClient` is shared by every mirrored
/// tab from that peer. Two controllers each picking "the lowest id I am not
/// using" both pick 0, and the peer answers the second `attach` with
/// `protocolError("stream 0 is already attached")` — which tears down the
/// socket for *both* tabs (`RemoteBroker.attach`). Restoring two mirrored
/// tabs from one peer on relaunch is exactly the case that reaches it, which
/// is why this arrives with Task 15.
///
/// A controller given no pool builds its own, so a mirror that is the only
/// one on its connection behaves exactly as it did before.
///
/// **Threading.** Lock-guarded: `RemoteTabController.close()` runs from any
/// thread (it runs from `deinit`), and two controllers on one connection
/// allocate from the main thread but release from wherever the last reference
/// dropped.
final class PeerStreamPool {
    private let lock = NSLock()
    private var inUse: Set<UInt8> = []

    init() {}

    /// Lowest free id, or nil at the cap. Lowest rather than next: ids are
    /// per-connection and the peer rejects anything past the cap, so a freed
    /// id has to come back into use.
    func allocate() -> UInt8? {
        lock.lock(); defer { lock.unlock() }
        for candidate in 0..<RemoteBroker.maxStreams where !inUse.contains(UInt8(candidate)) {
            inUse.insert(UInt8(candidate))
            return UInt8(candidate)
        }
        return nil
    }

    /// Idempotent: every teardown path calls it, and more than one of them
    /// can run for the same pane (a relay close racing the peer dropping it).
    func release(_ id: UInt8) {
        lock.lock(); defer { lock.unlock() }
        inUse.remove(id)
    }

    /// Test seam. Not used in production: nothing should ask a pool what it
    /// holds, only for the next id.
    var allocatedForTesting: Set<UInt8> {
        lock.lock(); defer { lock.unlock() }
        return inUse
    }
}
