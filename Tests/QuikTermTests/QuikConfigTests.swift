import XCTest
@testable import QuikTermCore

final class QuikConfigTests: XCTestCase {
    func testDefaults() {
        let c = QuikConfig.default
        XCTAssertEqual(c.edge, .top)
        XCTAssertEqual(c.hotkey, "ctrl+`")
        XCTAssertTrue(c.autoHide)
        XCTAssertEqual(c.screen, .main)
        XCTAssertEqual(c.animationDuration, 0.18, accuracy: 0.0001)
    }

    func testParseFull() throws {
        let toml = """
        edge = "right"
        hotkey = "cmd+shift+t"
        auto_hide = false
        screen = "mouse"
        animation_duration = 0.3
        """
        let c = try QuikConfig.parse(toml: toml)
        XCTAssertEqual(c.edge, .right)
        XCTAssertEqual(c.hotkey, "cmd+shift+t")
        XCTAssertFalse(c.autoHide)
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
        c.autoHide = false
        let reparsed = try QuikConfig.parse(toml: c.tomlString())
        XCTAssertEqual(reparsed, c)
    }
}
