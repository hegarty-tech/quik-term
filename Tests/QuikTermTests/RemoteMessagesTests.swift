import XCTest
import QuikTermControl
@testable import QuikTermCore

final class RemoteMessagesTests: XCTestCase {
    func testDecodeClientMessages() {
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"auth","token":"t"}"#),
                       .auth(token: "t"))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"list"}"#), .list)
        XCTAssertEqual(
            RemoteClientMessage.decode(
                #"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#),
            .attach(target: "%1", streamId: 0, cols: 80, rows: 24, gridPriority: false))
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"attach","streamId":3,"cols":80,"rows":24}"#),
            .attach(target: nil, streamId: 3, cols: 80, rows: 24, gridPriority: false))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"detach","streamId":2}"#),
                       .detach(streamId: 2))
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"resize","streamId":1,"cols":100,"rows":30}"#),
            .resize(streamId: 1, cols: 100, rows: 30))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"create-tab"}"#),
                       .createTab(cwd: nil))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"close-tab","target":"@2"}"#),
                       .closeTab(target: "@2"))
        XCTAssertNil(RemoteClientMessage.decode("not json"))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"launch-missiles"}"#))
    }

    /// Stream ids are per-connection and capped at 16 (`0...15`). An
    /// out-of-range or missing id must decode to nil — never trap on the
    /// `UInt8` conversion — so the caller can answer with
    /// `error{code:"protocol"}` and close.
    func testStreamIdsAreValidatedAtDecode() {
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"attach","streamId":15,"cols":80,"rows":24}"#),
            .attach(target: nil, streamId: 15, cols: 80, rows: 24, gridPriority: false))
        XCTAssertNil(
            RemoteClientMessage.decode(#"{"type":"attach","streamId":16,"cols":80,"rows":24}"#))
        XCTAssertNil(
            RemoteClientMessage.decode(#"{"type":"attach","streamId":999,"cols":80,"rows":24}"#))
        XCTAssertNil(
            RemoteClientMessage.decode(#"{"type":"attach","streamId":-1,"cols":80,"rows":24}"#))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"attach","cols":80,"rows":24}"#))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"detach"}"#))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"detach","streamId":16}"#))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"resize","cols":10,"rows":10}"#))
        XCTAssertNil(
            RemoteClientMessage.decode(#"{"type":"resize","streamId":16,"cols":10,"rows":10}"#))
    }

    /// Grid dimensions come from an authenticated but remote peer and end up
    /// in `TIOCSWINSZ`; 0x0 and 65535x65535 are both nonsense to ask a
    /// terminal for.
    func testGridDimensionsClampedAtDecode() {
        XCTAssertEqual(
            RemoteClientMessage.decode(
                #"{"type":"attach","target":"%1","streamId":0,"cols":0,"rows":0}"#),
            .attach(target: "%1", streamId: 0, cols: 1, rows: 1, gridPriority: false))
        XCTAssertEqual(
            RemoteClientMessage.decode(
                #"{"type":"resize","streamId":0,"cols":65535,"rows":65535}"#),
            .resize(streamId: 0, cols: 1000, rows: 1000))
        // In-range values pass through untouched.
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"resize","streamId":0,"cols":1000,"rows":1}"#),
            .resize(streamId: 0, cols: 1000, rows: 1))
    }

    func testDecodePaletteMessages() {
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"palette-list"}"#), .paletteList)
        XCTAssertEqual(
            RemoteClientMessage.decode(
                #"{"type":"palette-run","kind":"command","id":"c1","streamId":2}"#),
            .paletteRun(kind: "command", id: "c1", streamId: 2, name: nil))
        XCTAssertEqual(
            RemoteClientMessage.decode(
                #"{"type":"palette-run","kind":"save-tab","name":"work"}"#),
            .paletteRun(kind: "save-tab", id: nil, streamId: nil, name: "work"))
        // `kind` is mandatory; a present-but-out-of-range streamId is still
        // a protocol violation even though the field itself is optional.
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"palette-run","id":"c1"}"#))
        XCTAssertNil(
            RemoteClientMessage.decode(
                #"{"type":"palette-run","kind":"command","id":"c1","streamId":16}"#))
    }

    func testDecodeFilesystemMessages() {
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"fs-list"}"#), .fsList(path: nil))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"fs-list","path":"/tmp"}"#),
                       .fsList(path: "/tmp"))
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"fs-cd","streamId":4,"path":"/tmp"}"#),
            .fsCd(streamId: 4, path: "/tmp"))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"fs-cd","path":"/tmp"}"#))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"fs-cd","streamId":4}"#))
        XCTAssertEqual(RemoteClientMessage.decode(#"{"type":"fs-open","path":"/tmp/a.txt"}"#),
                       .fsOpen(path: "/tmp/a.txt"))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"fs-open"}"#))
    }

    /// `split` mirrors the desktop's cmd+d / cmd+shift+d: both `streamId`
    /// and `sideBySide` are mandatory, and — like every other stream-naming
    /// message — an out-of-range `streamId` fails to decode at all.
    func testDecodeSplitMessage() {
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"split","streamId":2,"sideBySide":true}"#),
            .split(streamId: 2, sideBySide: true))
        XCTAssertEqual(
            RemoteClientMessage.decode(#"{"type":"split","streamId":0,"sideBySide":false}"#),
            .split(streamId: 0, sideBySide: false))
        // Missing `sideBySide`.
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"split","streamId":2}"#))
        // Missing `streamId`.
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"split","sideBySide":true}"#))
        // Out-of-range `streamId`.
        XCTAssertNil(
            RemoteClientMessage.decode(#"{"type":"split","streamId":16,"sideBySide":true}"#))
    }

    func testEncodeServerMessages() {
        // No features: byte-identical to every build before the feature list
        // existed, which is what makes adding it additive.
        XCTAssertEqual(
            RemoteServerMessage.hello(version: 2, leaderKey: "ctrl+b", features: []).encoded(),
            #"{"leaderKey":"ctrl+b","type":"hello","version":2}"#)
        XCTAssertEqual(
            RemoteServerMessage.hello(version: 2, leaderKey: "ctrl+b",
                                      features: ["fs-read"]).encoded(),
            #"{"features":["fs-read"],"leaderKey":"ctrl+b","type":"hello","version":2}"#)
        XCTAssertEqual(RemoteServerMessage.authed.encoded(), #"{"type":"authed"}"#)
        XCTAssertEqual(RemoteServerMessage.attached(target: "%1", streamId: 3).encoded(),
                       #"{"streamId":3,"target":"%1","type":"attached"}"#)
        XCTAssertEqual(RemoteServerMessage.exited(streamId: 7).encoded(),
                       #"{"streamId":7,"type":"exited"}"#)
        XCTAssertEqual(
            RemoteServerMessage.error(code: "auth", message: "nope").encoded(),
            #"{"code":"auth","message":"nope","type":"error"}"#)
        let tabs = [TabInfo(id: "@1", position: 1, title: "work", active: true,
                            panes: [PaneInfo(id: "%1", name: nil, pwd: "/tmp",
                                             busy: false, focused: true,
                                             width: 800, height: 600)])]
        let encoded = RemoteServerMessage.sessions(tabs, edge: "left").encoded()
        XCTAssertTrue(encoded.contains(#""type":"sessions""#))
        XCTAssertTrue(encoded.contains(#""id":"%1""#))
        XCTAssertTrue(encoded.contains(#""edge":"left""#))
        // Optional, and omitted rather than sent as null when unknown.
        XCTAssertFalse(RemoteServerMessage.sessions(tabs, edge: nil).encoded()
            .contains("edge"))
    }

    /// Palette and fs payloads are flat on the message, matching every other
    /// server message (`attached {target, streamId}` etc.), so the client
    /// never has to unwrap a nested envelope.
    func testEncodePalettePayload() {
        let payload = PalettePayload(
            commands: [PaletteEntryInfo(id: "c1", name: "Build", detail: "make", color: nil)],
            savedTabs: [PaletteEntryInfo(id: "s1", name: "work", detail: "3 panes",
                                         color: "blue")],
            actions: [PaletteEntryInfo(id: "reload-config", name: "Reload Config",
                                       detail: "", color: nil)])
        XCTAssertEqual(
            RemoteServerMessage.palette(payload).encoded(),
            #"{"actions":[{"detail":"","id":"reload-config","name":"Reload Config"}],"# +
            #""commands":[{"detail":"make","id":"c1","name":"Build"}],"# +
            #""savedTabs":[{"color":"blue","detail":"3 panes","id":"s1","name":"work"}],"# +
            #""type":"palette"}"#)
    }

    func testEncodeFsListing() {
        let listing = FsListing(path: "/tmp/x", parent: "/tmp",
                                entries: [FsEntry(name: "sub", dir: true),
                                          FsEntry(name: "a.txt", dir: false)])
        XCTAssertEqual(
            RemoteServerMessage.fsListing(listing).encoded(),
            #"{"entries":[{"dir":true,"name":"sub"},{"dir":false,"name":"a.txt"}],"# +
            #""parent":"/tmp","path":"/tmp/x","type":"fs-listing"}"#)

        // A root listing has no parent, and the key is simply absent.
        let root = FsListing(path: "/", parent: nil, entries: [])
        XCTAssertEqual(RemoteServerMessage.fsListing(root).encoded(),
                       #"{"entries":[],"path":"/","type":"fs-listing"}"#)
    }
}
