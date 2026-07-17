import AppKit

extension NSView {
    /// The terminal surface for a pane, whether the pane is a bare
    /// `GhosttySurfaceView` (pre-migration) or a `PaneContainer` wrapping one.
    var paneSurface: GhosttySurfaceView? {
        (self as? PaneContainer)?.surface ?? (self as? GhosttySurfaceView)
    }
}
