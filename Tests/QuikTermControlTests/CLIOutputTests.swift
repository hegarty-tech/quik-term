import XCTest

@testable import QuikTermControl

final class CLIOutputTests: XCTestCase {
    func testJSONModePassesRawLineThrough() {
        let resp = ControlResponse(ok: true, data: ControlData(version: "1.0.8"))
        let raw = ControlCodec.encode(resp)
        let out = CLIOutput.render(resp, rawLine: raw, json: true)
        XCTAssertEqual(out.text, raw)
        XCTAssertEqual(out.exitCode, 0)
    }

    func testErrorRendersToCodeAndMessage() {
        let resp = ControlResponse.failure(.notFound, "no pane %9")
        let out = CLIOutput.render(resp, rawLine: "", json: false)
        XCTAssertEqual(out.text, "error (not_found): no pane %9")
        XCTAssertEqual(out.exitCode, 1)
    }

    func testWaitTimeoutExitsTwoButStillPrintsScreen() {
        let resp = ControlResponse(
            ok: false, code: ControlErrorCode.waitTimeout.rawValue,
            error: "still running after 30s",
            data: ControlData(text: "compiling..."))
        let out = CLIOutput.render(resp, rawLine: "", json: false)
        XCTAssertEqual(out.exitCode, 2)
        XCTAssertTrue(out.text.contains("compiling..."))
        XCTAssertTrue(out.text.contains("wait_timeout"))
    }

    func testListRendersTree() {
        let resp = ControlResponse(ok: true, data: ControlData(tabs: [
            TabInfo(id: "@1", position: 1, title: "work", active: true, panes: [
                PaneInfo(id: "%1", name: "api", pwd: "/srv", busy: true,
                         focused: true, width: 800, height: 300),
                PaneInfo(id: "%2", name: nil, pwd: "/tmp", busy: false,
                         focused: false, width: 800, height: 300),
            ]),
        ]))
        let out = CLIOutput.render(resp, rawLine: "", json: false)
        XCTAssertEqual(out.text, """
        @1* work
          %1* api  /srv  busy
          %2   /tmp
        """)
        XCTAssertEqual(out.exitCode, 0)
    }

    func testScalarPayloads() {
        let created = ControlResponse(ok: true, data: ControlData(tab: "@2", pane: "%5"))
        XCTAssertEqual(CLIOutput.render(created, rawLine: "", json: false).text, "@2 %5")
        let text = ControlResponse(ok: true, data: ControlData(text: "hello\nworld"))
        XCTAssertEqual(CLIOutput.render(text, rawLine: "", json: false).text, "hello\nworld")
        let pong = ControlResponse(ok: true, data: ControlData(version: "1.0.8"))
        XCTAssertEqual(CLIOutput.render(pong, rawLine: "", json: false).text, "QuikTerm 1.0.8")
        let bare = ControlResponse(ok: true)
        XCTAssertEqual(CLIOutput.render(bare, rawLine: "", json: false).text, "ok")
    }

    func testAmbiguousRendersCandidateListAndExits1() {
        var resp = ControlResponse.failure(.ambiguous, "\"logs\" is ambiguous — matches:")
        resp.data = ControlData(candidates: [
            CandidateInfo(id: "%3", kind: "pane", tab: "build", name: "logs"),
            CandidateInfo(id: "%7", kind: "pane", tab: "deploy", name: "logs"),
            CandidateInfo(id: "@2", kind: "tab", tab: nil, name: "logs"),
        ])
        let (text, code) = CLIOutput.render(resp, rawLine: "raw", json: false)
        XCTAssertEqual(code, 1)
        XCTAssertEqual(text, """
        error (ambiguous): "logs" is ambiguous — matches:
          %3  build/logs
          %7  deploy/logs
          @2  logs
        """)
    }

    func testBrowserURLRendersOnItsOwnLine() {
        let resp = ControlResponse(ok: true, data: ControlData(url: "https://example.com/docs"))
        let (text, code) = CLIOutput.render(resp, rawLine: "raw", json: false)
        XCTAssertEqual(code, 0)
        XCTAssertEqual(text, "https://example.com/docs")
    }

    func testPanelVisibilityRendersAsShownOrHidden() {
        for (visible, expected) in [(true, "shown"), (false, "hidden")] {
            let resp = ControlResponse(ok: true, data: ControlData(visible: visible))
            let (text, code) = CLIOutput.render(resp, rawLine: "raw", json: false)
            XCTAssertEqual(code, 0)
            XCTAssertEqual(text, expected)
        }
    }
}
