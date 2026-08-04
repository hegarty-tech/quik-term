import AppKit

public enum PaneDirection {
    case left, right, up, down

    /// True when the move/resize runs along the horizontal axis, i.e. it
    /// concerns a side-by-side split (vertical divider).
    var isHorizontalAxis: Bool { self == .left || self == .right }

    /// Moving toward the top/left shrinks the leading pane of a split.
    var shrinksLeading: Bool { self == .left || self == .up }
}

/// Thin-divider binary split view hosting terminal panes. Always has
/// exactly two arranged subviews (leaves or nested splits).
public final class PaneSplitView: NSSplitView, NSSplitViewDelegate {
    /// Smallest edge a pane can be dragged or keyed down to.
    public static let minPaneSize: CGFloat = 80

    /// Fired once, when the user lets go of the divider — **not** while it
    /// moves. Only a mirrored tab sets it (see `RemoteTabHost`), and only
    /// because of what a mirror's ratio change costs: every `set-ratio`
    /// provokes a `sessions` broadcast from the peer, and that push
    /// reconciles the divider. A stream of them during a drag would put the
    /// peer's idea of the divider on screen a round trip behind the mouse,
    /// fighting the cursor the whole way down. One message on release is
    /// both correct and invisible.
    ///
    /// Deliberately mirrors `ResizeHandleView.onDragEnd`, the panel's own
    /// grab strip, which exists for the same reason.
    public var onDividerDragEnd: ((PaneSplitView) -> Void)?

    public init(sideBySide: Bool) {
        super.init(frame: .zero)
        isVertical = sideBySide
        dividerStyle = .thin
        delegate = self
    }

    /// `NSSplitView.mouseDown` runs AppKit's own modal tracking loop for the
    /// divider and does not return until the mouse is up, so "after super"
    /// **is** drag end. There is no delegate callback for it: the only ones
    /// AppKit offers (`splitViewDidResizeSubviews`) fire continuously, which
    /// is precisely what must not happen here.
    ///
    /// Events that miss the divider land on the arranged subviews, not here,
    /// so this is effectively divider-only; a stray fire would send the
    /// ratio the divider already has, which the peer applies as a no-op.
    public override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        onDividerDragEnd?(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public var totalExtent: CGFloat { isVertical ? bounds.width : bounds.height }

    /// Divider position = leading pane's extent (NSSplitView is flipped,
    /// so this measures from the top/left).
    public var dividerPosition: CGFloat {
        let f = arrangedSubviews[0].frame
        return isVertical ? f.width : f.height
    }

    public func splitView(_ splitView: NSSplitView,
                          constrainMinCoordinate proposedMinimumPosition: CGFloat,
                          ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(proposedMinimumPosition, Self.minPaneSize)
    }

    public func splitView(_ splitView: NSSplitView,
                          constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                          ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(proposedMaximumPosition, totalExtent - Self.minPaneSize)
    }
}
