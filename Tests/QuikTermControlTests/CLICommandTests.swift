import XCTest

@testable import QuikTermControl

final class CLICommandTests: XCTestCase {
    private func parsed(_ argv: [String]) throws -> CLIInvocation {
        try XCTUnwrap(try? CLICommand.parse(argv).get())
    }

    func testList() throws {
        let inv = try parsed(["list", "--json"])
        XCTAssertEqual(inv.request.cmd, "list")
        XCTAssertTrue(inv.json)
    }

    func testRunWithWaitAndTimeout() throws {
        let inv = try parsed(["run", "%2", "make test", "--wait", "--timeout", "60"])
        XCTAssertEqual(inv.request.cmd, "run")
        XCTAssertEqual(inv.request.args?.pane, "%2")
        XCTAssertEqual(inv.request.args?.text, "make test")
        XCTAssertEqual(inv.request.args?.wait, true)
        XCTAssertEqual(inv.request.args?.timeout, 60)
    }

    func testRunDefaultsToFocusedPane() throws {
        let inv = try parsed(["run", "echo hi"])
        XCTAssertNil(inv.request.args?.pane)
        XCTAssertEqual(inv.request.args?.text, "echo hi")
    }

    func testSplitDirectionAndName() throws {
        let inv = try parsed(["split", "%1", "down", "--name", "logs"])
        XCTAssertEqual(inv.request.args?.pane, "%1")
        XCTAssertEqual(inv.request.args?.direction, "down")
        XCTAssertEqual(inv.request.args?.name, "logs")
    }

    func testNewTabTitleAndCwd() throws {
        let inv = try parsed(["new-tab", "--title", "build", "--cwd", "/tmp"])
        XCTAssertEqual(inv.request.args?.title, "build")
        XCTAssertEqual(inv.request.args?.cwd, "/tmp")
    }

    func testReadHistory() throws {
        let inv = try parsed(["read", "%3", "--history", "200"])
        XCTAssertEqual(inv.request.args?.pane, "%3")
        XCTAssertEqual(inv.request.args?.history, 200)
    }

    func testFocusCloseNameTitlePing() throws {
        XCTAssertEqual(try parsed(["focus", "@2"]).request.args?.target, "@2")
        XCTAssertEqual(try parsed(["close", "%4"]).request.args?.target, "%4")
        let name = try parsed(["name", "%1", "api server"])
        XCTAssertEqual(name.request.args?.pane, "%1")
        XCTAssertEqual(name.request.args?.text, "api server")
        let nameFocused = try parsed(["name", "api server"])
        XCTAssertNil(nameFocused.request.args?.pane)
        XCTAssertEqual(nameFocused.request.args?.text, "api server")
        let title = try parsed(["title", "@1", "frontend"])
        XCTAssertEqual(title.request.args?.tab, "@1")
        XCTAssertEqual(title.request.args?.text, "frontend")
        XCTAssertEqual(try parsed(["ping"]).request.cmd, "ping")
    }

    func testErrors() {
        // Unknown command, bad direction, focus without target, title
        // without @tab, non-numeric timeout: all Result.failure with a
        // message mentioning usage.
        for argv in [[String]](arrayLiteral:
            ["bogus"], ["split", "%1", "sideways"], ["focus"],
            ["title", "frontend"], ["run", "ls", "--timeout", "soon"], []) {
            if case .success = CLICommand.parse(argv) {
                XCTFail("expected failure for \(argv)")
            }
        }
    }

    func testFocusCloseTitleAcceptBareNames() throws {
        XCTAssertEqual(try parsed(["focus", "logs"]).request.args?.target, "logs")
        XCTAssertEqual(try parsed(["close", "build/logs"]).request.args?.target, "build/logs")
        let title = try parsed(["title", "build", "new title"])
        XCTAssertEqual(title.request.args?.tab, "build")
        XCTAssertEqual(title.request.args?.text, "new title")
    }

    func testRunOnePositionalIsTheCommand() throws {
        let inv = try parsed(["run", "logs"])
        XCTAssertNil(inv.request.args?.pane)
        XCTAssertEqual(inv.request.args?.text, "logs")
    }

    func testRunTwoPositionalsFirstIsTheTarget() throws {
        let inv = try parsed(["run", "logs", "make test", "--wait"])
        XCTAssertEqual(inv.request.args?.pane, "logs")
        XCTAssertEqual(inv.request.args?.text, "make test")
        XCTAssertEqual(inv.request.args?.wait, true)
    }

    func testNameTwoPositionalsFirstIsTheTarget() throws {
        let inv = try parsed(["name", "logs", "api server"])
        XCTAssertEqual(inv.request.args?.pane, "logs")
        XCTAssertEqual(inv.request.args?.text, "api server")
    }

    func testSplitBareTargetBeforeDirection() throws {
        let inv = try parsed(["split", "logs", "right"])
        XCTAssertEqual(inv.request.args?.pane, "logs")
        XCTAssertEqual(inv.request.args?.direction, "right")
        XCTAssertNil(try parsed(["split", "down"]).request.args?.pane)
    }

    func testReadBareTarget() throws {
        XCTAssertEqual(try parsed(["read", "build/logs"]).request.args?.pane, "build/logs")
    }

    func testPanelActionsParseIntoText() throws {
        for action in ["show", "hide", "toggle", "status"] {
            let inv = try parsed(["panel", action])
            XCTAssertEqual(inv.request.cmd, "panel")
            XCTAssertEqual(inv.request.args?.text, action)
            // Not `target`: the router name-resolves that field, and there
            // is no pane called "show".
            XCTAssertNil(inv.request.args?.target)
        }
    }

    func testPanelRejectsMissingUnknownAndExtraActions() {
        // Asserted against `parse` directly rather than the XCTUnwrap-based
        // `parsed` helper, which records its own failure on a nil result.
        for argv in [["panel"], ["panel", "wobble"], ["panel", "show", "please"]] {
            switch CLICommand.parse(argv) {
            case .success: XCTFail("\(argv) should not parse")
            case .failure(let error):
                XCTAssertTrue(error.message.contains("panel"), error.message)
            }
        }
    }

    func testUsageListsPanel() {
        XCTAssertTrue(CLICommand.usage.contains("panel show|hide|toggle|status"))
    }

    func testBrowserOpenParsesTheURLIntoText() throws {
        let inv = try parsed(["browser", "https://example.com"])
        XCTAssertEqual(inv.request.cmd, "browser")
        XCTAssertEqual(inv.request.args?.text, "https://example.com")
        // Not `target`: the router name-resolves that field, and a URL is
        // not the name of a pane.
        XCTAssertNil(inv.request.args?.target)
    }

    func testBrowserURLFlagParsesToTheBrowserURLCommand() throws {
        let bare = try parsed(["browser", "--url"])
        XCTAssertEqual(bare.request.cmd, "browser-url")
        XCTAssertNil(bare.request.args?.target)
        let targeted = try parsed(["browser", "--url", "dash"])
        XCTAssertEqual(targeted.request.cmd, "browser-url")
        XCTAssertEqual(targeted.request.args?.target, "dash")
    }

    func testBrowserRejectsMissingURLAndExtraArguments() {
        for argv in [["browser"], ["browser", "https://a.example", "https://b.example"],
                     ["browser", "--url", "dash", "extra"]] {
            switch CLICommand.parse(argv) {
            case .success: XCTFail("\(argv) should not parse")
            case .failure(let error):
                XCTAssertTrue(error.message.contains("browser")
                              || error.message.contains("unexpected"), error.message)
            }
        }
    }

    func testUsageListsBrowser() {
        XCTAssertTrue(CLICommand.usage.contains("browser <url>"))
        XCTAssertTrue(CLICommand.usage.contains("browser --url [target]"))
    }
}
