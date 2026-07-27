import XCTest
@testable import QuikTermCore

final class WebSocketCodecTests: XCTestCase {
    func testAcceptKeyRFCExample() {
        // RFC 6455 §1.3 worked example.
        XCTAssertEqual(WebSocketCodec.acceptKey("dGhlIHNhbXBsZSBub25jZQ=="),
                       "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    private func mask(_ frame: Data) -> Data {
        // Turn a server (unmasked) frame into a client (masked) one.
        var out = Data([frame[0], frame[1] | 0x80])
        let key: [UInt8] = [1, 2, 3, 4]
        var lenBytes = Data()
        if frame[1] & 0x7F == 126 { lenBytes = frame[2..<4] }
        if frame[1] & 0x7F == 127 { lenBytes = frame[2..<10] }
        out.append(lenBytes)
        out.append(contentsOf: key)
        let payload = frame.dropFirst(2 + lenBytes.count)
        for (i, byte) in payload.enumerated() { out.append(byte ^ key[i % 4]) }
        return out
    }

    func testMaskedRoundTrip() {
        let payload = Data("hello from the browser".utf8)
        let masked = mask(WebSocketCodec.encodeFrame(.text, payload))
        let decoder = WebSocketFrameDecoder()
        XCTAssertEqual(decoder.feed(masked),
                       [.init(opcode: .text, payload: payload)])
    }

    func testSplitAndLargeFrames() {
        let payload = Data(repeating: 0x41, count: 70_000) // needs 64-bit length
        let masked = mask(WebSocketCodec.encodeFrame(.binary, payload))
        let decoder = WebSocketFrameDecoder()
        var frames: [WebSocketFrameDecoder.Frame] = []
        let mid = masked.count / 2
        frames += decoder.feed(masked.prefix(mid))
        frames += decoder.feed(masked.suffix(masked.count - mid))
        XCTAssertEqual(frames, [.init(opcode: .binary, payload: payload)])
    }

    func testContinuationReassembly() {
        // FIN=0 text "he" + FIN=1 continuation "llo" (both masked).
        var first = WebSocketCodec.encodeFrame(.text, Data("he".utf8))
        first[0] &= 0x7F // clear FIN
        var second = WebSocketCodec.encodeFrame(.text, Data("llo".utf8))
        second[0] = 0x80 // FIN + opcode 0 (continuation)
        let decoder = WebSocketFrameDecoder()
        XCTAssertEqual(decoder.feed(mask(first) + mask(second)),
                       [.init(opcode: .text, payload: Data("hello".utf8))])
    }
}
