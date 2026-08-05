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

    /// The pty streaming path used to build `Data([streamId]) + payload`
    /// and then hand it to `encodeFrame`, which copies again — two extra
    /// copies per output chunk on the hottest path in the app.
    /// `encodeBinaryFrame(streamId:payload:)` writes header, id, and
    /// payload into one reserved buffer; the two-step composition is the
    /// oracle, across all three length regimes (the stream-id byte counts
    /// toward the length, so the boundaries sit at 125 and 65535 payload
    /// bytes).
    func testEncodeBinaryFrameMatchesTheTwoStepComposition() {
        for payloadCount in [0, 124, 125, 4_000, 65_534, 65_535, 70_000] {
            let payload = Data(repeating: 0x42, count: payloadCount)
            var composed = Data([7])
            composed.append(payload)
            XCTAssertEqual(
                WebSocketCodec.encodeBinaryFrame(streamId: 7, payload: payload),
                WebSocketCodec.encodeFrame(.binary, composed),
                "payload count \(payloadCount)")
        }
    }

    // MARK: - Malformed / hostile frame hardening

    func testAllOnes64BitLengthDoesNotCrashAndMarksFailed() {
        // Header only: FIN + binary opcode, 64-bit length indicator (127),
        // 8 length bytes all 0xFF. A naive `reduce(0) { $0 << 8 | Int($1) }`
        // over these bytes overflows into the sign bit and yields a negative
        // Int, which used to slip past the buffered-bytes guard and crash on
        // an invalid Range. This must instead mark the decoder failed.
        var header = Data([0x82, 0xFF])
        header.append(Data(repeating: 0xFF, count: 8))
        let decoder = WebSocketFrameDecoder()
        let frames = decoder.feed(header)
        XCTAssertEqual(frames, [])
        XCTAssertTrue(decoder.failed)
    }

    func testDeclaredLengthAboveMaxDoesNotBufferAndMarksFailed() {
        var header = Data([0x82, 0x7F])
        var be = UInt64(WebSocketFrameDecoder.maxFrameSize + 1).bigEndian
        withUnsafeBytes(of: &be) { header.append(contentsOf: $0) }
        let decoder = WebSocketFrameDecoder()
        let frames = decoder.feed(header)
        XCTAssertEqual(frames, [])
        XCTAssertTrue(decoder.failed)
    }

    func testBareContinuationFrameMarksFailed() {
        // FIN=1, opcode=0 (continuation), unmasked, zero length: a
        // continuation with no preceding initiating frame is a protocol
        // error per RFC 6455 §5.4.
        let frame = Data([0x80, 0x00])
        let decoder = WebSocketFrameDecoder()
        let frames = decoder.feed(frame)
        XCTAssertEqual(frames, [])
        XCTAssertTrue(decoder.failed)
    }

    func testFragmentReassemblyExceedingMaxMarksFailed() {
        // A first fragment right at the cap, followed by one more byte of
        // continuation, pushes the reassembled total over maxFrameSize.
        // Many small non-final fragments are the same memory-exhaustion
        // attack as one big declared length.
        let big = Data(repeating: 0x41, count: WebSocketFrameDecoder.maxFrameSize)
        var first = WebSocketCodec.encodeFrame(.binary, big)
        first[0] &= 0x7F // clear FIN
        var second = WebSocketCodec.encodeFrame(.text, Data([0x01]))
        second[0] = 0x80 // FIN + opcode 0 (continuation)
        let decoder = WebSocketFrameDecoder()
        var frames: [WebSocketFrameDecoder.Frame] = []
        frames += decoder.feed(first)
        frames += decoder.feed(second)
        XCTAssertEqual(frames, [])
        XCTAssertTrue(decoder.failed)
    }

    func testNonFinalControlFrameMarksFailed() {
        // FIN=0, opcode=9 (ping). RFC 6455 §5.5 forbids fragmenting control
        // frames; the decoder used to treat this as a fragment start.
        var ping = WebSocketCodec.encodeFrame(.ping, Data("x".utf8))
        ping[0] &= 0x7F
        let decoder = WebSocketFrameDecoder()
        XCTAssertEqual(decoder.feed(mask(ping)), [])
        XCTAssertTrue(decoder.failed)
    }

    func testNonFinalControlFrameCannotClobberAnInProgressFragment() {
        // A data fragment is open; a non-final ping used to overwrite
        // `fragmentOpcode`/`fragmentPayload`, so the continuation that
        // followed would emit a *ping* frame carrying spliced data — the
        // real message silently discarded. It must be a protocol error.
        var first = WebSocketCodec.encodeFrame(.text, Data("he".utf8))
        first[0] &= 0x7F
        var ping = WebSocketCodec.encodeFrame(.ping, Data())
        ping[0] &= 0x7F
        var last = WebSocketCodec.encodeFrame(.text, Data("llo".utf8))
        last[0] = 0x80 // FIN + continuation

        let decoder = WebSocketFrameDecoder()
        let frames = decoder.feed(mask(first) + mask(ping) + mask(last))
        XCTAssertTrue(decoder.failed)
        XCTAssertFalse(frames.contains { $0.opcode == .ping },
                       "a fragmented control frame was accepted")
    }

    func testFinalControlFrameStillDecodes() {
        let decoder = WebSocketFrameDecoder()
        XCTAssertEqual(decoder.feed(mask(WebSocketCodec.encodeFrame(.ping, Data("p".utf8)))),
                       [.init(opcode: .ping, payload: Data("p".utf8))])
        XCTAssertFalse(decoder.failed)
    }

    func testFreshDecoderStillDecodesNormalFrameAfterHardening() {
        let payload = Data("still works".utf8)
        let masked = mask(WebSocketCodec.encodeFrame(.text, payload))
        let decoder = WebSocketFrameDecoder()
        XCTAssertFalse(decoder.failed)
        XCTAssertEqual(decoder.feed(masked), [.init(opcode: .text, payload: payload)])
        XCTAssertFalse(decoder.failed)
    }
}
