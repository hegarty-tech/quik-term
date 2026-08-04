import Foundation
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// Shared doubles for the peer/mirror tests. Lives in its own file rather
/// than in `RemoteTabControllerTests` because Task 15's restore tests drive
/// the same controller through the same harness, and a `Harness` nested in
/// one test class cannot be reached from another file.

/// Stands in for `PeerClient`, recording what the controller asked the peer
/// to send instead of putting it on a socket.
///
/// A class, not a struct: `PeerSending` is `AnyObject`-constrained so the
/// controller can hold the connection weakly (a shared `PeerClient` outlives
/// no mirrored tab, and a strong reference either way round is a cycle).
/// Not `final`: `FakePeerConnection` below is this plus the callbacks, and
/// one copy of "what went out" is the point.
class RecordingPeerClient: PeerSending {
    private let lock = NSLock()
    private var _sent: [RemoteClientMessage] = []
    private var _binary: [(streamId: UInt8, data: Data)] = []

    /// Callbacks from a `RemotePaneSession` fire on that session's queue, so
    /// these recorders are genuinely touched from more than one thread.
    var sent: [RemoteClientMessage] {
        lock.lock(); defer { lock.unlock() }; return _sent
    }

    var binary: [(streamId: UInt8, data: Data)] {
        lock.lock(); defer { lock.unlock() }; return _binary
    }

    func send(_ message: RemoteClientMessage) {
        lock.lock(); _sent.append(message); lock.unlock()
    }

    func sendBinary(streamId: UInt8, _ data: Data) {
        lock.lock(); _binary.append((streamId, data)); lock.unlock()
    }

    // MARK: - What went out, by kind
    //
    // On the CLIENT rather than on `Harness`, because the routing tests
    // (`RemoteLocalEditRoutingTests`) drive a real `RemoteTabHost` inside a
    // real `AppDelegate` and have no `Harness` at all. Having had two copies
    // of these for one round was one copy too many.

    func sentAttaches() -> [RemoteClientMessage] {
        sent.filter { if case .attach = $0 { return true }; return false }
    }

    func sentAttachTargets() -> [String] {
        sent.compactMap {
            if case .attach(let target, _, _, _, _) = $0 { return target }
            return nil
        }
    }

    func sentDetachStreams() -> [UInt8] {
        sent.compactMap {
            if case .detach(let streamId) = $0 { return streamId }
            return nil
        }
    }

    func sentCloseTabTargets() -> [String] {
        sent.compactMap {
            if case .closeTab(let target) = $0 { return target }
            return nil
        }
    }

    func sentResizes() -> [(streamId: UInt8, cols: UInt16, rows: UInt16)] {
        sent.compactMap {
            if case .resize(let streamId, let cols, let rows) = $0 {
                return (streamId, cols, rows)
            }
            return nil
        }
    }

    /// A `split` names a STREAM, not a pane: the peer resolves it through
    /// that stream's attach target, so the mirror has to have built the pane
    /// before it can ask for it to be split.
    func sentSplits() -> [(streamId: UInt8, sideBySide: Bool)] {
        sent.compactMap {
            if case .split(let streamId, let sideBySide) = $0 {
                return (streamId, sideBySide)
            }
            return nil
        }
    }

    func sentRenames() -> [(target: String, name: String)] {
        sent.compactMap {
            if case .rename(let target, let name) = $0 { return (target, name) }
            return nil
        }
    }

    func sentColors() -> [(target: String, color: String?)] {
        sent.compactMap {
            if case .setColor(let target, let color) = $0 { return (target, color) }
            return nil
        }
    }

    func sentRatios() -> [(target: String, ratio: Double)] {
        sent.compactMap {
            if case .setRatio(let target, let ratio) = $0 { return (target, ratio) }
            return nil
        }
    }
}

/// A whole peer connection with no socket: everything `PeerConnections`
/// asks of a `PeerClient`, plus the ability to *fire* the three callbacks so
/// a test can hand the registry a `sessions` push, a binary frame or a state
/// change directly.
///
/// Subclassing the recorder keeps one copy of "what went out" — the routing
/// assertions and the restore assertions read the same accessors.
final class FakePeerConnection: RecordingPeerClient, PeerConnecting {
    var onMessage: ((RemoteServerMessage) -> Void)?
    var onBinary: ((UInt8, Data) -> Void)?
    var onStateChange: ((PeerClient.State) -> Void)?

    private(set) var started = false
    private(set) var stopped = false
    /// How many times the status strip (or a returning network path) asked
    /// for the reconnect to be brought forward.
    private(set) var retries = 0

    func start() { started = true }
    func stop() { stopped = true }
    func retryNow() { retries += 1 }

    /// `PeerClient` fires its callbacks on its own serial queue; these fire
    /// on the caller's thread, which for these tests is main. What matters to
    /// the code under test is that `PeerConnections` does its own hop, which
    /// it does either way.
    func fire(_ message: RemoteServerMessage) { onMessage?(message) }
    func fire(streamId: UInt8, _ data: Data) { onBinary?(streamId, data) }
    func fire(_ state: PeerClient.State) { onStateChange?(state) }
}

/// Records what the controller asked the app layer to build, so the
/// controller's own logic — stream allocation, attach/detach, plan
/// application — is testable without ghostty, AppKit or a tab.
final class FakePaneFactory: RemoteTabPaneFactory {
    var created: [String] = []
    var createdStyles: [String: PaneStyle] = [:]
    var socketPaths: [String: String] = [:]
    /// The session each pane was handed, so a test can check the app layer
    /// receives the object itself and not just a path to its socket.
    var sessions: [String: RemotePaneSession] = [:]
    var removed: [String] = []
    var layouts: [LayoutNode] = []
    var retitledPanes: [(peerPane: String, title: String?, color: String?)] = []
    var retitledTabs: [(title: String?, color: String?)] = []

    func createPane(peerPane: String, session: RemotePaneSession,
                    title: String?, color: String?) {
        created.append(peerPane)
        createdStyles[peerPane] = PaneStyle(title: title, color: color)
        socketPaths[peerPane] = session.socketPath
        sessions[peerPane] = session
    }

    func removePane(peerPane: String) { removed.append(peerPane) }

    func reshape(layout: LayoutNode) { layouts.append(layout) }

    func retitlePane(peerPane: String, title: String?, color: String?) {
        retitledPanes.append((peerPane, title, color))
    }

    func retitleTab(title: String?, color: String?) {
        retitledTabs.append((title, color))
    }
}

/// One mirrored tab wired to doubles on both sides.
final class Harness {
    let client = RecordingPeerClient()
    let factory = FakePaneFactory()
    let controller: RemoteTabController

    init(peerTabID: String = "@1") throws {
        controller = RemoteTabController(client: client, peerTabID: peerTabID,
                                         paneFactory: factory)
    }

    /// Unlinks every pane socket even when a test fails before `close()`.
    deinit { controller.close() }

    // Forwards to the recorder, which is where these now live (one copy, see
    // `RecordingPeerClient`). Kept so the existing controller tests read as
    // they always have.
    func sentAttaches() -> [RemoteClientMessage] { client.sentAttaches() }
    func sentAttachTargets() -> [String] { client.sentAttachTargets() }
    func sentDetachStreams() -> [UInt8] { client.sentDetachStreams() }
    func sentDetachCount() -> Int { client.sentDetachStreams().count }
    func sentCloseTabTargets() -> [String] { client.sentCloseTabTargets() }
    func sentResizes() -> [(streamId: UInt8, cols: UInt16, rows: UInt16)] {
        client.sentResizes()
    }
    func sentSplits() -> [(streamId: UInt8, sideBySide: Bool)] { client.sentSplits() }
    func sentRenames() -> [(target: String, name: String)] { client.sentRenames() }
    func sentColors() -> [(target: String, color: String?)] { client.sentColors() }
    func sentRatios() -> [(target: String, ratio: Double)] { client.sentRatios() }

    /// The assertion that keeps a mirror from destroying someone else's
    /// running work: closing a view of a peer's shell must never close the
    /// shell.
    func sentCloseTabCount() -> Int { client.sentCloseTabTargets().count }

    /// Everything the factory was told to do, as one comparable value. The
    /// "one writer" rule is a statement about this: a local edit must leave
    /// it completely untouched until the peer's `sessions` push arrives.
    func factoryWork() -> [String] {
        factory.created.map { "create \($0)" }
            + factory.removed.map { "remove \($0)" }
            + factory.layouts.map { "reshape \($0)" }
            + factory.retitledPanes.map {
                "retitle \($0.peerPane) \($0.title ?? "-") \($0.color ?? "-")"
            }
            + factory.retitledTabs.map { "retitleTab \($0.title ?? "-") \($0.color ?? "-")" }
    }
}
