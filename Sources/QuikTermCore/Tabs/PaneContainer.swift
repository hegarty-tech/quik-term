import AppKit

/// A pane: a `GhosttySurfaceView` with an optional title strip pinned above
/// it. The strip is shown only while the tab is split, so a single pane is
/// laid out identically to a bare surface.
public final class PaneContainer: NSView {
    public let surface: GhosttySurfaceView
    private let titleBar = PaneTitleBar()

    public var customTitle: String? { didSet { refreshTitle() } }
    public var color: TabColor? { didSet { refreshTitle() } }
    /// The peer QuikTerm this pane's shell runs on, or nil for a local pane.
    ///
    /// Set once by `RemoteTabHost.createPane`, which is the only place a
    /// mirrored pane is built. The strip renders it as "<peer> · <title>" so
    /// a user focused inside the pane — where the tab strip is out of the
    /// corner of their eye — can still see whose machine they are typing on.
    ///
    /// Its presence is also what keeps the strip on for an *unsplit* mirrored
    /// tab (see `TabManager.updateFocusDimming`), which would otherwise be the
    /// common case with no marker in the pane at all.
    public var peerName: String? { didSet { refreshTitle() } }
    public var showsTitleBar: Bool = false {
        didSet { guard showsTitleBar != oldValue else { return }; needsLayout = true }
    }
    private var active = true

    public var onRenameRequested: ((PaneContainer) -> Void)?
    public var onColorChanged: ((PaneContainer) -> Void)?
    public var onFocusRequested: ((PaneContainer) -> Void)?

    /// Offered a colour before this pane takes it. Returning **true** means
    /// someone else owns the change and this pane must NOT apply it.
    ///
    /// It exists for exactly one case: a pane mirroring a peer QuikTerm,
    /// whose colour — like its title, its splits and its ratios — is written
    /// by the peer and arrives back as a `sessions` push. Setting it here as
    /// well would make the pane a second writer of state that has one, and
    /// the push a moment later would either agree (and the local write was
    /// pointless) or disagree (and the colour visibly flips). So the strip
    /// asks first, and for a mirrored pane the answer is "not yours".
    ///
    /// A `Bool` rather than moving the assignment out to the delegate: every
    /// other builder of a `PaneContainer` (restores, tests, the split path)
    /// would then have to remember to write the colour back, and forgetting
    /// would silently break the ordinary case.
    public var onColorRequested: ((PaneContainer, TabColor?) -> Bool)?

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
            // Asked before applied — see `onColorRequested`.
            if self.onColorRequested?(self, picked) == true { return }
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

    /// The title strip's right-click menu (Rename… + the colour picker).
    ///
    /// The strip is private, and it is the only way a pane's colour is ever
    /// picked, so without this seam the rename/colour route could only be
    /// tested by re-implementing it — which is how a route ends up correct
    /// in the test and unwired in the app.
    func titleBarContextMenu() -> NSMenu { titleBar.makeContextMenu() }

    /// The line the strip is showing. Test seam, for the same reason
    /// `titleBarContextMenu` is one: the strip is private, so the only other
    /// way to check what a mirrored pane advertises would be to re-implement
    /// the composition in the test.
    func titleBarRenderedTitle() -> String { titleBar.renderedTitle }

    public func refreshTitle() {
        titleBar.update(
            title: paneDisplayTitle(customTitle: customTitle, cwd: surface.currentPwd),
            color: color, active: active, peerName: peerName)
    }
}
