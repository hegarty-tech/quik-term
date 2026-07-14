import AppKit

public final class PanelController: NSObject, NSWindowDelegate {
    public let panel = SlidePanel()
    public let contentContainer = NSView()

    private var config: QuikConfig
    private var horizontalThickness: CGFloat
    private var verticalThickness: CGFloat
    private var animating = false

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

    private var targetScreen: NSScreen {
        switch config.screen {
        case .main:
            return NSScreen.screens.first { $0.frame.origin == .zero }
                ?? NSScreen.main ?? NSScreen.screens[0]
        case .mouse:
            let mouse = NSEvent.mouseLocation
            return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
                ?? NSScreen.main ?? NSScreen.screens[0]
        }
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
        panel.level = restLevel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let responder = preferredFirstResponder {
            panel.makeFirstResponder(responder)
        }
    }

    public func show() {
        guard !animating else { return }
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
        panel.makeKeyAndOrderFront(nil)
        // Take keyboard focus immediately — deferring activation to the
        // animation completion leaves keystrokes going to the previous app
        // during the slide-in.
        NSApp.activate(ignoringOtherApps: true)
        if let responder = preferredFirstResponder {
            panel.makeFirstResponder(responder)
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = config.animationDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(onscreen, display: true)
            panel.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.panel.level = self.restLevel
            self.panel.makeKey()
            if let responder = self.preferredFirstResponder {
                self.panel.makeFirstResponder(responder)
            }
            NSApp.activate(ignoringOtherApps: true)
            self.animating = false
        })
    }

    public func hide() {
        guard !animating, isShown else { return }
        animating = true
        isShown = false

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
    public func apply(config: QuikConfig) {
        self.config = config
        applyLevel()
        if isShown {
            let vf = (panel.screen ?? targetScreen).visibleFrame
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
