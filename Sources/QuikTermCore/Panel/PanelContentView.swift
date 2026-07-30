import AppKit

/// Lays out the tab bar on its placement side with the terminal view
/// filling the remainder. Manual layout — placement changes at runtime.
public final class PanelContentView: NSView {
    public let tabBar: TabBarView
    private var terminalView: NSView?

    public var placement: TabBarPlacement = .bottom {
        didSet { needsLayout = true }
    }

    public let resizeHandle = ResizeHandleView()
    public var slideEdge: Edge = .top {
        didSet {
            resizeHandle.edge = slideEdge
            needsLayout = true
        }
    }

    public init(tabBar: TabBarView) {
        self.tabBar = tabBar
        super.init(frame: .zero)
        addSubview(tabBar)
        addSubview(resizeHandle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public func setTerminalView(_ view: NSView?, focus: NSView? = nil) {
        // Don't churn the hierarchy (and first responder) when the tab's
        // container is unchanged — e.g. a split inside the current tab.
        if terminalView !== view {
            terminalView?.removeFromSuperview()
            terminalView = view
            if let view { addSubview(view) }
        }
        // `IfNeeded`: this runs on every tab-list change, not just a switch,
        // and re-pointing at a pane that already holds focus costs a
        // resign/become round-trip inside the pane (see `WindowFocus`).
        if let focus { window?.makeFirstResponderIfNeeded(focus) }
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        let t = TabBarView.thickness
        let b = bounds
        switch placement {
        case .bottom:
            tabBar.frame = NSRect(x: 0, y: 0, width: b.width, height: t)
            terminalView?.frame = NSRect(x: 0, y: t, width: b.width, height: b.height - t)
        case .top:
            tabBar.frame = NSRect(x: 0, y: b.height - t, width: b.width, height: t)
            terminalView?.frame = NSRect(x: 0, y: 0, width: b.width, height: b.height - t)
        case .left:
            tabBar.frame = NSRect(x: 0, y: 0, width: t, height: b.height)
            terminalView?.frame = NSRect(x: t, y: 0, width: b.width - t, height: b.height)
        case .right:
            tabBar.frame = NSRect(x: b.width - t, y: 0, width: t, height: b.height)
            terminalView?.frame = NSRect(x: 0, y: 0, width: b.width - t, height: b.height)
        }
        tabBar.placement = placement

        let h = ResizeHandleView.thickness
        switch slideEdge {
        case .top:
            resizeHandle.frame = NSRect(x: 0, y: 0, width: b.width, height: h)
        case .bottom:
            resizeHandle.frame = NSRect(x: 0, y: b.height - h, width: b.width, height: h)
        case .left:
            resizeHandle.frame = NSRect(x: b.width - h, y: 0, width: h, height: b.height)
        case .right:
            resizeHandle.frame = NSRect(x: 0, y: 0, width: h, height: b.height)
        }
    }
}
