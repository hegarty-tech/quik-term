import AppKit
import GhosttyKit

public enum GhosttyError: Error {
    case configFailed
    case appFailed
}

public protocol GhosttyRuntimeDelegate: AnyObject {
    func surfaceTitleChanged(_ view: GhosttySurfaceView, title: String)
    func surfacePwdChanged(_ view: GhosttySurfaceView, pwd: String)
    func surfaceCloseRequested(_ view: GhosttySurfaceView, processAlive: Bool)
    func surfaceBellRang(_ view: GhosttySurfaceView)
    func surfaceNotification(_ view: GhosttySurfaceView, title: String, body: String)
    func surfaceOpenURL(_ view: GhosttySurfaceView, url: String)
    func newTabRequested()
}

public final class GhosttyRuntime {
    public private(set) var app: ghostty_app_t?
    private var config: ghostty_config_t?
    public weak var delegate: GhosttyRuntimeDelegate?

    /// One pasteboard item reduced to the two flavors we paste from.
    struct PasteboardItem {
        /// Filesystem path if the item is a file URL, else nil.
        var fileURLPath: String?
        /// Plain-text (`public.utf8-plain-text`) contents, else nil.
        var string: String?
    }

    /// Builds the paste string from all pasteboard items, mirroring
    /// upstream `NSPasteboard.getOpinionatedStringContents`: a file-URL
    /// item contributes its shell-escaped path, any other item its plain
    /// string; items are joined with spaces. Returns nil when nothing
    /// text-like is present so the paste binding can fall through instead
    /// of pasting an empty string. Reading only `.string` (as the old code
    /// did) dropped file-copy and multi-item pastes, which read to the
    /// user as paste being flaky.
    static func clipboardString(from items: [PasteboardItem]) -> String? {
        let parts = items.compactMap { item -> String? in
            if let path = item.fileURLPath { return shellEscape(path) }
            return item.string
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// POSIX single-quote escaping so a pasted file path survives the shell
    /// intact regardless of spaces or metacharacters.
    static func shellEscape(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public init() throws {
        guard let config = ghostty_config_new() else { throw GhosttyError.configFailed }
        // Reuse the user's regular Ghostty config for fonts/theme/shell-integration.
        ghostty_config_load_default_files(config)
        ghostty_config_finalize(config)
        self.config = config

        var runtime = ghostty_runtime_config_s()
        runtime.userdata = Unmanaged.passUnretained(self).toOpaque()
        runtime.supports_selection_clipboard = false

        runtime.wakeup_cb = { userdata in
            guard let userdata else { return }
            let rt = Unmanaged<GhosttyRuntime>.fromOpaque(userdata).takeUnretainedValue()
            DispatchQueue.main.async { rt.tick() }
        }

        runtime.action_cb = { app, target, action in
            GhosttyRuntime.handleAction(app, target: target, action: action)
        }

        runtime.close_surface_cb = { userdata, processAlive in
            guard let userdata else { return }
            let view = Unmanaged<GhosttySurfaceView>.fromOpaque(userdata).takeUnretainedValue()
            DispatchQueue.main.async {
                view.runtime?.delegate?.surfaceCloseRequested(view, processAlive: processAlive)
            }
        }

        runtime.read_clipboard_cb = { userdata, location, state in
            guard let userdata, location == GHOSTTY_CLIPBOARD_STANDARD else { return false }
            let view = Unmanaged<GhosttySurfaceView>.fromOpaque(userdata).takeUnretainedValue()
            guard let surface = view.surface else { return false }
            let items = (NSPasteboard.general.pasteboardItems ?? []).map { item in
                GhosttyRuntime.PasteboardItem(
                    fileURLPath: item.propertyList(forType: .fileURL)
                        .flatMap { NSURL(pasteboardPropertyList: $0, ofType: .fileURL) as URL? }
                        .flatMap { $0.isFileURL ? $0.path : nil },
                    string: item.string(forType: .string))
            }
            // Nothing text-like on the pasteboard: return false so the paste
            // binding falls through to the terminal instead of pasting an
            // empty string.
            guard let str = GhosttyRuntime.clipboardString(from: items) else { return false }
            str.withCString { ptr in
                ghostty_surface_complete_clipboard_request(surface, ptr, state, false)
            }
            return true
        }

        runtime.confirm_read_clipboard_cb = { userdata, str, state, _ in
            // v1: always allow paste.
            guard let userdata else { return }
            let view = Unmanaged<GhosttySurfaceView>.fromOpaque(userdata).takeUnretainedValue()
            guard let surface = view.surface else { return }
            ghostty_surface_complete_clipboard_request(surface, str, state, true)
        }

        runtime.write_clipboard_cb = { _, location, contents, count, _ in
            guard location == GHOSTTY_CLIPBOARD_STANDARD, let contents else { return }
            for i in 0..<count {
                let item = contents[i]
                guard let mime = item.mime, let data = item.data,
                      String(cString: mime).hasPrefix("text/") else { continue }
                let str = String(cString: data)
                DispatchQueue.main.async {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(str, forType: .string)
                }
                break
            }
        }

        guard let app = ghostty_app_new(&runtime, config) else {
            throw GhosttyError.appFailed
        }
        self.app = app
    }

    func tick() {
        guard let app else { return }
        ghostty_app_tick(app)
    }

    public func setFocus(_ focused: Bool) {
        guard let app else { return }
        ghostty_app_set_focus(app, focused)
    }

    private static func handleAction(
        _ app: ghostty_app_t?, target: ghostty_target_s, action: ghostty_action_s
    ) -> Bool {
        guard let app, let userdata = ghostty_app_userdata(app) else { return false }
        let rt = Unmanaged<GhosttyRuntime>.fromOpaque(userdata).takeUnretainedValue()

        func surfaceView() -> GhosttySurfaceView? {
            guard target.tag == GHOSTTY_TARGET_SURFACE,
                  let s = target.target.surface,
                  let ud = ghostty_surface_userdata(s) else { return nil }
            return Unmanaged<GhosttySurfaceView>.fromOpaque(ud).takeUnretainedValue()
        }

        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            guard let view = surfaceView(),
                  let cTitle = action.action.set_title.title else { return false }
            let title = String(cString: cTitle)
            DispatchQueue.main.async {
                view.title = title
                rt.delegate?.surfaceTitleChanged(view, title: title)
            }
            return true

        case GHOSTTY_ACTION_PWD:
            guard let view = surfaceView(),
                  let cPwd = action.action.pwd.pwd else { return false }
            let pwd = String(cString: cPwd)
            DispatchQueue.main.async {
                view.currentPwd = pwd
                // First pwd report means the shell is at a prompt — safe to
                // replay a restored foreground command.
                view.flushPendingCommand()
                rt.delegate?.surfacePwdChanged(view, pwd: pwd)
            }
            return true

        case GHOSTTY_ACTION_RING_BELL:
            let view = surfaceView()
            DispatchQueue.main.async {
                NSSound.beep()
                if let view { rt.delegate?.surfaceBellRang(view) }
            }
            return true

        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            guard let view = surfaceView() else { return false }
            let notification = action.action.desktop_notification
            let title = notification.title.map { String(cString: $0) } ?? ""
            let body = notification.body.map { String(cString: $0) } ?? ""
            DispatchQueue.main.async {
                rt.delegate?.surfaceNotification(view, title: title, body: body)
            }
            return true

        case GHOSTTY_ACTION_OPEN_URL:
            guard let view = surfaceView() else { return false }
            let openURL = action.action.open_url
            guard let base = openURL.url, openURL.len > 0 else { return false }
            // Not necessarily NUL-terminated — honor len.
            let url = String(decoding: UnsafeRawBufferPointer(
                start: base, count: Int(openURL.len)), as: UTF8.self)
            DispatchQueue.main.async {
                rt.delegate?.surfaceOpenURL(view, url: url)
            }
            return true

        case GHOSTTY_ACTION_NEW_TAB, GHOSTTY_ACTION_NEW_WINDOW:
            DispatchQueue.main.async { rt.delegate?.newTabRequested() }
            return true

        case GHOSTTY_ACTION_MOUSE_SHAPE, GHOSTTY_ACTION_MOUSE_VISIBILITY,
             GHOSTTY_ACTION_MOUSE_OVER_LINK:
            return true // accepted, no-op in v1

        default:
            return false
        }
    }
}
