import XCTest
@testable import QuikTermCore

final class CrashLogTests: XCTestCase {
    func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("crash.log")
    }

    func testEntryIncludesNameReasonAndSymbols() {
        let entry = QuikTermMain.crashLogEntry(
            name: "NSInternalInconsistencyException",
            reason: "notified of NSStatusBarWindow but expected (null)",
            symbols: ["0 CoreFoundation __exceptionPreprocess", "1 libobjc objc_exception_throw"],
            date: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(entry.contains("NSInternalInconsistencyException"))
        XCTAssertTrue(entry.contains("expected (null)"))
        XCTAssertTrue(entry.contains("objc_exception_throw"))
        XCTAssertTrue(entry.contains("1970-01-01"))
    }

    func testMissingReasonHasPlaceholder() {
        let entry = QuikTermMain.crashLogEntry(
            name: "X", reason: nil, symbols: [], date: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(entry.contains("(no reason)"))
    }

    func testAppendAccumulatesAcrossCrashes() {
        let url = tempURL()
        QuikTermMain.appendCrashLog("first\n", to: url)
        QuikTermMain.appendCrashLog("second\n", to: url)
        let contents = try? String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(contents, "first\nsecond\n")
    }

    func testAppendCreatesMissingDirectory() {
        let url = tempURL()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        QuikTermMain.appendCrashLog("entry", to: url)
        XCTAssertEqual(try? String(contentsOf: url, encoding: .utf8), "entry")
    }
}
