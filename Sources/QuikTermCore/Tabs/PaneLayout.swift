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

    public init(sideBySide: Bool) {
        super.init(frame: .zero)
        isVertical = sideBySide
        dividerStyle = .thin
        delegate = self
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
