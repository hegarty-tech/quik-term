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
    /// Copies files on **this** Mac to the machine a mirrored pane's shell runs
    /// on, and answers with that machine's own paths for them.
    ///
    /// Asked by `GhosttySurfaceView.remotePasteText` for a mirrored pane only.
    /// The surface cannot answer it itself: the transport belongs to the tab's
    /// `RemoteTabHost`, and a surface knows nothing about tabs.
    ///
    /// `completion` fires exactly once, on main. **A `.failed` must leave
    /// nothing typed** — see `RemotePaste`.
    func surfaceSendFilesToPeer(_ view: GhosttySurfaceView, paths: [String],
                                completion: @escaping (PeerDropResult) -> Void)
    /// The display name of the peer a mirrored pane belongs to, for the
    /// sentences a person reads. Nil for an ordinary pane.
    func surfacePeerName(_ view: GhosttySurfaceView) -> String?
}

public final class GhosttyRuntime {
    public private(set) var app: ghostty_app_t?
    private var config: ghostty_config_t?
    public weak var delegate: GhosttyRuntimeDelegate?

    public init() throws {
        guard let config = ghostty_config_new() else { throw GhosttyError.configFailed }
        // QuikTerm's own defaults go in first so the user's regular Ghostty
        // config (fonts/theme/shell-integration), loaded next, wins any
        // conflict.
        Self.loadQuikTermDefaults(into: config)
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
            guard view.surface != nil else { return false }
            // Resolve text, file URLs, or a materialized image path from the
            // pasteboard. Nil means nothing paste-worthy, so return false and
            // let the paste binding fall through instead of pasting "".
            let items = ClipboardPaste.resolve(from: .general)
            guard let localText = ClipboardPaste.joined(items) else { return false }
            // May complete asynchronously (ssh remote transfer): libghostty
            // holds the request open until complete_clipboard_request runs.
            // Guard the surface again at completion — the pane can close
            // while scp is in flight.
            view.remotePasteText(items: items, localText: localText) { [weak view] text in
                guard let view, let surface = view.surface else { return }
                text.withCString { ptr in
                    ghostty_surface_complete_clipboard_request(surface, ptr, state, false)
                }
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

    /// Ghostty-config lines QuikTerm layers under the user's own config.
    /// cmd+x acts as copy: a terminal has nothing to cut, and an unbound
    /// cmd+x reads as a broken copy to macOS muscle memory.
    static let quikTermDefaults = """
        keybind = super+x=copy_to_clipboard
        """

    /// Parses `quikTermDefaults` into `config`. libghostty's C API only
    /// loads config from files, so the snippet goes through a temp file.
    static func loadQuikTermDefaults(into config: ghostty_config_t) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-ghostty-defaults-\(getpid())")
        guard (try? quikTermDefaults.write(to: url, atomically: true, encoding: .utf8)) != nil
        else { return }
        defer { try? FileManager.default.removeItem(at: url) }
        url.path.withCString { ghostty_config_load_file(config, $0) }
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
                view.onPwdChanged?()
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
