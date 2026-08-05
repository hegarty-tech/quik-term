import AppKit

public final class Tab {
    public let id = UUID()
    /// An AI CLI in this tab finished/awaits input — shows the tab badge.
    public var needsAttention = false
    /// User-chosen name (saved tabs) — shown instead of the directory.
    public var customName: String?
    public var title: String = "Terminal"
    public var lastCwd: String?
    public var color: TabColor?
    /// Root container hosting the pane tree: a single pane or nested
    /// PaneSplitViews whose leaves are the entries of `panes`.
    public let view: NSView
    public private(set) var panes: [NSView]
    public var activePane: NSView? {
        didSet { updateFocusDimming() }
    }
    /// False while the panel isn't the key window: every pane renders
    /// unfocused until the app regains focus.
    public var appearsFocused: Bool = true {
        didSet { updateFocusDimming() }
    }
    /// Non-nil when this tab mirrors a peer QuikTerm's tab: the object that
    /// owns the mirror (its controller, its peer connection, its pane map).
    /// Strong — `RemoteTabController` holds its factory weakly, so the tab is
    /// what keeps a mirror alive, and closing the tab is what ends it.
    ///
    /// **Stored, not derived.** `isBrowser` can afford to be computed from
    /// the panes; this cannot. `kind: TabInfo.remoteKind` is a security
    /// boundary (it is what keeps another machine's shells off this Mac's
    /// remote wire), and a pane-derived answer would read *false* for every
    /// moment a mirrored tab has no peer-backed pane yet — before the first
    /// `sessions` push lands, or while the peer's panes are all beyond the
    /// 16-stream cap. Set once at construction, it fails closed instead.
    var mirror: RemoteTabHost?

    /// Whether this tab mirrors a peer QuikTerm. See `mirror`.
    public var isMirrored: Bool { mirror != nil }

    convenience init(pane: NSView, cwd: String?) {
        self.init(root: pane, panes: [pane], cwd: cwd)
    }

    /// `root` is a pane or a prebuilt PaneSplitView tree whose leaves are
    /// `panes`. The nominal container size keeps split-ratio math sane
    /// until the panel lays the tab out for real.
    init(root: NSView, panes: [NSView], cwd: String?) {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        root.frame = container.bounds
        root.autoresizingMask = [.width, .height]
        container.addSubview(root)
        self.view = container
        self.panes = panes
        self.activePane = panes.first
        self.lastCwd = cwd
        updateFocusDimming()
    }

    /// Serializable snapshot of the pane tree; `cwdFor` extracts each
    /// leaf's working directory, `commandFor` its foreground command.
    public func layoutSnapshot(
        cwdFor: (NSView) -> String?,
        commandFor: (NSView) -> String? = { _ in nil },
        zoomFor: (NSView) -> Int = { _ in 0 },
        titleFor: (NSView) -> String? = { _ in nil },
        colorFor: (NSView) -> String? = { _ in nil }
    ) -> PaneLayoutSession {
        func walk(_ node: NSView) -> PaneLayoutSession {
            if let split = node as? PaneSplitView, split.arrangedSubviews.count == 2 {
                let extent = split.totalExtent
                let ratio = extent > 0 ? Double(split.dividerPosition / extent) : 0.5
                return .split(sideBySide: split.isVertical, ratio: ratio,
                              first: walk(split.arrangedSubviews[0]),
                              second: walk(split.arrangedSubviews[1]))
            }
            let zoom = zoomFor(node)
            return .leaf(cwd: cwdFor(node) ?? NSHomeDirectory(),
                         command: commandFor(node),
                         zoom: zoom == 0 ? nil : zoom,
                         title: titleFor(node),
                         color: colorFor(node))
        }
        guard let root = view.subviews.first else {
            return .leaf(cwd: lastCwd ?? NSHomeDirectory(), command: nil,
                         zoom: nil, title: nil, color: nil)
        }
        return walk(root)
    }

    /// Splices `newPane` next to `pane` inside a fresh 50/50 split.
    func split(pane: NSView, newPane: NSView, sideBySide: Bool) {
        guard let parent = pane.superview,
              let index = panes.firstIndex(where: { $0 === pane }) else { return }
        let split = PaneSplitView(sideBySide: sideBySide)
        // The split takes over the pane's slot at the pane's current size;
        // splicing it in at .zero makes the 50/50 divider math degenerate.
        split.frame = pane.frame
        if let parentSplit = parent as? NSSplitView,
           let slot = parentSplit.arrangedSubviews.firstIndex(where: { $0 === pane }) {
            pane.removeFromSuperview()
            parentSplit.insertArrangedSubview(split, at: slot)
        } else {
            pane.removeFromSuperview()
            split.frame = parent.bounds
            split.autoresizingMask = [.width, .height]
            parent.addSubview(split)
        }
        pane.autoresizingMask = []
        newPane.autoresizingMask = []
        split.addArrangedSubview(pane)
        split.addArrangedSubview(newPane)
        split.adjustSubviews()
        split.setPosition(split.totalExtent / 2, ofDividerAt: 0)
        panes.insert(newPane, at: index + 1)
        activePane = newPane
    }

    /// Replaces the whole pane tree at once. The mirrored path only: the
    /// peer is the sole writer of a mirrored tab's shape, and every push
    /// replaces the local tree wholesale rather than being diffed into it,
    /// so there is never a second, divergent version to reconcile.
    ///
    /// `split`/`closePane` above stay the local path — locally there is no
    /// peer to say what the tree should now be, so each edit has to splice
    /// or collapse in place.
    func setTree(root: NSView, panes: [NSView]) {
        view.subviews.forEach { $0.removeFromSuperview() }
        root.frame = view.bounds
        root.autoresizingMask = [.width, .height]
        view.addSubview(root)
        self.panes = panes
        // Keep the focused pane across a reshape when it survived it: the
        // peer re-sends the whole tree for something as ordinary as a
        // divider move, and stealing focus back to the first pane each time
        // would make the mirror unusable.
        if !panes.contains(where: { $0 === activePane }) {
            activePane = panes.first
        }
        updateFocusDimming()
    }

    /// Drops `pane` from the tab without collapsing anything. The mirrored
    /// path's counterpart to `closePane`: a removal is normally followed by
    /// the peer's `reshape` saying what the tree looks like afterwards, so
    /// collapsing the split here would only be undone a line later — and when
    /// no reshape follows (the tab lost its last pane, leaving no tree to
    /// describe) this is what still gets the view off the screen.
    func forgetPane(_ pane: NSView) {
        pane.removeFromSuperview()
        panes.removeAll { $0 === pane }
        if activePane === pane { activePane = panes.first }
        updateFocusDimming()
    }

    /// Removes `pane`, collapsing its split so the sibling takes the whole
    /// slot. Returns false when it is the last pane (close the tab instead).
    func closePane(_ pane: NSView) -> Bool {
        guard panes.count > 1,
              let index = panes.firstIndex(where: { $0 === pane }),
              let split = pane.superview as? NSSplitView,
              let sibling = split.arrangedSubviews.first(where: { $0 !== pane }),
              let parent = split.superview else { return false }
        pane.removeFromSuperview()
        sibling.removeFromSuperview()
        if let parentSplit = parent as? NSSplitView,
           let slot = parentSplit.arrangedSubviews.firstIndex(where: { $0 === split }) {
            split.removeFromSuperview()
            parentSplit.insertArrangedSubview(sibling, at: slot)
        } else {
            split.removeFromSuperview()
            sibling.frame = parent.bounds
            sibling.autoresizingMask = [.width, .height]
            parent.addSubview(sibling)
        }
        panes.remove(at: index)
        if activePane === pane { activePane = Tab.firstLeaf(of: sibling) }
        updateFocusDimming()
        return true
    }

    /// Highlights the focused pane: unfocused panes are dimmed (Ghostty's
    /// unfocused-split-opacity behavior) and the focused pane gets an
    /// accent ring. With the app unfocused, everything renders dimmed.
    func updateFocusDimming() {
        for pane in panes {
            let focused = appearsFocused && (panes.count == 1 || pane === activePane)
            let host = pane.paneSurface ?? pane
            let dim = host.subviews.compactMap { $0 as? PaneDimOverlay }.first
                ?? PaneDimOverlay.install(on: host)
            dim.isHidden = focused
            let ring = host.subviews.compactMap { $0 as? PaneFocusRing }.first
                ?? PaneFocusRing.install(on: host)
            ring.isHidden = !(focused && panes.count > 1)
            if let container = pane as? PaneContainer {
                // `|| peerName != nil`: a mirrored pane's strip is the only
                // place the peer's name appears once the user is focused
                // inside it, and a mirrored tab is very often a single pane —
                // exactly the case that would otherwise carry no marker at
                // all. Costs 20pt of a mirrored tab and nothing anywhere else.
                container.showsTitleBar = panes.count > 1 || container.peerName != nil
                container.setActive(focused)
            }
        }
    }

    /// Click-through veil laid over unfocused panes.
    private final class PaneDimOverlay: NSView {
        static func install(on pane: NSView) -> PaneDimOverlay {
            let overlay = PaneDimOverlay(frame: pane.bounds)
            overlay.wantsLayer = true
            overlay.layer?.backgroundColor =
                NSColor.black.withAlphaComponent(0.4).cgColor
            overlay.autoresizingMask = [.width, .height]
            pane.addSubview(overlay)
            return overlay
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// Click-through accent border marking the focused pane in a split.
    private final class PaneFocusRing: NSView {
        static func install(on pane: NSView) -> PaneFocusRing {
            let ring = PaneFocusRing(frame: pane.bounds)
            ring.wantsLayer = true
            ring.layer?.borderWidth = 2
            ring.layer?.borderColor =
                NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
            ring.autoresizingMask = [.width, .height]
            pane.addSubview(ring)
            return ring
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private static func firstLeaf(of node: NSView) -> NSView {
        if let split = node as? NSSplitView, let first = split.arrangedSubviews.first {
            return firstLeaf(of: first)
        }
        return node
    }

    /// Nearest pane strictly beyond the active pane's edge in `direction`,
    /// overlapping it on the cross axis.
    public func neighbor(_ direction: PaneDirection) -> NSView? {
        guard let pane = activePane else { return nil }
        let f = pane.convert(pane.bounds, to: view)
        var best: (pane: NSView, distance: CGFloat)?
        for candidate in panes where candidate !== pane {
            let g = candidate.convert(candidate.bounds, to: view)
            let beyond: Bool, distance: CGFloat, overlap: CGFloat
            switch direction {
            case .left:
                beyond = g.maxX <= f.minX + 1
                distance = f.minX - g.maxX
                overlap = min(f.maxY, g.maxY) - max(f.minY, g.minY)
            case .right:
                beyond = g.minX >= f.maxX - 1
                distance = g.minX - f.maxX
                overlap = min(f.maxY, g.maxY) - max(f.minY, g.minY)
            case .up:
                beyond = g.minY >= f.maxY - 1
                distance = g.minY - f.maxY
                overlap = min(f.maxX, g.maxX) - max(f.minX, g.minX)
            case .down:
                beyond = g.maxY <= f.minY + 1
                distance = f.minY - g.maxY
                overlap = min(f.maxX, g.maxX) - max(f.minX, g.minX)
            }
            guard beyond, overlap > 0 else { continue }
            if best == nil || distance < best!.distance {
                best = (candidate, distance)
            }
        }
        return best?.pane
    }

    public func pane(after pane: NSView, offset: Int) -> NSView? {
        guard panes.count > 1,
              let index = panes.firstIndex(where: { $0 === pane }) else { return nil }
        return panes[(index + offset + panes.count) % panes.count]
    }

    /// Moves the divider of the innermost enclosing split running along
    /// `direction`'s axis. Top/left directions shrink the leading pane.
    /// The split a keyboard resize in `direction` would move: the nearest
    /// ancestor split of the active pane whose axis matches. Nil when there
    /// is no divider on that axis to move.
    ///
    /// Split out of `resizeActivePane` so a MIRRORED tab can name the same
    /// divider on the wire instead of moving it — one walk, so the divider
    /// the peer is asked about can never drift from the one a local tab
    /// would have moved.
    public func splitForResize(_ direction: PaneDirection) -> PaneSplitView? {
        var node = activePane
        while let current = node, current !== view {
            if let split = current.superview as? PaneSplitView,
               split.isVertical == direction.isHorizontalAxis {
                return split
            }
            node = current.superview
        }
        return nil
    }

    public func resizeActivePane(_ direction: PaneDirection, by step: CGFloat) {
        guard let split = splitForResize(direction) else { return }
        split.setPosition(split.dividerPosition + Self.resizeDelta(direction, by: step),
                          ofDividerAt: 0)
    }

    /// Signed movement for a keyboard resize: toward the top/left shrinks the
    /// leading pane. Shared with the mirrored path so both compute the same
    /// target from the same divider.
    public static func resizeDelta(_ direction: PaneDirection, by step: CGFloat) -> CGFloat {
        direction.shrinksLeading ? -step : step
    }

    /// Resets every split in the tab to 50/50.
    public func equalizeSplits() {
        func walk(_ node: NSView) {
            guard let split = node as? PaneSplitView else { return }
            split.setPosition(split.totalExtent / 2, ofDividerAt: 0)
            split.arrangedSubviews.forEach(walk)
        }
        view.subviews.forEach(walk)
    }

    /// The user-chosen name when the tab was saved with one, else just the
    /// current directory's name — never the user@host shell title. Feeds
    /// `quikterm list`, `TabInfo.title` on the wire, the command palette's
    /// current-tab name, and the pre-filled name when saving a tab — every
    /// consumer that has no glyph of its own to lean on, so a mirrored tab's
    /// "<peer> · <tab>" carries its own disambiguation. The TAB STRIP is the
    /// one exception: see `tabStripLabel`.
    public var displayTitle: String {
        if let customName, !customName.isEmpty {
            return customName
        }
        // A browser tab has no cwd to fall back on -- its title already
        // tracks the page (or "Browser" before one loads), so use it as-is
        // rather than falling through to the shell-title salvage below,
        // which would misread it and show "Terminal".
        //
        // A mirrored tab is the same shape of exception: `lastCwd` is nil —
        // enforced, not assumed, by the two writers in `AppDelegate`
        // (`surfacePwdChanged`, `paneDidFocus`), which refuse to record a
        // mirrored pane's cwd because the directories are the peer's — and
        // `title` already carries
        // "<peer> · <the peer's tab title>", which is the whole point.
        //
        // `title` is enforced the same way, and by the same kind of guard:
        // `surfaceTitleChanged` refuses to record a mirrored pane's OSC title,
        // because that is the PEER's shell talking and `RemoteTabHost` is the
        // sole writer of a mirrored tab's title. Without that guard this
        // branch returns the peer's shell title with no peer prefix — a
        // mirrored tab reading exactly like a local one.
        if isBrowser || isMirrored {
            return title
        }
        if let cwd = lastCwd, !cwd.isEmpty {
            return Tab.directoryLabel(cwd)
        }
        // Shells that don't emit OSC 7 still put a path in the title,
        // e.g. "user@host: ~/work" — salvage the trailing path.
        if let range = title.range(of: ": ", options: .backwards) {
            let path = String(title[range.upperBound...])
            if path.hasPrefix("/") || path.hasPrefix("~") {
                return Tab.directoryLabel(path)
            }
        }
        return "Terminal"
    }

    /// Label shown in the TAB STRIP specifically — `displayTitle` everywhere
    /// else, but a mirrored tab drops the "<peer> · " prefix here.
    ///
    /// **Why the strip alone.** The strip already carries a glyph marking a
    /// mirrored tab (`TabBarView.update`'s `isMirrored`), and on a narrow
    /// vertical bar with the label rotated, that prefix is often the only
    /// thing truncation leaves on screen — costing the tab's own name, the
    /// one piece of text that tells two mirrored tabs apart, to repeat a fact
    /// the glyph already states. `displayTitle` keeps the full string for
    /// every consumer that has no glyph to lean on instead — see its doc.
    ///
    /// Strips the *known* prefix (`peerName` + " · ") rather than splitting
    /// on the separator, for the same reason `TabBarView.update` computes
    /// `isMirrored` from `Tab.mirror` and not from the title: the peer's own
    /// tab title is free to contain " · " too, and only the exact prefix
    /// this host wrote is safe to remove.
    public var tabStripLabel: String {
        if let customName, !customName.isEmpty {
            return customName
        }
        guard isMirrored, let peerName = mirror?.peerName else { return displayTitle }
        let prefix = "\(peerName) · "
        return title.hasPrefix(prefix) ? String(title.dropFirst(prefix.count)) : title
    }

    private static func directoryLabel(_ path: String) -> String {
        if path == "~" || path == NSHomeDirectory() { return "~" }
        return (path as NSString).lastPathComponent
    }
}

public final class TabManager {
    private let viewFactory: (String?) -> NSView
    public private(set) var tabs: [Tab] = []
    public private(set) var activeIndex: Int = 0
    public var onChange: (() -> Void)?

    public init(viewFactory: @escaping (String?) -> NSView) {
        self.viewFactory = viewFactory
    }

    public var isEmpty: Bool { tabs.isEmpty }

    public var activeTab: Tab? {
        guard !tabs.isEmpty, tabs.indices.contains(activeIndex) else { return nil }
        return tabs[activeIndex]
    }

    @discardableResult
    public func newTab(cwd: String?) -> Tab {
        let tab = Tab(pane: viewFactory(cwd), cwd: cwd)
        tabs.append(tab)
        activeIndex = tabs.count - 1
        onChange?()
        return tab
    }

    /// Adds a tab around an already-built pane. Used for a browser tab,
    /// whose view `viewFactory` cannot make: keeping the factory
    /// terminal-only is what stops TabManager needing WebKit.
    public func newTab(pane: NSView, cwd: String?) -> Tab {
        let tab = Tab(pane: pane, cwd: cwd)
        tabs.append(tab)
        activeIndex = tabs.count - 1
        onChange?()
        return tab
    }

    /// Rebuilds a tab from a persisted split layout.
    @discardableResult
    public func newTab(layout: PaneLayoutSession) -> Tab {
        var panes: [NSView] = []
        let root = Self.buildLayout(
            layout, size: NSSize(width: 800, height: 600),
            factory: viewFactory, panes: &panes)
        let tab = Tab(root: root, panes: panes, cwd: layout.firstCwd)
        tabs.append(tab)
        activeIndex = tabs.count - 1
        onChange?()
        return tab
    }

    private static func buildLayout(
        _ layout: PaneLayoutSession, size: NSSize,
        factory: (String?) -> NSView, panes: inout [NSView]
    ) -> NSView {
        switch layout {
        case .leaf(let cwd, _, _, _, _):
            let pane = factory(cwd)
            pane.frame = NSRect(origin: .zero, size: size)
            panes.append(pane)
            return pane
        case .split(let sideBySide, let ratio, let first, let second):
            let split = PaneSplitView(sideBySide: sideBySide)
            split.frame = NSRect(origin: .zero, size: size)
            // The one clamp, not a fourth copy of the literal: a restored
            // layout is as capable of hiding a pane as a wire message is.
            let r = CGFloat(AppControlFacade.clampRatio(ratio))
            var firstSize = size, secondSize = size
            if sideBySide {
                firstSize.width = size.width * r
                secondSize.width = size.width - firstSize.width
            } else {
                firstSize.height = size.height * r
                secondSize.height = size.height - firstSize.height
            }
            let a = buildLayout(first, size: firstSize, factory: factory, panes: &panes)
            let b = buildLayout(second, size: secondSize, factory: factory, panes: &panes)
            a.autoresizingMask = []
            b.autoresizingMask = []
            split.addArrangedSubview(a)
            split.addArrangedSubview(b)
            split.adjustSubviews()
            split.setPosition(split.totalExtent * r, ofDividerAt: 0)
            return split
        }
    }

    /// Splits a specific pane (control CLI); pane may be the container or
    /// its surface. Returns the new pane, focused.
    @discardableResult
    public func split(pane: NSView, cwd: String?, sideBySide: Bool) -> NSView? {
        guard let tab = tab(for: pane) else { return nil }
        let container = tab.panes.first { $0 === pane || $0.paneSurface === pane } ?? pane
        let newPane = viewFactory(cwd)
        tab.split(pane: container, newPane: newPane, sideBySide: sideBySide)
        onChange?()
        return newPane
    }

    /// Splits the active pane of the active tab, focusing the new pane.
    @discardableResult
    public func splitActivePane(cwd: String?, sideBySide: Bool) -> NSView? {
        guard let tab = activeTab, let pane = tab.activePane else { return nil }
        return split(pane: pane, cwd: cwd, sideBySide: sideBySide)
    }

    /// Closes the pane wherever it lives; closes its tab when it was the
    /// last pane.
    public func closePane(_ pane: NSView) {
        guard let tab = tab(for: pane),
              let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        let container = tab.panes.first { $0 === pane || $0.paneSurface === pane } ?? pane
        if tab.closePane(container) {
            onChange?()
        } else {
            closeTab(at: index)
        }
    }

    public func closeActivePaneOrTab() {
        guard let tab = activeTab else { return }
        if let pane = tab.activePane, tab.panes.count > 1 {
            closePane(pane)
        } else {
            closeActiveTab()
        }
    }

    public func closeTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        let closed = tabs.remove(at: index)
        // The one place a tab leaves the app, so the one place a browser pane
        // can be told to stop: WebKit's dealloc is delayed, and until it runs
        // a closed browser tab keeps executing JS and playing audio. A
        // terminal pane needs nothing here -- closing its surface tears the
        // pty down through ghostty.
        for pane in closed.panes { pane.paneBrowser?.close() }
        // Same reasoning for a mirrored tab, with the opposite ending:
        // `close()` DETACHES every stream and sends no `close-tab`, because
        // the shells behind it are running on someone else's machine.
        // Explicit rather than left to ARC so the detach is on the wire
        // before this method returns, not whenever the last reference drops.
        //
        // **BEFORE `onChange?()`, and that ordering is load-bearing.** The
        // notification runs `AppDelegate.tabsDidChange`, which runs
        // `PeerConnections.prune()`, which stops the client of any peer with no
        // mirrored tab left — and a stopped client writes nothing. Moving this
        // line below the notification would leave the peer holding the streams
        // and their shells with no detach ever sent, silently and with nothing
        // on screen. `RemoteTabRestoreTests` pins the order rather than the
        // symptom, because the symptom only appears against a real peer.
        closed.mirror?.close()
        if tabs.isEmpty {
            activeIndex = 0
        } else if activeIndex >= tabs.count {
            activeIndex = tabs.count - 1
        } else if index < activeIndex {
            activeIndex -= 1
        }
        onChange?()
    }

    public func closeActiveTab() {
        guard !tabs.isEmpty else { return }
        closeTab(at: activeIndex)
    }

    public func select(index: Int) {
        guard tabs.indices.contains(index), index != activeIndex else { return }
        activeIndex = index
        onChange?()
    }

    /// Reorders a tab; cmd+number shortcuts always follow array order,
    /// so the visual order and shortcuts stay in sync.
    public func moveTab(from: Int, to: Int) {
        guard tabs.indices.contains(from), tabs.indices.contains(to),
              from != to else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: to)
        if activeIndex == from {
            activeIndex = to
        } else if from < activeIndex, to >= activeIndex {
            activeIndex -= 1
        } else if from > activeIndex, to <= activeIndex {
            activeIndex += 1
        }
        onChange?()
    }

    public func selectNext() {
        guard tabs.count > 1 else { return }
        select(index: (activeIndex + 1) % tabs.count)
    }

    public func selectPrevious() {
        guard tabs.count > 1 else { return }
        select(index: (activeIndex + tabs.count - 1) % tabs.count)
    }

    /// Fires `onChange` without mutating anything. For a mirrored tab, whose
    /// shape and title are written by its peer through `RemoteTabHost`
    /// rather than by any method here — the tab bar and the session file
    /// still have to hear about it.
    public func notifyChanged() { onChange?() }

    public func tab(for pane: NSView) -> Tab? {
        tabs.first { $0.panes.contains { $0 === pane || $0.paneSurface === pane } }
    }
}
