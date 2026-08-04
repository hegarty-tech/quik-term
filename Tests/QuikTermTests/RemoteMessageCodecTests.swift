import XCTest
import QuikTermControl
@testable import QuikTermCore

final class RemoteMessageCodecTests: XCTestCase {
    /// Every client message must survive encode → decode unchanged, so the
    /// peer client and the browser client can never drift apart.
    func testClientMessagesRoundTrip() {
        let cases: [RemoteClientMessage] = [
            .auth(token: "abc"),
            .list,
            .attach(target: "%1", streamId: 3, cols: 80, rows: 24),
            .detach(streamId: 3),
            .resize(streamId: 0, cols: 120, rows: 40),
            .createTab(cwd: "/tmp"),
            .closeTab(target: "@1"),
            .split(streamId: 2, sideBySide: true),
        ]
        for message in cases {
            XCTAssertEqual(RemoteClientMessage.decode(message.encoded()), message,
                           "round trip failed for \(message)")
        }
    }

    func testServerMessagesDecode() {
        let tabs = [TabInfo(id: "@1", position: 1, title: "t", active: true,
                            panes: [PaneInfo(id: "%1", name: nil, pwd: nil,
                                             busy: false, focused: true,
                                             width: 80, height: 24)])]
        let encoded = RemoteServerMessage.sessions(tabs, edge: "top").encoded()
        guard case .sessions(let decoded, let edge)? =
                RemoteServerMessage.decode(encoded) else {
            return XCTFail("sessions did not decode")
        }
        XCTAssertEqual(decoded, tabs)
        XCTAssertEqual(edge, "top")
    }

    func testServerAttachedAndExitedDecode() {
        guard case .attached(let target, let streamId)? = RemoteServerMessage
            .decode(RemoteServerMessage.attached(target: "%2", streamId: 5).encoded())
        else { return XCTFail("attached did not decode") }
        XCTAssertEqual(target, "%2")
        XCTAssertEqual(streamId, 5)

        guard case .exited(let exitedStream)? = RemoteServerMessage
            .decode(RemoteServerMessage.exited(streamId: 5).encoded())
        else { return XCTFail("exited did not decode") }
        XCTAssertEqual(exitedStream, 5)
    }

    /// An unknown type is nil, not a crash — a newer peer may send messages
    /// this build has never heard of.
    func testUnknownServerTypeIsNil() {
        XCTAssertNil(RemoteServerMessage.decode(#"{"type":"from-the-future"}"#))
    }
}
