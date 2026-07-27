import Foundation

/// Wire protocol between the app (PTY owner) and the quikterm-relay
/// helper that ghostty runs: [type:1][length:4 BE][payload].
/// type 0 = data; type 1 = winsize (cols UInt16 BE + rows UInt16 BE).
public enum MuxFrame: Equatable {
    case data(Data)
    case winsize(cols: UInt16, rows: UInt16)
}

public enum MuxFrameCodec {
    public static func encode(_ frame: MuxFrame) -> Data {
        var out = Data()
        switch frame {
        case .data(let payload):
            out.append(0)
            appendUInt32(&out, UInt32(payload.count))
            out.append(payload)
        case .winsize(let cols, let rows):
            out.append(1)
            appendUInt32(&out, 4)
            appendUInt16(&out, cols)
            appendUInt16(&out, rows)
        }
        return out
    }

    static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    static func appendUInt16(_ data: inout Data, _ value: UInt16) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }
}

/// Stateful: survives frames split across arbitrary read boundaries.
public final class MuxFrameDecoder {
    private var buffer = Data()

    public init() {}

    public func feed(_ bytes: Data) -> [MuxFrame] {
        buffer.append(bytes)
        var frames: [MuxFrame] = []
        while buffer.count >= 5 {
            let type = buffer[buffer.startIndex]
            let len = buffer.withUnsafeBytes { raw -> UInt32 in
                var v: UInt32 = 0
                withUnsafeMutableBytes(of: &v) {
                    $0.copyBytes(from: raw[1..<5])
                }
                return UInt32(bigEndian: v)
            }
            guard buffer.count >= 5 + Int(len) else { break }
            let payload = buffer.subdata(in: buffer.startIndex + 5
                ..< buffer.startIndex + 5 + Int(len))
            buffer.removeFirst(5 + Int(len))
            switch type {
            case 0:
                frames.append(.data(payload))
            case 1 where payload.count == 4:
                let cols = UInt16(payload[payload.startIndex]) << 8
                    | UInt16(payload[payload.startIndex + 1])
                let rows = UInt16(payload[payload.startIndex + 2]) << 8
                    | UInt16(payload[payload.startIndex + 3])
                frames.append(.winsize(cols: cols, rows: rows))
            default:
                break // unknown type: skip payload, stay in sync
            }
        }
        return frames
    }
}
