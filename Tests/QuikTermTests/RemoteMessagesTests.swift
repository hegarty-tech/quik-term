import XCTest
import QuikTermControl
@testable import QuikTermCore

final class RemoteMessagesTests: XCTestCase {
    func testDecodeClientMessages() {
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"auth","token":"t"}"#),
                       .auth(token: "t"))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"list"}"#), .list)
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"attach","target":"%1","cols":80,"rows":24}"#),
            .attach(target: "%1", cols: 80, rows: 24))
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"attach","cols":80,"rows":24}"#),
            .attach(target: nil, cols: 80, rows: 24))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"detach"}"#), .detach)
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"resize","cols":100,"rows":30}"#),
                       .resize(cols: 100, rows: 30))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"create-tab"}"#),
                       .createTab(cwd: nil))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"close-tab","target":"@2"}"#),
                       .closeTab(target: "@2"))
        XCTAssertNil(RemoteClientMessage.decode("not json"))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"launch-missiles"}"#))
    }

    /// Grid dimensions come from an authenticated but remote peer and end up
    /// in `TIOCSWINSZ`; 0x0 and 65535x65535 are both nonsense to ask a
    /// terminal for.
    func testGridDimensionsClampedAtDecode() {
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"attach","target":"%1","cols":0,"rows":0}"#),
            .attach(target: "%1", cols: 1, rows: 1))
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"resize","cols":65535,"rows":65535}"#),
            .resize(cols: 1000, rows: 1000))
        // In-range values pass through untouched.
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"resize","cols":1000,"rows":1}"#),
                       .resize(cols: 1000, rows: 1))
    }

    func testEncodeServerMessages() {
        XCTAssertEqual(RemoteServerMessage.hello(version: 1).encoded(),
                       #"{"type":"hello","version":1}"#)
        XCTAssertEqual(RemoteServerMessage.authed.encoded(), #"{"type":"authed"}"#)
        XCTAssertEqual(RemoteServerMessage.attached(target: "%1").encoded(),
                       #"{"target":"%1","type":"attached"}"#)
        XCTAssertEqual(
            RemoteServerMessage.error(code: "auth", message: "nope").encoded(),
            #"{"code":"auth","message":"nope","type":"error"}"#)
        let tabs = [TabInfo(id: "@1", position: 1, title: "work", active: true,
                            panes: [PaneInfo(id: "%1", name: nil, pwd: "/tmp",
                                             busy: false, focused: true,
                                             width: 800, height: 600)])]
        let encoded = RemoteServerMessage.sessions(tabs).encoded()
        XCTAssertTrue(encoded.contains(#""type":"sessions""#))
        XCTAssertTrue(encoded.contains(#""id":"%1""#))
    }
}
