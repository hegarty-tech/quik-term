import AppKit
import GhosttyKit

public final class GhosttySurfaceView: NSView {
    public private(set) var surface: ghostty_surface_t?
    weak var runtime: GhosttyRuntime?
    public var title: String = "Terminal"
    public var currentPwd: String?

    public init(runtime: GhosttyRuntime, workingDirectory: String?) {
        self.runtime = runtime
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        guard let app = runtime.app else { return }
        var cfg = ghostty_surface_config_new()
        cfg.userdata = Unmanaged.passUnretained(self).toOpaque()
        cfg.platform_tag = GHOSTTY_PLATFORM_MACOS
        cfg.platform = ghostty_platform_u(
            macos: ghostty_platform_macos_s(
                nsview: Unmanaged.passUnretained(self).toOpaque()))
        cfg.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2.0)
        cfg.context = GHOSTTY_SURFACE_CONTEXT_TAB

        if let wd = workingDirectory {
            wd.withCString { ptr in
                cfg.working_directory = ptr
                self.surface = ghostty_surface_new(app, &cfg)
            }
        } else {
            self.surface = ghostty_surface_new(app, &cfg)
        }
        // libghostty installs its own layer on this NSView and renders on
        // its own thread; we never touch wantsLayer here.
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    deinit {
        if let surface { ghostty_surface_free(surface) }
    }
}
