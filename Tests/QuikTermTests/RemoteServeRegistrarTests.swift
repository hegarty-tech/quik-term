import XCTest
@testable import QuikTermCore

final class RemoteServeRegistrarTests: XCTestCase {
    private func status(_ hostPort: String, proxyPort: Int, path: String = "/") -> Data {
        Data("""
        {"Web": {"\(hostPort)": {"Handlers": {"\(path)": {"Proxy": "http://127.0.0.1:\(proxyPort)"}}}}}
        """.utf8)
    }

    func testNothingToDoWhenAlreadyServedOnTheWantedPort() {
        let s = status("mac-studio.tail07292f.ts.net:8443", proxyPort: 7677)
        XCTAssertFalse(RemoteServeRegistrar.needsRegistering(s, port: 7677, servePort: 8443))
    }

    func testRegistersWhenAnotherAppOwnsTheRoot() {
        // Exactly what happened across a reboot: something else took 443.
        let s = status("mac-studio.tail07292f.ts.net:443", proxyPort: 3773)
        XCTAssertTrue(RemoteServeRegistrar.needsRegistering(s, port: 7677, servePort: 8443))
    }

    func testRegistersWhenOurMappingIsOnAStalePort() {
        // A mapping for us, but left on the port a previous config used.
        let s = status("mac-studio.tail07292f.ts.net:443", proxyPort: 7677)
        XCTAssertTrue(RemoteServeRegistrar.needsRegistering(s, port: 7677, servePort: 8443))
    }

    func testRegistersWhenOnlyASubpathServesUs() {
        // The client loads its modules from the root, so a subpath mount is
        // not a usable mapping.
        let s = status("mac-studio.tail07292f.ts.net:8443", proxyPort: 7677, path: "/term")
        XCTAssertTrue(RemoteServeRegistrar.needsRegistering(s, port: 7677, servePort: 8443))
    }

    func testUnparseableStatusErrsTowardsRegistering() {
        // `serve` is idempotent, so acting beats leaving the URL dead.
        XCTAssertTrue(RemoteServeRegistrar.needsRegistering(Data("{}".utf8), port: 7677, servePort: 8443))
        XCTAssertTrue(RemoteServeRegistrar.needsRegistering(Data("nonsense".utf8), port: 7677, servePort: 8443))
    }

    // MARK: - ensure()

    func testDisabledWhenNoServePortConfigured() {
        var calls = 0
        let outcome = RemoteServeRegistrar.ensure(port: 7677, servePort: 0) { _, _ in
            calls += 1; return nil
        }
        XCTAssertEqual(outcome, .disabled)
        XCTAssertEqual(calls, 0, "must not shell out when unconfigured")
    }

    func testRegistersOnceWhenTheMappingIsMissing() {
        var commands: [[String]] = []
        let outcome = RemoteServeRegistrar.ensure(port: 7677, servePort: 8443) { _, args in
            commands.append(args)
            return args.contains("status")
                ? self.status("mac-studio.tail07292f.ts.net:443", proxyPort: 3773)
                : Data()
        }
        // Skipped entirely on a machine with no tailscale CLI.
        if outcome == .noCLI { return }
        XCTAssertEqual(outcome, .registered)
        XCTAssertEqual(commands.last,
                       ["serve", "--bg", "--https=8443", "http://127.0.0.1:7677"])
    }

    func testDoesNotReRegisterWhenAlreadyCorrect() {
        var commands: [[String]] = []
        let outcome = RemoteServeRegistrar.ensure(port: 7677, servePort: 8443) { _, args in
            commands.append(args)
            return self.status("mac-studio.tail07292f.ts.net:8443", proxyPort: 7677)
        }
        if outcome == .noCLI { return }
        XCTAssertEqual(outcome, .alreadyServed)
        XCTAssertEqual(commands.count, 1, "status only; no mutation")
    }
}
