import AppKit

public final class PanelController: NSObject, NSWindowDelegate {
    public let panel = SlidePanel()
    public let contentContainer = NSView()

    private var config: QuikConfig
    private var horizontalThickness: CGFloat
    private var verticalThickness: CGFloat
    private var animating = false

    /// The application that was frontmost when we last took focus. Now that
    /// the panel is an activating panel, summoning it deactivates whatever the
    /// user was in; we remember that app so `hide()` can hand focus back to
    /// it, the way a quake terminal should. Nil when we were summoned from our
    /// own app or nothing else was frontmost.
    private var previousApp: NSRunningApplication?

    public weak var preferredFirstResponder: NSResponder?
    public var onThicknessChanged: ((Edge, CGFloat) -> Void)?
    public var onVisibilityChanged: ((Bool) -> Void)?
    public private(set) var isShown = false

    public init(config: QuikConfig,
                thickness: (horizontal: CGFloat, vertical: CGFloat)) {
        self.config = config
        self.horizontalThickness = thickness.horizontal
        self.verticalThickness = thickness.vertical
        super.init()
        panel.delegate = self
        contentContainer.autoresizingMask = [.width, .height]
        panel.contentView = contentContainer
        applyLevel()
    }

    /// The panel's level when not animating: above everything
    /// (always_on_top, the default) or an ordinary window that other
    /// apps can cover.
    var restLevel: NSWindow.Level {
        config.alwaysOnTop ? .floating : .normal
    }

    private func applyLevel() {
        panel.isFloatingPanel = config.alwaysOnTop
        if !animating {
            panel.level = restLevel
        }
    }

    public var edge: Edge { config.edge }

    public func thickness(for edge: Edge) -> CGFloat {
        edge.isHorizontal ? horizontalThickness : verticalThickness
    }

    public var currentThickness: CGFloat {
        get { config.edge.isHorizontal ? horizontalThickness : verticalThickness }
        set {
            if config.edge.isHorizontal { horizontalThickness = newValue }
            else { verticalThickness = newValue }
        }
    }

    /// Adapter over `ScreenResolver`: gathers live AppKit state, delegates the
    /// rules. Recomputed on every show, so unplugging the configured display
    /// drops the panel to main and plugging it back in returns it there, with
    /// no state to invalidate.
    private var targetScreen: NSScreen {
        let screens = NSScreen.screens
        // Restores the rescue rung the resolver rewrite dropped. An empty
        // screen list during display reconfiguration must not trap: v1.2.1
        // and v1.2.2 were both crash fixes, and a misplaced panel beats a
        // dead app.
        guard !screens.isEmpty else { return NSScreen.main ?? NSScreen.screens[0] }
        let mainIndex = NSScreen.main.flatMap { screens.firstIndex(of: $0) } ?? 0
        let i = ScreenResolver.index(
            for: config.screen,
            names: screens.map(\.localizedName),
            frames: screens.map(\.frame),
            mouse: NSEvent.mouseLocation,
            mainIndex: mainIndex)
        return screens[i]
    }

    /// True when the panel is shown, focused, and the app is active.
    private var isFocused: Bool {
        NSApp.isActive && panel.isKeyWindow
    }

    public func toggle() {
        if isShown {
            // If the panel is visible but doesn't have focus (e.g. another
            // app is active on top of it), bring it into focus rather than
            // hiding it. Only hide when it's already the focused window.
            if isFocused { hide() } else { focus() }
        } else {
            show()
        }
    }

    /// Raises the already-shown panel and takes keyboard focus.
    public func focus() {
        guard !animating, isShown else { return }
        capturePreviousApp()
        panel.level = restLevel
        grabFocus()
    }

    /// Takes keyboard focus, retrying on later event-loop ticks until the
    /// panel is actually the key window. A nonactivating panel summoned by
    /// global hotkey is frequently NOT key after a single
    /// `makeKeyAndOrderFront` — macOS assigns key-window status over a
    /// variable number of ticks — which left the panel looking focused
    /// while keystrokes and dictation went to the app behind it. Mirrors
    /// Ghostty's `QuickTerminalController.makeWindowKey`.
    /// Remembers the current frontmost app (unless it's us) so `hide()` can
    /// restore it. Call before taking focus, while another app is still front.
    private func capturePreviousApp() {
        guard !NSApp.isActive,
              let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != NSRunningApplication.current.processIdentifier
        else { return }
        previousApp = front
    }

    /// Hands focus back to whatever was frontmost before we were summoned.
    private func restorePreviousApp() {
        guard let app = previousApp else { return }
        previousApp = nil
        guard !app.isTerminated else { return }
        app.activate()
    }

    private func grabFocus(retries: Int = 10) {
        guard isShown else { return }
        // Activate so QuikTerm becomes the OS frontmost application, not just
        // a key window. This only takes effect because the panel is an
        // activating panel (see SlidePanel): a nonactivating panel would let
        // us be key while some other app stayed frontmost, so external
        // "paste into the frontmost app" tools (Raycast dictation, clipboard
        // managers) would paste into that other app instead of our panel.
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        // `IfNeeded` because this is a retry loop: without it every one of
        // the (up to eleven) attempts re-points at the same pane, and a pane
        // that forwards first responder to a child hands it back each time.
        // For a browser tab that is a WebKit resign/become round-trip per
        // attempt, and it also stole focus back from the URL bar.
        if let responder = preferredFirstResponder {
            panel.makeFirstResponderIfNeeded(responder)
        }
        guard !panel.isKeyWindow, retries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
            self?.grabFocus(retries: retries - 1)
        }
    }

    public func show() {
        guard !animating else { return }
        capturePreviousApp()
        animating = true
        isShown = true
        onVisibilityChanged?(true)

        let vf = targetScreen.visibleFrame
        let thickness = PanelGeometry.clampThickness(
            currentThickness, edge: config.edge, visibleFrame: vf)
        currentThickness = thickness
        let offscreen = PanelGeometry.offscreenFrame(
            edge: config.edge, visibleFrame: vf, thickness: thickness)
        let onscreen = PanelGeometry.onscreenFrame(
            edge: config.edge, visibleFrame: vf, thickness: thickness)

        panel.setFrame(offscreen, display: false)
        panel.alphaValue = 0
        // popUpMenu level lets the panel render above the menu bar while
        // animating in from the top edge; lowered afterward so IME popups work.
        panel.level = .popUpMenu
        // Start grabbing focus immediately (the retry loop keeps trying
        // through the slide-in) so keystrokes don't land in the previously
        // active app during the animation.
        grabFocus()

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = config.animationDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(onscreen, display: true)
            panel.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.panel.level = self.restLevel
            self.animating = false
            // Re-assert focus now that the window is fully on-screen; the
            // retry loop settles any key-window assignment lost mid-slide.
            self.grabFocus()
        })
    }

    public func hide() {
        guard !animating, isShown else { return }
        animating = true
        isShown = false

        // Hand focus back to whoever we took it from, BEFORE animating out:
        // once the slide-out completes macOS would otherwise pick some other
        // window to bring forward.
        restorePreviousApp()

        let vf = (panel.screen ?? targetScreen).visibleFrame
        let offscreen = PanelGeometry.offscreenFrame(
            edge: config.edge, visibleFrame: vf, thickness: currentThickness)

        panel.level = .popUpMenu
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = config.animationDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(offscreen, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.panel.orderOut(nil)
            self.panel.level = self.restLevel
            self.animating = false
            self.onVisibilityChanged?(false)
        })
    }

    /// Re-applies config (edge/screen/duration/level changes).
    /// Repositions instantly if currently shown.
    public func apply(config newConfig: QuikConfig) {
        let screenChanged = newConfig.screen != config.screen
        self.config = newConfig
        applyLevel()
        if isShown {
            let vf = ScreenResolver.reframeFrame(
                screenChanged: screenChanged,
                currentFrame: panel.screen?.visibleFrame,
                targetFrame: targetScreen.visibleFrame)
            let thickness = PanelGeometry.clampThickness(
                currentThickness, edge: config.edge, visibleFrame: vf)
            currentThickness = thickness
            panel.setFrame(
                PanelGeometry.onscreenFrame(
                    edge: config.edge, visibleFrame: vf, thickness: thickness),
                display: true)
        }
    }

    /// Live drag-resize support (Task 13): grow/shrink thickness by delta.
    public func resizeBy(delta: CGFloat) {
        let vf = targetScreen.visibleFrame
        let thickness = PanelGeometry.clampThickness(
            currentThickness + delta, edge: config.edge, visibleFrame: vf)
        currentThickness = thickness
        panel.setFrame(
            PanelGeometry.onscreenFrame(
                edge: config.edge, visibleFrame: vf, thickness: thickness),
            display: true)
    }

    public func endResize() {
        onThicknessChanged?(config.edge, currentThickness)
    }
}
