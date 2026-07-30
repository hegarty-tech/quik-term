import AppKit

extension NSView {
    /// The browser pane, if this pane is one. The counterpart to
    /// `paneSurface`: a pane has one or the other, never both.
    public var paneBrowser: BrowserPaneView? { self as? BrowserPaneView }
}

extension Tab {
    /// A browser tab is one whose only pane is a browser. Splitting a
    /// browser tab is refused (`AppControlFacade.split` checks
    /// `paneBrowser` before calling `TabManager.split`), so "single pane"
    /// is an invariant, not a coincidence -- but it is checked rather than
    /// assumed here too.
    public var isBrowser: Bool {
        panes.count == 1 && panes[0].paneBrowser != nil
    }
}
