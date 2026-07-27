import XCTest
@testable import QuikTermCore

final class QuikConfigTests: XCTestCase {
    func testDefaults() {
        let c = QuikConfig.default
        XCTAssertEqual(c.edge, .top)
        XCTAssertEqual(c.hotkey, "ctrl+`")
        XCTAssertEqual(c.screen, .main)
        XCTAssertEqual(c.animationDuration, 0.18, accuracy: 0.0001)
    }

    func testParseFull() throws {
        let toml = """
        edge = "right"
        hotkey = "cmd+shift+t"
        screen = "mouse"
        animation_duration = 0.3
        """
        let c = try QuikConfig.parse(toml: toml)
        XCTAssertEqual(c.edge, .right)
        XCTAssertEqual(c.hotkey, "cmd+shift+t")
        XCTAssertEqual(c.screen, .mouse)
        XCTAssertEqual(c.animationDuration, 0.3, accuracy: 0.0001)
    }

    func testParsePartialKeepsDefaults() throws {
        let c = try QuikConfig.parse(toml: "edge = \"bottom\"")
        XCTAssertEqual(c.edge, .bottom)
        XCTAssertEqual(c.hotkey, QuikConfig.default.hotkey)
    }

    func testParseInvalidEdgeThrows() {
        XCTAssertThrowsError(try QuikConfig.parse(toml: "edge = \"diagonal\""))
    }

    func testParseMalformedTomlThrows() {
        XCTAssertThrowsError(try QuikConfig.parse(toml: "edge = ["))
    }

    func testLoadMissingFileReturnsDefaultsNoError() {
        let url = URL(fileURLWithPath: "/nonexistent/quikterm/config.toml")
        let result = QuikConfig.load(from: url)
        XCTAssertEqual(result.config, .default)
        XCTAssertNil(result.error)
    }

    func testLoadBadFileReturnsDefaultsWithError() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("config.toml")
        try "edge = \"diagonal\"".write(to: url, atomically: true, encoding: .utf8)
        let result = QuikConfig.load(from: url)
        XCTAssertEqual(result.config, .default)
        XCTAssertNotNil(result.error)
    }

    func testTomlRoundTrip() throws {
        var c = QuikConfig.default
        c.edge = .left
        let reparsed = try QuikConfig.parse(toml: c.tomlString())
        XCTAssertEqual(reparsed, c)
    }

    func testAlwaysOnTopParsesAndRoundTrips() throws {
        XCTAssertTrue(QuikConfig.default.alwaysOnTop)
        let parsed = try QuikConfig.parse(toml: "always_on_top = false")
        XCTAssertFalse(parsed.alwaysOnTop)
        XCTAssertEqual(try QuikConfig.parse(toml: parsed.tomlString()), parsed)
    }

    func testShowInDockParsesAndRoundTrips() throws {
        XCTAssertFalse(QuikConfig.default.showInDock)
        let parsed = try QuikConfig.parse(toml: "show_in_dock = true")
        XCTAssertTrue(parsed.showInDock)
        XCTAssertEqual(try QuikConfig.parse(toml: parsed.tomlString()), parsed)
    }

    func testConfirmQuitParsesAndRoundTrips() throws {
        XCTAssertTrue(QuikConfig.default.confirmQuit)
        let parsed = try QuikConfig.parse(toml: "confirm_quit = false")
        XCTAssertFalse(parsed.confirmQuit)
        XCTAssertEqual(try QuikConfig.parse(toml: parsed.tomlString()), parsed)
    }

    func testPanelLevelFollowsAlwaysOnTop() {
        var config = QuikConfig.default
        let onTop = PanelController(config: config, thickness: (450, 650))
        XCTAssertEqual(onTop.panel.level, .floating)
        XCTAssertTrue(onTop.panel.isFloatingPanel)

        config.alwaysOnTop = false
        let normal = PanelController(config: config, thickness: (450, 650))
        XCTAssertEqual(normal.panel.level, .normal)
        XCTAssertFalse(normal.panel.isFloatingPanel)

        // Reload path: apply() re-levels an existing panel.
        normal.apply(config: QuikConfig.default)
        XCTAssertEqual(normal.panel.level, .floating)
    }

    func testGhosttyConfigPrefersAppSupportWhenPresent() {
        let url = QuikConfig.ghosttyConfigURL(
            environment: [:], fileExists: { _ in true })
        XCTAssertTrue(url.path.hasSuffix(
            "Application Support/com.mitchellh.ghostty/config"))
    }

    func testGhosttyConfigUsesXDGConfigHome() {
        let url = QuikConfig.ghosttyConfigURL(
            environment: ["XDG_CONFIG_HOME": "/tmp/xdg"],
            fileExists: { _ in false })
        XCTAssertEqual(url.path, "/tmp/xdg/ghostty/config")
    }

    func testGhosttyConfigDefaultsToDotConfig() {
        let url = QuikConfig.ghosttyConfigURL(
            environment: [:], fileExists: { _ in false })
        XCTAssertEqual(
            url.path,
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/ghostty/config").path)
    }

    func testRemoteDefaultsOff() throws {
        let c = try QuikConfig.parse(toml: "")
        XCTAssertFalse(c.remote.enabled)
        XCTAssertEqual(c.remote.bind, "127.0.0.1")
        XCTAssertEqual(c.remote.port, 7677)
    }

    func testRemoteTable() throws {
        let c = try QuikConfig.parse(toml: """
            [remote]
            enabled = true
            bind = "100.64.0.5"
            port = 9000
            """)
        XCTAssertTrue(c.remote.enabled)
        XCTAssertEqual(c.remote.bind, "100.64.0.5")
        XCTAssertEqual(c.remote.port, 9000)
    }

    func testRemoteBadPortRejected() {
        XCTAssertThrowsError(try QuikConfig.parse(toml: "[remote]\nport = 70000"))
    }

    func testRemoteDefaultNotInTomlString() {
        XCTAssertFalse(QuikConfig.default.tomlString().contains("[remote]"))
    }

    func testRemoteModifiedRoundTrips() throws {
        var modified = QuikConfig.default
        modified.remote.enabled = true
        modified.remote.bind = "192.168.1.1"
        modified.remote.port = 8888
        let reparsed = try QuikConfig.parse(toml: modified.tomlString())
        XCTAssertEqual(reparsed.remote, modified.remote)
    }
}
