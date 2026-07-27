import XCTest
@testable import QuikTermCore

final class RemoteAuthTests: XCTestCase {
    private var url: URL!
    override func setUp() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: url) }

    func testGeneratesStableTokenWithTightPermissions() throws {
        let auth = RemoteAuth(tokenURL: url)
        let token = try auth.token()
        XCTAssertEqual(token.count, 64) // 32 random bytes, hex
        XCTAssertEqual(try RemoteAuth(tokenURL: url).token(), token) // persisted
        let perms = try FileManager.default
            .attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)
    }

    func testVerifyAndCooldown() throws {
        var clock = Date(timeIntervalSince1970: 1_000)
        let auth = RemoteAuth(tokenURL: url, now: { clock })
        let token = try auth.token()
        XCTAssertTrue(auth.verify(token, from: "h1"))
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        // Third failure trips the cooldown: even the right token fails…
        XCTAssertFalse(auth.verify(token, from: "h1"))
        // …other hosts are unaffected…
        XCTAssertTrue(auth.verify(token, from: "h2"))
        // …and the cooldown expires.
        clock = clock.addingTimeInterval(301)
        XCTAssertTrue(auth.verify(token, from: "h1"))
    }

    func testSuccessResetsFailureCount() throws {
        let auth = RemoteAuth(tokenURL: url)
        let token = try auth.token()
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        XCTAssertTrue(auth.verify(token, from: "h1"))
        XCTAssertFalse(auth.verify("wrong", from: "h1")) // count restarted at 1
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        XCTAssertTrue(auth.verify(token, from: "h1"))    // still not tripped
    }
}
