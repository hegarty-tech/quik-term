import XCTest
@testable import QuikTermCore

final class PeerStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("peerstore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testAddThenLoadRoundTrips() {
        let store = PeerStore(url: dir.appendingPathComponent("peers.json"))
        let peer = store.add(name: "studio", origin: "ws://studio:7677")
        XCTAssertEqual(store.load(), [peer])
    }

    func testRemoveDropsThePeer() {
        let store = PeerStore(url: dir.appendingPathComponent("peers.json"))
        let peer = store.add(name: "studio", origin: "ws://studio:7677")
        store.remove(id: peer.id)
        XCTAssertTrue(store.load().isEmpty)
    }

    /// A missing file is an empty list, not a crash -- first launch.
    func testMissingFileLoadsEmpty() {
        XCTAssertTrue(PeerStore(url: dir.appendingPathComponent("nope.json")).load().isEmpty)
    }

    /// A corrupt file must not take the app down on launch.
    func testCorruptFileLoadsEmpty() throws {
        let url = dir.appendingPathComponent("peers.json")
        try Data("{{{not json".utf8).write(to: url)
        XCTAssertTrue(PeerStore(url: url).load().isEmpty)
    }

    /// The token never belongs in this file -- it lives in the Keychain.
    /// Reads the file back off disk (not an in-memory value) so a future
    /// regression that adds a token field to `Peer` or writes it out of
    /// band would actually be caught here.
    func testPeerHasNoTokenField() throws {
        let store = PeerStore(url: dir.appendingPathComponent("peers.json"))
        _ = store.add(name: "studio", origin: "ws://studio:7677")
        let raw = try String(contentsOf: dir.appendingPathComponent("peers.json"),
                             encoding: .utf8)
        XCTAssertFalse(raw.lowercased().contains("token"))
    }

    /// Adding two peers keeps both -- `add` must not clobber the existing list.
    func testAddTwicePreservesBoth() {
        let store = PeerStore(url: dir.appendingPathComponent("peers.json"))
        let first = store.add(name: "studio", origin: "ws://studio:7677")
        let second = store.add(name: "laptop", origin: "ws://laptop:7677")
        XCTAssertEqual(Set(store.load().map(\.id)), Set([first.id, second.id]))
    }

    /// Removing one peer out of several leaves the others untouched.
    func testRemoveOnlyDropsTheMatchingPeer() {
        let store = PeerStore(url: dir.appendingPathComponent("peers.json"))
        let first = store.add(name: "studio", origin: "ws://studio:7677")
        let second = store.add(name: "laptop", origin: "ws://laptop:7677")
        store.remove(id: first.id)
        XCTAssertEqual(store.load(), [second])
    }
}
