import Foundation
import Security

/// The client half of this app's WebSocket implementation. `WebSocketCodec`
/// is the server half and deliberately never masks (RFC 6455 §5.1 forbids
/// it for server frames); §5.1 equally *requires* it for client frames, so
/// the two cannot share an encoder. Framing is verified against
/// `WebSocketFrameDecoder` in tests, which is what keeps them honest.
enum WebSocketClientCodec {
    /// 16 random bytes, base64 — RFC 6455 §4.1. `SecRandomCopyBytes`
    /// matches how `RemoteAuth` mints its token.
    static func randomKey() -> String {
        Data(randomBytes(16)).base64EncodedString()
    }

    /// The 4-byte masking key applied to every client frame (RFC 6455
    /// §5.3). A fresh key must be drawn per frame.
    static func randomMask() -> [UInt8] {
        randomBytes(4)
    }

    /// **The status must be checked.** `SecRandomCopyBytes` leaves the buffer
    /// untouched when it fails, so a discarded `OSStatus` hands back all
    /// zeroes — a fixed `Sec-WebSocket-Key`, and a mask that XORs with 0 and
    /// therefore does not mask at all. That is silent: the frames still decode
    /// and the connection still works, so nothing anywhere would report that
    /// the one thing this file exists to do had stopped happening.
    ///
    /// `SystemRandomNumberGenerator` (what `UInt8.random` uses) is itself
    /// seeded from the system CSPRNG on Darwin, so the fallback is a weaker
    /// *API* rather than weaker bytes — and it is unconditionally better than
    /// a buffer of zeroes.
    private static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            return (0..<count).map { _ in UInt8.random(in: .min ... .max) }
        }
        return bytes
    }

    static func handshakeRequest(host: String, path: String, key: String) -> Data {
        // Built as separate lines (rather than one large concatenated
        // string) because the Swift type-checker times out on a single
        // chained `+` expression this long.
        let lines: [String] = [
            "GET \(path) HTTP/1.1",
            "Host: \(host)",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: \(key)",
            "Sec-WebSocket-Version: 13",
        ]
        let request = lines.joined(separator: "\r\n") + "\r\n\r\n"
        return Data(request.utf8)
    }

    /// Status line must be 101 *and* the accept key must match. Checking
    /// only the key would accept a 200 from an unrelated HTTP server that
    /// happened to echo the header. Reuses `WebSocketCodec.acceptKey` so
    /// client and server can never disagree about the handshake
    /// computation.
    static func acceptsHandshake(_ response: Data, key: String) -> Bool {
        let text = String(decoding: response, as: UTF8.self)
        guard let statusLine = text.split(separator: "\r\n").first else { return false }
        // Match the status code as its own token (surrounded by spaces),
        // not merely "contains the substring 101" — that would also match
        // a 201 or a stray header value containing those digits.
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, parts[1] == "101" else { return false }
        return text.range(of: "Sec-WebSocket-Accept: \(WebSocketCodec.acceptKey(key))",
                          options: .caseInsensitive) != nil
    }

    /// Encodes a client-to-server frame. RFC 6455 §5.1/§5.3: client frames
    /// MUST be masked, unlike `WebSocketCodec.encodeFrame` on the server
    /// side, which MUST NOT mask.
    static func encodeMasked(_ opcode: WSOpcode, _ payload: Data,
                             mask: [UInt8] = randomMask()) -> Data {
        precondition(mask.count == 4)
        var out = Data([0x80 | opcode.rawValue])
        switch payload.count {
        case ..<126:
            out.append(0x80 | UInt8(payload.count))
        case ..<65536:
            out.append(0x80 | 126)
            var be = UInt16(payload.count).bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        default:
            out.append(0x80 | 127)
            var be = UInt64(payload.count).bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        out.append(contentsOf: mask)
        var masked = payload
        for i in masked.indices {
            masked[i] ^= mask[(i - masked.startIndex) % 4]
        }
        out.append(masked)
        return out
    }
}
