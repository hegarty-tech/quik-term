import XCTest

@testable import QuikTermControl

final class ControlProtocolTests: XCTestCase {
    func testRequestDecodesFromWireLine() throws {
        let line = #"{"v":1,"cmd":"run","args":{"pane":"%2","text":"make test","wait":true,"timeout":30}}"#
        let req = try XCTUnwrap(ControlCodec.decodeRequest(line))
        XCTAssertEqual(req.v, 1)
        XCTAssertEqual(req.cmd, "run")
        XCTAssertEqual(req.args?.pane, "%2")
        XCTAssertEqual(req.args?.text, "make test")
        XCTAssertEqual(req.args?.wait, true)
        XCTAssertEqual(req.args?.timeout, 30)
    }

    func testMalformedLineDecodesToNil() {
        XCTAssertNil(ControlCodec.decodeRequest("not json"))
        XCTAssertNil(ControlCodec.decodeRequest(#"{"cmd":"list"}"#)) // missing v
    }

    func testResponseEncodesToSingleSortedLine() throws {
        let resp = ControlResponse(
            ok: false, code: ControlErrorCode.notFound.rawValue,
            error: "no pane %9", data: nil)
        let line = ControlCodec.encode(resp)
        XCTAssertFalse(line.contains("\n"))
        XCTAssertEqual(line, #"{"code":"not_found","error":"no pane %9","ok":false}"#)
    }

    func testEncodeRequestLineRoundTripsThroughDecodeRequest() throws {
        let request = ControlRequest(
            v: 1, cmd: "run",
            args: ControlArgs(pane: "%2", text: "make test", wait: true, timeout: 30))
        let line = ControlCodec.encodeRequestLine(request)
        XCTAssertFalse(line.contains("\n"))
        let decoded = try XCTUnwrap(ControlCodec.decodeRequest(line))
        XCTAssertEqual(decoded, request)
    }

    func testResponseRoundTripsData() throws {
        let data = ControlData(
            version: nil,
            tabs: [TabInfo(id: "@1", position: 1, title: "work", active: true,
                           panes: [PaneInfo(id: "%1", name: nil, pwd: "/tmp",
                                            busy: false, focused: true,
                                            width: 800, height: 600)])],
            tab: nil, pane: nil, text: nil)
        let line = ControlCodec.encode(ControlResponse(ok: true, code: nil, error: nil, data: data))
        let decoded = try JSONDecoder().decode(ControlResponse.self, from: Data(line.utf8))
        XCTAssertEqual(decoded.data?.tabs?.first?.panes.first?.id, "%1")
    }

    func testAmbiguousResponseEncodesCandidates() {
        var resp = ControlResponse.failure(.ambiguous, "\"logs\" is ambiguous — matches:")
        resp.data = ControlData(candidates: [
            CandidateInfo(id: "%3", kind: "pane", tab: "build", name: "logs")
        ])
        let line = ControlCodec.encode(resp)
        XCTAssertTrue(line.contains(#""code":"ambiguous""#), line)
        XCTAssertTrue(
            line.contains(#""candidates":[{"id":"%3","kind":"pane","name":"logs","tab":"build"}]"#),
            line)
    }

    func testCandidatesRoundTrip() throws {
        let original = ControlResponse(
            ok: false, code: "ambiguous", error: "ambiguous",
            data: ControlData(candidates: [
                CandidateInfo(id: "%3", kind: "pane", tab: "build", name: "logs"),
                CandidateInfo(id: "@2", kind: "tab", tab: nil, name: "logs"),
            ]))
        let line = ControlCodec.encode(original)
        let decoded = try JSONDecoder().decode(ControlResponse.self, from: Data(line.utf8))
        XCTAssertEqual(decoded, original)
    }
}
