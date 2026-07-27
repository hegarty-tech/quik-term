import XCTest
@testable import QuikTermMuxShared

final class MuxFrameTests: XCTestCase {
    func testDataRoundTrip() {
        let frame = MuxFrame.data(Data("hello".utf8))
        let decoder = MuxFrameDecoder()
        XCTAssertEqual(decoder.feed(MuxFrameCodec.encode(frame)), [frame])
    }

    func testWinsizeRoundTrip() {
        let frame = MuxFrame.winsize(cols: 213, rows: 57)
        let decoder = MuxFrameDecoder()
        XCTAssertEqual(decoder.feed(MuxFrameCodec.encode(frame)), [frame])
    }

    func testSplitDelivery() {
        // Frames arriving byte-by-byte must still decode.
        let encoded = MuxFrameCodec.encode(.data(Data("ab".utf8)))
            + MuxFrameCodec.encode(.winsize(cols: 80, rows: 24))
        let decoder = MuxFrameDecoder()
        var frames: [MuxFrame] = []
        for byte in encoded { frames += decoder.feed(Data([byte])) }
        XCTAssertEqual(frames, [.data(Data("ab".utf8)), .winsize(cols: 80, rows: 24)])
    }

    func testUnknownTypeDropsFrame() {
        var bad = Data([9]) // unknown type
        var len = UInt32(2).bigEndian
        withUnsafeBytes(of: &len) { bad.append(contentsOf: $0) }
        bad.append(contentsOf: [1, 2])
        let decoder = MuxFrameDecoder()
        XCTAssertEqual(decoder.feed(bad + MuxFrameCodec.encode(.data(Data("x".utf8)))),
                       [.data(Data("x".utf8))])
    }
}
