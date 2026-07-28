import Foundation
import QuikTermControl

/// JSON text frames on the remote WebSocket. Binary frames are raw
/// terminal bytes (client→server: input; server→client: output) and
/// never appear here.
enum RemoteClientMessage: Equatable {
    case auth(token: String)
    case list
    case attach(target: String?, cols: UInt16, rows: UInt16)
    case detach
    case resize(cols: UInt16, rows: UInt16)
    case createTab(cwd: String?)
    case closeTab(target: String)

    private struct Raw: Decodable {
        var type: String
        var token: String?
        var target: String?
        var cols: UInt16?
        var rows: UInt16?
        var cwd: String?
    }

    /// Grid dimensions arrive from an authenticated but still remote peer
    /// and go straight to `PtySession.setRemoteGrid` -> `TIOCSWINSZ`. A 0x0
    /// grid makes every curses app's layout arithmetic divide into nothing,
    /// and 65535x65535 asks the terminal for a four-gigacell screen.
    /// Clamped here, at the single decode boundary, so no message path can
    /// skip it.
    static func clampGrid(_ value: UInt16) -> UInt16 { min(max(value, 1), 1000) }

    static func decode(_ text: String) -> RemoteClientMessage? {
        guard let raw = try? JSONDecoder()
            .decode(Raw.self, from: Data(text.utf8)) else { return nil }
        switch raw.type {
        case "auth":
            guard let token = raw.token else { return nil }
            return .auth(token: token)
        case "list": return .list
        case "attach":
            guard let cols = raw.cols, let rows = raw.rows else { return nil }
            return .attach(target: raw.target,
                           cols: clampGrid(cols), rows: clampGrid(rows))
        case "detach": return .detach
        case "resize":
            guard let cols = raw.cols, let rows = raw.rows else { return nil }
            return .resize(cols: clampGrid(cols), rows: clampGrid(rows))
        case "create-tab": return .createTab(cwd: raw.cwd)
        case "close-tab":
            guard let target = raw.target else { return nil }
            return .closeTab(target: target)
        default: return nil
        }
    }
}

enum RemoteServerMessage {
    case hello(version: Int)
    case authed
    case sessions([TabInfo])
    case attached(target: String)
    case exited
    case error(code: String, message: String)

    private struct Raw: Encodable {
        var type: String
        var version: Int?
        var tabs: [TabInfo]?
        var target: String?
        var code: String?
        var message: String?
    }

    func encoded() -> String {
        let raw: Raw
        switch self {
        case .hello(let version): raw = Raw(type: "hello", version: version)
        case .authed: raw = Raw(type: "authed")
        case .sessions(let tabs): raw = Raw(type: "sessions", tabs: tabs)
        case .attached(let target): raw = Raw(type: "attached", target: target)
        case .exited: raw = Raw(type: "exited")
        case .error(let code, let message):
            raw = Raw(type: "error", code: code, message: message)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(raw) else {
            return #"{"code":"encode","message":"encoding failed","type":"error"}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}
