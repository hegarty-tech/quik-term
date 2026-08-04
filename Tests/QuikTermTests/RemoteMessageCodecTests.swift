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
            .attach(target: "%1", streamId: 3, cols: 80, rows: 24, gridPriority: false),
            // Priority takes a different path in both directions — encode
            // writes the field, a plain attach omits it entirely — so one
            // case cannot cover both.
            .attach(target: "%1", streamId: 3, cols: 80, rows: 24, gridPriority: true),
            .detach(streamId: 3),
            .resize(streamId: 0, cols: 120, rows: 40),
            .createTab(cwd: "/tmp"),
            .closeTab(target: "@1"),
            .split(streamId: 2, sideBySide: true),
            .paletteList,
            // Non-nil streamId: exercises `streamId.map(Int.init)` on encode
            // and the `raw.streamId != nil` guard on decode.
            .paletteRun(kind: "command", id: "cmd-1", streamId: 4, name: "Run"),
            // Nil streamId takes a different path in both encode (`.map`
            // short-circuits to nil) and decode (the guard is skipped
            // entirely) — one case cannot cover both.
            .paletteRun(kind: "action", id: nil, streamId: nil, name: nil),
            .fsList(path: "/tmp"),
            .fsCd(streamId: 1, path: "/tmp/sub"),
            .fsOpen(path: "/tmp/file.txt"),
            .rename(target: "%1", name: "build"),
            .setColor(target: "%1", color: "teal"),
            // Nil color takes a different path than a non-nil one on both
            // encode (the field is simply omitted) and decode (`raw.color`
            // stays nil) — one case cannot cover both.
            .setColor(target: "@1", color: nil),
            .setRatio(target: "%1", ratio: 0.4),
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

    func testServerHelloDecode() {
        let message = RemoteServerMessage.hello(version: 3, leaderKey: "ctrl-a",
                                                features: ["fs-read"])
        XCTAssertEqual(RemoteServerMessage.decode(message.encoded()), message)
    }

    func testServerPaletteDecode() {
        let payload = PalettePayload(
            commands: [PaletteEntryInfo(id: "c1", name: "Command", detail: "d")],
            savedTabs: [PaletteEntryInfo(id: "t1", name: "Tab", detail: "d2", color: "red")],
            actions: [PaletteEntryInfo(id: "a1", name: "Action", detail: "d3")])
        let message = RemoteServerMessage.palette(payload)
        XCTAssertEqual(RemoteServerMessage.decode(message.encoded()), message)
    }

    func testServerFsListingDecode() {
        let listing = FsListing(path: "/tmp", parent: "/",
                                entries: [FsEntry(name: "sub", dir: true),
                                          FsEntry(name: "file.txt", dir: false)])
        let message = RemoteServerMessage.fsListing(listing)
        XCTAssertEqual(RemoteServerMessage.decode(message.encoded()), message)
    }

    func testServerErrorDecode() {
        let message = RemoteServerMessage.error(code: "protocol", message: "bad frame")
        XCTAssertEqual(RemoteServerMessage.decode(message.encoded()), message)
    }
}
