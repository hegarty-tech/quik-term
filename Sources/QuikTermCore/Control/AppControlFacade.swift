import AppKit
import QuikTermControl

/// Anything a pane view can be asked for a user-set title. Lets
/// `paneCustomTitle` be exercised in tests with a bare fake view instead of
/// a real `PaneContainer` (which needs a live ghostty surface to build).
protocol CustomTitledPane: AnyObject {
    var customTitle: String? { get }
}

extension PaneContainer: CustomTitledPane {}

/// Pure so it's testable without AppKit view-tree ceremony: the pane's
/// user-set title (browser parity with the desktop title strip), or nil for
/// panes without one.
func paneCustomTitle(_ pane: NSView) -> String? {
    (pane as? CustomTitledPane)?.customTitle
}

/// Live AppFacade over TabManager. Handle registries live here so ids
/// stay stable for the app's lifetime regardless of tab order.
final class AppControlFacade: AppFacade {
    private let tabManager: TabManager
    private let version: String
    private let focusPane: (NSView) -> Void
    private let persist: () -> Void
    private let paneIDs = ControlIDRegistry<NSView>(prefix: "%")
    private let tabIDs = ControlIDRegistry<Tab>(prefix: "@")

    /// Palette storage and the app operations palette entries trigger.
    /// These are the *same* instances/methods `AppDelegate` uses for the
    /// desktop palette — threaded in rather than duplicated, so a saved
    /// command edited locally is immediately visible to a remote client
    /// and vice versa (both read the store fresh on every request).
    private let commandStore: CommandStore
    private let savedTabStore: SavedTabStore
    private let openSavedTabAction: (SavedTab) -> Void
    private let saveActiveTabAction: (String) -> Void
    private let reloadConfigAction: () -> Void
    /// The desktop's file/URL opener (`AppDelegate.openExternally`),
    /// honouring `[open_with]`. Threaded in rather than duplicated.
    private let openExternallyAction: (URL) -> Void
    /// Opens a URL in a browser tab, reusing the active one when it is
    /// already a browser (`AppDelegate.navigateOrOpenBookmark` — the same
    /// helper the book menu and the palette's bookmark rows use).
    private let openBrowserAction: (URL) -> Void
    /// Whether a URL addresses *this* QuikTerm's own remote server
    /// (`AppDelegate.isOwnRemoteURL`). Threaded in like every other
    /// app-side effect rather than reached for. No default: forgetting to
    /// pass it would silently drop `openBrowser`'s own-remote refusal, so a
    /// construction site must say what it wants.
    private let isOwnRemoteURL: (URL) -> Bool
    /// Panel visibility, threaded in as a read and a write rather than a
    /// `PanelController` reference: this type is unit-tested without a live
    /// AppKit window, and `AppDelegate` already funnels both directions
    /// through `panelController.show()`/`hide()` so the visibility callback
    /// (and with it `applyRemoteResizePolicy`) fires exactly once.
    private let isPanelVisible: () -> Bool
    private let setPanelVisibleAction: (Bool) -> Void

    init(tabManager: TabManager, appVersion: String,
         focusPane: @escaping (NSView) -> Void,
         persist: @escaping () -> Void,
         commandStore: CommandStore,
         savedTabStore: SavedTabStore,
         openSavedTab: @escaping (SavedTab) -> Void,
         saveActiveTab: @escaping (String) -> Void,
         reloadConfig: @escaping () -> Void,
         openExternally: @escaping (URL) -> Void,
         openBrowser: @escaping (URL) -> Void = { _ in },
         isOwnRemoteURL: @escaping (URL) -> Bool,
         isPanelVisible: @escaping () -> Bool = { false },
         setPanelVisible: @escaping (Bool) -> Void = { _ in }) {
        self.tabManager = tabManager
        self.version = appVersion
        self.focusPane = focusPane
        self.persist = persist
        self.commandStore = commandStore
        self.savedTabStore = savedTabStore
        self.openSavedTabAction = openSavedTab
        self.saveActiveTabAction = saveActiveTab
        self.reloadConfigAction = reloadConfig
        self.openExternallyAction = openExternally
        self.openBrowserAction = openBrowser
        self.isOwnRemoteURL = isOwnRemoteURL
        self.isPanelVisible = isPanelVisible
        self.setPanelVisibleAction = setPanelVisible
    }

    func panelVisible() -> Bool { isPanelVisible() }

    func setPanelVisible(_ visible: Bool) { setPanelVisibleAction(visible) }

    func appVersion() -> String { version }

    func listTabs() -> [TabInfo] {
        tabManager.tabs.enumerated().map { index, tab in
            TabInfo(
                id: tabIDs.id(for: tab),
                position: index + 1,
                title: tab.customName ?? tab.title,
                active: index == tabManager.activeIndex,
                panes: tab.panes.map { pane in
                    let surface = pane.paneSurface
                    return PaneInfo(
                        id: paneIDs.id(for: pane),
                        name: paneCustomTitle(pane),
                        pwd: surface?.currentPwd,
                        busy: surface.map(isBusy) ?? false,
                        focused: index == tabManager.activeIndex && pane === tab.activePane,
                        width: Int(pane.frame.width),
                        height: Int(pane.frame.height),
                        // Not `paneCustomTitle`: that is nil unless the user
                        // named the pane, which left every ordinary pane
                        // untitled in the browser. `paneDisplayTitle` is the
                        // same rule the desktop's `PaneTitleBar` renders
                        // (custom title, else the cwd's basename, else
                        // "Terminal"), so the two strips always agree.
                        // `name` stays custom-only for the CLI.
                        title: paneDisplayTitle(customTitle: paneCustomTitle(pane),
                                                cwd: surface?.currentPwd),
                        // The pane's own accent, not the tab's: the desktop
                        // colours panes individually, so sending the tab's
                        // colour made every header in a split the same shade.
                        color: (pane as? PaneContainer)?.color?.rawValue)
                },
                color: tab.color?.rawValue,
                layout: tab.view.subviews.first.flatMap {
                    layoutNode($0, panes: Set(tab.panes.map(ObjectIdentifier.init)))
                },
                kind: Self.wireKind(of: tab))
        }
    }

    /// The `TabInfo.kind` a live tab reports — the ONE producer of the field
    /// `RemoteBroker.isHiddenFromRemotes` keys on, so this is where both
    /// hidden kinds are actually marked. Nil (an ordinary terminal tab) is
    /// the only value that reaches a remote client.
    ///
    /// The mirrored case is a security boundary, not a cosmetic label:
    /// unmarked, a tab mirroring a peer would be relayed onward to anything
    /// holding *this* Mac's token, laundering the peer owner's credential
    /// through a machine they never authorised. The two kinds are mutually
    /// exclusive (a browser tab has one browser pane, a mirrored tab has
    /// peer-backed terminal panes), and both are hidden, so the order is
    /// documentation rather than behaviour.
    private static func wireKind(of tab: Tab) -> String? {
        if tab.isMirrored { return TabInfo.remoteKind }
        if tab.isBrowser { return TabInfo.browserKind }
        return nil
    }

    /// Walks the live pane/split view tree into the wire `LayoutNode`
    /// shape; leaf ids come from the same `paneIDs` registry `listTabs()`
    /// uses, so they match the panes reported alongside the layout.
    ///
    /// `panes` is the tab's own pane list, and only a view in it may become
    /// a leaf. Minting an id for anything else (a decoration view, a split
    /// with an unexpected child count) would put a pane id on the wire that
    /// appears in no `panes` array, so the client would `attach` it, the
    /// server would answer `not_found`, and the client would be left holding
    /// a stream that does not exist — exactly the phantom-stream state the
    /// unknown-stream handling in RemoteBroker exists to survive. Better to
    /// omit the subtree: the client falls back to the focused pane and the
    /// tab still renders.
    private func layoutNode(_ node: NSView, panes: Set<ObjectIdentifier>) -> LayoutNode? {
        if let split = node as? PaneSplitView, split.arrangedSubviews.count == 2 {
            let first = layoutNode(split.arrangedSubviews[0], panes: panes)
            let second = layoutNode(split.arrangedSubviews[1], panes: panes)
            // A split that lost one side is reported as its surviving side,
            // not as a split with a hole in it.
            guard let first else { return second }
            guard let second else { return first }
            let extent = split.totalExtent
            let ratio = extent > 0 ? Double(split.dividerPosition / extent) : 0.5
            return .split(sideBySide: split.isVertical, ratio: ratio,
                          first: first, second: second)
        }
        guard panes.contains(ObjectIdentifier(node)) else { return nil }
        return .leaf(pane: paneIDs.id(for: node))
    }

    /// The directory a `create-tab` with no `cwd` inherits: the active tab's
    /// last one — unless the active tab is mirroring a peer, in which case
    /// its `lastCwd` describes a directory on the PEER's disk.
    ///
    /// Belt to `AppDelegate`'s braces. The two writers of `lastCwd`
    /// (`surfacePwdChanged` and `paneDidFocus`) now refuse to record a
    /// mirrored tab's path at all, which is what makes `Tab.displayTitle`'s
    /// "a mirrored tab's `lastCwd` is nil" true rather than merely asserted.
    /// This is the second condition, on the read side, because the failure it
    /// prevents is not a cosmetic one: `create-tab` spawns a LOCAL shell, and
    /// the tab it makes IS remote-visible, so its `PaneInfo.pwd` would echo
    /// the peer's directory layout straight back to a client holding only
    /// THIS Mac's token.
    private var inheritableCwd: String? {
        guard let tab = tabManager.activeTab, !tab.isMirrored else { return nil }
        return tab.lastCwd
    }

    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) {
        let tab = tabManager.newTab(cwd: cwd ?? inheritableCwd)
        if let title { tab.customName = title }
        persist()
        return (tabIDs.id(for: tab),
                // Tab.init guarantees >=1 pane; fallback is unreachable.
                tab.panes.first.map { paneIDs.id(for: $0) } ?? "%0")
    }

    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        switch resolvePane(pane) {
        case .failure(let failure): return .failure(failure)
        case .success(let target):
            // `pane` is optional, and `resolvePane(nil)` resolves *live* to
            // whatever's currently focused -- not fixed to whatever a
            // remote stream last named at attach time (see
            // `RemoteBroker.handleSplit`'s `stream.target`). If the desktop
            // user is looking at a browser tab at this exact moment,
            // `TabManager.split` would splice an ordinary second pane into
            // it with no complaint, and `Tab.isBrowser` -- true only for a
            // single-pane browser tab, see `PaneBrowserAccessor` -- would
            // then read false, exposing the whole tab (browser pane
            // included) to the remote on the next `sessions` push. Checked
            // here, not assumed, which is what makes that invariant real.
            guard target.paneBrowser == nil else {
                return .failure(.init(code: .notFound, message: "cannot split a browser tab"))
            }
            // A mirrored pane, for a second reason on top of `isMirroredPane`'s:
            // splicing a LOCAL shell into a mirrored tab would put a pane the
            // peer does not know about into a tree the peer alone writes, and
            // the peer's next `sessions` push would blow it away. The peer is
            // the sole writer — Task 14 routes ⌘D on a mirrored tab to it as a
            // `split` message instead.
            guard !isMirroredPane(target) else {
                return .failure(.init(
                    code: .notFound,
                    message: "cannot split a tab mirroring a peer QuikTerm"))
            }
            guard let newPane = tabManager.split(
                pane: target, cwd: target.paneSurface?.currentPwd, sideBySide: sideBySide)
            else { return .failure(.init(code: .notFound, message: "pane vanished")) }
            if let name, let container = newPane as? PaneContainer {
                container.customTitle = name
            }
            persist()
            return .success(paneIDs.id(for: newPane))
        }
    }

    /// The one divider clamp in the app. A divider outside this range hides a
    /// pane entirely, which no wire message should be able to do — and the
    /// value arrives from three directions, so there is one function rather
    /// than three literals: this write path, the restore path
    /// (`TabManager.buildLayout`), and the mirror's tree builder
    /// (`RemoteTabHost.buildTree`, applying a ratio straight off the wire).
    ///
    /// It is deliberately looser than the 80 pt floor `PaneSplitView`'s
    /// delegate enforces at drag time: this only has to stop a *layout* from
    /// being unrepresentable, and AppKit tightens it afterwards.
    static func clampRatio(_ ratio: Double) -> Double { min(max(ratio, 0.05), 0.95) }

    func setSplitRatio(pane: String, ratio: Double) -> ControlFailure? {
        guard let view = paneIDs.object(for: pane) else { return notFound(pane) }
        guard let split = view.superview as? PaneSplitView else {
            return ControlFailure(code: .notFound, message: "pane \(pane) is not split")
        }
        // `LayoutNode.ratio` is the LEADING child's share, so a request
        // naming the trailing pane is the complement of what gets stored.
        let leading = split.arrangedSubviews.first === view
        let share = Self.clampRatio(leading ? ratio : 1 - ratio)
        // Routed, not written — see `namePane`, and see `AppDelegate`'s
        // `resizeActiveDivider`, which sends cmd+ctrl+arrow the same way.
        // A required target means `RemoteBroker.handleSetRatio`'s
        // addressability guard already refuses a mirrored pane off the wire,
        // so today this only answers the local CLI. It is here anyway because
        // that is the rule this file keeps (see `isMirroredPane`): a facade
        // half left naked is a guard that depends on a sibling staying exactly
        // as it is, and `setSplitRatio` was the last write verb still doing
        // that. `requestRatio` reads `ratio` as the LEADING child's share,
        // which is precisely what `share` already is.
        if let host = mirroredHost(of: view) {
            if let refusal = peerRefusal(host, RemoteFeature.setRatio) { return refusal }
            guard host.requestRatio(split: split, ratio: share) else {
                return Self.noMirroredPaneYet
            }
            return nil
        }
        let extent = split.totalExtent
        guard extent > 0 else {
            return ControlFailure(code: .notFound, message: "pane \(pane) has no size yet")
        }
        // `dividerPosition` is a read-only computed property (derived from
        // the leading arranged subview's frame) -- NSSplitView has no
        // settable position property. `setPosition(_:ofDividerAt:)`,
        // inherited from NSSplitView, is the real setter; it is exactly
        // what `TabManager.resizeActivePane`/`equalizeSplits`/`buildLayout`
        // already use to move a divider at runtime.
        split.setPosition(CGFloat(share) * extent, ofDividerAt: 0)
        persist()
        return nil
    }

    /// Deliberately **not** mirror-guarded, and this says so because every
    /// other write verb in this file is (see `isMirroredPane`).
    ///
    /// `focus` writes nothing the peer owns. It moves THIS window's selection
    /// and first responder — the same thing a click, ⌘1..9 or ⌘⌥arrow does,
    /// and exactly what the desktop user needs in order to type into a
    /// mirrored pane at all. Refusing would break `quikterm focus @mirror`
    /// for the one caller with a legitimate reason to ask, and there is
    /// nothing to route: the wire protocol has no "focus" message, because
    /// which pane the *viewer* is looking at is not the peer's business.
    ///
    /// Nor is it a door into the nil-target hazard. Moving focus onto a
    /// mirror is precisely what `run`, `readText`, `changeDirectory`,
    /// `split`, `close`, `namePane`, `colorPane`, `setSplitRatio`,
    /// `muxSession` and `listDirectory` each already handle for themselves —
    /// a desktop user does it by hand every time they look at the tab — so
    /// this cannot reach anything those do not already cover. It is also
    /// unreachable from `RemoteBroker`, which has no focus handler at all.
    func focus(target: String) -> ControlFailure? {
        if target.hasPrefix("@") {
            guard let tab = tabIDs.object(for: target),
                  let index = tabManager.tabs.firstIndex(where: { $0 === tab })
            else { return notFound(target) }
            tabManager.select(index: index)
            return nil
        }
        guard let pane = paneIDs.object(for: target),
              let tab = tabManager.tab(for: pane),
              let index = tabManager.tabs.firstIndex(where: { $0 === tab })
        else { return notFound(target) }
        tabManager.select(index: index)
        tab.activePane = pane
        focusPane(pane)
        return nil
    }

    func close(target: String) -> ControlFailure? {
        if target.hasPrefix("@") {
            guard let tab = tabIDs.object(for: target),
                  let index = tabManager.tabs.firstIndex(where: { $0 === tab })
            else { return notFound(target) }
            // A mirrored TAB is deliberately closed locally, not routed: the
            // user is closing their VIEW of the peer's tab, not asking the
            // peer to end shells running on someone else's machine.
            // `TabManager.closeTab` runs `mirror.close()`, which detaches
            // every stream and sends no `close-tab` — the same rule ⌘W
            // follows (`AppDelegate.closeActivePaneOrTab`).
            tabManager.closeTab(at: index)
        } else {
            guard let pane = paneIDs.object(for: target) else { return notFound(target) }
            // A mirrored PANE is the peer's to close — routed, exactly as
            // `namePane`/`colorPane` route, and exactly where ⌘W already goes
            // (`AppDelegate.closeActivePaneOrTab` → `host.requestClose`).
            //
            // Closing it locally was wrong twice over. `TabManager.closePane`
            // mutates a tree the peer alone writes, so `RemoteTabHost` still
            // holds the view in `panesByPeerID` and the next `reshape` RE-ADDS
            // the pane the user just closed. And the teardown that follows
            // runs `GhosttySurfaceView.deinit` → `remoteSession?.close()` =
            // `detachRelay(notify: false)`, so NO `detach` ever reaches the
            // peer: the stream stays attached there and its id stays allocated
            // in `PeerStreamPool` for the life of the socket, one of sixteen
            // consumed by a pane that no longer exists.
            //
            // **Where this diverges from ⌘W, deliberately.** ⌘W treats the
            // LAST pane of a mirror as "close my view of the peer's tab" and
            // detaches instead, because one chord has to resolve an ambiguity
            // the user did not spell out. Here there is no ambiguity: the
            // caller named a pane, and `close @tab` is how the same caller
            // says "close the tab". So the last pane is routed like any other,
            // and if the peer's tab ends as a result the mirror says "that tab
            // is no longer on <peer>" — explicable, and within a trust model
            // where ⌘W on a two-pane mirror already ends a shell over there.
            if let host = mirroredHost(of: pane) {
                guard host.requestClose(pane: pane) else { return Self.noMirroredPaneYet }
                return nil
            }
            tabManager.closePane(pane)
        }
        persist()
        return nil
    }

    func namePane(_ pane: String?, name: String) -> ControlFailure? {
        switch resolvePane(pane) {
        case .failure(let failure): return failure
        case .success(let target):
            // `quikterm name-pane` with no `--pane` resolves LIVE to whatever
            // is focused, which can be a mirrored pane — the same live-nil
            // hazard `run` and `changeDirectory` guard. Here it becomes a
            // routing decision rather than a denial, exactly as
            // `isMirroredPane`'s note predicted: the peer owns a mirrored
            // pane's title, so the rename goes to it and the local title
            // changes when the peer's `sessions` push says so. Writing it
            // here as well would make this a second writer of state that has
            // one, and the push would flip it back a moment later.
            if let host = mirroredHost(of: target) {
                if let refusal = peerRefusal(host, RemoteFeature.rename) { return refusal }
                guard host.requestRename(pane: target, name: name) else {
                    return Self.noMirroredPaneYet
                }
                return nil
            }
            guard let container = target as? PaneContainer else {
                return ControlFailure(code: .notFound, message: "pane has no title bar")
            }
            container.customTitle = name
            persist()
            return nil
        }
    }

    /// The mirror owning `pane`, or nil for an ordinary local pane. Keyed on
    /// the TAB, so it also covers the placeholder window (see
    /// `isMirroredPane`) where the pane itself has no surface to ask.
    private func mirroredHost(of pane: NSView) -> RemoteTabHost? {
        tabManager.tab(for: pane)?.mirror
    }

    /// The mirrored tab is real but the pane is not one the peer has sent
    /// yet — a `PlaceholderPaneView` before the first `sessions` push, or
    /// forever when no relay binary exists. There is nothing to name on the
    /// wire, so the write is dropped; saying so is the point, because
    /// answering "ok" to a write that went nowhere is a lie the caller has
    /// no way to notice.
    private static let noMirroredPaneYet = ControlFailure(
        code: .notFound,
        message: "that tab mirrors a peer QuikTerm but has no pane from it yet")

    /// The peer's build cannot be asked for `feature`, as a `ControlFailure`.
    ///
    /// **Why the CLI asks separately from the host.** `RemoteTabHost` refuses
    /// these itself and puts the reason on the tab's status strip, which is
    /// the right channel for a click or a drag — but a `quikterm` invocation
    /// is not looking at that strip, and the host's `request…` methods answer
    /// `true` on a refusal (they DID take the edit over; see their note). So
    /// the routed CLI paths ask first and return the sentence, rather than
    /// reporting a success for a message that was never sent. Checked before
    /// the call, so exactly one of the two channels ever reports it.
    private func peerRefusal(_ host: RemoteTabHost, _ feature: String) -> ControlFailure? {
        guard let reason = host.featureRefusal(feature) else { return nil }
        return ControlFailure(code: .notFound, message: reason)
    }

    func titleTab(_ tab: String, title: String) -> ControlFailure? {
        guard let target = tabIDs.object(for: tab) else { return notFound(tab) }
        // Routed, not written — see `namePane`. Sharper here than for a pane:
        // `customName` WINS over `Tab.title`, and the mirror only ever writes
        // `title`, so a local rename of a mirrored tab would mask the peer's
        // own title permanently rather than until the next push.
        if let host = target.mirror {
            if let refusal = peerRefusal(host, RemoteFeature.rename) { return refusal }
            host.requestTabRename(title)
            return nil
        }
        target.customName = title
        tabManager.onChange?() // repaint the tab bar
        persist()
        return nil
    }

    func colorPane(_ pane: String?, color: String?) -> ControlFailure? {
        guard let resolved = Self.parseColor(color) else {
            return ControlFailure(code: .notFound, message: "no colour \(color ?? "")")
        }
        switch resolvePane(pane) {
        case .failure(let failure): return failure
        case .success(let target):
            // Routed, not written — see `namePane`.
            if let host = mirroredHost(of: target) {
                if let refusal = peerRefusal(host, RemoteFeature.setColor) { return refusal }
                guard host.requestColor(pane: target, color: resolved) else {
                    return Self.noMirroredPaneYet
                }
                return nil
            }
            guard let container = target as? PaneContainer else {
                return ControlFailure(code: .notFound, message: "pane has no title bar")
            }
            container.color = resolved
            persist()
            return nil
        }
    }

    func colorTab(_ tab: String, color: String?) -> ControlFailure? {
        guard let resolved = Self.parseColor(color) else {
            return ControlFailure(code: .notFound, message: "no colour \(color ?? "")")
        }
        guard let target = tabIDs.object(for: tab) else { return notFound(tab) }
        // Routed, not written — see `namePane`.
        if let host = target.mirror {
            if let refusal = peerRefusal(host, RemoteFeature.setColor) { return refusal }
            host.requestTabColor(resolved)
            return nil
        }
        target.color = resolved
        persist()
        return nil
    }

    /// `.some(nil)` means "clear it"; `nil` means the name was not a
    /// `TabColor`. Two different nils, so the callers above can tell an
    /// intentional clear from a bad value.
    private static func parseColor(_ name: String?) -> TabColor?? {
        guard let name else { return .some(nil) }
        guard let color = TabColor(rawValue: name) else { return nil }
        return .some(color)
    }

    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> {
        resolvePane(pane).map { $0.paneSurface.map(isBusy) ?? false }
    }

    /// A pane rendering a peer QuikTerm's shell.
    ///
    /// The guard sites below exist for the same reason as the `paneBrowser`
    /// ones beside them, and they close the same *shape* of hole: `pane` is
    /// optional, and `resolvePane(nil)` resolves **live** to whatever is
    /// focused right now — which can be a mirrored pane. `RemoteBroker`'s
    /// `isRemotelyAddressable` cannot catch that: it judges a target *string*,
    /// and here there is no string. So a remote client holding THIS Mac's
    /// token could type into the PEER's shell — the same credential
    /// laundering the `remoteKind` filter blocks, arriving through a
    /// different door.
    ///
    /// **Why the facade and not the broker.** The broker is where "who is
    /// asking" is known, but this is where every caller funnels — the local
    /// CLI, the remote, and the palette — and the browser precedent is
    /// literally the adjacent line at each site (`changeDirectory`'s comment
    /// already records that a nil target resolving live is the hazard). One
    /// choke point cannot drift from three. The cost is real and accepted:
    /// `quikterm run --pane <mirror>` is refused locally too, even though the
    /// desktop user may type into that pane by hand. Scripting a peer's shell
    /// belongs on the peer, which has its own `quikterm`; and if a later task
    /// routes these to the peer as wire messages (as Task 14 does for
    /// split/close/rename), the refusal becomes a routing decision rather
    /// than a denial.
    ///
    /// **Two checks, and both are needed.**
    ///
    /// The surface check is the precise one: it marks a pane that is
    /// genuinely relaying a peer's shell, wherever it sits.
    ///
    /// The tab check covers the window the surface check cannot see. A
    /// mirrored tab holds a `RemoteTabHost.PlaceholderPaneView` from the
    /// moment the user picks a peer tab until the first `sessions` push
    /// builds real panes — and permanently when there is no relay binary, so
    /// no pane can ever be built. A placeholder has no `paneSurface` at all,
    /// so the surface check answers false, and a `split` arriving on a
    /// nil-target stream in that window would splice a LOCAL shell into a
    /// tree the peer alone writes. Nothing leaks there (`run` and
    /// `changeDirectory` fail on "pane has no surface" anyway) and the next
    /// push wipes the stray pane, but wrong-and-self-repairing is still
    /// wrong: a tab is mirrored from the instant it exists, and this says so
    /// from that instant too.
    private func isMirroredPane(_ pane: NSView) -> Bool {
        if pane.paneSurface?.remoteSession != nil { return true }
        return tabManager.tab(for: pane)?.isMirrored == true
    }

    func run(pane: String?, command: String) -> ControlFailure? {
        switch resolvePane(pane) {
        case .failure(let failure): return failure
        case .success(let target):
            guard !isMirroredPane(target) else {
                return ControlFailure(
                    code: .notFound,
                    message: "cannot run a command in a pane mirroring a peer QuikTerm")
            }
            guard let surface = target.paneSurface else {
                return ControlFailure(code: .notFound, message: "pane has no surface")
            }
            surface.run(command: command)
            return nil
        }
    }

    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> {
        resolvePane(pane).flatMap { target in
            // `run`'s twin, and the sharper half of the pair: `run` writes to
            // the peer's shell, this READS it — screen and scrollback both.
            // Identical nil-target shape (see `isMirroredPane`), and reachable
            // even without one: a remote client attached to an ORDINARY pane
            // can type `quikterm read --pane <mirrored id>` into that shell,
            // and the CLI resolves the handle with no idea a network client
            // composed the line. Guarded here for the same reason `run` and
            // `changeDirectory` are — one choke point cannot drift from three.
            guard !isMirroredPane(target) else {
                return .failure(.init(
                    code: .notFound,
                    message: "cannot read a pane mirroring a peer QuikTerm"))
            }
            guard let surface = target.paneSurface,
                  let text = surface.readScreenText(historyLines: history)
            else { return .failure(.init(code: .notFound, message: "pane has no surface")) }
            return .success(text)
        }
    }

    func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
        resolvePane(target).flatMap { pane in
            // A mirrored pane WOULD hit the generic failure below anyway (a
            // mirror leaves `muxSession` nil), but "pane has no mux session"
            // reads as a spawn failure the user could retry. Name the real
            // reason: there is no pty here to attach to, because the shell is
            // on another machine. `RemoteBroker` never gets this far — the
            // `remoteKind` filter refuses a mirrored target before dispatch —
            // so in practice this answers the local CLI.
            //
            // `isMirroredPane`, not the surface half of it on its own: the
            // note at that declaration says both checks are needed, and a
            // guard that quietly uses one of them is how the two drift apart.
            // The tab half also gives the placeholder window a truthful
            // answer — before the first push a mirrored tab's pane has no
            // surface at all, so the surface check said "not mirrored" and
            // the caller got "pane has no mux session", which reads as a
            // spawn failure to retry rather than "the shell is on another
            // machine".
            if isMirroredPane(pane) {
                return .failure(.init(
                    code: .notFound,
                    message: "pane mirrors a peer QuikTerm; its pty lives on that peer"))
            }
            guard let session = pane.paneSurface?.muxSession else {
                return .failure(.init(code: .notFound,
                                      message: "pane has no mux session"))
            }
            return .success(session)
        }
    }

    // MARK: - Palette

    /// The single non-destructive app action exposed in v1. The id space
    /// is open (per the design) so more can be added later without a
    /// protocol change, but only this one ships today.
    private static let reloadConfigActionID = "reload-config"

    func paletteEntries() -> PalettePayload {
        let commands = commandStore.load().map { command in
            PaletteEntryInfo(id: command.id.uuidString, name: command.name,
                             detail: command.command, color: nil)
        }
        let savedTabs = savedTabStore.load().map { tab in
            PaletteEntryInfo(id: tab.id.uuidString, name: tab.name,
                             detail: Self.savedTabDetail(tab), color: tab.color,
                             browser: tab.browserURL != nil)
        }
        let actions = [PaletteEntryInfo(
            id: Self.reloadConfigActionID, name: "Reload Config",
            detail: "re-read config.toml and apply it", color: nil)]
        return PalettePayload(commands: commands, savedTabs: savedTabs, actions: actions)
    }

    /// Matches the desktop palette's own "open saved tab — dir1 · dir2"
    /// summary (`PaletteEntry.detail` in `CommandPaletteView.swift`) -- with
    /// one deliberate divergence: the desktop shows a saved *browser* tab's
    /// URL here and this does not. A page address is local browsing history,
    /// and the cheapest way for it never to reach a remote is for it never to
    /// enter the payload at all, filter or no filter. A saved browser tab's
    /// directory summary is the `$HOME` placeholder `snapshotSavedTab` writes.
    private static func savedTabDetail(_ tab: SavedTab) -> String {
        let dirs = tab.layout.leafCwds
            .map { ($0 as NSString).lastPathComponent }
            .joined(separator: " · ")
        return "open saved tab — \(dirs)"
    }

    func runPaletteCommand(id: String, pane: String?) -> ControlFailure? {
        guard let command = commandStore.load().first(where: { $0.id.uuidString == id }) else {
            return ControlFailure(code: .notFound, message: "no command \(id)")
        }
        return run(pane: pane, command: command.command)
    }

    func openSavedTab(id: String) -> ControlFailure? {
        guard let tab = savedTabStore.load().first(where: { $0.id.uuidString == id }) else {
            return ControlFailure(code: .notFound, message: "no saved tab \(id)")
        }
        openSavedTabAction(tab)
        return nil
    }

    func saveCurrentTab(name: String) -> ControlFailure? {
        guard let activeTab = tabManager.activeTab else {
            return ControlFailure(code: .notFound, message: "no active tab")
        }
        // `SavedTab` can represent a browser tab now, so this is no longer
        // about what can be stored -- it is about the remote's blindness.
        // `saveCurrentTab` names *whatever is active on the desktop*, which the
        // remote cannot see when that is a browser tab (`remoteVisibleTabs`
        // filters it out). Saving it would mean a client asking to save "the
        // current tab" silently minting a saved tab out of a page it has no
        // idea is there, named after it. ⌘⇧S on the desk is fine; this is not.
        guard !activeTab.isBrowser else {
            return ControlFailure(code: .notFound, message: "cannot save a browser tab")
        }
        // A mirrored tab is refused for the *older* of the two reasons —
        // what can be stored. `SavedTab` has no field able to mark a pane as
        // mirrored, so `snapshotSavedTab` records the peer's panes as local
        // cwd leaves and reopening hands the user LOCAL shells where they
        // expected their peer's. And `customName` masks the peer's own title
        // for good, since the mirror only ever writes `title`. See
        // `AppDelegate.saveActiveTab`, which refuses at the write so the
        // keyboard path cannot drift from this one.
        guard !activeTab.isMirrored else {
            return ControlFailure(
                code: .notFound,
                message: "cannot save a tab mirroring a peer QuikTerm")
        }
        saveActiveTabAction(name)
        return nil
    }

    func runPaletteAction(id: String) -> ControlFailure? {
        guard id == Self.reloadConfigActionID else {
            return ControlFailure(code: .notFound, message: "no action \(id)")
        }
        reloadConfigAction()
        return nil
    }

    // MARK: - Browser

    func openBrowser(url string: String) -> ControlFailure? {
        // http(s) only, not merely "has a scheme": nothing else renders in
        // a browser tab, and any URL handed on still reaches
        // `BrowserPaneView.load`, whose `#token=` handling persists a peer
        // token for whatever origin the caller named. Refusing here keeps
        // that path to addresses a browser tab can actually show.
        guard let url = URL(string: string),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return ControlFailure(code: .badRequest, message: "not an http(s) URL: \(string)")
        }
        // Refused *here*, before anything opens. `BrowserPaneView` refuses
        // the same URL with a rendered explanation page, which is right for
        // a human and wrong for a script -- a CLI caller must get an error,
        // not a window to go and look at.
        guard !isOwnRemoteURL(url) else {
            return ControlFailure(
                code: .badRequest,
                message: "that is this QuikTerm's own remote address -- "
                       + "opening it here would attach a remote client to us")
        }
        openBrowserAction(url)
        return nil
    }

    func browserURL(target: String?) -> Result<String, ControlFailure> {
        resolveBrowser(target).flatMap { browser in
            // `currentURL`, never `webView.url`: it is token-stripped, so a
            // peer's auth token stays out of scripts and shell histories.
            guard let url = browser.currentURL else {
                return .failure(.init(code: .notFound,
                                      message: "browser tab has no page loaded"))
            }
            return .success(url.absoluteString)
        }
    }

    /// nil = the active tab, @N a tab, %N a pane — the same target shapes
    /// `close` accepts. Anything that resolves but is not a browser answers
    /// not_found, matching how other verbs treat a target of the wrong kind.
    private func resolveBrowser(_ target: String?) -> Result<BrowserPaneView, ControlFailure> {
        guard let target else {
            guard let tab = tabManager.activeTab else {
                return .failure(.init(code: .notFound, message: "no active tab"))
            }
            guard tab.isBrowser, let browser = tab.panes.first?.paneBrowser else {
                return .failure(.init(code: .notFound,
                                      message: "active tab is not a browser tab"))
            }
            return .success(browser)
        }
        if target.hasPrefix("@") {
            guard let tab = tabIDs.object(for: target) else { return .failure(notFound(target)) }
            guard tab.isBrowser, let browser = tab.panes.first?.paneBrowser else {
                return .failure(.init(code: .notFound,
                                      message: "\(target) is not a browser tab"))
            }
            return .success(browser)
        }
        guard let pane = paneIDs.object(for: target) else { return .failure(notFound(target)) }
        guard let browser = pane.paneBrowser else {
            return .failure(.init(code: .notFound, message: "\(target) is not a browser pane"))
        }
        return .success(browser)
    }

    // MARK: - Filesystem

    /// `path` canonicalised (symlinks resolved) and confirmed to exist as
    /// a directory/file. There is deliberately no allow-list: a client
    /// that can attach to a pane already has a shell, so this guard is
    /// only here for a predictable error, not a security boundary.
    private func canonicalize(_ path: String) -> URL {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardized
    }

    /// Where `listDirectory(path: nil)` starts. The focused pane's cwd —
    /// unless that pane is mirroring a peer, in which case its cwd is the
    /// PEER's.
    ///
    /// The same nil-target hazard `isMirroredPane` documents, arriving
    /// through the one door with no target string at all: a mirrored pane is
    /// a real ghostty surface being fed the peer's bytes, so `currentPwd`
    /// comes from the PEER shell's OSC 7. Left alone, a client holding THIS
    /// Mac's token could send `{"cmd":"fs-list"}` while the desktop happens
    /// to focus a mirrored tab and be handed the peer's absolute path plus a
    /// listing of it — or the path back inside "no such directory" when it
    /// does not exist locally, which leaks it just as completely.
    ///
    /// **Fall back rather than refuse**, unlike `fs-cd` two lines away. The
    /// difference is what the verb does: `fs-cd` *writes* into a shell, so
    /// there is no correct thing to do with a mirrored target except say no.
    /// `fs-list` reads THIS Mac's own filesystem, and the only thing wrong
    /// with the mirrored case is which directory it defaults to. Home is
    /// already the last fallback here, it is a correct and useful answer, and
    /// it keeps the browser's file tree working when the desktop user happens
    /// to be looking at a mirrored tab — where a refusal would break a
    /// feature for an unrelated client with no leak to show for it. Nothing
    /// about the peer survives the substitution.
    private func defaultListingPath() -> String {
        guard let pane = tabManager.activeTab?.activePane, !isMirroredPane(pane) else {
            return NSHomeDirectory()
        }
        return pane.paneSurface?.currentPwd ?? NSHomeDirectory()
    }

    func listDirectory(path: String?) -> Result<FsListing, ControlFailure> {
        let requested = path ?? defaultListingPath()
        let resolved = canonicalize(requested)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return .failure(.init(code: .notFound, message: "no such directory \(resolved.path)"))
        }
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: resolved, includingPropertiesForKeys: [.isDirectoryKey], options: [])
        else {
            return .failure(.init(code: .notFound, message: "cannot read \(resolved.path)"))
        }
        // Directories first, then case-insensitive name order — matches
        // the desktop file tree. Hidden files are included: no
        // `.skipsHiddenFiles`, since the desktop tree shows them too.
        let entries = contents.map { url -> FsEntry in
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            return FsEntry(name: url.lastPathComponent, dir: isDir)
        }.sorted { lhs, rhs in
            if lhs.dir != rhs.dir { return lhs.dir }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        let parentPath = resolved.deletingLastPathComponent().path
        let parent = parentPath == resolved.path ? nil : parentPath
        return .success(FsListing(path: resolved.path, parent: parent, entries: entries))
    }

    func changeDirectory(pane: String?, path: String) -> ControlFailure? {
        let resolved = canonicalize(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return ControlFailure(code: .notFound, message: "no such directory \(resolved.path)")
        }
        // Same nil-target fallback as `split` (see there): a stray `cd`
        // typed into a browser pane is far less harmful -- `run` already
        // refuses it below since a browser pane has no surface -- but the
        // check is one condition, and it stops this from silently
        // depending on `run`'s guard staying exactly as it is today.
        switch resolvePane(pane) {
        case .failure(let failure): return failure
        case .success(let target):
            guard target.paneBrowser == nil else {
                return ControlFailure(code: .notFound, message: "cannot cd in a browser tab")
            }
            // Checked here as well as in `run` below, deliberately: the
            // comment above says why this file does not let one guard depend
            // on a sibling's staying exactly as it is today. See
            // `isMirroredPane`.
            guard !isMirroredPane(target) else {
                return ControlFailure(
                    code: .notFound,
                    message: "cannot cd in a pane mirroring a peer QuikTerm")
            }
        }
        return run(pane: pane, command: Self.cdCommand(forPath: resolved.path))
    }

    /// The exact `cd` command line `changeDirectory` types into a pane.
    /// Split out (rather than inlined into `changeDirectory`) so the
    /// quoting itself is directly testable — exercising the typed command
    /// end-to-end needs a live ghostty surface, which no unit test builds.
    static func cdCommand(forPath path: String) -> String {
        "cd \(ForegroundCommand.quoted(path))"
    }

    func openPath(_ path: String) -> ControlFailure? {
        let resolved = canonicalize(path)
        guard FileManager.default.fileExists(atPath: resolved.path) else {
            return ControlFailure(code: .notFound, message: "no such file \(resolved.path)")
        }
        openExternallyAction(resolved)
        return nil
    }

    // MARK: - Helpers

    /// nil handle = focused pane of the active tab.
    private func resolvePane(_ handle: String?) -> Result<NSView, ControlFailure> {
        if let handle {
            guard let pane = paneIDs.object(for: handle) else {
                return .failure(.init(code: .notFound, message: "no pane \(handle)"))
            }
            return .success(pane)
        }
        guard let pane = tabManager.activeTab?.activePane else {
            return .failure(.init(code: .notFound, message: "no focused pane"))
        }
        return .success(pane)
    }

    private func isBusy(_ surface: GhosttySurfaceView) -> Bool {
        surface.foregroundCommand != nil
    }

    private func notFound(_ handle: String) -> ControlFailure {
        ControlFailure(code: .notFound, message: "no \(handle.hasPrefix("@") ? "tab" : "pane") \(handle)")
    }
}
