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

    func testPreexistingTokenFilePermissionsEnforced() throws {
        // Pre-create token file with known contents and loose permissions
        let token = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        try Data(token.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: url.path)

        // Load token and verify it is returned unchanged and perms tightened
        let auth = RemoteAuth(tokenURL: url)
        let loaded = try auth.token()
        XCTAssertEqual(loaded, token)
        let perms = try FileManager.default
            .attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)
    }

    func testStaleEntriesDontCountTowardCooldown() throws {
        var clock = Date(timeIntervalSince1970: 1_000)
        let auth = RemoteAuth(tokenURL: url, now: { clock })
        let token = try auth.token()

        // Host "h1" gets 2 failures, then stale out
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        XCTAssertFalse(auth.verify("wrong", from: "h1"))
        clock = clock.addingTimeInterval(301)

        // Host "h2" gets 2 failures in the future
        XCTAssertFalse(auth.verify("wrong", from: "h2"))
        XCTAssertFalse(auth.verify("wrong", from: "h2"))

        // Now verify from "h1" with stale entry (should not be in table; no cooldown)
        XCTAssertTrue(auth.verify(token, from: "h1"))

        // But "h2" is still at 2 failures; one more trips cooldown
        XCTAssertFalse(auth.verify("wrong", from: "h2"))
        XCTAssertFalse(auth.verify(token, from: "h2"))
    }

    func testGlobalFailureLimiter() throws {
        var clock = Date(timeIntervalSince1970: 1_000)
        let auth = RemoteAuth(tokenURL: url, now: { clock })
        let token = try auth.token()

        // 5 hosts × 3 failures each = 15 total (at global limit)
        for i in 1...5 {
            let host = "host\(i)"
            XCTAssertFalse(auth.verify("wrong", from: host))
            XCTAssertFalse(auth.verify("wrong", from: host))
            XCTAssertFalse(auth.verify("wrong", from: host))
        }

        // 6th host with CORRECT token is rejected due to global limit
        XCTAssertFalse(auth.verify(token, from: "host6"))

        // After cooldown expires, correct token succeeds
        clock = clock.addingTimeInterval(301)
        XCTAssertTrue(auth.verify(token, from: "host6"))
    }

    func testConstantTimeComparison() throws {
        let auth = RemoteAuth(tokenURL: url)
        let token = try auth.token()

        // Wrong token of same length: fails
        let wrongSameLen = String(repeating: "0", count: 64)
        XCTAssertFalse(auth.verify(wrongSameLen, from: "h1"))

        // Wrong token of different length: fails
        XCTAssertFalse(auth.verify("wrong", from: "h1"))

        // Correct token: succeeds
        XCTAssertTrue(auth.verify(token, from: "h1"))
    }
}
