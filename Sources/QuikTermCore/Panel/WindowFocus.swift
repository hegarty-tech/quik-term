import AppKit

extension NSWindow {
    /// `makeFirstResponder`, skipped when the keyboard is already *inside*
    /// `responder` -- i.e. when the window's first responder is that view or
    /// one of its descendants.
    ///
    /// Panes forward first responder to a child (`PaneContainer` to its
    /// `GhosttySurfaceView`, `BrowserPaneView` to its `WKWebView`), so
    /// `makeFirstResponder(pane)` is never a no-op even when focus is already
    /// where it belongs: AppKit resigns the child, re-points at the pane, and
    /// the pane hands it straight back. Measured on macOS 27 with a real
    /// `WKWebView` under a forwarding pane: ten repeat calls produced ten
    /// extra resign/become pairs on the web view, and each of those makes
    /// WebKit round-trip the focus/activity state to a separate web content
    /// process on the main thread.
    ///
    /// This matters because the app re-points at the same pane a lot:
    /// `PanelController.grabFocus` alone retries up to eleven times in 275ms
    /// on every panel show, and `tabsDidChange` re-applies focus on any tab
    /// list change, not just a switch.
    ///
    /// It also fixes a visible bug: a fresh browser tab focuses its URL bar,
    /// and any of those re-points used to yank focus out of it into the page.
    @discardableResult
    func makeFirstResponderIfNeeded(_ responder: NSResponder?) -> Bool {
        // Focus already inside the target? Leave it exactly where it is --
        // "focus this pane" is already satisfied, and which descendant holds
        // it (the web view, or the URL field's field editor) is a distinction
        // the caller does not have an opinion about.
        if let target = responder as? NSView,
           let current = firstResponder as? NSView,
           current === target || current.isDescendant(of: target) {
            return true
        }
        return makeFirstResponder(responder)
    }
}
