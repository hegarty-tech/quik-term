import XCTest
@testable import QuikTermCore

final class WebSocketClientCodecTests: XCTestCase {
    /// A masked frame must decode, through our own server-side decoder, to
    /// exactly the bytes that went in — the two halves of this app's
    /// WebSocket implementation meeting in the middle.
    func testMaskedFrameDecodesThroughTheServerDecoder() {
        let payload = Data("hello peer".utf8)
        let frame = WebSocketClientCodec.encodeMasked(.text, payload,
                                                      mask: [0x01, 0x02, 0x03, 0x04])
        let frames = WebSocketFrameDecoder().feed(frame)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?.payload, payload)
        XCTAssertEqual(frames.first?.opcode, .text)
    }

    /// The mask bit must actually be set, and the payload must not appear in
    /// the clear — a decoder that tolerates both would hide a missing mask.
    func testMaskedFrameSetsTheMaskBitAndObscuresThePayload() {
        let payload = Data("secret".utf8)
        let frame = WebSocketClientCodec.encodeMasked(.binary, payload,
                                                      mask: [0xAA, 0xBB, 0xCC, 0xDD])
        XCTAssertEqual(frame[1] & 0x80, 0x80, "client frames must set the mask bit")
        XCTAssertFalse(frame.range(of: payload) != nil,
                       "payload must not appear unmasked on the wire")
    }

    /// A non-trivial mask must actually change every byte of a
    /// same-valued payload — a masking bug that XORs with 0 (or forgets
    /// to mask at all) would still pass the "not literally equal" check
    /// above by accident if the mask happened to be all-zero, but would
    /// fail this: every masked byte must differ from the plaintext byte
    /// it corresponds to.
    func testEveryPayloadByteIsActuallyMasked() {
        let payload = Data(repeating: 0x41, count: 8)
        let mask: [UInt8] = [0xAA, 0xBB, 0xCC, 0xDD]
        let frame = WebSocketClientCodec.encodeMasked(.binary, payload, mask: mask)
        // header(2) + mask(4) precedes the payload for this short length.
        let maskedPayload = frame.suffix(payload.count)
        for (i, byte) in maskedPayload.enumerated() {
            XCTAssertEqual(byte, payload[payload.startIndex + i] ^ mask[i % 4])
            XCTAssertNotEqual(byte, payload[payload.startIndex + i])
        }
    }

    // MARK: - Length encoding boundaries

    /// 125 is the largest length that fits directly in the 7-bit length
    /// field — no extended length bytes.
    func testPayloadOf125BytesUsesDirectLength() {
        let payload = Data(repeating: 0x42, count: 125)
        let frame = WebSocketClientCodec.encodeMasked(.binary, payload, mask: [1, 2, 3, 4])
        XCTAssertEqual(frame[1] & 0x7F, 125)
        XCTAssertEqual(WebSocketFrameDecoder().feed(frame).first?.payload, payload)
    }

    /// 126 is the smallest length that must switch to the 16-bit extended
    /// length encoding — the classic off-by-one boundary.
    func testPayloadOf126BytesUsesSixteenBitExtendedLength() {
        let payload = Data(repeating: 0x42, count: 126)
        let frame = WebSocketClientCodec.encodeMasked(.binary, payload, mask: [1, 2, 3, 4])
        XCTAssertEqual(frame[1] & 0x7F, 126)
        XCTAssertEqual(WebSocketFrameDecoder().feed(frame).first?.payload, payload)
    }

    /// 65535 is the largest length representable in the 16-bit extended
    /// length field.
    func testPayloadOf65535BytesUsesSixteenBitExtendedLength() {
        let payload = Data(repeating: 0x43, count: 65_535)
        let frame = WebSocketClientCodec.encodeMasked(.binary, payload, mask: [1, 2, 3, 4])
        XCTAssertEqual(frame[1] & 0x7F, 126)
        XCTAssertEqual(WebSocketFrameDecoder().feed(frame).first?.payload, payload)
    }

    /// 65536 is the smallest length that must switch to the 64-bit
    /// extended length encoding — the other classic off-by-one boundary.
    func testPayloadOf65536BytesUsesSixtyFourBitExtendedLength() {
        let payload = Data(repeating: 0x43, count: 65_536)
        let frame = WebSocketClientCodec.encodeMasked(.binary, payload, mask: [1, 2, 3, 4])
        XCTAssertEqual(frame[1] & 0x7F, 127)
        XCTAssertEqual(WebSocketFrameDecoder().feed(frame).first?.payload, payload)
    }

    func testLargePayloadUsesExtendedLength() {
        let payload = Data(repeating: 0x41, count: 70_000)
        let frame = WebSocketClientCodec.encodeMasked(.binary, payload,
                                                      mask: [1, 2, 3, 4])
        XCTAssertEqual(frame[1] & 0x7F, 127)
        XCTAssertEqual(WebSocketFrameDecoder().feed(frame).first?.payload, payload)
    }

    // MARK: - Handshake request

    func testHandshakeRequestHasTheRequiredHeaders() {
        let request = String(decoding: WebSocketClientCodec.handshakeRequest(
            host: "studio:7677", path: "/ws", key: "dGhlIHNhbXBsZSBub25jZQ=="),
                             as: UTF8.self)
        XCTAssertTrue(request.hasPrefix("GET /ws HTTP/1.1\r\n"))
        XCTAssertTrue(request.contains("Host: studio:7677\r\n"))
        XCTAssertTrue(request.contains("Upgrade: websocket\r\n"))
        XCTAssertTrue(request.contains("Sec-WebSocket-Version: 13\r\n"))
        XCTAssertTrue(request.hasSuffix("\r\n\r\n"))
    }

    // MARK: - Handshake verification

    /// Verified against our own server's acceptKey, so the two can never
    /// disagree about the handshake.
    func testAcceptsAWellFormedResponse() {
        let key = "dGhlIHNhbXBsZSBub25jZQ=="
        let response = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\n"
            + "Sec-WebSocket-Accept: \(WebSocketCodec.acceptKey(key))\r\n\r\n"
        XCTAssertTrue(WebSocketClientCodec.acceptsHandshake(Data(response.utf8), key: key))
    }

    func testRejectsAWrongAcceptKey() {
        let response = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Sec-WebSocket-Accept: wrong\r\n\r\n"
        XCTAssertFalse(WebSocketClientCodec.acceptsHandshake(Data(response.utf8),
                                                             key: "dGhlIHNhbXBsZSBub25jZQ=="))
    }

    func testRejectsANon101Status() {
        let key = "dGhlIHNhbXBsZSBub25jZQ=="
        let response = "HTTP/1.1 401 Unauthorized\r\n"
            + "Sec-WebSocket-Accept: \(WebSocketCodec.acceptKey(key))\r\n\r\n"
        XCTAssertFalse(WebSocketClientCodec.acceptsHandshake(Data(response.utf8), key: key))
    }

    /// Guards against an implementation that only checks "the status line
    /// contains the substring 101 somewhere" instead of parsing the actual
    /// status code token. A 200 whose reason phrase happens to contain
    /// "101" (contrived, but exactly the class of bug a naive `contains`
    /// check permits) must still be rejected.
    func testRejectsAStatusLineWhoseReasonPhraseContainsTheDigits101() {
        let key = "dGhlIHNhbXBsZSBub25jZQ=="
        let response = "HTTP/1.1 200 Code 101 Success\r\n"
            + "Sec-WebSocket-Accept: \(WebSocketCodec.acceptKey(key))\r\n\r\n"
        XCTAssertFalse(WebSocketClientCodec.acceptsHandshake(Data(response.utf8), key: key))
    }

    func testRandomKeyIsSixteenBytesBase64() {
        let key = WebSocketClientCodec.randomKey()
        XCTAssertEqual(Data(base64Encoded: key)?.count, 16)
        XCTAssertNotEqual(key, WebSocketClientCodec.randomKey())
    }

    func testRandomMaskProducesDifferentValuesAcrossCalls() {
        // Not a proof of randomness, but catches an implementation that
        // returns a fixed mask (e.g. all zero, which would silently
        // disable masking for callers relying on the default parameter).
        let masks = (0..<20).map { _ in WebSocketClientCodec.randomMask() }
        XCTAssertTrue(masks.dropFirst().contains { $0 != masks[0] })
    }

    /// The all-zero case specifically, and over enough draws that a single
    /// legitimate 1-in-4-billion zero mask cannot fail it.
    ///
    /// This is the failure mode of a discarded `SecRandomCopyBytes` status:
    /// the buffer is left as it was initialised — all zeroes — and a mask of
    /// zeroes XORs the payload with nothing. Every frame still decodes, so
    /// the connection keeps working and *nothing* reports that the masking
    /// this file exists to do has stopped happening.
    func testRandomMaskIsNeverAllZeroAcrossManyDraws() {
        let zero: [UInt8] = [0, 0, 0, 0]
        let masks = (0..<64).map { _ in WebSocketClientCodec.randomMask() }
        XCTAssertEqual(masks.filter { $0 == zero }.count, 0,
                       "an all-zero mask does not mask; see randomBytes")
        XCTAssertTrue(masks.allSatisfy { $0.count == 4 })
    }

    /// The same failure, one step earlier: an all-zero `Sec-WebSocket-Key` is
    /// a *constant* nonce, which defeats the point of RFC 6455 §4.1 — and
    /// every connection would present the identical key.
    func testRandomKeyIsNeverAllZeroAcrossManyDraws() {
        let keys = (0..<64).map { _ in WebSocketClientCodec.randomKey() }
        for key in keys {
            let bytes = Data(base64Encoded: key)
            XCTAssertEqual(bytes?.count, 16)
            XCTAssertFalse(bytes?.allSatisfy { $0 == 0 } ?? true,
                           "an all-zero key is a fixed nonce")
        }
        XCTAssertEqual(Set(keys).count, keys.count, "keys must not repeat")
    }
}
