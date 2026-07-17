import AppKit

/// A pane: a `GhosttySurfaceView` with an optional title strip pinned above
/// it. The strip is shown only while the tab is split, so a single pane is
/// laid out identically to a bare surface.
public final class PaneContainer: NSView {
    public let surface: GhosttySurfaceView
    private let titleBar = PaneTitleBar()

    public var customTitle: String? { didSet { refreshTitle() } }
    public var color: TabColor? { didSet { refreshTitle() } }
    public var showsTitleBar: Bool = false {
        didSet { guard showsTitleBar != oldValue else { return }; needsLayout = true }
    }
    private var active = true

    public var onRenameRequested: ((PaneContainer) -> Void)?
    public var onColorChanged: ((PaneContainer) -> Void)?
    public var onFocusRequested: ((PaneContainer) -> Void)?

    public init(surface: GhosttySurfaceView) {
        self.surface = surface
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        addSubview(surface)
        addSubview(titleBar)
        titleBar.onFocusRequested = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.surface)
            self.onFocusRequested?(self)
        }
        titleBar.onRename = { [weak self] in
            guard let self else { return }
            self.onRenameRequested?(self)
        }
        titleBar.onColor = { [weak self] picked in
            guard let self else { return }
            self.color = picked
            self.onColorChanged?(self)
        }
        refreshTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public override var isFlipped: Bool { true }

    public override var acceptsFirstResponder: Bool { true }
    public override func becomeFirstResponder() -> Bool {
        window?.makeFirstResponder(surface) ?? false
    }

    public override func layout() {
        super.layout()
        let stripH = showsTitleBar ? PaneTitleBar.height : 0
        titleBar.isHidden = !showsTitleBar
        titleBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: stripH)
        surface.frame = NSRect(x: 0, y: stripH,
                               width: bounds.width, height: bounds.height - stripH)
    }

    public func setActive(_ active: Bool) {
        self.active = active
        refreshTitle()
    }

    public func refreshTitle() {
        titleBar.update(
            title: paneDisplayTitle(customTitle: customTitle, cwd: surface.currentPwd),
            color: color, active: active)
    }
}
