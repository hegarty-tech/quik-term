import XCTest

@testable import QuikTermCore

final class ControlIDsTests: XCTestCase {
    private final class Thing {}

    func testAssignsStableSequentialIDs() {
        let registry = ControlIDRegistry<Thing>(prefix: "%")
        let a = Thing(), b = Thing()
        XCTAssertEqual(registry.id(for: a), "%1")
        XCTAssertEqual(registry.id(for: b), "%2")
        XCTAssertEqual(registry.id(for: a), "%1") // stable on re-ask
        XCTAssertTrue(registry.object(for: "%2") === b)
    }

    func testIDsNeverReusedAfterDeallocation() {
        let registry = ControlIDRegistry<Thing>(prefix: "@")
        var a: Thing? = Thing()
        XCTAssertEqual(registry.id(for: a!), "@1")
        a = nil
        XCTAssertNil(registry.object(for: "@1"))
        XCTAssertEqual(registry.id(for: Thing()), "@2") // @1 not recycled
    }

    func testUnknownIDIsNil() {
        let registry = ControlIDRegistry<Thing>(prefix: "%")
        XCTAssertNil(registry.object(for: "%7"))
        XCTAssertNil(registry.object(for: "nonsense"))
    }
}
