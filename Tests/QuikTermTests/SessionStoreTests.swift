import XCTest
@testable import QuikTermCore

final class SessionStoreTests: XCTestCase {
    func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("session.json")
    }

    func testLoadMissingReturnsDefault() {
        let store = SessionStore(url: tempURL())
        XCTAssertEqual(store.load(), .default)
    }

    func testSaveNowThenLoadRoundTrips() {
        let store = SessionStore(url: tempURL())
        var state = SessionState.default
        state.tabs = [TabSession(cwd: "/tmp"), TabSession(cwd: "/usr")]
        state.activeTabIndex = 1
        state.horizontalThickness = 333
        store.saveNow(state)
        XCTAssertEqual(store.load(), state)
    }

    func testTabColorRoundTrips() {
        let store = SessionStore(url: tempURL())
        var state = SessionState.default
        state.tabs = [TabSession(cwd: "/tmp", color: "blue"), TabSession(cwd: "/usr")]
        store.saveNow(state)
        XCTAssertEqual(store.load(), state)
    }

    func testSplitLayoutRoundTrips() {
        let layout = PaneLayoutSession.split(
            sideBySide: true, ratio: 0.3,
            first: .leaf(cwd: "/tmp", command: "vim notes.txt", zoom: 2,
                        title: nil, color: nil),
            second: .split(sideBySide: false, ratio: 0.5,
                           first: .leaf(cwd: "/usr", command: nil, zoom: -1,
                                       title: nil, color: nil),
                           second: .leaf(cwd: "/", command: nil, zoom: nil,
                                        title: nil, color: nil)))
        var state = SessionState.default
        state.tabs = [TabSession(cwd: "/tmp", layout: layout)]
        let store = SessionStore(url: tempURL())
        store.saveNow(state)
        XCTAssertEqual(store.load(), state)
        XCTAssertEqual(layout.leafCommands, ["vim notes.txt", nil, nil])
        XCTAssertTrue(layout.hasCommand)
        XCTAssertEqual(layout.leafZooms, [2, -1, 0])
        XCTAssertTrue(layout.hasZoom)
    }

    func testLoadSessionWithoutColorField() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = """
        {"tabs":[{"cwd":"/tmp"}],"activeTabIndex":0,
         "horizontalThickness":450,"verticalThickness":650}
        """
        try old.write(to: url, atomically: true, encoding: .utf8)
        let state = SessionStore(url: url).load()
        XCTAssertEqual(state.tabs, [TabSession(cwd: "/tmp")])
        XCTAssertNil(state.tabs[0].color)
    }

    func testLoadCorruptReturnsDefault() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "not json".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(SessionStore(url: url).load(), .default)
    }

    func testScheduleSaveDebounces() {
        let store = SessionStore(url: tempURL(), debounceInterval: 0.1)
        var state = SessionState.default
        state.tabs = [TabSession(cwd: "/tmp")]
        store.scheduleSave(state)
        state.tabs.append(TabSession(cwd: "/usr"))
        store.scheduleSave(state)
        // Not yet written. Safe to assert synchronously: the debounce work
        // item is queued on the main queue, and this test body owns the main
        // thread until it returns to the run loop below.
        XCTAssertEqual(store.load(), .default)
        // Wait for the write itself, not for a wall-clock guess at when it
        // should have happened. Racing a fixed 0.3s deadline against the
        // 0.1s debounce is what made this test fail intermittently on loaded
        // CI runners and block releases: dispatch timer leeway can fire the
        // debounce *after* the deadline that was supposed to outlast it.
        // Spinning the run loop also drains the main queue, which is what
        // lets the work item run at all.
        let deadline = Date().addingTimeInterval(5)
        while store.load().tabs.count != 2, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(store.load().tabs.count, 2)
    }

    /// The 5s heartbeat calls `saveNow` with a snapshot that is almost
    /// always byte-identical to the last one; an unchanged state must not
    /// pay the atomic rewrite. Pinned by planting sentinel bytes in the
    /// file between two identical saves: if the second save writes, the
    /// sentinel is gone.
    func testSaveNowSkipsTheRewriteWhenStateIsUnchanged() throws {
        let url = tempURL()
        let store = SessionStore(url: url)
        var state = SessionState.default
        state.tabs = [TabSession(cwd: "/tmp")]
        store.saveNow(state)
        try Data("sentinel".utf8).write(to: url)
        store.saveNow(state)
        XCTAssertEqual(try Data(contentsOf: url), Data("sentinel".utf8))
    }

    /// The other half of the guard: a state that *did* change still lands
    /// on disk.
    func testSaveNowStillWritesWhenStateChanges() throws {
        let url = tempURL()
        let store = SessionStore(url: url)
        var state = SessionState.default
        state.tabs = [TabSession(cwd: "/tmp")]
        store.saveNow(state)
        state.tabs.append(TabSession(cwd: "/usr"))
        store.saveNow(state)
        XCTAssertEqual(store.load(), state)
    }

    func testValidatedCwd() {
        XCTAssertEqual(SessionStore.validatedCwd("/tmp"), "/tmp")
        XCTAssertEqual(SessionStore.validatedCwd("/nope/nope"), NSHomeDirectory())
        XCTAssertEqual(SessionStore.validatedCwd(nil), NSHomeDirectory())
    }

    func testLeafTitleAndColorRoundTrip() {
        let layout = PaneLayoutSession.split(
            sideBySide: true, ratio: 0.5,
            first: .leaf(cwd: "/tmp", command: nil, zoom: nil,
                         title: "Logs", color: "blue"),
            second: .leaf(cwd: "/usr", command: nil, zoom: nil,
                          title: nil, color: nil))
        var state = SessionState.default
        state.tabs = [TabSession(cwd: "/tmp", layout: layout)]
        let store = SessionStore(url: tempURL())
        store.saveNow(state)
        XCTAssertEqual(store.load(), state)
        XCTAssertEqual(layout.leafTitles, ["Logs", nil])
        XCTAssertEqual(layout.leafColors, ["blue", nil])
    }

    func testLoadOldLeafWithoutTitleColorFields() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A pre-feature session file: leaf has only cwd/command/zoom.
        let old = """
        {"tabs":[{"cwd":"/tmp","layout":{"leaf":{"cwd":"/tmp","command":null,"zoom":null}}}],
         "activeTabIndex":0,"horizontalThickness":450,"verticalThickness":650}
        """
        try old.write(to: url, atomically: true, encoding: .utf8)
        let state = SessionStore(url: url).load()
        XCTAssertEqual(state.tabs.first?.layout?.leafTitles, [nil])
        XCTAssertEqual(state.tabs.first?.layout?.leafColors, [nil])
    }

    func testHasTitleAndHasColor() {
        let plain = PaneLayoutSession.leaf(cwd: "/tmp", command: nil, zoom: nil,
                                           title: nil, color: nil)
        XCTAssertFalse(plain.hasTitle); XCTAssertFalse(plain.hasColor)
        let titled = PaneLayoutSession.leaf(cwd: "/tmp", command: nil, zoom: nil,
                                            title: "X", color: nil)
        XCTAssertTrue(titled.hasTitle); XCTAssertFalse(titled.hasColor)
        let split = PaneLayoutSession.split(sideBySide: true, ratio: 0.5,
            first: plain,
            second: .leaf(cwd: "/x", command: nil, zoom: nil, title: nil, color: "blue"))
        XCTAssertFalse(split.hasTitle); XCTAssertTrue(split.hasColor)
    }

    func testBrowserURLRoundTrips() throws {
        let state = SessionState(
            tabs: [TabSession(cwd: NSHomeDirectory(),
                              browserURL: "https://example.com/docs")],
            activeTabIndex: 0)
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(SessionState.self, from: data)
        XCTAssertEqual(decoded.tabs.first?.browserURL, "https://example.com/docs")
    }

    /// Existing session.json files predate this field and must still load.
    func testOldFileWithoutBrowserURLStillDecodes() throws {
        let json = """
        {"tabs":[{"cwd":"/tmp"}],"activeTabIndex":0,
         "horizontalThickness":450,"verticalThickness":650}
        """
        let state = try JSONDecoder().decode(SessionState.self, from: Data(json.utf8))
        XCTAssertEqual(state.tabs.count, 1)
        XCTAssertNil(state.tabs[0].browserURL)
        XCTAssertEqual(state.tabs[0].cwd, "/tmp")
    }
}
