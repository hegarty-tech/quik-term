import AppKit

/// Slim grab strip along the panel's inner edge. Drag deltas are reported
/// as positive-= grow-thickness, already sign-adjusted per edge.
public final class ResizeHandleView: NSView {
    public var edge: Edge = .top {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    public var onDrag: ((CGFloat) -> Void)?
    public var onDragEnd: (() -> Void)?

    public static let thickness: CGFloat = 6

    public override func resetCursorRects() {
        addCursorRect(bounds,
                      cursor: edge.isHorizontal ? .resizeUpDown : .resizeLeftRight)
    }

    public override func mouseDragged(with event: NSEvent) {
        let delta: CGFloat
        switch edge {
        case .top: delta = event.deltaY        // drag down grows a top panel
        case .bottom: delta = -event.deltaY    // drag up grows a bottom panel
        case .left: delta = event.deltaX       // drag right grows a left panel
        case .right: delta = -event.deltaX     // drag left grows a right panel
        }
        onDrag?(delta)
    }

    public override func mouseUp(with event: NSEvent) {
        onDragEnd?()
    }
}
