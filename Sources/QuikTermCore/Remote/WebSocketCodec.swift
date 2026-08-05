import Foundation
import CryptoKit

enum WSOpcode: UInt8 { case text = 1, binary = 2, close = 8, ping = 9, pong = 10 }

enum WebSocketCodec {
    static func acceptKey(_ clientKey: String) -> String {
        let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data((clientKey + guid).utf8))
        return Data(digest).base64EncodedString()
    }

    /// Server frames are never masked (RFC 6455 §5.1).
    static func encodeFrame(_ opcode: WSOpcode, _ payload: Data) -> Data {
        var out = Data([0x80 | opcode.rawValue])
        switch payload.count {
        case ..<126:
            out.append(UInt8(payload.count))
        case ..<65536:
            out.append(126)
            var be = UInt16(payload.count).bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        default:
            out.append(127)
            var be = UInt64(payload.count).bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        out.append(payload)
        return out
    }

    /// `encodeFrame(.binary, Data([streamId]) + payload)`, minus the two
    /// intermediate copies that composition costs. This is the pty
    /// streaming path — every output chunk of every attached pane goes
    /// through here — so header, stream-id byte, and payload are written
    /// into one buffer reserved at final size. Byte-for-byte identical to
    /// the composition (the stream id counts toward the declared length),
    /// which is exactly how the test pins it.
    static func encodeBinaryFrame(streamId: UInt8, payload: Data) -> Data {
        let length = payload.count + 1
        var out = Data()
        out.reserveCapacity(10 + length)
        out.append(0x80 | WSOpcode.binary.rawValue)
        switch length {
        case ..<126:
            out.append(UInt8(length))
        case ..<65536:
            out.append(126)
            var be = UInt16(length).bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        default:
            out.append(127)
            var be = UInt64(length).bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }
        out.append(streamId)
        out.append(payload)
        return out
    }
}

final class WebSocketFrameDecoder {
    struct Frame: Equatable {
        let opcode: WSOpcode
        let payload: Data
    }

    /// Upper bound on a single frame's declared payload length, and on the
    /// total size of a reassembled fragmented message. 16 MB is comfortably
    /// above any terminal input/paste this app expects, and far below the
    /// point where buffering an attacker-declared length would cause memory
    /// pressure.
    static let maxFrameSize = 16 << 20 // 16 MB

    /// Set once the peer sends a malformed, oversized, or otherwise
    /// protocol-violating frame. A failed decoder does not recover: further
    /// calls to `feed(_:)` return `[]` without parsing. The caller (the
    /// WebSocket server) MUST close the underlying connection as soon as it
    /// observes `failed == true`.
    private(set) var failed = false

    private var buffer = Data()
    private var fragmentOpcode: WSOpcode?
    private var fragmentPayload = Data()

    func feed(_ data: Data) -> [Frame] {
        guard !failed else { return [] }
        buffer.append(data)
        var frames: [Frame] = []
        while !failed, let parsed = nextRaw() {
            let (fin, rawOpcode, payload) = parsed
            switch rawOpcode {
            case 0: // continuation
                guard fragmentOpcode != nil else {
                    // RFC 6455 §5.4: a continuation frame with no preceding
                    // initiating (non-continuation) frame is a protocol error.
                    failed = true
                    continue
                }
                fragmentPayload.append(payload)
                guard fragmentPayload.count <= Self.maxFrameSize else {
                    // A stream of small non-final fragments is the same
                    // memory-exhaustion attack as one big declared length.
                    failed = true
                    fragmentOpcode = nil
                    fragmentPayload = Data()
                    continue
                }
                if fin, let opcode = fragmentOpcode {
                    frames.append(Frame(opcode: opcode, payload: fragmentPayload))
                    fragmentOpcode = nil
                    fragmentPayload = Data()
                }
            default:
                // RFC 6455 §5.5: control frames (opcode >= 8) MUST NOT be
                // fragmented. Without this the non-final branch below would
                // treat one as a fragment start, silently discarding an
                // in-progress data fragment's opcode and payload — so a peer
                // could splice a half-sent message by interleaving a
                // non-final ping.
                guard fin || rawOpcode < 8 else {
                    failed = true
                    continue
                }
                guard let opcode = WSOpcode(rawValue: rawOpcode) else { continue }
                if fin {
                    frames.append(Frame(opcode: opcode, payload: payload))
                } else {
                    fragmentOpcode = opcode
                    fragmentPayload = payload
                }
            }
        }
        return frames
    }

    private func nextRaw() -> (fin: Bool, opcode: UInt8, payload: Data)? {
        guard buffer.count >= 2 else { return nil }
        let b = Array(buffer.prefix(14)) // max header size
        let fin = b[0] & 0x80 != 0
        let opcode = b[0] & 0x0F
        let masked = b[1] & 0x80 != 0
        var len = Int(b[1] & 0x7F)
        var offset = 2
        if len == 126 {
            guard b.count >= 4 else { return nil }
            len = Int(b[2]) << 8 | Int(b[3])
            offset = 4
        } else if len == 127 {
            guard b.count >= 10 else { return nil }
            // Build the 64-bit length as a UInt64 first. Reducing directly
            // into an Int (`reduce(0) { $0 << 8 | Int($1) }`) can overflow
            // into the sign bit for a length with the top bit set, producing
            // a negative Int; the buffered-bytes guard below then passes
            // trivially and the subsequent slice forms an invalid Range
            // (upperBound < lowerBound), crashing the process on a single
            // crafted frame. Reject oversized/unrepresentable lengths here,
            // before any arithmetic that could go negative or overflow Int.
            let len64 = b[2..<10].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard len64 <= UInt64(Self.maxFrameSize) else {
                failed = true
                return nil
            }
            len = Int(len64)
            offset = 10
        }
        guard len <= Self.maxFrameSize else {
            failed = true
            return nil
        }
        let maskLen = masked ? 4 : 0
        guard buffer.count >= offset + maskLen + len else { return nil }
        let start = buffer.startIndex
        var payload = Data(buffer[start + offset + maskLen ..< start + offset + maskLen + len])
        if masked {
            let key = Array(buffer[start + offset ..< start + offset + 4])
            for i in payload.indices { payload[i] ^= key[(i - payload.startIndex) % 4] }
        }
        buffer.removeFirst(offset + maskLen + len)
        return (fin, opcode, payload)
    }
}
