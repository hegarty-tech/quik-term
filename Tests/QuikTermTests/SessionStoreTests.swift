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
        // Not yet written.
        XCTAssertEqual(store.load(), .default)
        let exp = expectation(description: "debounce fired")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exp.fulfill() }
        wait(for: [exp], timeout: 1.0)
        XCTAssertEqual(store.load().tabs.count, 2)
    }

    func testValidatedCwd() {
        XCTAssertEqual(SessionStore.validatedCwd("/tmp"), "/tmp")
        XCTAssertEqual(SessionStore.validatedCwd("/nope/nope"), NSHomeDirectory())
        XCTAssertEqual(SessionStore.validatedCwd(nil), NSHomeDirectory())
    }
}
