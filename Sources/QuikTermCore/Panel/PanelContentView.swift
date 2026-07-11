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

    public func setTerminalView(_ view: NSView?) {
        terminalView?.removeFromSuperview()
        terminalView = view
        if let view {
            addSubview(view)
            if let responderView = view as? GhosttySurfaceView {
                window?.makeFirstResponder(responderView)
            }
        }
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
            let w: CGFloat = 140
            tabBar.frame = NSRect(x: 0, y: 0, width: w, height: b.height)
            terminalView?.frame = NSRect(x: w, y: 0, width: b.width - w, height: b.height)
        case .right:
            let w: CGFloat = 140
            tabBar.frame = NSRect(x: b.width - w, y: 0, width: w, height: b.height)
            terminalView?.frame = NSRect(x: 0, y: 0, width: b.width - w, height: b.height)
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
