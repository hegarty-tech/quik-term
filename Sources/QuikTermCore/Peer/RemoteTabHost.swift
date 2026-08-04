import AppKit
import QuikTermControl

/// The app-side half of one mirrored tab: the object `RemoteTabController`
/// calls when its plan says "build a pane here, shape the tree like this".
///
/// This is where the mirror stops being a protocol and becomes AppKit. The
/// controller deliberately knows nothing about views (that is what makes
/// stream allocation and plan application testable against a recorder), and
/// `AppDelegate` deliberately knows nothing about mirror plans — so the
/// translation lives here, in one type, testable with a fake pane maker.
///
/// **Ownership.** `Tab.mirror` holds this strongly and this holds the `Tab`
/// weakly; the controller holds *this* weakly (see `RemoteTabPaneFactory`).
/// So the chain is tab → host → controller, and closing the tab is what ends
/// the mirror. The peer connection is held strongly here for the reason
/// spelled out at `client`.
///
/// **Threading.** Every method here is main-thread only except `deliver`,
/// which is a pass-through to the controller's own thread-safe entry point.
final class RemoteTabHost: RemoteTabPaneFactory {
    /// The peer's display name, used to title the tab: "<peer> · <tab>".
    let peerName: String

    /// Weak: `Tab.mirror` is the strong reference back, and the tab is what
    /// owns this. See the type's ownership note.
    private weak var tab: Tab?

    /// Implicitly unwrapped because it is built with `paneFactory: self`,
    /// which is only legal once every other stored property is set. Assigned
    /// on the last line of `init` and never nil afterwards.
    private(set) var controller: RemoteTabController!

    /// **Strong, and load-bearing.** `RemoteTabController` holds the peer
    /// connection weakly (it would otherwise be a cycle, since the connection
    /// layer routes that client's pushes back into the controller), so
    /// something in the app layer has to keep it alive or every `attach`,
    /// every keystroke and every `detach` silently no-ops and the mirror is a
    /// dead rectangle with no error anywhere. Holding it per-host means ARC
    /// answers "when is a peer's socket no longer needed?" correctly for
    /// free: the client outlives exactly as long as some mirrored tab from
    /// that peer is open, and `PeerClient.deinit` cancels the connection when
    /// the last one closes. Tasks 15/16 (the connection layer) may add a
    /// shared per-peer registry above this; that does not change what has to
    /// be true here.
    private let client: PeerSending

    /// Builds a pane rendering the mux socket at the given path — in
    /// production `AppDelegate.makeTerminalPane(cwd:remoteSocketPath:)`,
    /// which is the *same* factory a local pane comes from. That is the
    /// whole trick: `quikterm-relay` cannot tell a `RemotePaneSession`'s
    /// socket from a `PtySession`'s, so a mirrored pane is an ordinary
    /// ghostty surface.
    private let makePane: (String) -> NSView

    /// The pane view standing for each of the peer's pane ids. The only
    /// mapping between the peer's world and this window's.
    private var panesByPeerID: [String: NSView] = [:]

    /// Fires whenever the peer changed something the tab bar or the session
    /// file cares about (shape, title, colour). Set by `open`.
    var onChange: (() -> Void)?

    /// Forwarded from the controller: the peer no longer has this tab.
    /// Rendering the "no longer on <peer>" state is Task 15's; the mirror
    /// deliberately keeps its panes and their scrollback until then.
    var onPeerTabGone: (() -> Void)? {
        get { controller.onPeerTabGone }
        set { controller.onPeerTabGone = newValue }
    }

    private var closed = false

    /// What a mirrored tab shows before its first `sessions` push builds any
    /// pane. A `Tab` must have at least one pane, and a mirrored tab exists
    /// from the moment the user picks a peer tab — which is strictly before
    /// the peer has answered. Named rather than a bare `NSView` so Task 15
    /// has something to render connection state into.
    final class PlaceholderPaneView: NSView {}

    /// Creates the mirrored tab and its host together. They are meaningless
    /// apart: a tab whose `mirror` is nil is an ordinary tab as far as
    /// `listTabs()` — and therefore as far as the remote filter — is
    /// concerned, and a host whose tab was never registered drives nothing.
    static func open(in tabManager: TabManager, client: PeerSending,
                     peerName: String, peerTabID: String, peerTabTitle: String?,
                     makePane: @escaping (String) -> NSView) -> RemoteTabHost {
        let host = RemoteTabHost(client: client, peerName: peerName,
                                 peerTabID: peerTabID, makePane: makePane)
        let tab = tabManager.newTab(pane: PlaceholderPaneView(), cwd: nil)
        // Before anything else can read the tab: `mirror` is what makes
        // `listTabs()` report `remoteKind`, and an unmarked mirrored tab is
        // relayable to this Mac's own remote clients.
        tab.mirror = host
        host.tab = tab
        host.onChange = { [weak tabManager] in tabManager?.notifyChanged() }
        host.applyTabTitle(peerTabTitle)
        tabManager.notifyChanged()
        return host
    }

    init(client: PeerSending, peerName: String, peerTabID: String,
         makePane: @escaping (String) -> NSView) {
        self.client = client
        self.peerName = peerName
        self.makePane = makePane
        // Every stored property above is set, so `self` may now be passed on.
        self.controller = RemoteTabController(client: client, peerTabID: peerTabID,
                                              paneFactory: self)
    }

    // MARK: - Driving the mirror

    /// A `sessions` push from the peer. Main only, like everything the
    /// controller does with the app layer.
    func apply(_ tabs: [TabInfo]) { controller.apply(tabs) }

    /// Peer output for one stream. Safe from the client's queue.
    func deliver(streamId: UInt8, _ data: Data) {
        controller.deliver(streamId: streamId, data)
    }

    /// The tab is closing. Detaches every stream — and sends no `close-tab`,
    /// because the shells are the peer's. Idempotent.
    ///
    /// Does **not** stop the peer connection: one client is shared by every
    /// mirrored tab from that peer, and stopping it here would silence the
    /// others. Releasing this host's strong reference is what eventually
    /// closes the socket, once no mirrored tab holds one.
    func close() {
        guard !closed else { return }
        closed = true
        controller.close()
        panesByPeerID.removeAll()
    }

    // MARK: - Local edits driving the peer

    /// The peer's id for a local pane view, or nil when the view is not one
    /// of this mirror's panes — a `PlaceholderPaneView` before the first
    /// push, or a pane the peer has already dropped.
    ///
    /// Identity, not equality: `NSView` is `Equatable` by identity anyway,
    /// but saying so here is the point — two mirrored panes can carry the
    /// same title and the same colour, and only the object tells them apart.
    func peerPaneID(for view: NSView) -> String? {
        panesByPeerID.first { $0.value === view }?.key
    }

    /// Each of these answers **true** when it took the edit over, which is
    /// what tells `AppDelegate` not to also do it locally. False means "not
    /// one of my panes" — and for a mirrored tab that still must not fall
    /// through to a local edit, because a pane spliced into a tree the peer
    /// alone writes is a divergence the next push silently destroys.
    @discardableResult
    func requestSplit(pane: NSView, sideBySide: Bool) -> Bool {
        guard !closed, let id = peerPaneID(for: pane) else { return false }
        controller.requestSplit(peerPane: id, sideBySide: sideBySide)
        return true
    }

    @discardableResult
    func requestClose(pane: NSView) -> Bool {
        guard !closed, let id = peerPaneID(for: pane) else { return false }
        controller.requestClose(peerPane: id)
        return true
    }

    /// `name` is nil for "back to the working directory", which the wire
    /// spells as the empty string — `paneDisplayTitle` falls back to the cwd
    /// for a blank custom title, so the peer renders it the same way the
    /// local pane would.
    @discardableResult
    func requestRename(pane: NSView, name: String?) -> Bool {
        guard !closed, let id = peerPaneID(for: pane) else { return false }
        controller.requestRename(target: id, name: name ?? "")
        return true
    }

    @discardableResult
    func requestColor(pane: NSView, color: TabColor?) -> Bool {
        guard !closed, let id = peerPaneID(for: pane) else { return false }
        controller.requestColor(target: id, color: color?.rawValue)
        return true
    }

    /// The tab's own title and colour. Always handled: the tab this host owns
    /// is the peer's tab by definition, so there is no "not mine" case.
    func requestTabColor(_ color: TabColor?) {
        guard !closed else { return }
        controller.requestColor(target: controller.peerTabID, color: color?.rawValue)
    }

    func requestTabRename(_ title: String) {
        guard !closed else { return }
        controller.requestRename(target: controller.peerTabID, name: title)
    }

    /// A finished divider drag on one of this mirror's splits — wired by
    /// `buildTree` onto every split it makes, and fired on **drag end only**
    /// (see `PaneSplitView.onDividerDragEnd`).
    ///
    /// `set-ratio` names a pane and the peer reads the value as that pane's
    /// own share (`AppControlFacade.setSplitRatio` takes the complement
    /// itself for a trailing pane). So the leading child is named when it is
    /// a pane, and otherwise the trailing one, from the other side. A divider
    /// whose children are BOTH nested splits cannot be named at all in this
    /// protocol; it is left alone, and the next push puts it back where the
    /// peer thinks it belongs.
    private func dividerDragEnded(_ split: PaneSplitView) {
        guard !closed, split.arrangedSubviews.count == 2 else { return }
        let extent = split.totalExtent
        guard extent > 0 else { return }
        let ratio = Double(split.dividerPosition / extent)
        if let leading = peerPaneID(for: split.arrangedSubviews[0]) {
            controller.requestRatio(peerPane: leading, ratio: ratio)
        } else if let trailing = peerPaneID(for: split.arrangedSubviews[1]) {
            controller.requestRatio(peerPane: trailing, ratio: 1 - ratio)
        }
    }

    // MARK: - RemoteTabPaneFactory

    func createPane(peerPane: String, session: RemotePaneSession,
                    title: String?, color: String?) {
        guard !closed else { return }
        let pane = makePane(session.socketPath)
        // THE line that makes the pane a mirror rather than merely a pane
        // showing a peer's bytes. Without it the surface answers every
        // question about itself as an ordinary local pane:
        // `foregroundSource` falls through to libghostty and names the RELAY
        // HELPER, and `deinit` never detaches, leaving the stream attached
        // and the socket live behind a view that is gone.
        //
        // `paneSurface` is nil only for the no-relay placeholder, which has
        // no surface to render into and nothing to detach.
        pane.paneSurface?.remoteSession = session
        if let container = pane as? PaneContainer {
            container.customTitle = title
            container.color = color.flatMap(TabColor.init(rawValue:))
        }
        // The pane is registered but NOT placed: the tree is `reshape`'s to
        // write, and `RemoteTabController.apply` guarantees a reshape follows
        // any push that built a pane — even when the peer's own layout did
        // not change — precisely so a created pane cannot end up unplaced.
        panesByPeerID[peerPane] = pane
    }

    func removePane(peerPane: String) {
        guard let pane = panesByPeerID.removeValue(forKey: peerPane) else { return }
        // Dropped from the tab here rather than waiting for the reshape that
        // follows: a tab that just lost its LAST pane gets no reshape at all
        // (there is no tree left to describe), and the view would otherwise
        // stay on screen rendering a stream that is already detached.
        tab?.forgetPane(pane)
    }

    func reshape(layout: LayoutNode) {
        guard !closed, let tab else { return }
        var leaves: [NSView] = []
        let size = tab.view.bounds.size
        guard let root = Self.buildTree(
            layout, panes: panesByPeerID,
            size: size.width > 0 && size.height > 0
                ? size : NSSize(width: 800, height: 600),
            leaves: &leaves,
            // Weak: the split lives in the tab, the tab owns this host, so a
            // strong capture here is a cycle that outlives the mirror.
            onDividerDragEnd: { [weak self] split in self?.dividerDragEnded(split) })
        else { return }
        tab.setTree(root: root, panes: leaves)
        warnAboutUnplacedPanes(placed: leaves)
        onChange?()
    }

    /// A pane the peer reports in `panes` but leaves OUT of its `layout` is
    /// built, holds a stream, and renders nowhere.
    ///
    /// It is deliberately NOT detached: the peer is the sole writer, it still
    /// says the pane exists, and the very next push can place it — detaching
    /// here would fight the writer and throw away the pane's scrollback over
    /// a condition that may last exactly one push. But it is invisible
    /// meanwhile, so it is loud, for the same reason
    /// `RemoteTabController.streamExhaustedPanes` is: the alternative is a
    /// stream quietly consuming one of sixteen forever with nothing on
    /// screen to show for it.
    private func warnAboutUnplacedPanes(placed: [NSView]) {
        let placedIDs = Set(placed.map(ObjectIdentifier.init))
        let unplaced = panesByPeerID
            .filter { !placedIDs.contains(ObjectIdentifier($0.value)) }
            .keys.sorted()
        guard !unplaced.isEmpty else { return }
        NSLog("QuikTerm peer: mirrored pane(s) %@ are absent from the peer's layout "
              + "and render nowhere; they keep their streams for the next push",
              unplaced.joined(separator: ", "))
    }

    func retitlePane(peerPane: String, title: String?, color: String?) {
        guard let container = panesByPeerID[peerPane] as? PaneContainer else { return }
        container.customTitle = title
        container.color = color.flatMap(TabColor.init(rawValue:))
        onChange?()
    }

    func retitleTab(title: String?, color: String?) {
        applyTabTitle(title)
        tab?.color = color.flatMap(TabColor.init(rawValue:))
        onChange?()
    }

    /// "<peer> · <the peer's title>". The peer prefix is always present:
    /// with a dozen tabs open, "build" is not enough to tell you the shell
    /// you are about to type into is on another machine.
    private func applyTabTitle(_ peerTitle: String?) {
        let trimmed = peerTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            tab?.title = "\(peerName) · \(trimmed)"
        } else {
            tab?.title = peerName
        }
    }

    // MARK: - Tree building

    /// Turns the peer's `LayoutNode` into a live split tree over the pane
    /// views already built for it.
    ///
    /// Returns nil for a leaf naming a pane this mirror does not have, which
    /// is a NORMAL case, not a defect: `reshape` can name a pane the
    /// 16-stream cap turned away (`RemoteTabController.streamExhaustedPanes`),
    /// and a push can describe a tree that includes it. A split with one
    /// unknown side collapses to its known side, exactly as the read path
    /// (`AppControlFacade.layoutNode`) collapses a split that lost one side,
    /// so the rest of the tab still renders instead of the whole push being
    /// dropped or — worse — a force-unwrap trapping.
    private static func buildTree(_ node: LayoutNode, panes: [String: NSView],
                                  size: NSSize, leaves: inout [NSView],
                                  onDividerDragEnd: @escaping (PaneSplitView) -> Void)
    -> NSView? {
        switch node {
        case .leaf(let peerPane):
            guard let pane = panes[peerPane] else { return nil }
            // Reparenting: the same view is a leaf of every tree until the
            // peer drops the pane, and it is still sitting in the previous
            // one.
            pane.removeFromSuperview()
            pane.frame = NSRect(origin: .zero, size: size)
            leaves.append(pane)
            return pane
        case .split(let sideBySide, let ratio, let first, let second):
            // The same clamp the local read/write paths use: a divider
            // outside this range hides a pane entirely, and this ratio came
            // off the wire.
            let r = CGFloat(AppControlFacade.clampRatio(ratio))
            var firstSize = size, secondSize = size
            if sideBySide {
                firstSize.width = size.width * r
                secondSize.width = size.width - firstSize.width
            } else {
                firstSize.height = size.height * r
                secondSize.height = size.height - firstSize.height
            }
            let a = buildTree(first, panes: panes, size: firstSize, leaves: &leaves,
                              onDividerDragEnd: onDividerDragEnd)
            let b = buildTree(second, panes: panes, size: secondSize, leaves: &leaves,
                              onDividerDragEnd: onDividerDragEnd)
            guard let a else { return b }
            guard let b else { return a }
            let split = PaneSplitView(sideBySide: sideBySide)
            // Every split this mirror builds reports its drag ends; an
            // ordinary tab's splits (built by `TabManager`) set nothing, so
            // the callback is also the marker for "this divider is the
            // peer's to place".
            split.onDividerDragEnd = onDividerDragEnd
            split.frame = NSRect(origin: .zero, size: size)
            a.autoresizingMask = []
            b.autoresizingMask = []
            split.addArrangedSubview(a)
            split.addArrangedSubview(b)
            split.adjustSubviews()
            split.setPosition(split.totalExtent * r, ofDividerAt: 0)
            return split
        }
    }
}
