import XCTest
@testable import QuikTermCore

final class HTTPRequestTests: XCTestCase {
    func testParsesRequestLineAndHeaders() {
        let raw = Data("GET /ws?x=1 HTTP/1.1\r\nHost: mac:7677\r\nUpgrade: websocket\r\nSec-WebSocket-Key: abc\r\n\r\n".utf8)
        let req = HTTPRequest.parse(raw)
        XCTAssertEqual(req?.method, "GET")
        XCTAssertEqual(req?.path, "/ws")
        XCTAssertEqual(req?.headers["upgrade"], "websocket")
        XCTAssertEqual(req?.headers["sec-websocket-key"], "abc")
    }

    func testIncompleteReturnsNil() {
        XCTAssertNil(HTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)))
    }
}
