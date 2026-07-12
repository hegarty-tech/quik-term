import AppKit
import GhosttyKit

public final class GhosttySurfaceView: NSView {
    public private(set) var surface: ghostty_surface_t?
    weak var runtime: GhosttyRuntime?
    public var title: String = "Terminal"
    public var currentPwd: String?
    /// Fired when this surface becomes first responder — pane focus tracking.
    public var onFocus: (() -> Void)?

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

    public override var acceptsFirstResponder: Bool { true }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncSurfaceSize()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let surface else { return }
        let scale = window?.backingScaleFactor ?? 2.0
        ghostty_surface_set_content_scale(surface, Double(scale), Double(scale))
        syncSurfaceSize()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let surface, let screen = window?.screen,
              let number = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return }
        ghostty_surface_set_display_id(surface, number.uint32Value)
        syncSurfaceSize()
    }

    private func syncSurfaceSize() {
        guard let surface, bounds.width > 0, bounds.height > 0 else { return }
        let backing = convertToBacking(bounds.size)
        ghostty_surface_set_size(surface, UInt32(backing.width), UInt32(backing.height))
    }

    public override func becomeFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, true) }
        onFocus?()
        return super.becomeFirstResponder()
    }

    public override func resignFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, false) }
        return super.resignFirstResponder()
    }

    public func setOccluded(_ occluded: Bool) {
        if let surface { ghostty_surface_set_occlusion(surface, !occluded) }
    }

    /// Net font-zoom steps applied to this surface (0 = default size).
    /// Tracked here because libghostty exposes no font-size getter.
    public private(set) var zoomSteps: Int = 0

    /// Zooms the terminal font by `steps` points (positive = larger).
    public func adjustFontSize(steps: Int) {
        guard let surface, steps != 0 else { return }
        let action = steps > 0 ? "increase_font_size:1" : "decrease_font_size:1"
        for _ in 0..<abs(steps) {
            _ = action.withCString {
                ghostty_surface_binding_action(surface, $0, UInt(strlen($0)))
            }
        }
        zoomSteps += steps
    }

    public func resetFontSize() {
        guard let surface else { return }
        _ = "reset_font_size".withCString {
            ghostty_surface_binding_action(surface, $0, UInt(strlen($0)))
        }
        zoomSteps = 0
    }

    /// Shell-quoted command line of whatever is running in the foreground,
    /// or nil when the shell is idle.
    public var foregroundCommand: String? {
        guard let surface else { return nil }
        return ForegroundCommand.capture(pid: ghostty_surface_foreground_pid(surface))
    }

    private var pendingCommand: String?

    /// Queues a command to be typed into the shell once it is ready
    /// (first pwd report), with a timeout fallback for shells without
    /// integration.
    public func runWhenReady(_ command: String) {
        pendingCommand = command
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.flushPendingCommand()
        }
    }

    func flushPendingCommand() {
        guard let command = pendingCommand, let surface else { return }
        pendingCommand = nil
        let line = command + "\r"
        line.withCString { ptr in
            ghostty_surface_text(surface, ptr, UInt(strlen(ptr)))
        }
    }

    private static func ghosttyMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var mods = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
        return ghostty_input_mods_e(rawValue: mods)
    }

    public override func keyDown(with event: NSEvent) {
        handleKey(event, action: GHOSTTY_ACTION_PRESS)
    }

    public override func keyUp(with event: NSEvent) {
        handleKey(event, action: GHOSTTY_ACTION_RELEASE)
    }

    private func handleKey(_ event: NSEvent, action: ghostty_input_action_e) {
        guard let surface else { return }
        var key = ghostty_input_key_s()
        key.action = action
        key.mods = Self.ghosttyMods(event.modifierFlags)
        key.keycode = UInt32(event.keyCode)
        key.composing = false
        key.unshifted_codepoint =
            event.charactersIgnoringModifiers?.unicodeScalars.first?.value ?? 0

        let text = event.characters ?? ""
        if action == GHOSTTY_ACTION_PRESS, !text.isEmpty,
           !event.modifierFlags.contains(.command) {
            text.withCString { ptr in
                key.text = ptr
                _ = ghostty_surface_key(surface, key)
            }
        } else {
            _ = ghostty_surface_key(surface, key)
        }
    }

    public override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self))
        super.updateTrackingAreas()
    }

    private func sendMouseButton(
        _ event: NSEvent, state: ghostty_input_mouse_state_e,
        button: ghostty_input_mouse_button_e
    ) {
        guard let surface else { return }
        _ = ghostty_surface_mouse_button(
            surface, state, button, Self.ghosttyMods(event.modifierFlags))
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        sendMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
    }
    public override func mouseUp(with event: NSEvent) {
        sendMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
    }
    public override func rightMouseDown(with event: NSEvent) {
        sendMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT)
    }
    public override func rightMouseUp(with event: NSEvent) {
        sendMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT)
    }

    private func sendMousePos(_ event: NSEvent) {
        guard let surface else { return }
        let pos = convert(event.locationInWindow, from: nil)
        // libghostty expects top-left-origin coordinates.
        ghostty_surface_mouse_pos(
            surface, pos.x, frame.height - pos.y,
            Self.ghosttyMods(event.modifierFlags))
    }

    public override func mouseMoved(with event: NSEvent) { sendMousePos(event) }
    public override func mouseDragged(with event: NSEvent) { sendMousePos(event) }

    /// Maps `NSEvent.Phase` (an AppKit bit-flag `OptionSet`) to the sequential
    /// momentum values `ghostty_input_mouse_momentum_e` expects.
    private static func ghosttyMomentum(_ phase: NSEvent.Phase) -> Int32 {
        let momentum: ghostty_input_mouse_momentum_e
        switch phase {
        case .began: momentum = GHOSTTY_MOUSE_MOMENTUM_BEGAN
        case .stationary: momentum = GHOSTTY_MOUSE_MOMENTUM_STATIONARY
        case .changed: momentum = GHOSTTY_MOUSE_MOMENTUM_CHANGED
        case .ended: momentum = GHOSTTY_MOUSE_MOMENTUM_ENDED
        case .cancelled: momentum = GHOSTTY_MOUSE_MOMENTUM_CANCELLED
        case .mayBegin: momentum = GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
        default: momentum = GHOSTTY_MOUSE_MOMENTUM_NONE
        }
        return Int32(momentum.rawValue)
    }

    /// Builds `ghostty_input_scroll_mods_t`, a packed bitmask matching Ghostty
    /// core's `ScrollMods`: bit 0 is the high-precision flag, bits 1-3 are the
    /// momentum phase. Ghostty core itself multiplies non-precision deltas by
    /// the cell height, so we must NOT pre-scale the raw deltas here.
    private static func ghosttyScrollMods(_ event: NSEvent, precision: Bool) -> ghostty_input_scroll_mods_t {
        var mods: Int32 = precision ? 0b0000_0001 : 0
        mods |= ghosttyMomentum(event.momentumPhase) << 1
        return ghostty_input_scroll_mods_t(mods)
    }

    public override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        var x = event.scrollingDeltaX
        var y = event.scrollingDeltaY
        let precision = event.hasPreciseScrollingDeltas
        if precision {
            // Matches upstream Ghostty's 2x speed multiplier for high-precision
            // (trackpad/Magic Mouse) deltas. Non-precision deltas are left
            // unscaled: Ghostty core multiplies them by cell height itself.
            x *= 2
            y *= 2
        }
        ghostty_surface_mouse_scroll(surface, x, y, Self.ghosttyScrollMods(event, precision: precision))
    }
}
