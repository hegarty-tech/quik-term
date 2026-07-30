import XCTest
@testable import QuikTermCore
@testable import QuikTermControl

final class BookmarkStoreTests: XCTestCase {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("bookmarks.json")
    }

    func testLoadMissingReturnsEmpty() {
        XCTAssertEqual(BookmarkStore(url: tempURL()).load(), [])
    }

    func testRoundTrip() {
        let store = BookmarkStore(url: tempURL())
        let marks = [
            Bookmark(name: "Studio", url: "https://mac-studio.tail07292f.ts.net:8443"),
            Bookmark(name: "Ghostty docs", url: "https://ghostty.org/docs#install"),
        ]
        store.save(marks)
        XCTAssertEqual(store.load(), marks)
    }

    /// The fragment is part of an ordinary bookmark and must survive; only a
    /// QuikTerm token is ever stripped, and that happens before this layer.
    func testFragmentIsPreservedVerbatim() {
        let store = BookmarkStore(url: tempURL())
        store.save([Bookmark(name: "anchor", url: "https://example.com/x#L42")])
        XCTAssertEqual(store.load().first?.url, "https://example.com/x#L42")
    }

    func testBookmarkStorePathSitsBesideSavedTabs() {
        let env = ["QUIKTERM_HOME": "/tmp/qt-bookmark-path-test"]
        XCTAssertEqual(
            QuikPaths.bookmarkStore(environment: env).lastPathComponent,
            "bookmarks.json")
        XCTAssertEqual(
            QuikPaths.bookmarkStore(environment: env).deletingLastPathComponent(),
            QuikPaths.savedTabStore(environment: env).deletingLastPathComponent())
    }
}
