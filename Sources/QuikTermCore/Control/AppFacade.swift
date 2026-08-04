import QuikTermControl

/// A control-command failure with its wire code. Messages are meant for
/// agents' logs — short, factual, includes the offending handle.
struct ControlFailure: Error, Equatable {
    let code: ControlErrorCode
    let message: String
}

/// Everything the control router may do to the app, and nothing more.
/// AppDelegate implements it against TabManager; tests implement fakes.
/// All calls arrive on the main thread. `pane: nil` means the focused pane.
protocol AppFacade: AnyObject {
    func appVersion() -> String
    func listTabs() -> [TabInfo]
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String)
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure>
    /// Sets the split ratio of the split that *directly contains* `pane`,
    /// where `ratio` is that pane's own share. A split node has no id, so a
    /// pane it contains is how the wire names it; every pane has at most one
    /// parent split, so this is unambiguous even when nested. A pane with no
    /// parent split answers `notFound`.
    func setSplitRatio(pane: String, ratio: Double) -> ControlFailure?
    func focus(target: String) -> ControlFailure?
    func close(target: String) -> ControlFailure?
    func namePane(_ pane: String?, name: String) -> ControlFailure?
    func titleTab(_ tab: String, title: String) -> ControlFailure?
    /// Sets or clears a pane's accent colour. `color` is a `TabColor` raw
    /// value; nil clears. An unrecognised name is `notFound` — validated at
    /// the facade so every caller (CLI, remote, peer) gets one rule.
    func colorPane(_ pane: String?, color: String?) -> ControlFailure?
    /// The same for a tab.
    func colorTab(_ tab: String, color: String?) -> ControlFailure?
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure>
    func run(pane: String?, command: String) -> ControlFailure?
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure>
    /// The app-owned pty behind a pane target (nil = focused pane).
    func muxSession(target: String?) -> Result<PtySession, ControlFailure>

    // MARK: - Panel

    /// Whether the slide-out panel is currently on screen.
    func panelVisible() -> Bool
    /// Shows or hides the slide-out panel.
    ///
    /// Deliberately reachable from the control socket but *not* from the
    /// browser (the palette's "Hide Panel" is desktop-only, see
    /// `paletteEntries`). The two are different trust domains: the control
    /// socket is a 0700 unix socket rooted under the user's own
    /// `QuikPaths.applicationSupport`, whereas a remote client is on the
    /// network. It exists so `resize_policy` is verifiable end to end —
    /// panel visibility is the input that policy is a function of.
    func setPanelVisible(_ visible: Bool)

    // MARK: - Palette

    /// Everything the remote command palette can show: the user's saved
    /// commands, their saved tabs, and the (deliberately short) list of
    /// non-destructive app actions. Quit, Hide Panel, and Edit Config are
    /// desktop-only — a browser client should never be able to reach for
    /// them.
    func paletteEntries() -> PalettePayload
    /// Runs a `PaletteCommand` by id in `pane` (nil = focused pane).
    func runPaletteCommand(id: String, pane: String?) -> ControlFailure?
    /// Reopens a `SavedTab` by id (or focuses it if already open).
    func openSavedTab(id: String) -> ControlFailure?
    /// Snapshots the active tab under `name`.
    func saveCurrentTab(name: String) -> ControlFailure?
    /// Runs a built-in app action by id. v1: "reload-config" only.
    func runPaletteAction(id: String) -> ControlFailure?

    // MARK: - Browser

    /// Opens `url` in a browser tab — reusing the active tab when it is
    /// already a browser, else opening a new one (the rule bookmarks
    /// follow). Refuses this QuikTerm's own remote address with a failure
    /// and opens *nothing*: a script must be told, where a human typing
    /// the same URL gets a rendered explanation page instead.
    func openBrowser(url: String) -> ControlFailure?
    /// A browser tab's current address. `target` is a resolved %/@ id, or
    /// nil for the active tab; a target that is not a browser answers
    /// not_found.
    func browserURL(target: String?) -> Result<String, ControlFailure>

    // MARK: - Filesystem

    /// Lists `path` (nil = the focused pane's cwd, else `NSHomeDirectory()`).
    func listDirectory(path: String?) -> Result<FsListing, ControlFailure>
    /// Types `cd <quoted path>` + Return into `pane` (nil = focused pane).
    func changeDirectory(pane: String?, path: String) -> ControlFailure?
    /// Opens `path` with the desktop's own opener (`[open_with]` honoured).
    func openPath(_ path: String) -> ControlFailure?
}

/// Seam for time so wait-loops test with a manual clock.
protocol ControlScheduling: AnyObject {
    func after(_ seconds: Double, _ work: @escaping () -> Void)
}
