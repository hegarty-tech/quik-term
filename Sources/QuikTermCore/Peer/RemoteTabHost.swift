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
final class RemoteTabHost: RemoteTabPaneFactory, RemoteDirectorySource {
    /// The peer's display name, used to title the tab: "<peer> · <tab>".
    let peerName: String

    /// Which peer this mirrors — a `Peer.id.uuidString`, the id
    /// `AppDelegate.snapshotSession` writes to the session file and
    /// `restoreMirroredTab` looks back up in `PeerStore`.
    ///
    /// The **id**, not the origin and emphatically not the token: the origin
    /// can be re-pointed (a Tailscale name changes) without the peer becoming
    /// a different machine, and a token in a session file is the leak
    /// `KeychainPeerTokenStore`'s `ThisDeviceOnly` accessibility exists to
    /// prevent.
    let peerID: String

    /// Which of the peer's tabs this mirrors. The value that survives a
    /// relaunch in the session file.
    var peerTabID: String { controller.peerTabID }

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

    /// The mirror is over. Set by `PeerConnections` so a peer's socket is
    /// dropped when its last mirrored tab closes — **on the close**, not
    /// whenever ARC gets round to releasing the host. `TabManager.closeTab`
    /// calls `close()` explicitly for exactly that reason, and a registry
    /// that waited for a weak reference to go nil would keep the socket open
    /// until some unrelated tab change happened to look again.
    ///
    /// Must not capture this host, or the host retains itself through it.
    var onClose: (() -> Void)?

    /// Forwarded from the controller: the peer no longer has this tab. Set by
    /// `init` to raise the "no longer on <peer>" line; a caller that assigns
    /// it replaces that, which the tests do.
    ///
    /// The mirror deliberately keeps its panes and their scrollback — an
    /// explicable dead tab beats a vanished one.
    var onPeerTabGone: (() -> Void)? {
        get { controller.onPeerTabGone }
        set { controller.onPeerTabGone = newValue }
    }

    var onPeerTabReturned: (() -> Void)? {
        get { controller.onPeerTabReturned }
        set { controller.onPeerTabReturned = newValue }
    }

    private var closed = false

    /// One dim line across the top of a mirrored tab, over whatever the panes
    /// are already showing.
    ///
    /// **Over, not instead of.** A reconnect must not cost the user their
    /// scrollback — the peer replays its ring buffer on re-attach and the
    /// pane lands where it left off, which only works if the pane is still
    /// there. So this is a translucent strip, never a takeover.
    ///
    /// Click-through (`hitTest` → nil) **unless it is offering a retry**, like
    /// `PaneDimOverlay` and `PaneFocusRing`: while it is only a report,
    /// swallowing a click meant for the terminal underneath would be worse
    /// than not showing it. A strip with a retry on it is a control, and takes
    /// its clicks — but only over the 22pt it occupies, and only in the two
    /// states where retrying means anything.
    final class PeerStatusLineView: NSView {
        static let height: CGFloat = 22
        /// Room reserved at the trailing end for the retry affordance.
        private static let hintWidth: CGFloat = 78

        private let label = NSTextField(labelWithString: "")
        private let hint = NSTextField(labelWithString: "")

        /// Non-nil turns the strip from a report into a control. See
        /// `hitTest`.
        private(set) var onRetry: (() -> Void)?

        init() {
            super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
            label.font = .systemFont(ofSize: 11)
            label.lineBreakMode = .byTruncatingTail
            label.autoresizingMask = [.width]
            addSubview(label)
            hint.alignment = .right
            hint.isHidden = true
            // Sticks to the trailing edge while the label takes the slack.
            hint.autoresizingMask = [.minXMargin]
            hint.attributedStringValue = NSAttributedString(
                string: "Retry now",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.95),
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                ])
            addSubview(hint)
            layoutContents()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        /// `terminal` is the spinner-less rendering: a refusal and a tab that
        /// is gone are dead ends, so they are coloured as a problem rather
        /// than as something in progress.
        func setText(_ text: String, terminal: Bool) {
            label.stringValue = text
            label.textColor = terminal
                ? NSColor.systemRed.withAlphaComponent(0.95)
                : NSColor.white.withAlphaComponent(0.75)
        }

        /// Offers (or withdraws) "try now".
        ///
        /// The affordance is a **separate** label rather than a suffix on the
        /// status text: `text` is what the status tests read and what a human
        /// reads as the report, and folding a control into it would make the
        /// two inseparable.
        func setRetry(_ action: (() -> Void)?) {
            onRetry = action
            hint.isHidden = action == nil
            layoutContents()
            window?.invalidateCursorRects(for: self)
        }

        /// Test seam and the thing a human reads.
        var text: String { label.stringValue }

        /// The retry affordance as shown, or nil when none is offered.
        var retryHint: String? { hint.isHidden ? nil : hint.stringValue }

        /// Pinned to the top of the tab, full width. Sized here rather than
        /// with constraints because everything else in a tab's view tree is
        /// frame-based (`PaneSplitView`, `PaneDimOverlay`).
        func layoutIn(_ bounds: NSRect) {
            frame = NSRect(x: 0, y: bounds.height - Self.height,
                           width: bounds.width, height: Self.height)
            autoresizingMask = [.width, .minYMargin]
            layoutContents()
        }

        private func layoutContents() {
            let reserved = hint.isHidden ? 0 : Self.hintWidth
            hint.frame = NSRect(x: max(0, bounds.width - reserved - 8), y: 3,
                                width: reserved, height: 16)
            label.frame = NSRect(x: 8, y: 3,
                                 width: max(0, bounds.width - 16 - reserved), height: 16)
        }

        /// Self, never a subview: the labels would otherwise swallow the
        /// click and `mouseDown` would never run.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard onRetry != nil, let superview else { return nil }
            return bounds.contains(convert(point, from: superview)) ? self : nil
        }

        override func mouseDown(with event: NSEvent) { onRetry?() }

        override func resetCursorRects() {
            guard onRetry != nil else { return }
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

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
    ///
    /// `peerID` defaults to empty for the tests that build a mirror with no
    /// peer behind it. Production always names one (`openMirroredTab`), and
    /// an empty one fails *visibly* rather than dangerously: it persists, and
    /// restores as the "no longer paired" dead mirror — never as a local
    /// terminal wearing the peer's name.
    static func open(in tabManager: TabManager, client: PeerSending,
                     peerID: String = "", peerName: String,
                     peerTabID: String, peerTabTitle: String?,
                     streams: PeerStreamPool = PeerStreamPool(),
                     makePane: @escaping (String) -> NSView) -> RemoteTabHost {
        openTab(in: tabManager, client: client, peerID: peerID, peerName: peerName,
                peerTabID: peerTabID, peerTabTitle: peerTabTitle, streams: streams,
                makePane: makePane).host
    }

    /// `open`, also handing back the tab it made — the restore path has to
    /// return one, and `tabs.last` would be a guess about `TabManager`'s
    /// insertion order rather than a fact.
    static func openTab(in tabManager: TabManager, client: PeerSending,
                        peerID: String = "", peerName: String,
                        peerTabID: String, peerTabTitle: String?,
                        streams: PeerStreamPool = PeerStreamPool(),
                        makePane: @escaping (String) -> NSView)
    -> (host: RemoteTabHost, tab: Tab) {
        let host = RemoteTabHost(client: client, peerID: peerID, peerName: peerName,
                                 peerTabID: peerTabID, streams: streams,
                                 makePane: makePane)
        let tab = tabManager.newTab(pane: PlaceholderPaneView(), cwd: nil)
        // Before anything else can read the tab: `mirror` is what makes
        // `listTabs()` report `remoteKind`, and an unmarked mirrored tab is
        // relayable to this Mac's own remote clients.
        tab.mirror = host
        // A mirrored tab's title belongs to the peer, and `applyTabTitle`
        // writes `Tab.title` — but `displayTitle` prefers `customName`, so a
        // custom name riding on this tab would outrank every title the peer
        // ever sends, for good, with no UI to clear it.
        //
        // Enforced *here* rather than trusted to the callers. Several of them
        // (`AppDelegate.restoreTab`, `AppControlFacade`'s rename paths) each
        // carry their own comment explaining that they must not set one on a
        // mirror; that is four places that have to keep remembering, and the
        // one that forgets fails silently. This is the invariant stated once,
        // in the function that makes a tab a mirror.
        tab.customName = nil
        host.tab = tab
        host.onChange = { [weak tabManager] in tabManager?.notifyChanged() }
        host.applyTabTitle(peerTabTitle)
        tabManager.notifyChanged()
        return (host, tab)
    }

    init(client: PeerSending, peerID: String = "", peerName: String, peerTabID: String,
         streams: PeerStreamPool = PeerStreamPool(),
         makePane: @escaping (String) -> NSView) {
        self.client = client
        self.peerID = peerID
        self.peerName = peerName
        self.makePane = makePane
        // Every stored property above is set, so `self` may now be passed on.
        self.controller = RemoteTabController(client: client, peerTabID: peerTabID,
                                              paneFactory: self, streams: streams)
        // The default rendering of the two conditions the user has to be able
        // to see. Assigning `onPeerTabGone` from outside replaces it, which is
        // what the controller-level tests do.
        controller.onPeerTabGone = { [weak self] in self?.setPeerTabGone(true) }
        controller.onPeerTabReturned = { [weak self] in self?.setPeerTabGone(false) }
    }

    // MARK: - Connection state on screen

    /// The peer said this tab is gone (or has it again). Held next to the
    /// connection state rather than replacing it: the two are independent —
    /// a mirror can be reconnecting to a peer that still has the tab, and a
    /// live connection can be the thing that tells you the tab is gone.
    private var peerTabGone = false

    /// The last `PeerClient.State` the connection layer reported. Nil for a
    /// mirror nothing is driving (the tests' recording client), which shows
    /// no connection line at all.
    private var connectionState: PeerClient.State?

    /// A dead end that is not a connection state at all: the peer this tab
    /// mirrored is no longer in `PeerStore`, so there is nothing to connect
    /// to and no reason to say "reconnecting". Outranks everything.
    private var permanentProblem: String?

    /// The last thing this mirror refused to ask the peer for, because the
    /// peer never advertised the verb — see `featureRefusal`.
    ///
    /// **On the strip rather than in an alert.** A refusal answers something
    /// the user just did to *this tab* (renamed a pane, picked a colour,
    /// dragged a divider), and the strip is already where this tab explains
    /// itself. An alert would also be wrong for `requestEqualSplits`, which is
    /// one gesture and several messages, and for a divider drag, which a user
    /// may repeat while they work out that nothing is moving.
    ///
    /// Sticky, and correctly so: nothing can change the answer except the peer
    /// being updated and greeting again, which is exactly when it is cleared
    /// (see `deliver(peerMessage:)`).
    private(set) var actionRefusal: String?

    /// Called by the connection layer on every state change, on **main**.
    func showConnectionState(_ state: PeerClient.State) {
        connectionState = state
        refreshStatusLine()
        failFetchIfUnreachable()
        // Both halves, and the second one is easy to forget: a write in flight
        // when the socket drops has to be reported *now* (its bytes are safe,
        // but the user must know they did not land), and an edit that failed
        // while the link was down has to be pushed when it comes back — the
        // user already saved it once, and asking them to notice a missed
        // notification and save again is not a recovery story.
        if let reason = unreachableReason() {
            // A paste in flight, too. Its bytes are safe (they are still on this
            // Mac), but the user must be told rather than left with a ⌘V that
            // never completed — and, above all, nothing may be typed for a file
            // that did not arrive.
            pendingDrop?.connectionUnreachable(reason)
            for watch in writeBacks { watch.connectionUnreachable(reason) }
        } else {
            for watch in writeBacks { watch.connectionReturned() }
        }
    }

    /// A transfer cannot survive the socket under it. Failing here rather than
    /// waiting for `peerFetchStallTimeout` is what turns "the spinner sat
    /// there for twenty seconds" into "studio dropped the connection" the
    /// moment it happens. The stall deadline still covers the other shape of
    /// this — a peer that holds the socket open and simply stops sending.
    private func failFetchIfUnreachable() {
        guard let fetch = pendingFetch, let reason = unreachableReason() else { return }
        pendingFetch = nil
        fetch.fail(reason)
    }

    /// "Try the connection now instead of at the end of the backoff." Wired by
    /// `PeerConnections` to `PeerClient.retryNow`; nil for a mirror nothing is
    /// driving (the tests' recording client), which is also what makes its
    /// status line stay a click-through report.
    ///
    /// A property rather than a parameter of `showConnectionState` because the
    /// action belongs to the *connection*, not to any one state it passes
    /// through.
    var onRetryRequested: (() -> Void)? {
        didSet { refreshStatusLine() }
    }

    /// See `permanentProblem`. Main only, like everything that draws.
    func showPermanentProblem(_ reason: String) {
        permanentProblem = reason
        refreshStatusLine()
    }

    private func setPeerTabGone(_ gone: Bool) {
        peerTabGone = gone
        refreshStatusLine()
    }

    /// What the pane shows over its scrollback, or nil for "nothing".
    ///
    /// Static and pure so the precedence is testable without a window.
    ///
    /// **Precedence.** A refusal outranks everything: it is terminal (the
    /// peer answered and said no, and `PeerClient` deliberately never retries
    /// — its `RemoteAuth` allows three failures per 300s, so a blind retry
    /// locks the user out of their own Mac), so it is the only line that
    /// tells the user why nothing will ever happen. A connection that is
    /// down outranks a missing tab, because while it is down "that tab is no
    /// longer on studio" is a claim from a push that may already be stale.
    /// `.live` on its own shows nothing.
    ///
    /// **A capability refusal sits inside the `.live` branch on purpose.** It
    /// is only ever the true explanation while the socket is up: with the
    /// connection down the send would have been dropped by `PeerClient`
    /// whatever the peer can decode, so "reconnecting to studio…" is the more
    /// useful sentence and the refusal is moot until the link returns. It
    /// outranks `peerTabGone` within that branch because it answers something
    /// the user did a moment ago, where the missing tab is standing news.
    static func statusLine(problem: String? = nil, refusal: String? = nil,
                           state: PeerClient.State?,
                           peerTabGone: Bool, peerName: String) -> String? {
        if let problem { return problem }
        switch state {
        case .refused(let reason):
            return "\(peerName) refused the connection — \(reason)"
        case .connecting:
            return "connecting to \(peerName)…"
        case .retrying(let after):
            return "reconnecting to \(peerName)… (retrying in \(Int(after.rounded()))s)"
        case .live, nil:
            if let refusal { return refusal }
            // "…with a way to pick another" is Task 16's picker; naming the
            // peer is what makes the dead tab explicable in the meantime.
            return peerTabGone ? "that tab is no longer on \(peerName)" : nil
        }
    }

    /// Whether the line is a dead end rather than something in progress. The
    /// spinner-less rendering of `.refused`: nothing is being waited for, so
    /// nothing animates.
    private var statusIsTerminal: Bool {
        if permanentProblem != nil { return true }
        if case .refused = connectionState { return true }
        // A capability refusal is a dead end too: the peer's build is what it
        // is until someone updates it, so nothing is in progress to animate.
        if actionRefusal != nil { return true }
        return peerTabGone
    }

    /// Whether the line is something the user can act on right now.
    ///
    /// **Never for `.refused`, and this is a rule about safety rather than
    /// about tidiness.** The peer answered and said no; the peer's
    /// `RemoteAuth` allows three failures per 300s per host, so a retry
    /// button on a refusal is a button that locks the user out of their own
    /// Mac in three clicks. `PeerClient.retryNow` refuses a terminal client
    /// too — this is the half that means the user is never invited.
    ///
    /// A `permanentProblem` (the peer is no longer paired) has nothing to
    /// connect to at all, and `.live`/nil nothing to retry — including when
    /// `peerTabGone` is what the line is reporting, since the connection
    /// carrying that news is up.
    ///
    /// Static and pure, like `statusLine`, so the rule is testable without a
    /// window.
    static func offersRetry(problem: String? = nil, state: PeerClient.State?) -> Bool {
        guard problem == nil else { return false }
        switch state {
        case .connecting, .retrying: return true
        case .refused, .live, nil: return false
        }
    }

    /// The overlay itself. Strong, because `Tab.setTree` removes **every**
    /// subview of the tab's container on each reshape — and the peer reshapes
    /// for something as ordinary as a divider move — so the view has to be
    /// re-added rather than found.
    private var statusOverlay: PeerStatusLineView?

    private func refreshStatusLine() {
        guard !closed else { return }
        let text = Self.statusLine(problem: permanentProblem, refusal: actionRefusal,
                                   state: connectionState,
                                   peerTabGone: peerTabGone, peerName: peerName)
        guard let text, let tab else {
            statusOverlay?.removeFromSuperview()
            statusOverlay = nil
            return
        }
        let overlay = statusOverlay ?? PeerStatusLineView()
        statusOverlay = overlay
        overlay.setText(text, terminal: statusIsTerminal)
        // Handed straight to the overlay: the closure `PeerConnections`
        // installs holds the *client*, never this host, so passing it down to
        // a view this host owns closes no cycle.
        overlay.setRetry(
            Self.offersRetry(problem: permanentProblem, state: connectionState)
                ? onRetryRequested : nil)
        // Deliberately NOT clearing anything underneath: the panes keep their
        // scrollback through a reconnect, which is the whole point of holding
        // the tab instead of closing it.
        if overlay.superview !== tab.view {
            overlay.removeFromSuperview()
            tab.view.addSubview(overlay)
        }
        overlay.layoutIn(tab.view.bounds)
    }

    /// The status line for `Tab.setTree`, which has just removed it. Called
    /// from `reshape`, the one place the tree is replaced.
    private func reinstallStatusLine() {
        guard statusOverlay != nil else { return }
        refreshStatusLine()
    }

    // MARK: - Driving the mirror

    /// A `sessions` push from the peer. Main only, like everything the
    /// controller does with the app layer.
    func apply(_ tabs: [TabInfo]) {
        controller.apply(tabs)
        warnAboutStreamExhaustedPanes()
    }

    /// The set last logged, so a peer pushing `sessions` every second does
    /// not reprint the same line every second. Reported again — correctly —
    /// the moment the set changes, including when it empties.
    private var reportedStreamExhausted: Set<String> = []

    /// Panes the peer has that the 16-stream cap turned away. Surfaced here,
    /// next to `warnAboutUnplacedPanes`, for exactly its reason: the
    /// controller's `streamExhaustedPanes` is the fact, but a fact no
    /// production code reads is a fact nobody ever learns. The user's
    /// experience of this is a mirrored tab that is simply missing a pane,
    /// with nothing anywhere saying why.
    private func warnAboutStreamExhaustedPanes() {
        let exhausted = controller.streamExhaustedPanes
        guard exhausted != reportedStreamExhausted else { return }
        reportedStreamExhausted = exhausted
        guard !exhausted.isEmpty else { return }
        NSLog("QuikTerm peer: mirrored pane(s) %@ from %@ could not be built — all 16 "
              + "streams of this peer's connection are in use; they appear as soon as "
              + "one frees",
              RemoteTabMirror.sortedPaneIDs(exhausted).joined(separator: ", "), peerName)
    }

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
        // Answered rather than abandoned: an open file browser would
        // otherwise sit on "Loading…" until `peerListingTimeout` for a mirror
        // that is already gone.
        if let pending = pendingListing {
            pendingListing = nil
            pending.completion(.failed("this mirror is closed"))
        }
        // The same courtesy for a fetch, plus the partial file it has on disk:
        // a tab closed mid-transfer must leave nothing behind, and the browser
        // (if it is still up) must be told rather than left spinning.
        if let fetch = pendingFetch {
            pendingFetch = nil
            client.send(.fsCancel(transfer: fetch.transfer))
            fetch.fail("this mirror is closed")
        }
        // And a paste on its way to the peer: the pane it was going to be typed
        // into is going away, so the transfer is cancelled and the caller is
        // answered rather than left holding an open clipboard request.
        pendingDrop?.cancel("this mirror is closed")
        pendingDrop = nil
        // Every watch stops here — this tab is the only thing that could push a
        // save, and a dispatch source outliving it would be a leak watching for
        // nobody. A copy the user has edited is rescued and reported rather
        // than deleted; one they have not is swept up.
        for watch in writeBacks { endWatch(watch, closing: true) }
        writeBacks.removeAll()
        controller.close()
        panesByPeerID.removeAll()
        statusOverlay?.removeFromSuperview()
        statusOverlay = nil
        onClose?()
        onClose = nil
    }

    /// The connection came back: re-`attach` this mirror's streams. See
    /// `RemoteTabController.reattachAll` for why a reconnect needs it.
    func reattach() { controller.reattachAll() }

    // MARK: - Browsing the peer's filesystem

    /// How long a `fs-list` may go unanswered before the browser is told so.
    ///
    /// Bounded rather than open-ended because the failure it covers is
    /// *silence*: `PeerClient.send` drops a frame written to a socket that is
    /// not upgraded, and a peer can also simply take the request and die. The
    /// tests set this to milliseconds; nothing else writes it.
    var peerListingTimeout: TimeInterval = 5

    /// The `fs-list` this mirror is waiting on. At most one: the desktop has
    /// exactly one file browser, and it asks for one directory at a time.
    private struct PendingListing {
        let id: Int
        let completion: (PeerListingResult) -> Void
    }

    private var pendingListing: PendingListing?
    /// Distinguishes a request from its predecessor, so a late answer or a
    /// fired deadline cannot resolve a request that has since been replaced.
    private var listingSeq = 0

    /// Why the peer cannot be asked anything right now, or nil when it can.
    ///
    /// Static and pure for the same reason `statusLine` is, and it answers in
    /// the same terms — a browser that says "reconnecting to studio…" and the
    /// status strip that says the same thing are reading one rule.
    ///
    /// **`.connecting` and `.retrying` are refusals, not waits.** A frame
    /// written to a socket that is not upgraded is *dropped* by
    /// `PeerClient.send` — silently, with no error and no reply — so asking
    /// anyway would buy nothing but `peerListingTimeout` seconds of a
    /// spinner. `nil` is allowed: that is a host nothing is driving (the
    /// tests' recording client), exactly as in `statusLine`.
    static func unreachableReason(problem: String? = nil, state: PeerClient.State?,
                                  peerName: String) -> String? {
        if let problem { return problem }
        switch state {
        case .refused(let reason):
            return "\(peerName) refused the connection — \(reason)"
        case .connecting:
            return "connecting to \(peerName)…"
        case .retrying(let after):
            return "reconnecting to \(peerName)… (retrying in \(Int(after.rounded()))s)"
        case .live, nil:
            return nil
        }
    }

    private func unreachableReason() -> String? {
        if closed { return "this mirror is closed" }
        return Self.unreachableReason(problem: permanentProblem, state: connectionState,
                                      peerName: peerName)
    }

    /// A peer message that is not a `sessions` push — routed here by
    /// `PeerConnections`, on **main**.
    ///
    /// Only what a pending `fs-list` could be the answer to is consumed.
    /// `code:"fs"` specifically, and not every error: the wire has no request
    /// ids for the *listing* verbs, so an `error` raised by something else
    /// entirely (a failed `attach`, an unknown stream) must not be handed to
    /// the file browser as if the directory it asked for had failed.
    /// `RemoteBroker.sendFsError` is the only producer of `code:"fs"`, and
    /// `fs-list` is the only one of the three original fs verbs this Mac sends
    /// that has a reply at all.
    ///
    /// The transfer messages are matched by their own id instead, which is why
    /// `fs-error` exists as a separate type rather than as another
    /// `code:"fs"`: a failed fetch must not be mistaken for a failed listing.
    func deliver(peerMessage message: RemoteServerMessage) {
        switch message {
        case .fsBegin(let transfer, _, let size):
            guard let fetch = pendingFetch, fetch.transfer == transfer else { return }
            fetch.begin(size: size)
            return
        case .fsAck(let transfer, let bytes):
            // A paste's window, or a write-back's. Offered to the drop first
            // and only then broadcast: each ignores a transfer that is not its
            // own, and one socket carries every mirrored tab of this peer.
            if pendingDrop?.acknowledged(transfer: transfer, bytes: bytes) == true { return }
            for watch in writeBacks { watch.acknowledged(transfer: transfer, bytes: bytes) }
            return
        case .fsEnd(let transfer, let identity, let landedAt):
            // `fs-end` now answers BOTH directions — a fetch finishing, and a
            // write-back landing. Getting this wrong in either direction is the
            // sibling-path mistake this feature has made eight times: a
            // write-back whose `fs-end` was swallowed here would leave the user
            // told nothing and the watch waiting forever.
            if let fetch = pendingFetch, fetch.transfer == transfer {
                pendingFetch = nil
                fetch.finish(announced: identity)
                return
            }
            // `fs-end` now answers THREE things. A paste's completion is the one
            // that carries a path, and dropping it here would leave the user's
            // ⌘V hanging with the bytes already on the other machine.
            if pendingDrop?.completed(transfer: transfer, path: landedAt) == true { return }
            for watch in writeBacks { watch.completed(transfer: transfer, identity: identity) }
            return
        case .fsError(let transfer, let text):
            if let fetch = pendingFetch, fetch.transfer == transfer {
                pendingFetch = nil
                fetch.fail(text.isEmpty ? "\(peerName) could not read it" : text)
                return
            }
            if pendingDrop?.failed(transfer: transfer,
                                   message: text.isEmpty
                                       ? "\(peerName) refused the file" : text) == true { return }
            for watch in writeBacks {
                watch.failed(transfer: transfer,
                             message: text.isEmpty ? "\(peerName) refused the write" : text)
            }
            return
        case .hello(_, _, let features):
            // Recorded, not acted on: a fetch may be requested long after the
            // greeting, and the alternative — asking for a verb the peer has
            // never heard of — closes the socket. See `peerFeatures`.
            peerFeatures = Set(features)
            // A greeting is the ONLY thing that can change the answer a
            // refusal was based on, so it is the only thing that clears one.
            // The peer was updated and reconnected; the strip must not go on
            // saying its build is old.
            if actionRefusal != nil {
                actionRefusal = nil
                refreshStatusLine()
            }
            return
        default:
            break
        }
        guard let pending = pendingListing else { return }
        switch message {
        case .fsListing(let listing):
            pendingListing = nil
            pending.completion(.listing(listing))
        case .error(let code, let text) where code == "fs":
            pendingListing = nil
            pending.completion(.failed(text.isEmpty ? "the peer could not read it" : text))
        default:
            break
        }
    }

    // MARK: - Fetching a peer's file

    /// The optional verbs the peer's `hello` advertised, or **nil for "it has
    /// not greeted us yet"**.
    ///
    /// The nil is load-bearing, not tidiness: an empty set means "this peer
    /// told us it speaks nothing optional", which is a sentence about an older
    /// build, and saying that about a socket that is merely still coming up
    /// would send the user to update a Mac that is perfectly current.
    ///
    /// **Replayed into a host that opened after the greeting** — see
    /// `PeerConnections.openMirror`. The peer sends `hello` exactly once per
    /// connection, and a mirror joining a socket a sibling tab (or the
    /// picker's browse) already started was not there to receive it. That is
    /// the same trap the `sessions` replay exists for, and getting it wrong
    /// here would look like "fetching a file works on the first mirrored tab
    /// and is refused on the second".
    var peerFeatures: Set<String>?

    /// Why this peer cannot be asked for `feature`, or **nil when it can be**.
    ///
    /// The single capability question in this file. Every verb that is not in
    /// every supported build's `decode` asks it before it sends, because the
    /// answer to sending one anyway is `error{code:"protocol"}` and a closed
    /// socket (`RemoteBroker.Connection.protocolError`) — the client then
    /// reconnects and the mirror flaps, which is silent, confusing, and
    /// triggered by ordinary UI.
    ///
    /// Three-way, not two: `peerFeatures` nil is "we have not been greeted
    /// yet", and telling the user to update a Mac that is perfectly current
    /// would be a confident lie. See `peerFeatures` for why the nil matters.
    func featureRefusal(_ feature: String) -> String? {
        guard let features = peerFeatures else { return "connecting to \(peerName)…" }
        guard features.contains(feature) else {
            return RemoteFeature.tooOld(peerName: peerName, feature: feature)
        }
        return nil
    }

    /// The gate the write verbs sit behind: true to go ahead, false having
    /// already put the reason on the status strip.
    ///
    /// Main only, like everything that draws.
    private func allows(_ feature: String) -> Bool {
        guard let reason = featureRefusal(feature) else { return true }
        actionRefusal = reason
        refreshStatusLine()
        return false
    }

    /// How long a transfer may make no progress before it is called dead.
    ///
    /// A *stall* deadline, not a total one: a 30 MB file over a slow link is
    /// allowed to take as long as it takes, but a peer that stops mid-file
    /// (crashed, volume unmounted) must not leave a spinner up forever. Tests
    /// set it to milliseconds; nothing else writes it.
    var peerFetchStallTimeout: TimeInterval = 20

    /// The fetch in flight, or nil. At most one, exactly like
    /// `pendingListing`, and for the same reason.
    private var pendingFetch: PeerFileFetch?
    /// The byte count at the last stall check, so the next one can tell "slow"
    /// from "stopped".
    private var lastFetchProgressBytes = 0

    /// Fetches `path` from the peer into a read-only local temp copy.
    ///
    /// Every refusal this Mac can make is made *before* anything goes on the
    /// wire, and each names its own reason: the connection is down, the peer's
    /// build is too old, or this mirror is closed.
    func fetchPeerFile(path: String,
                       progress: @escaping (PeerFetchProgress) -> Void,
                       completion: @escaping (PeerFetchResult) -> Void) {
        // A second fetch replaces the first, and the first is told so rather
        // than being dropped on the floor.
        cancelPeerFileFetch()
        if let reason = unreachableReason() {
            completion(.failed(reason))
            return
        }
        // The peer may never have advertised the verb, in which case asking
        // would be a message it cannot decode — and an undecodable message
        // closes the socket (see `RemoteFeature`). Refusing with a sentence is
        // the whole point of the feature list. Reported through `completion`
        // rather than on the status strip because this one has a caller
        // waiting on it with a place of its own to say so (the file browser's
        // status line).
        if let reason = featureRefusal(RemoteFeature.fsRead) {
            completion(.failed(reason))
            return
        }
        let transfer = RemoteFileTransfer.newTransferID()
        let directory = PeerFileFetch.temporaryDirectory(peerName: peerName,
                                                         transfer: transfer)
        let fetch = PeerFileFetch(
            transfer: transfer, path: path,
            directory: directory,
            progress: progress,
            completion: { [weak self] result in
                // The one place the fetch is forgotten on every ending,
                // including the ones this object did not initiate.
                if self?.pendingFetch?.transfer == transfer { self?.pendingFetch = nil }
                // And the one place a copy of a peer's file comes into
                // existence — so watching it for saves is wired HERE rather
                // than at any of the callers, and no future door that fetches a
                // file can forget to. Before `completion`, so the caller that
                // hands the file to an editor cannot beat the watch to it.
                if case .file(let url) = result {
                    self?.beginWatching(localURL: url, peerPath: path, directory: directory)
                }
                completion(result)
            })
        pendingFetch = fetch
        lastFetchProgressBytes = 0
        client.send(.fsRead(transfer: transfer, path: path))
        scheduleFetchStallCheck(transfer: transfer)
    }

    // MARK: - Pushing an edit back

    /// The copies of this peer's files that this tab is watching for saves.
    ///
    /// One per *fetch*, not one per path: fetching the same file twice really
    /// does produce two copies (two transfer directories, two editor windows),
    /// and quietly dropping the older watch would mean a save in the window the
    /// user still has open going nowhere. Both are watched; the conflict rule
    /// is what keeps the second save from destroying the first one's result,
    /// and it says so out loud.
    private var writeBacks: [PeerFileWriteBack] = []

    /// How a watch is made. A seam: a test drives the filesystem by hand rather
    /// than waiting on a real kqueue, which is the only way the events that
    /// matter (a save, a bare `touch`, the file being deleted) can be produced
    /// deterministically and without a sleep.
    var makeFileWatcher: FileChangeWatcherMaking = {
        DirectoryChangeWatcher(directory: $0, onChange: $1)
    }

    /// Where a write-back's outcome goes beyond this tab's own status strip —
    /// `AppDelegate` posts a notification, because the user is in their editor
    /// and not looking at the mirrored tab when their save fails.
    var onWriteBackReport: ((PeerWriteBackReport) -> Void)?

    /// See `PeerFileWriteBack.settleDelay`. Tests drive this in milliseconds;
    /// nothing else writes it.
    var writeBackSettleDelay: TimeInterval = 0.4

    /// See `PeerFileWriteBack.stallTimeout`. Tests drive this in milliseconds;
    /// nothing else writes it.
    var writeBackStallTimeout: TimeInterval = 20

    /// Where an edit that never reached the peer is copied to when this tab
    /// closes. Nil is `QuikPaths.rescuedPeerEdits()`, the real location; a test
    /// points it at a temp directory so no suite can ever write into the user's
    /// own Application Support.
    var writeBackRescueRoot: URL?

    /// Whether an edited copy is being watched — the fact `close()` acts on and
    /// the tests assert.
    var watchedFileCount: Int { writeBacks.count }

    /// How many of this tab's copies hold an edit that has not reached the
    /// peer. What `AppDelegate` asks before it lets the app quit: this tab is
    /// the only thing that could ever deliver them, and quitting ends it.
    var unpushedEditCount: Int { writeBacks.filter(\.hasUnpushedEdit).count }

    /// Begins watching a freshly fetched copy. Called from the one place a
    /// fetch can produce a file, so no door that opens a peer's file can
    /// forget it.
    private func beginWatching(localURL: URL, peerPath: String, directory: URL) {
        // Read from the file as it now sits on disk rather than carried out of
        // the fetch: this is what the write-back will be comparing against, and
        // it should be the truth about the bytes the editor is opening.
        guard let identity = RemoteFileTransfer.identity(ofFileAt: localURL.path) else { return }
        let watch = PeerFileWriteBack(
            localURL: localURL, peerPath: peerPath, directory: directory, peerName: peerName,
            peerIdentity: identity,
            send: { [weak self] message in self?.client.send(message) },
            sendChunk: { [weak self] payload in
                // The same channel a fetch's chunks arrive on, framed by the
                // transport exactly as they are on the peer.
                self?.client.sendBinary(streamId: RemoteBinaryChannel.file, payload)
            },
            refusal: { [weak self] in
                guard let self else { return "this mirror is closed" }
                return self.writeBackRefusal()
            },
            report: { [weak self] report in self?.report(writeBack: report) },
            onEnded: { [weak self] watch in self?.forget(watch) },
            makeWatcher: makeFileWatcher)
        watch.settleDelay = writeBackSettleDelay
        watch.stallTimeout = writeBackStallTimeout
        writeBacks.append(watch)
        watch.start()
    }

    // MARK: - Pasting or dropping a file into a mirrored pane

    /// The paste in flight, or nil. At most one, exactly like `pendingFetch`:
    /// a paste is one gesture, and a second one before the first has landed is
    /// the user having changed their mind.
    private var pendingDrop: PeerFileDrop?

    /// See `PeerFileDrop.stallTimeout`. Tests drive this in milliseconds;
    /// nothing else writes it.
    var dropStallTimeout: TimeInterval = 20

    /// Copies `localPaths` — files on THIS Mac — to the peer, and answers with
    /// the peer's own paths for them.
    ///
    /// This is what makes pasting a screenshot or dropping a file into a
    /// mirrored pane work at all. The pane's shell is on the peer, so the local
    /// path is meaningless there (and, when it happens to exist, actively
    /// wrong); the bytes have to go across before anything can be typed.
    ///
    /// **`fs-put`, not `scp`.** The ssh route this parallels has to negotiate an
    /// authenticated connection — keys, a password dialog, a ControlMaster
    /// socket. A mirror already has an authenticated channel to that machine,
    /// so there is nothing to negotiate; using it also means the transfer is
    /// paced by the same window that keeps a fetch off the terminal's back,
    /// rather than by a subprocess this app cannot see into.
    ///
    /// Every refusal this Mac can make is made **before anything goes on the
    /// wire**, each naming its own reason, and `completion` fires exactly once
    /// on main.
    func sendFilesToPeer(_ localPaths: [String],
                         completion: @escaping (PeerDropResult) -> Void) {
        if let reason = unreachableReason() {
            completion(.failed(reason))
            return
        }
        // The peer may never have advertised the verb, in which case asking
        // would be a message it cannot decode — and an undecodable message
        // closes the socket (see `RemoteFeature`).
        if let reason = featureRefusal(RemoteFeature.fsPut) {
            completion(.failed(reason))
            return
        }
        guard pendingDrop == nil else {
            completion(.failed("another paste to \(peerName) is still going"))
            return
        }
        let drop = PeerFileDrop(
            localPaths: localPaths, peerName: peerName,
            send: { [weak self] message in self?.client.send(message) },
            sendChunk: { [weak self] payload in
                // The same channel a fetch's chunks arrive on and a write-back's
                // leave on, framed by the transport exactly as they are there.
                self?.client.sendBinary(streamId: RemoteBinaryChannel.file, payload)
            },
            refusal: { [weak self] in
                guard let self else { return "this mirror is closed" }
                return self.unreachableReason()
            },
            completion: { [weak self] result in
                self?.pendingDrop = nil
                completion(result)
            })
        drop.stallTimeout = dropStallTimeout
        drop.onProgress = { [weak self] index, count in
            self?.onDropProgress?(index, count)
        }
        pendingDrop = drop
        drop.start()
    }

    /// "File `index + 1` of `count` is on its way" — the caller turns this into
    /// the notice a user sees when a big paste takes a moment.
    var onDropProgress: ((Int, Int) -> Void)?

    /// Whether a paste is on the wire. The fact `close()` acts on, and what a
    /// test asserts.
    var hasPendingDrop: Bool { pendingDrop != nil }

    /// Why an edit cannot go back right now, or nil when it can.
    ///
    /// Both gates, in the order that produces the more useful sentence: a
    /// connection that is down makes the capability question moot (see
    /// `statusLine`), and a peer that never advertised `fs-write` can never
    /// take one however healthy the link is.
    private func writeBackRefusal() -> String? {
        if let reason = unreachableReason() { return reason }
        return featureRefusal(RemoteFeature.fsWrite)
    }

    /// The watch found its file gone — the user deleted the copy. Nothing to
    /// push and nothing to lose, so the directory goes with it.
    private func forget(_ watch: PeerFileWriteBack) {
        writeBacks.removeAll { $0 === watch }
        try? FileManager.default.removeItem(at: watch.directory)
    }

    /// Ends one watch. `closing` is the tab going away, which is the one case
    /// where an unpushed edit has to be **rescued**: this tab was the only
    /// thing that could ever have delivered it, and the temp copy it lives in
    /// is under a directory the system sweeps.
    private func endWatch(_ watch: PeerFileWriteBack, closing: Bool) {
        let dirty = watch.hasUnpushedEdit
        watch.stop()
        guard dirty else {
            // Untouched (or already delivered): the copy is litter, not work.
            try? FileManager.default.removeItem(at: watch.directory)
            return
        }
        let rescued = PeerEditRescue.rescue(watch.localURL, peerName: peerName,
                                            at: writeBackRescueRoot)
        report(writeBack: .refused(
            name: watch.localURL.lastPathComponent, peer: peerName,
            reason: closing
                ? "the mirrored tab closed before this edit reached \(peerName)"
                : "this edit never reached \(peerName)",
            localPath: (rescued ?? watch.localURL).path))
        // The temp copy is deliberately NOT deleted even once it is rescued:
        // the editor still has that path open, and pulling a file out from
        // under an open document is its own way of losing an edit.
    }

    /// The sentence a person reads, as a pure function so what they are told is
    /// testable without a peer, a watcher or a notification centre.
    static func writeBackSentence(_ report: PeerWriteBackReport) -> String {
        switch report {
        case .saved(let name, let peer):
            return "Saved \(name) to \(peer)."
        case .refused(let name, let peer, let reason, let localPath):
            return "\(name) was NOT saved to \(peer): \(reason). "
                + "Your edited copy is at \(localPath)"
        }
    }

    private func report(writeBack report: PeerWriteBackReport) {
        let sentence = Self.writeBackSentence(report)
        if case .refused = report {
            // On the strip as well as in a notification: the strip is where
            // this tab explains itself, and a notification can be missed.
            actionRefusal = sentence
            refreshStatusLine()
            NSLog("QuikTerm peer: %@", sentence)
        }
        onWriteBackReport?(report)
    }

    /// Stops the fetch and tells the peer to stop sending. Idempotent.
    func cancelPeerFileFetch() {
        guard let fetch = pendingFetch else { return }
        pendingFetch = nil
        // Told even when the connection is down: a `send` on a dead socket is
        // dropped by `PeerClient`, which costs nothing, and a peer that is
        // merely slow rather than gone must stop reading the file.
        client.send(.fsCancel(transfer: fetch.transfer))
        fetch.cancel()
    }

    /// One chunk of a transfer, routed here by `PeerConnections` on **main**.
    /// A chunk for a transfer this host does not own is dropped: several
    /// mirrors share one socket, and exactly one of them asked for this file.
    func deliver(fileChunk transfer: UInt32, _ bytes: Data) {
        guard let fetch = pendingFetch, fetch.transfer == transfer else { return }
        let taken = fetch.write(bytes)
        // Acknowledged only for what was actually written. The peer's window
        // is what keeps this transfer from queueing ahead of the terminal
        // bytes on the same socket (see `PeerFileSend`), so an ack for a chunk
        // that was rejected would defeat the one mechanism protecting typing.
        guard taken > 0 else { return }
        client.send(.fsAck(transfer: transfer, bytes: taken))
    }

    /// Fails a transfer that has stopped making progress. Re-arms itself while
    /// the fetch is alive, so one timer covers a file of any size.
    private func scheduleFetchStallCheck(transfer: UInt32) {
        let waited = peerFetchStallTimeout
        DispatchQueue.main.asyncAfter(deadline: .now() + waited) { [weak self] in
            guard let self, let fetch = self.pendingFetch,
                  fetch.transfer == transfer else { return }
            // No progress since the last look. This also covers a peer that
            // never answers at all — `received` is still 0 — so there is no
            // separate "did it even start" deadline to forget.
            guard fetch.received > self.lastFetchProgressBytes else {
                self.pendingFetch = nil
                // Tell the peer to stop reading: this end has given up, and a
                // peer that is merely wedged rather than dead should not keep
                // a file handle and a window open for a fetch nobody wants.
                self.client.send(.fsCancel(transfer: transfer))
                fetch.fail("\(self.peerName) stopped sending after "
                           + "\(String(format: "%g", waited))s")
                return
            }
            self.lastFetchProgressBytes = fetch.received
            self.scheduleFetchStallCheck(transfer: transfer)
        }
    }

    /// Asks the peer for one directory. `path` nil lets the peer choose (its
    /// own focused pane's cwd) — the desktop passes the mirrored pane's
    /// `currentPwd`, which is already the peer's, whenever it has one.
    ///
    /// `completion` fires on **main**, at most once, and is dropped without
    /// firing if a later request replaces this one — the browser tracks its
    /// own generation too, so a double answer could not reach the screen
    /// either way.
    func listPeerDirectory(path: String?,
                           completion: @escaping (PeerListingResult) -> Void) {
        if let reason = unreachableReason() {
            completion(.failed(reason))
            return
        }
        listingSeq += 1
        let id = listingSeq
        pendingListing = PendingListing(id: id, completion: completion)
        client.send(.fsList(path: path))
        let waited = peerListingTimeout
        DispatchQueue.main.asyncAfter(deadline: .now() + waited) { [weak self] in
            guard let self, self.pendingListing?.id == id else { return }
            self.pendingListing = nil
            completion(.failed("\(self.peerName) did not answer in "
                                + "\(String(format: "%g", waited))s"))
        }
    }

    /// `cd` in the peer's pane — the mirrored tab's focused one — by way of
    /// `fs-cd`, which the peer answers by typing the `cd` into that shell
    /// itself. Returns nil when the request went out, else why it did not.
    ///
    /// **Fire and forget, like every other local edit that drives the peer**
    /// (see `requestSplit`): the peer's `fs-cd` failure is an
    /// `error{code:"not_found"}` with no request id on it, and the browser is
    /// closed by then. So the conditions this Mac *can* know — no connection,
    /// no pane, no stream — are checked here, before the browser dismisses,
    /// and the pane itself is the report for the rest: the `cd` either
    /// appears in the shell or it does not.
    func changePeerDirectory(to path: String) -> String? {
        if let reason = unreachableReason() { return reason }
        guard let pane = tab?.activePane, let id = peerPaneID(for: pane) else {
            return "this tab has no pane on \(peerName) yet"
        }
        guard let streamId = controller.streamID(forPeerPane: id) else {
            return "this pane is no longer attached to \(peerName)"
        }
        client.send(.fsCd(streamId: streamId, path: path))
        return nil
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

    /// The peer's cwd for one of this mirror's panes, as the peer's own
    /// `sessions` push reported it — nil when the peer has not said, or when
    /// the view is not one of this mirror's panes.
    ///
    /// **This is what makes ⌘⇧F name a directory instead of asking the peer
    /// to pick one**, and with more than one mirrored tab open that
    /// distinction is the whole feature. `fs-list` carries a path and nothing
    /// else — no tab id, no pane id — so a nil path is not "this tab's
    /// directory": the peer resolves it through
    /// `AppControlFacade.defaultListingPath`, which is *its own* focused
    /// tab's cwd, the same answer for every mirror of that peer. The user's
    /// experience of that is a file browser showing one tab's files no matter
    /// which mirrored tab they open it on.
    ///
    /// A fallback rather than the primary source: the mirrored surface's
    /// `currentPwd` is the live shell (OSC 7), while this is only as fresh as
    /// the last `sessions` frame. But `currentPwd` is nil until that shell
    /// emits an OSC 7, which a freshly attached mirror has not seen — so the
    /// nil case this covers is the ordinary one, not a corner.
    func peerCwd(forPane view: NSView) -> String? {
        guard let id = peerPaneID(for: view) else { return nil }
        return controller.peerPaneCwds[id]
    }

    /// Each of these answers **true** when it took the edit over, which is
    /// what tells `AppDelegate` not to also do it locally. False means "not
    /// one of my panes" — and for a mirrored tab that still must not fall
    /// through to a local edit, because a pane spliced into a tree the peer
    /// alone writes is a divergence the next push silently destroys.
    @discardableResult
    func requestSplit(pane: NSView, sideBySide: Bool) -> Bool {
        guard !closed, let id = peerPaneID(for: pane) else { return false }
        // `true` on a refusal, for the reason `requestRename` gives: a ⌘D the
        // peer cannot be asked for must NOT fall through to a local split,
        // which would splice a pane this Mac owns into a tree the peer alone
        // writes. The strip says why (`allows`).
        guard allows(RemoteFeature.split) else { return true }
        controller.requestSplit(peerPane: id, sideBySide: sideBySide)
        return true
    }

    @discardableResult
    func requestClose(pane: NSView) -> Bool {
        guard !closed, let id = peerPaneID(for: pane) else { return false }
        controller.requestClose(peerPane: id)
        return true
    }

    /// Whether this mirror still holds a peer stream for `pane`.
    ///
    /// Deliberately **not** folded into `requestClose`: ⌘W and `quikterm
    /// close` name a pane the user is pointing at, and a pane whose relay has
    /// already died is still a pane they can point at and still want gone on
    /// the peer. This is a separate question, asked by the one caller that
    /// cannot tell whose intent it is carrying —
    /// `AppDelegate.surfaceCloseRequested`, which ghostty fires both for its
    /// own close binding (the user) and for the surface's process exiting (a
    /// dead `quikterm-relay`, which is not a shell and not the user).
    ///
    /// A relay's death goes through `RemotePaneSession.detachRelay(notify:
    /// true)` → `RemoteTabController.relayClosed` → `detach` — the single
    /// per-pane teardown path, which sends the `detach` and drops the stream.
    /// So no stream means this machine has already let the pane's peer end
    /// go, and a `close-tab` from here would kill a shell nobody asked to
    /// end.
    func isPaneAttached(_ pane: NSView) -> Bool {
        guard !closed, let id = peerPaneID(for: pane) else { return false }
        return controller.streamID(forPeerPane: id) != nil
    }

    /// `name` is nil for "back to the working directory", which the wire
    /// spells as the empty string — `paneDisplayTitle` falls back to the cwd
    /// for a blank custom title, so the peer renders it the same way the
    /// local pane would.
    ///
    /// **The `true` on a capability refusal is deliberate.** `true` means "I
    /// took this over", and a refused rename must still not fall through to a
    /// local write — a title spliced into a tree the peer alone writes is the
    /// divergence this whole file exists to prevent, and the peer's next push
    /// would silently undo it anyway. The user is told on the status strip
    /// (`allows`), and the CLI gets the sentence itself from `featureRefusal`
    /// before it ever calls this — see `AppControlFacade.namePane`.
    @discardableResult
    func requestRename(pane: NSView, name: String?) -> Bool {
        guard !closed, let id = peerPaneID(for: pane) else { return false }
        guard allows(RemoteFeature.rename) else { return true }
        controller.requestRename(target: id, name: name ?? "")
        return true
    }

    @discardableResult
    func requestColor(pane: NSView, color: TabColor?) -> Bool {
        guard !closed, let id = peerPaneID(for: pane) else { return false }
        guard allows(RemoteFeature.setColor) else { return true }
        controller.requestColor(target: id, color: color?.rawValue)
        return true
    }

    /// The tab's own title and colour. Always handled: the tab this host owns
    /// is the peer's tab by definition, so there is no "not mine" case.
    func requestTabColor(_ color: TabColor?) {
        guard !closed, allows(RemoteFeature.setColor) else { return }
        controller.requestColor(target: controller.peerTabID, color: color?.rawValue)
    }

    func requestTabRename(_ title: String) {
        guard !closed, allows(RemoteFeature.rename) else { return }
        controller.requestRename(target: controller.peerTabID, name: title)
    }

    /// A finished divider drag on one of this mirror's splits — wired by
    /// `buildTree` onto every split it makes, and fired on **drag end only**
    /// (see `PaneSplitView.onDividerDragEnd`).
    private func dividerDragEnded(_ split: PaneSplitView) {
        guard !closed, split.totalExtent > 0 else { return }
        requestRatio(split: split, ratio: Double(split.dividerPosition / split.totalExtent))
    }

    /// Puts one of this mirror's dividers at `ratio` — by asking the peer,
    /// never by moving it. Shared by the drag path and by cmd+ctrl+arrow, so
    /// a keyed divider and a dragged one cannot end up obeying different
    /// rules. Returns whether the divider could be named at all.
    @discardableResult
    func requestRatio(split: PaneSplitView, ratio: Double) -> Bool {
        guard !closed, let target = Self.ratioTarget(for: split, ratio: ratio,
                                                     id: peerPaneID) else { return false }
        // True on a refusal, for the same reason `requestRename` gives: the
        // divider snaps back to where the peer thinks it belongs, which is
        // exactly what it does for any other unconfirmed drag, and the strip
        // says why.
        guard allows(RemoteFeature.setRatio) else { return true }
        controller.requestRatio(peerPane: target.pane, ratio: target.ratio)
        return true
    }

    /// cmd+ctrl+= on a mirrored tab: one `set-ratio` per divider this
    /// protocol can name.
    ///
    /// **Why send several rather than refuse.** Equalize is one gesture, but
    /// the wire has no "equalize" — it has `set-ratio`, which addresses a
    /// divider by naming a pane that is its direct child. So the honest
    /// translation is one message per divider, under exactly the same
    /// addressability rule a single drag already obeys: name what can be
    /// named, leave what cannot. Refusing outright was the alternative and is
    /// worse — every tab of two or three panes (the overwhelmingly common
    /// case) has every divider nameable, so refusing would break the case
    /// that works to protect the case that cannot, and the drag path would
    /// then be more capable than the keyboard for no reason a user could see.
    ///
    /// The burst is bounded by the number of splits in ONE tab, and each
    /// message provokes a `sessions` broadcast the mirror reconciles — the
    /// same cost a drag pays, paid a handful of times.
    ///
    /// Targets are collected before any is sent: the sends are what make the
    /// peer replace this tree, and walking a tree while something can replace
    /// it is a bug waiting for a slower machine.
    func requestEqualSplits() {
        guard !closed, let tab else { return }
        // Asked once for the whole gesture rather than per divider, so an old
        // peer produces one line on the strip instead of one per split.
        guard allows(RemoteFeature.setRatio) else { return }
        var targets: [(pane: String, ratio: Double)] = []
        func walk(_ node: NSView) {
            guard let split = node as? PaneSplitView else { return }
            if split.totalExtent > 0,
               let target = Self.ratioTarget(for: split, ratio: 0.5, id: peerPaneID) {
                targets.append(target)
            }
            split.arrangedSubviews.forEach(walk)
        }
        tab.view.subviews.forEach(walk)
        for target in targets {
            controller.requestRatio(peerPane: target.pane, ratio: target.ratio)
        }
    }

    /// Which pane to name for a divider, and the share to name it with.
    ///
    /// `set-ratio` names a pane and the peer reads the value as **that
    /// pane's own share** (`AppControlFacade.setSplitRatio` takes the
    /// complement itself for a trailing pane). So the leading child is named
    /// when it is a pane, and otherwise the trailing one, from the other side.
    ///
    /// Nil when a divider's children are BOTH nested splits: no pane is its
    /// direct child, so this protocol cannot address it at all. Such a
    /// divider is left alone and the next push puts it back where the peer
    /// thinks it belongs — the same outcome a drag on it already produces.
    ///
    /// Static and taking the lookup as a function so the mapping rule is one
    /// piece of code with no access to anything it could accidentally mutate.
    private static func ratioTarget(for split: PaneSplitView, ratio: Double,
                                    id: (NSView) -> String?)
    -> (pane: String, ratio: Double)? {
        guard split.arrangedSubviews.count == 2 else { return nil }
        if let leading = id(split.arrangedSubviews[0]) { return (leading, ratio) }
        if let trailing = id(split.arrangedSubviews[1]) { return (trailing, 1 - ratio) }
        return nil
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
            // Set here, at the one place a mirrored pane is built, rather than
            // at each caller — the same reasoning as `openTab`'s `customName =
            // nil`. It is the pane's marker ("<peer> · <title>" on its strip)
            // and, via `TabManager.updateFocusDimming`, what keeps that strip
            // visible on an unsplit mirror.
            container.peerName = peerName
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
        // `setTree` removed every subview of the tab's container, the status
        // line among them. Put it back before anything can see the gap.
        reinstallStatusLine()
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
        let unplaced = RemoteTabMirror.sortedPaneIDs(
            panesByPeerID
                .filter { !placedIDs.contains(ObjectIdentifier($0.value)) }
                .keys)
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
