import XCTest
@testable import QuikTermCore

final class RingBufferTests: XCTestCase {
    func testKeepsEverythingUnderCapacity() {
        var ring = RingBuffer(capacity: 10)
        ring.append(Data("hello".utf8))
        XCTAssertEqual(ring.contents, Data("hello".utf8))
    }

    func testDropsOldestBeyondCapacity() {
        var ring = RingBuffer(capacity: 5)
        ring.append(Data("abcdef".utf8))
        XCTAssertEqual(ring.contents, Data("bcdef".utf8))
        ring.append(Data("XY".utf8))
        XCTAssertEqual(ring.contents, Data("defXY".utf8))
    }

    func testOversizedAppendKeepsTail() {
        var ring = RingBuffer(capacity: 3)
        ring.append(Data("0123456789".utf8))
        XCTAssertEqual(ring.contents, Data("789".utf8))
    }
}
