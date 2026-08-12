import AppKit
import GhosttyKit
import QuikTermControl
import ServiceManagement

public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation,
                                NSMenuDelegate {
    var statusItem: NSStatusItem!
    /// The "Display" submenu, held weakly so `menuNeedsUpdate` can tell it
    /// apart from the other menus this object is a delegate of.
    private weak var screenMenu: NSMenu?
    var ghostty: GhosttyRuntime!
    var panelController: PanelController!
    var hotkeyManager = HotkeyManager()
    var config = QuikConfig.default
    var configError: String?
    var sessionStore = SessionStore(url: SessionStore.defaultURL)
    var commandStore = CommandStore(url: CommandStore.defaultURL)
    var paletteCommands: [PaletteCommand] = []
    var savedTabStore = SavedTabStore(url: SavedTabStore.defaultURL)
    var savedTabs: [SavedTab] = []
    /// `var`, like every sibling store, so tests can redirect them: `let`
    /// meant `swift test` read the developer's real bookmarks.json and hit the
    /// real login Keychain (`SecItemCopyMatching`) the moment a test opened a
    /// browser tab.
    var bookmarkStore = BookmarkStore(url: BookmarkStore.defaultURL)
    var peerTokens: PeerTokenStoring = KeychainPeerTokenStore()
    /// `var` like every sibling store so tests can redirect it off the
    /// developer's real `~/.config/quik-term`.
    var peerStore = PeerStore(url: PeerStore.defaultURL)
    /// Retains one `PeerClient` per peer and routes its pushes into the
    /// mirrored tabs. **Built lazily from the two stores above** so a test
    /// that redirects them is redirecting this too.
    lazy var peerConnections = PeerConnections(peers: peerStore, tokens: peerTokens)
    var commandPalette: CommandPaletteView?
    var fileBrowser: FileBrowserView?
    var helpView: HelpView?
    /// The "Add Remote Tab" overlay. Built on first use, like every other
    /// overlay here.
    var peerPicker: PeerPickerView?
    /// The connection hold behind an open picker — see `PeerBrowse`. Non-nil
    /// only while the picker is looking at a peer, and released by
    /// `endPeerBrowse`, which is what lets `prune` collect a socket the user
    /// looked at and walked away from.
    var peerBrowse: PeerBrowse?
    /// The peer tab ids as of the last `sessions` push the picker saw. The
    /// snapshot a `create-tab` is diffed against — see `NewPeerTab`.
    var knownPeerTabIDs: Set<String>?
    /// Non-nil while a `create-tab` is outstanding: the ids that existed at
    /// the moment it was sent.
    var pendingPeerTabCreate: Set<String>?
    private var peerTabCreateTimeoutWork: DispatchWorkItem?
    var tabManager: TabManager!
    var contentView: PanelContentView!
    var keyMonitor: Any?
    var aiMonitor: AIActivityMonitor?
    var notificationPoster = NotificationPoster()
    var aiTimer: Timer?
    var sessionSaveTimer: Timer?
    private var controlServer: ControlServer?
    private var controlRouter: ControlRouter?
    /// Shared with `remoteServer` so pane/tab ids stay identical between
    /// the local control CLI and remote browser clients (`AppControlFacade`
    /// hands out ids from its own registries — two separate instances would
    /// each mint their own, diverging ids for the same panes).
    private var controlFacade: AppControlFacade?
    private var remoteServer: RemoteServer?
    /// The live server's authenticator, so the copied URL and the token the
    /// broker verifies cannot diverge by construction.
    private var remoteAuth: RemoteAuth?
    /// The `tailscale serve` base that currently fronts our remote port, e.g.
    /// `https://mac-studio.tail07292f.ts.net:8443`.
    ///
    /// Held in memory because the one reader, `isOwnRemoteURL`, runs on the
    /// navigation path of a browser tab: `detectServeBase` shells out to the
    /// tailscale CLI, which is fine on a menu click (`copyRemoteURL`) and not
    /// fine per page load.
    ///
    /// Seeded from `serveBaseCache` *synchronously* before the session is
    /// restored, and refreshed from real detection afterwards. Both halves
    /// matter -- see `seedOwnRemoteServeBase` and `adoptServeBase`.
    var ownRemoteServeBase: String?
    /// Where `ownRemoteServeBase` survives a relaunch. A `var` like every
    /// sibling store so tests can redirect it off the developer's real
    /// `~/.config/quik-term`.
    var serveBaseCache = RemoteServeBaseCache(url: RemoteServeBaseCache.defaultURL)

    /// QuikTermRelay sits next to the main executable both in the bundle
    /// (Contents/MacOS) and in a bare `swift build` (.build/release).
    static func relayBinaryURL() -> URL? {
        guard let exe = Bundle.main.executableURL else { return nil }
        let url = exe.deletingLastPathComponent().appendingPathComponent("QuikTermRelay")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Bundled ghostty share data; falls back to the vendor build for
    /// `swift run` during development.
    static func ghosttyShareURL(_ name: String) -> URL? {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent(name),
           FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }
        let dev = URL(fileURLWithPath: "vendor/ghostty/zig-out/share/\(name)")
        return FileManager.default.fileExists(atPath: dev.path) ? dev : nil
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            ghostty = try GhosttyRuntime()
        } catch {
            let alert = NSAlert()
            alert.messageText = "QuikTerm failed to start"
            alert.informativeText = "libghostty runtime init failed: \(error)"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        NSApp.applicationIconImage = AppIcon.dockIcon()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = AppIcon.menuBarIcon()
        statusItem.button?.toolTip = "QuikTerm"
        statusItem.menu = buildMenu()

        let loaded = QuikConfig.load(from: QuikConfig.defaultURL)
        config = loaded.config
        configError = loaded.error

        // Once, at launch, before anything can add to it. Nothing else prunes
        // the rescued-edit directory, and a directory that only grows is one
        // nobody ever looks in — see `PeerEditRescue.prune`, which never touches
        // a file younger than a month and never removes a peer's newest.
        let swept = PeerEditRescue.prune()
        if !swept.isEmpty {
            NSLog("QuikTerm peer: swept %d rescued edit(s) older than 30 days from %@",
                  swept.count, QuikPaths.rescuedPeerEdits().path)
        }
        // The transfer temp trees, at the same moment and for the same reason.
        // **Here, and only here**: at launch nothing in this run has fetched or
        // dropped anything yet, so everything this can see belongs to a process
        // that has already exited — no live transfer, no open editor and no
        // watch is within its reach. See `PeerTransferTemp`.
        let sweptTransfers = PeerTransferTemp.prune()
        if !sweptTransfers.isEmpty {
            NSLog("QuikTerm peer: swept %d leftover transfer director(ies) older than 7 days",
                  sweptTransfers.count)
        }

        let session = sessionStore.load()
        paletteCommands = commandStore.load()
        savedTabs = savedTabStore.load()
        panelController = PanelController(
            config: config,
            thickness: (CGFloat(session.horizontalThickness),
                        CGFloat(session.verticalThickness)))

        tabManager = TabManager(viewFactory: { [weak self] cwd in
            self?.makeTerminalPane(cwd: cwd) ?? NSView()
        })

        let tabBar = TabBarView()
        contentView = PanelContentView(tabBar: tabBar)
        contentView.frame = panelController.contentContainer.bounds
        contentView.autoresizingMask = [.width, .height]
        panelController.contentContainer.addSubview(contentView)
        contentView.resizeHandle.onDrag = { [weak self] delta in
            self?.panelController.resizeBy(delta: delta)
        }
        contentView.resizeHandle.onDragEnd = { [weak self] in
            self?.panelController.endResize()
        }

        wireTabBar(tabBar)

        tabManager.onChange = { [weak self] in self?.tabsDidChange() }
        ghostty.delegate = self

        // Before the restore loop, and synchronously. A browser tab persisted
        // at our own remote URL is loaded a few lines below, inside this
        // method, so anything the own-remote check needs has to be in hand
        // *now* -- real detection shells out and could not land before this
        // returns under any ordering.
        seedOwnRemoteServeBase()

        if session.tabs.isEmpty {
            _ = tabManager.newTab(cwd: nil)
        } else {
            for tabSession in session.tabs {
                restoreTab(from: tabSession)
            }
            tabManager.select(index: min(
                session.activeTabIndex, tabManager.tabs.count - 1))
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panelController.panel.isKeyWindow else { return event }
            return self.handleShortcut(event) ? nil : event
        }

        hotkeyManager.onHotkey = { [weak self] in self?.togglePanel() }
        applyConfig()
        startSessionSaveHeartbeat()

        panelController.onThicknessChanged = { [weak self] _, _ in self?.persistSession() }

        panelController.onVisibilityChanged = { [weak self] visible in
            guard let self else { return }
            // The one place both show paths (hotkey/menu toggle and the
            // auto-hide on focus loss) funnel through, so the resize policy
            // is applied here rather than at each caller.
            self.applyRemoteResizePolicy(panelVisible: visible)
            if !visible {
                self.commandPalette?.dismiss()
                self.fileBrowser?.dismiss()
                self.helpView?.dismiss()
                self.peerPicker?.dismiss()
            }
            guard let tab = self.tabManager.activeTab else { return }
            // Showing the panel means the user is now looking at the
            // active pane — its attention badge is served.
            if visible, let pane = tab.activePane {
                self.aiMonitor?.clearAttention(for: pane.paneSurface ?? pane)
            }
            for pane in tab.panes {
                guard let surfaceView = pane.paneSurface else { continue }
                surfaceView.setOccluded(!visible)
                if let surface = surfaceView.surface {
                    ghostty_surface_set_focus(surface, visible && pane === tab.activePane)
                }
            }
        }

        // Reflect the panel's key status in the panes: while another app
        // has focus, every pane renders unfocused.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: panelController.panel, queue: .main
        ) { [weak self] _ in self?.setPanesAppearFocused(true) }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panelController.panel, queue: .main
        ) { [weak self] _ in self?.setPanesAppearFocused(false) }

        setUpAIWatch()

        // Test seam: lets headless verification drive the show path.
        if ProcessInfo.processInfo.environment["QUIKTERM_AUTOSHOW"] == "1" {
            togglePanel()
        }

        startControlServer()
        startRemoteServerIfEnabled()
    }

    /// The tab bar's callbacks. Split out of `applicationDidFinishLaunching`
    /// so the colour route — the one that has to fork for a mirrored tab —
    /// is reachable from a test; launching the app is not.
    /// The working directory a new tab or pane should inherit from the tab
    /// the user is looking at — and **nil for a mirrored one**.
    ///
    /// The exact twin of `AppControlFacade.inheritableCwd`, which carries the
    /// full reasoning: a mirrored tab's `lastCwd` would name a directory on
    /// the PEER's disk, and a local shell started there in a tab that IS
    /// remote-visible echoes the peer's layout back to a client holding only
    /// this Mac's token.
    ///
    /// It exists because that belt was fitted on the CLI's door while the
    /// four local ones — ⌘T, the tab bar's +, ghostty's own new-tab binding
    /// and the split path — each went on reading `activeTab?.lastCwd` raw.
    /// They are safe today only because the three `lastCwd` writers make a
    /// mirror's nil; this is what stops that being the *only* thing between
    /// the peer's directories and a local shell.
    var inheritableCwd: String? {
        guard let tab = tabManager.activeTab, !tab.isMirrored else { return nil }
        return tab.lastCwd
    }

    func wireTabBar(_ tabBar: TabBarView) {
        tabBar.onSelect = { [weak self] i in self?.tabManager.select(index: i) }
        tabBar.onClose = { [weak self] i in self?.tabManager.closeTab(at: i) }
        tabBar.onNewTab = { [weak self] in
            guard let self else { return }
            _ = self.tabManager.newTab(cwd: self.inheritableCwd)
        }
        tabBar.onReorder = { [weak self] from, to in
            self?.tabManager.moveTab(from: from, to: to)
        }
        tabBar.onSetColor = { [weak self] i, color in
            guard let self, self.tabManager.tabs.indices.contains(i) else { return }
            let tab = self.tabManager.tabs[i]
            // A mirrored tab's colour is the peer's, like its title and its
            // shape: send it and wait for the push. Writing it here as well
            // would make this a second writer of state that has one — see
            // `RemoteTabController`'s note on the request methods.
            if let host = tab.mirror {
                host.requestTabColor(color)
                return
            }
            tab.color = color
            self.refreshTabBar()
            self.persistSession()
        }
    }

    /// The callbacks every `PaneContainer` gets, wherever it was built.
    ///
    /// Split out of `makeTerminalPane` for the same reason `wireTabBar` is
    /// split out of launch: building a real pane needs a live libghostty
    /// runtime, and this is where a mirrored pane's rename and colour become
    /// peer messages rather than local writes. One call, so the thing a test
    /// cannot reach stays trivially checkable by eye.
    func wirePaneCallbacks(_ container: PaneContainer) {
        container.onFocusRequested = { [weak self] c in self?.paneDidFocus(c.surface) }
        container.onColorChanged = { [weak self] _ in
            self?.refreshTabBar(); self?.persistSession()
        }
        container.onRenameRequested = { [weak self] c in self?.renamePane(c) }
        // Asked BEFORE the pane takes the colour, so a mirrored pane never
        // shows a colour the peer has not confirmed. See
        // `PaneContainer.onColorRequested`.
        container.onColorRequested = { [weak self] c, color in
            guard let self, let host = self.tabManager.tab(for: c)?.mirror else { return false }
            host.requestColor(pane: c, color: color)
            // Claimed either way. A pane the host does not recognise (the
            // placeholder before the first push) still sits in a tree the
            // peer alone writes, so a local write would be wrong there too.
            return true
        }
        container.surface.onOpenFile = { [weak self, weak container] url in
            guard let self, let container else { return }
            // A mirrored pane's cwd (and so this resolved path) is the
            // PEER's — this Mac's opener would silently show whatever *this*
            // machine has at that path instead (`/Users/me/notes.md` exists
            // on both). Same guard, and the same reason, as
            // `ensureFileBrowser`'s `onOpenFile`.
            guard self.tabManager.tab(for: container)?.isMirrored != true else {
                NSLog("QuikTerm peer: refusing to open \"%@\" — "
                      + "it is a path on the peer, not this Mac", url.path)
                return
            }
            self.openExternally(url)
        }
    }

    /// Builds one terminal pane. The single factory behind every pane in the
    /// app: `TabManager`'s view factory, restores, splits — and mirrored
    /// panes.
    ///
    /// A ghostty surface is never attached to the shell it displays. It runs
    /// `quikterm-relay`, whose stdin/stdout is ghostty's own pty, shuttled
    /// over the unix socket named by `QUIKTERM_MUX_SOCKET`. So the ONLY
    /// difference between a local pane and a mirrored one is who answers that
    /// socket: a `PtySession` forkpty'ing a shell here, or a
    /// `RemotePaneSession` relaying bytes from a peer. The relay cannot tell,
    /// which is why a mirrored pane needs no ghostty changes at all.
    ///
    /// What ghostty is told to run for a pane, and the environment it needs
    /// to do it.
    struct PaneLaunch: Equatable {
        var command: String?
        var environment: [String: String]
    }

    /// The mirrored pane's launch, as a pure function so the one path that
    /// must never be got wrong is testable without a ghostty runtime.
    ///
    /// Returns **nil** when there is no relay binary, and the caller must not
    /// fall back to a ghostty-spawned shell. The local path can afford that
    /// fallback ("the pane still works, it just isn't remotely attachable");
    /// for a mirror it would put a LOCAL login shell in a tab the user
    /// believes is running on another machine — commands typed at what looks
    /// like the peer's prompt would execute here instead.
    static func mirroredPaneLaunch(relay: URL?, socketPath: String) -> PaneLaunch? {
        guard let relay else { return nil }
        // ghostty runs `command` through a shell (observed:
        // `bash -c "exec -l <command>"`), so an unquoted path containing a
        // space or shell metacharacter would silently fail to launch.
        return PaneLaunch(command: ForegroundCommand.quoted(relay.path),
                          environment: ["QUIKTERM_MUX_SOCKET": socketPath])
    }

    /// `remoteSocketPath` non-nil selects the mirrored path.
    func makeTerminalPane(cwd: String?, remoteSocketPath: String? = nil) -> NSView {
        // `ptySession`, not `session`: the caller's scope may already have a
        // `session` (a SessionState) and shadowing it reads as a bug.
        var ptySession: PtySession?
        var command: String?
        var extraEnv: [String: String] = [:]
        if let remoteSocketPath {
            guard let launch = Self.mirroredPaneLaunch(
                relay: Self.relayBinaryURL(), socketPath: remoteSocketPath)
            else {
                NSLog("QuikTerm peer: no quikterm-relay binary; a mirrored pane cannot render")
                return RemoteTabHost.PlaceholderPaneView()
            }
            command = launch.command
            extraEnv = launch.environment
        } else if let relay = Self.relayBinaryURL() {
            let terminfo = Self.ghosttyShareURL("terminfo")
            let env = ShellEnvironment.build(
                base: ProcessInfo.processInfo.environment,
                shellPath: ShellEnvironment.loginShell(),
                ghosttyResources: Self.ghosttyShareURL("ghostty"),
                terminfo: terminfo,
                terminfoExists: { terminfo != nil })
            // Mux spawn failure falls back to ghostty's own shell: the pane
            // still works, it just isn't remotely attachable. That fallback
            // is the local path's alone — see `mirroredPaneLaunch`.
            if let s = try? PtySession(cwd: cwd, environment: env) {
                ptySession = s
                // ghostty runs `command` through a shell, so the path is
                // quoted; same reasoning as `mirroredPaneLaunch`.
                command = ForegroundCommand.quoted(relay.path)
                extraEnv["QUIKTERM_MUX_SOCKET"] = s.socketPath
            }
        }
        let surfaceView = GhosttySurfaceView(
            runtime: self.ghostty, workingDirectory: cwd,
            command: command, environment: extraEnv)
        surfaceView.muxSession = ptySession
        let container = PaneContainer(surface: surfaceView)
        surfaceView.onFocus = { [weak self, weak surfaceView] in
            guard let self, let surfaceView else { return }
            self.paneDidFocus(surfaceView)
        }
        surfaceView.onPwdChanged = { [weak container] in container?.refreshTitle() }
        wirePaneCallbacks(container)
        return container
    }

    /// Opens a tab mirroring `peerTabID` on `peer`, and returns the host
    /// driving it (which the tab now owns).
    ///
    /// Registering with `peerConnections` is not optional bookkeeping: it is
    /// what **retains** the `PeerClient` (the controller holds it weakly) and
    /// what routes the peer's pushes back in. It is also where the tab gets
    /// the connection's shared `PeerStreamPool`, so a second mirrored tab
    /// from the same peer cannot claim a stream id the first one holds.
    ///
    /// Task 16's picker calls this for a tab the user chose; `restoreTab`
    /// calls it for one the session file remembered.
    @discardableResult
    func openMirroredTab(peer: Peer, peerTabID: String,
                         peerTabTitle: String?) -> (host: RemoteTabHost, tab: Tab) {
        let made = peerConnections.openMirror(peer: peer) { client, streams in
            let opened = RemoteTabHost.openTab(
                in: tabManager, client: client,
                peerID: peer.id.uuidString, peerName: peer.name,
                peerTabID: peerTabID, peerTabTitle: peerTabTitle,
                streams: streams,
                makePane: { [weak self] socketPath in
                    self?.makeTerminalPane(cwd: nil, remoteSocketPath: socketPath)
                        ?? RemoteTabHost.PlaceholderPaneView()
                })
            // What happens to a save the user made in an editor. A banner, not
            // just the tab's status strip: when a write-back fails the user is
            // looking at their editor — which believes it saved — and not at a
            // mirrored tab that may not even be the front one. The message
            // names where their bytes are.
            opened.host.onWriteBackReport = { [weak self] report in
                guard let self, case .refused = report else { return }
                self.notificationPoster.post(
                    title: "QuikTerm: edit not saved to \(peer.name)",
                    body: RemoteTabHost.writeBackSentence(report), tabID: nil)
            }
            return (opened.host, opened.tab)
        }
        return (made.host, made.extra)
    }

    /// Rebuilds a mirrored tab from the session file.
    ///
    /// **Matched by id, never by title.** Peer pane and tab ids are not
    /// stable across the peer's own relaunch, so `peerTabID` either names a
    /// tab the peer still has or it does not — and when it does not, the tab
    /// lands in a visible "that tab is no longer on <peer>" state (see
    /// `RemoteTabController.apply` → `onPeerTabGone`). Falling back to a
    /// title match would silently attach the user to a *different* shell that
    /// happens to share a name, which is a worse failure than being asked;
    /// silently closing the tab is worse still, because the work it was
    /// showing would vanish with no explanation.
    ///
    /// A peer the user has since un-paired has no origin and no token, so
    /// there is nothing to connect to. The tab is still restored, still
    /// marked as a mirror (which is what keeps it off this Mac's own remote
    /// wire) and says why it is dead — for the same reason.
    @discardableResult
    func restoreMirroredTab(peerID: String, peerTabID: String) -> Tab {
        if let peer = peerConnections.peer(id: peerID) {
            return openMirroredTab(peer: peer, peerTabID: peerTabID,
                                   peerTabTitle: nil).tab
        }
        NSLog("QuikTerm peer: the session file has a tab mirroring peer %@, "
              + "which is no longer paired; restoring it as a dead mirror", peerID)
        let opened = RemoteTabHost.openTab(
            in: tabManager, client: UnpairedPeerSender(),
            peerID: peerID, peerName: "unknown peer",
            peerTabID: peerTabID, peerTabTitle: nil,
            makePane: { _ in RemoteTabHost.PlaceholderPaneView() })
        opened.host.showPermanentProblem(
            "this tab mirrored a peer that is no longer paired — pair it again to reconnect")
        return opened.tab
    }

    // MARK: - Adding a remote tab (the picker)

    /// How long the picker waits for the `sessions` push that answers a
    /// `create-tab` before saying so. `static var` purely so the timeout
    /// itself is testable without a ten-second test.
    static var peerTabCreateTimeout: TimeInterval = 10

    /// The "Add Remote Tab" palette action: pick a peer, then pick one of its
    /// tabs. Desktop only — see `paletteActions`.
    func addRemoteTab() {
        // No `panelController.show()`, unlike `toggleHelp`: the only way in is
        // the command palette, which is itself only reachable over a visible
        // panel — the same reason `toggleFileBrowser` does not show either.
        endPeerBrowse()
        ensurePeerPicker().presentPeers(peerStore.load())
    }

    func ensurePeerPicker() -> PeerPickerView {
        if let picker = peerPicker { return picker }
        let picker = PeerPickerView()
        picker.frame = panelController.contentContainer.bounds
        picker.autoresizingMask = [.width, .height]
        panelController.contentContainer.addSubview(
            picker, positioned: .above, relativeTo: nil)
        picker.onPickPeer = { [weak self] peer in self?.startPeerBrowse(peer) }
        picker.onAddPeer = { [weak self] name, address, token in
            guard let self else { return false }
            switch self.addPeer(name: name, origin: address, token: token) {
            case .unreachableAddress:
                // The one false: the form stays up with its error, which is
                // the only sane answer to an address nothing could dial.
                return false
            case .added(let peer):
                // Straight into that peer's tab list: pairing is a means, not
                // an end, and making the user pick the row they just created
                // would be a step with no decision in it.
                self.startPeerBrowse(peer)
                return true
            case .alreadyPaired(let peer):
                // Not an error — the machine the user wants IS reachable and
                // IS paired — so the form comes down and the existing row is
                // put under the cursor. See `presentExistingPeer`.
                self.peerPicker?.presentExistingPeer(peer, peers: self.peerStore.load())
                return true
            }
        }
        picker.onRemovePeer = { [weak self] peer in self?.removePeer(peer) }
        picker.onPickTab = { [weak self] tab in
            guard let self, let peer = self.peerBrowse?.peer else { return }
            self.mirrorPeerTab(id: tab.id, title: tab.title, peer: peer)
        }
        picker.onNewTab = { [weak self] in self?.createPeerTab() }
        picker.onDismiss = { [weak self] in
            guard let self else { return }
            self.endPeerBrowse()
            self.focusPane(self.tabManager.activeTab?.activePane)
        }
        peerPicker = picker
        return picker
    }

    /// Stores a peer the user typed in, and puts its token in the Keychain.
    ///
    /// **The token never touches peers.json.** `PeerStore` writes plain JSON
    /// next to the user's config, and `Peer` has no field to put a token in
    /// (see that type) — the split is enforced by the model, not by care
    /// here. `KeychainPeerTokenStore` is where it goes, `ThisDeviceOnly`, so
    /// it is not synced to devices the user was not thinking about.
    ///
    /// A pasted `#token` fragment counts as the token, so the URL "Copy
    /// Remote URL" produces on the *peer* can be pasted whole into the
    /// address field with nothing typed in the token field — and the
    /// fragment is stripped before the origin is stored, which is the same
    /// scrubbing `presentBookmarkSheet` does for a bookmark.
    ///
    /// **A peer is never stored twice.** An origin already in the store comes
    /// back as `.alreadyPaired`, and the typed token is deliberately *not*
    /// written over the stored one on that path: the user pressed "Add", not
    /// "change this machine's credential", and silently replacing a working
    /// token from a button that says something else is how a peer stops
    /// connecting for a reason nothing on screen explains. Rotating a token
    /// is ⌘⌫ on the row and then adding it again — one visible destructive
    /// step instead of an invisible one.
    ///
    /// Returns `.unreachableAddress` for an address `PeerClient` could never
    /// connect to, which leaves the form up rather than storing a peer that
    /// can only fail.
    @discardableResult
    func addPeer(name: String, origin: String, token: String) -> AddPeerOutcome {
        guard let address = Self.peerAddress(origin) else { return .unreachableAddress }
        if let existing = PeerStore.peer(matching: address.origin,
                                         in: peerStore.load()) {
            return .alreadyPaired(existing)
        }
        let typed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        // The typed field wins over a pasted fragment: someone who filled in
        // both means the one they typed.
        let secret = typed.isEmpty ? (address.token ?? "") : typed
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let peer = peerStore.add(
            name: trimmedName.isEmpty
                ? (URL(string: address.origin)?.host ?? address.origin)
                : trimmedName,
            origin: address.origin)
        if !secret.isEmpty {
            peerTokens.setToken(secret, for: address.origin)
        }
        return .added(peer)
    }

    /// What `addPeer` did. An enum rather than an optional because "already
    /// paired" is neither a success the caller should treat as new (it must
    /// not open a second row) nor the failure that keeps the form up.
    enum AddPeerOutcome: Equatable {
        case added(Peer)
        case alreadyPaired(Peer)
        case unreachableAddress
    }

    /// Forgets a peer: the row **and** its token.
    ///
    /// Removing the Keychain item is the deliberate part. "Forget this
    /// machine" that leaves a bearer token behind leaves a credential with no
    /// reader and no UI that can ever remove it — the app would be hoarding
    /// secrets for machines the user told it to forget.
    ///
    /// The cost, stated plainly: the Keychain item is keyed by origin and is
    /// shared with a *browser bookmark* of the same peer's web UI (see
    /// `peerAddress`), so forgetting the peer also de-authenticates that
    /// bookmark. That is visible and recoverable — the bookmark loads the bare
    /// origin and asks for a token again — which is the better half of the
    /// trade against an invisible, unremovable one.
    ///
    /// A mirrored tab already open on this peer keeps running: it holds a live
    /// connection, and closing someone's view of their own work because they
    /// tidied a list is not what "forget" means.
    func removePeer(_ peer: Peer) {
        peerStore.remove(id: peer.id)
        peerTokens.removeToken(for: peer.origin)
    }

    /// What the user typed, split into the origin to store and the token to
    /// move to the Keychain, or nil when it is not an address at all.
    ///
    /// The origin is normalised to `scheme://host:port` — the *same* spelling
    /// `PeerTokenURL.origin(of:)` produces — so a peer paired here and a
    /// bookmark of that peer's web UI share one Keychain item instead of
    /// silently needing the token pasted twice. A non-root path is kept
    /// (a peer behind a reverse proxy at `/quikterm/ws` is a real address,
    /// and `PeerClient.Endpoint` honours it); dropping it would fail in the
    /// most confusing way there is, by connecting to the wrong place.
    static func peerAddress(_ typed: String) -> (origin: String, token: String?)? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return nil }
        let (bare, token) = PeerTokenURL.split(url)
        let path = bare.path
        let origin = path.isEmpty || path == "/"
            ? PeerTokenURL.origin(of: bare)
            : PeerTokenURL.origin(of: bare) + path
        // Validated as what will actually be *stored*, not as what was typed:
        // a string that parses one way and is saved another is how an address
        // that "worked in the box" ends up unusable.
        guard PeerClient.Endpoint(origin: origin) != nil else { return nil }
        return (origin, token)
    }

    /// Connects to `peer` and asks for its tabs.
    func startPeerBrowse(_ peer: Peer) {
        endPeerBrowse()
        let picker = ensurePeerPicker()
        picker.presentConnecting(peer: peer)
        let browse = peerConnections.browse(
            peer: peer,
            onTabs: { [weak self] tabs in self?.peerBrowseDidList(tabs, peer: peer) },
            onState: { [weak self] state in
                self?.peerBrowseDidChangeState(state, peer: peer)
            })
        peerBrowse = browse
        // Sent twice, on purpose. This one answers the case where the socket
        // is *already* live because a mirrored tab from this peer is open, in
        // which case there is no `.live` transition left to trigger the one
        // below; `PeerClient` drops it silently when the socket is not up
        // yet, which is exactly when the `.live` handler will send it.
        browse.send(.list)
    }

    /// Releases the picker's hold on a peer socket. Idempotent, and the only
    /// place that hold is dropped — `prune` can then collect the connection
    /// unless a mirrored tab is still on it.
    func endPeerBrowse() {
        cancelPeerTabCreateTimeout()
        pendingPeerTabCreate = nil
        knownPeerTabIDs = nil
        peerBrowse?.end()
        peerBrowse = nil
        peerConnections.prune()
    }

    /// A `sessions` push while the picker is open. Main thread.
    func peerBrowseDidList(_ tabs: [TabInfo], peer: Peer) {
        guard let picker = peerPicker, picker.isActive,
              peerBrowse?.peer.id == peer.id else { return }
        if let snapshot = pendingPeerTabCreate {
            switch NewPeerTab.resolve(knownBefore: snapshot, push: tabs) {
            case .waiting:
                // A push provoked by something else — a title change, a
                // divider move, a pane closing — arriving before the peer got
                // to the `create-tab`. `sessions` is broadcast for *every*
                // change, so on a peer with anything running this is the
                // common case, not the rare one. The create therefore stays
                // outstanding: giving up on the first push that answers
                // something else would abandon the wait almost every time.
                //
                // **The rows still update.** They are a live list the user can
                // act on at any moment, including during this window, and a
                // frozen one can name a tab the peer has *closed* — picking
                // which mirrors a dead id. `pendingPeerTabCreate` is untouched
                // (it is the create's own baseline, and the whole point is
                // that it does not move); `knownPeerTabIDs` follows the push
                // so a second create after a timeout diffs against what is
                // actually there. The status is carried through, because this
                // push is not an answer and "creating a tab on studio…" is
                // still true.
                knownPeerTabIDs = Set(tabs.map(\.id))
                picker.presentTabs(peer: peer, tabs: tabs, status: picker.status)
                return
            case .identified(let id):
                pendingPeerTabCreate = nil
                cancelPeerTabCreateTimeout()
                mirrorPeerTab(id: id, title: tabs.first { $0.id == id }?.title,
                              peer: peer)
                return
            case .ambiguous(let ids):
                // Someone else created a tab in the same instant. Nothing on
                // the wire says which is which (see `NewPeerTab`), so this
                // asks instead of flipping a coin whose losing side mirrors a
                // stranger's shell.
                pendingPeerTabCreate = nil
                cancelPeerTabCreateTimeout()
                knownPeerTabIDs = Set(tabs.map(\.id))
                picker.presentTabs(
                    peer: peer, tabs: tabs, newIDs: Set(ids),
                    status: "\(ids.count) tabs appeared on \(peer.name) at once — "
                        + "pick the one you meant")
                return
            }
        }
        knownPeerTabIDs = Set(tabs.map(\.id))
        picker.presentTabs(peer: peer, tabs: tabs)
    }

    /// The connection's state, rendered in the picker in the same words the
    /// mirror's own status line uses (`RemoteTabHost.statusLine`).
    func peerBrowseDidChangeState(_ state: PeerClient.State, peer: Peer) {
        guard let picker = peerPicker, picker.isActive,
              peerBrowse?.peer.id == peer.id else { return }
        switch state {
        case .connecting:
            picker.showStatus("connecting to \(peer.name)…")
        case .live:
            picker.showStatus(picker.hasListed ? "" : "listing \(peer.name)'s tabs…")
            peerBrowse?.send(.list)
        case .retrying(let after):
            picker.showStatus(
                "reconnecting to \(peer.name)… (retrying in \(Int(after.rounded()))s)")
        case .refused(let reason):
            picker.showStatus("\(peer.name) refused the connection — \(reason)")
        }
    }

    /// "New tab": ask the peer to make one, then mirror whichever tab the
    /// following `sessions` push added. See `NewPeerTab` for why "whichever"
    /// is the hard part.
    func createPeerTab() {
        guard let picker = peerPicker, let peer = peerBrowse?.peer,
              let browse = peerBrowse,
              // No snapshot means no push has arrived, and a diff against an
              // empty set would call every tab the peer has "new". The picker
              // does not offer the row before then; this is the second lock.
              let known = knownPeerTabIDs
        else { return }
        pendingPeerTabCreate = known
        browse.send(.createTab(cwd: nil))
        picker.showStatus("creating a tab on \(peer.name)…")
        schedulePeerTabCreateTimeout(peer: peer)
    }

    /// Opens the mirror and closes the picker.
    ///
    /// **Open first, dismiss second.** Dismissing runs `endPeerBrowse`, and
    /// the browse is the second thing (after `openMirror`'s own `opening`
    /// mark) keeping `prune` off this peer's socket while the new tab is
    /// being built — and building it re-enters `tabsDidChange`, which prunes.
    func mirrorPeerTab(id: String, title: String?, peer: Peer) {
        openMirroredTab(peer: peer, peerTabID: id, peerTabTitle: title)
        peerPicker?.dismiss()
    }

    private func schedulePeerTabCreateTimeout(peer: Peer) {
        cancelPeerTabCreateTimeout()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingPeerTabCreate != nil else { return }
            self.pendingPeerTabCreate = nil
            // "pick one below" is a promise that everything is below. Same
            // rule as the `.ambiguous` branch — see `PeerPickerView.clearFilter`
            // — and the same dead end without it: a query that matches nothing
            // would leave the user told to pick from an empty list.
            self.peerPicker?.clearFilter()
            self.peerPicker?.showStatus(
                "\(peer.name) has not reported a new tab — pick one below, or try again")
        }
        peerTabCreateTimeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.peerTabCreateTimeout,
                                      execute: work)
    }

    private func cancelPeerTabCreateTimeout() {
        peerTabCreateTimeoutWork?.cancel()
        peerTabCreateTimeoutWork = nil
    }

    /// Watches panes for AI CLIs going quiet (finished / waiting for
    /// input): macOS notification + orange tab badge.
    func setUpAIWatch() {
        notificationPoster.setUp()
        notificationPoster.onActivate = { [weak self] tabID in
            guard let self else { return }
            if let index = self.tabManager.tabs.firstIndex(where: { $0.id == tabID }) {
                self.tabManager.select(index: index)
            }
            if !self.panelController.isShown { self.panelController.show() }
        }

        let monitor = AIActivityMonitor(aiNames: Set(config.aiCLIs))
        monitor.isUserWatching = { [weak self] pane in
            guard let self else { return true }
            return self.panelController.isShown
                && self.panelController.panel.isKeyWindow
                && self.tabManager.activeTab?.activePane?.paneSurface === pane
        }
        monitor.onNotify = { [weak self] pane, name in
            guard let self, self.config.aiNotify else { return }
            let tab = self.tabManager.tab(for: pane)
            self.notificationPoster.post(
                title: "\(name) is waiting for input",
                body: "Tab “\(tab?.displayTitle ?? "Terminal")” — task finished or input needed",
                tabID: tab?.id)
        }
        monitor.onAttentionChanged = { [weak self] in self?.refreshAttention() }
        aiMonitor = monitor

        aiTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) {
            [weak self] _ in
            guard let self, let monitor = self.aiMonitor else { return }
            monitor.tick(panes: self.tabManager.tabs.flatMap { tab in
                tab.panes.compactMap { $0.paneSurface }
            })
        }
    }

    /// Mirrors the monitor's per-pane attention into the tab badges.
    func refreshAttention() {
        guard let monitor = aiMonitor else { return }
        var changed = false
        for tab in tabManager.tabs {
            let flag = monitor.hasAttention(anyOf: tab.panes.compactMap { $0.paneSurface })
            if tab.needsAttention != flag {
                tab.needsAttention = flag
                changed = true
            }
        }
        if changed { refreshTabBar() }
    }

    func setPanesAppearFocused(_ focused: Bool) {
        for tab in tabManager.tabs {
            tab.appearsFocused = focused
        }
    }

    func tabsDidChange() {
        if tabManager.isEmpty {
            contentView.setTerminalView(nil)
            if panelController.isShown { panelController.hide() }
            refreshTabBar()
            persistSession()
            remoteServer?.tabsChanged()
            // Also here, not only on the path below: closing the LAST tab
            // takes this early return, and that is exactly the case where a
            // peer socket is left with no mirrored tab on it.
            peerConnections.prune()
            return
        }
        for tab in tabManager.tabs {
            let isActive = tab === tabManager.activeTab
            for pane in tab.panes {
                pane.paneSurface?
                    .setOccluded(isActive ? !panelController.isShown : true)
            }
        }
        contentView.setTerminalView(tabManager.activeTab?.view,
                                    focus: tabManager.activeTab?.activePane)
        panelController.preferredFirstResponder = tabManager.activeTab?.activePane
        refreshTabBar()
        persistSession()
        remoteServer?.tabsChanged()
        // The one place a tab closing is observable, and therefore the only
        // place a peer socket with no mirrored tab left on it can be noticed.
        peerConnections.prune()
    }

    /// Rebuilds one tab from its persisted `TabSession`. Extracted from the
    /// restore loop so the browser-or-terminal decision is reachable from a
    /// test -- `applicationDidFinishLaunching` is not.
    @discardableResult
    func restoreTab(from tabSession: TabSession) -> Tab {
        let tab: Tab
        // First, and returning early: a mirrored tab's colour and title are
        // the peer's to write (`RemoteTabHost.retitleTab`), and a `customName`
        // would mask the peer's own title for good — see `promptSaveTabAs`.
        // So none of the local styling below applies to one.
        if let peerID = tabSession.peerID, let peerTabID = tabSession.peerTabID {
            let mirrored = restoreMirroredTab(peerID: peerID, peerTabID: peerTabID)
            // The colour, but never the name: it is what the peer last said,
            // repainted so the tab bar does not flash the default on every
            // relaunch, and the peer's first push overwrites it either way.
            // A `customName`, by contrast, would mask the peer's own title
            // for good (`displayTitle` prefers it) — see `promptSaveTabAs`.
            mirrored.color = tabSession.color.flatMap(TabColor.init(rawValue:))
            return mirrored
        }
        if let string = tabSession.browserURL {
            // The *presence* of the key means "this was a browser tab"; an
            // empty value means one that was never navigated. Checked
            // explicitly because `URL(string: "")` is non-nil on recent
            // Foundation, so leaning on the optional would silently restore an
            // about:blank-ish browser tab for the empty case and, before the
            // key was written unconditionally, a terminal at $HOME.
            tab = newBrowserTab(url: string.isEmpty ? nil : URL(string: string))
        } else if let layout = tabSession.layout {
            tab = openTab(from: layout)
            tab.lastCwd = SessionStore.validatedCwd(tabSession.cwd)
        } else {
            tab = tabManager.newTab(cwd: SessionStore.validatedCwd(tabSession.cwd))
        }
        tab.color = tabSession.color.flatMap(TabColor.init(rawValue:))
        tab.customName = tabSession.name
        return tab
    }

    /// `captureCommands` records each pane's foreground process for
    /// relaunch (it costs a sysctl per pane). Enabled for every persisted
    /// save so a crash — which never reaches `applicationWillTerminate` —
    /// can still restore what was running.
    func snapshotSession(captureCommands: Bool = false) -> SessionState {
        var state = SessionState.default
        state.tabs = tabManager.tabs.map { tab in
            if let mirror = tab.mirror {
                // A mirrored tab records **which peer tab it was**, and
                // nothing else. Never its layout: the panes are ghostty
                // surfaces running `quikterm-relay`, so a layout snapshot
                // would restore local shells at the peer's working
                // directories — a tab that looks like the peer's and executes
                // here. Never a token either; `peerID` names the peer and the
                // token is re-read from the Keychain on load.
                //
                // The colour is kept only as a hint until the peer's first
                // push overwrites it: it is what stops the tab bar flickering
                // through the default colour on every relaunch.
                return TabSession(
                    cwd: NSHomeDirectory(),
                    color: tab.color?.rawValue,
                    layout: nil,
                    name: nil,
                    peerID: mirror.peerID,
                    peerTabID: mirror.peerTabID)
            }
            if tab.isBrowser, let browser = tab.panes.first?.paneBrowser {
                // cwd stays required in the file format, so browser tabs
                // record home and are recognised by browserURL instead.
                //
                // The empty string, never nil: `webView.url` is nil until a
                // load starts, so a fresh cmd+shift+t tab would otherwise
                // persist as `browserURL: nil` and restore as a *terminal* at
                // $HOME. Browser-ness is the key's presence, not its value.
                return TabSession(
                    cwd: NSHomeDirectory(),
                    color: tab.color?.rawValue,
                    layout: nil,
                    name: tab.customName,
                    browserURL: browser.currentURL?.absoluteString ?? "")
            }
            let layout = tab.layoutSnapshot(
                cwdFor: { $0.paneSurface?.currentPwd ?? tab.lastCwd },
                commandFor: { pane in
                    captureCommands
                        ? pane.paneSurface?.foregroundCommand
                        : nil
                },
                zoomFor: { $0.paneSurface?.zoomSteps ?? 0 },
                titleFor: { ($0 as? PaneContainer)?.customTitle },
                colorFor: { ($0 as? PaneContainer)?.color?.rawValue })
            let keepLayout = tab.panes.count > 1 || layout.hasCommand || layout.hasZoom || layout.hasTitle || layout.hasColor
            return TabSession(
                cwd: tab.lastCwd ?? NSHomeDirectory(),
                color: tab.color?.rawValue,
                layout: keepLayout ? layout : nil,
                name: tab.customName)
        }
        state.activeTabIndex = tabManager.activeIndex
        state.horizontalThickness = Double(panelController.thickness(for: .top))
        state.verticalThickness = Double(panelController.thickness(for: .left))
        return state
    }

    func persistSession() {
        sessionStore.scheduleSave(snapshotSession(captureCommands: true))
    }

    /// `persistSession` for a browser pane's URL changes.
    ///
    /// `scheduleSave` debounces the *write*, but `snapshotSession` runs
    /// synchronously in front of it and walks every pane in every tab. The
    /// `url` KVO is not a navigation counter: `history.replaceState` fires it
    /// too, QuikTerm's own remote client calls `replaceState` on every load,
    /// and a single-page app calls it while you scroll -- so this used to run
    /// a full snapshot per frame.
    ///
    /// Coalesced rather than switched to `captureCommands: false`, because
    /// the commandless snapshot would be the one left on disk: it wins the
    /// debounce race against the heartbeat's `captureCommands: true` save and
    /// then sits there until the next heartbeat, so a crash in that window
    /// would restore the tabs without the commands that were running. The
    /// leading edge keeps a real navigation as prompt as it was.
    lazy var browserURLPersist = CoalescingTrigger(interval: 1.0) {
        [weak self] in self?.persistSession()
    }

    /// GCD-backed scheduler for run --wait polling.
    private final class MainQueueScheduler: ControlScheduling {
        func after(_ seconds: Double, _ work: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    func startControlServer() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let facade = AppControlFacade(
            tabManager: tabManager,
            appVersion: version,
            focusPane: { [weak self] pane in self?.focusPane(pane) },
            persist: { [weak self] in self?.persistSession() },
            commandStore: commandStore,
            savedTabStore: savedTabStore,
            openSavedTab: { [weak self] tab in self?.openSavedTab(tab) },
            saveActiveTab: { [weak self] name in self?.saveActiveTab(named: name) },
            reloadConfig: { [weak self] in self?.reloadConfig() },
            openExternally: { [weak self] url in self?.openExternally(url) },
            // The same helper the book menu uses: reuse the active tab when
            // it is already a browser, else open a new one.
            openBrowser: { [weak self] url in self?.navigateOrOpenBookmark(url) },
            isOwnRemoteURL: { [weak self] url in self?.isOwnRemoteURL(url) ?? false },
            isPanelVisible: { [weak self] in self?.panelController.isShown ?? false },
            // show()/hide() rather than toggle(): the router has already
            // decided the target state, and these are the two methods
            // `onVisibilityChanged` — and therefore
            // `applyRemoteResizePolicy` — hangs off.
            setPanelVisible: { [weak self] visible in
                guard let self else { return }
                if visible { self.panelController.show() }
                else { self.panelController.hide() }
            })
        controlFacade = facade
        let router = ControlRouter(facade: facade, scheduler: MainQueueScheduler())
        controlRouter = router
        let socketURL = QuikPaths.controlSocket()
        // 0700: under the real home ~/Library shields this, but a scratch
        // instance rooted somewhere like /tmp lands in a shared namespace
        // where the default 0755 would expose session.json and commands.json
        // — the user's working directories and command lines — to every
        // account on the machine.
        try? FileManager.default.createDirectory(
            at: socketURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: QuikPaths.directoryPermissions])
        let server = ControlServer(socketPath: socketURL.path) {
            line, reply in
            // Socket thread → main thread: all facade work touches AppKit.
            DispatchQueue.main.async {
                router.handle(line: line) { response in
                    reply(ControlCodec.encode(response))
                }
            }
        }
        controlServer = server
        do { try server.start() } catch {
            NSLog("QuikTerm control server failed to start: \(error)")
        }
    }

    /// Starts (or restarts) the remote HTTP/WebSocket server per
    /// `config.remote`. Called at launch (after `startControlServer()` has
    /// populated `controlFacade`) and again from `reloadConfig()` so
    /// toggling `[remote]` in the config file takes effect without a
    /// relaunch. Always stops any previous instance first — both to apply
    /// a changed bind/port and to cleanly turn the feature off when
    /// `enabled` flips to false.
    func startRemoteServerIfEnabled() {
        remoteServer?.stop()
        remoteServer = nil
        remoteAuth = nil
        guard config.remote.enabled else { return }
        guard let facade = controlFacade else {
            NSLog("QuikTerm remote: control facade not ready yet, skipping start")
            return
        }
        let auth = RemoteAuth(tokenURL: QuikPaths.remoteToken())
        // Kept so `copyRemoteURL` hands out the token this server actually
        // verifies. Minting belongs to server startup and nowhere else.
        remoteAuth = auth
        let staticDir = Bundle.main.resourceURL?.appendingPathComponent("remote")
        let server = RemoteServer(bind: config.remote.bind, port: config.remote.port,
                                  staticDir: staticDir, facade: facade, auth: auth,
                                  leaderKey: config.remote.leaderKey,
                                  edge: config.edge.rawValue,
                                  resizePolicy: config.remote.resizePolicy)
        // Must be set before start(): a taken port does NOT throw
        // synchronously from start() — NWListener reports it asynchronously
        // via .failed, which only reaches the app through this callback.
        server.onStartFailure = { [weak self] error in
            guard let self else { return }
            self.notificationPoster.post(
                title: "QuikTerm remote",
                body: "cannot listen on "
                    + "\(Self.hostForURL(self.config.remote.bind)):\(self.config.remote.port)"
                    + " — \(error)",
                tabID: nil)
        }
        remoteServer = server
        // Seed the policy from the panel's current state, so a server
        // started (or restarted by a config reload) while the panel is up
        // does not let the first client that attaches reflow it.
        applyRemoteResizePolicy(panelVisible: panelController?.isShown ?? false)
        do {
            try server.start()
        } catch {
            // Same surface as an async bind failure: the notification
            // banner. (This branch covers the rarer synchronous throws —
            // e.g. an unparseable bind address — that start() can still
            // raise directly.)
            notificationPoster.post(
                title: "QuikTerm remote",
                body: "cannot listen on \(config.remote.bind):\(config.remote.port) — \(error)",
                tabID: nil)
            remoteServer = nil
            // Our own listener never came up, but a serve mapping may still be
            // out there fronting a *previous* instance -- and that address is
            // still one a browser tab must not load. Learn it anyway; only the
            // re-claim below is conditional on having started.
            detectOwnRemoteServeBase()
            return
        }
        claimTailscaleServe()
    }

    /// Re-claims our `tailscale serve` mapping if it has gone missing.
    ///
    /// Serve config is shared and unowned: another app claiming the same path
    /// silently displaces ours, which is exactly what happened across a
    /// reboot — the remote URL kept answering, but with a different app behind
    /// it. Checking at every start and config reload makes that self-healing.
    ///
    /// Off the main thread because it shells out to the tailscale CLI, and
    /// nothing downstream waits on the result: launch must not be delayed by
    /// a slow or unhappy CLI, and a machine without Tailscale must not care
    /// at all.
    private func claimTailscaleServe() {
        let port = config.remote.port
        let servePort = config.remote.serveHTTPSPort
        DispatchQueue.global(qos: .utility).async { [weak self] in
            if servePort > 0 {
                let outcome = RemoteServeRegistrar.ensure(port: port, servePort: servePort)
                switch outcome {
                case .registered:
                    NSLog("QuikTerm remote: claimed tailscale serve :%u -> 127.0.0.1:%u",
                          UInt(servePort), UInt(port))
                case .failed:
                    NSLog("QuikTerm remote: could not claim tailscale serve :%u",
                          UInt(servePort))
                case .alreadyServed, .disabled, .noCLI:
                    break // nothing worth a log line
                }
            }
            // *After* any registration above, so a mapping we just claimed is
            // in the answer -- and unconditionally, because a serve set up by
            // hand fronts us just as much as one we claimed, and `isOwnRemote`
            // has to recognise both.
            let detection = RemotePublicURL.detectServe(port: port)
            DispatchQueue.main.async { self?.adoptServeBase(detection) }
        }
    }

    /// `claimTailscaleServe` without the claiming: learn our public address and
    /// nothing else. For the paths where re-registering would be wrong (our
    /// listener failed to come up) but the address still matters.
    private func detectOwnRemoteServeBase() {
        let port = config.remote.port
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let detection = RemotePublicURL.detectServe(port: port)
            DispatchQueue.main.async { self?.adoptServeBase(detection) }
        }
    }

    /// Puts a detection result to work. Main thread.
    ///
    /// Three things, and each is load-bearing:
    ///
    /// 1. `ownRemoteServeBase`, which every later navigation is checked against.
    /// 2. The cache, so the *next* launch knows this before it restores tabs --
    ///    without which the check is nil-and-permissive at exactly the moment a
    ///    persisted browser tab at our own URL is loaded.
    /// 3. A sweep of what is already open. The backstop for the launch the
    ///    cache cannot help with -- the first one ever -- and for a serve
    ///    mapping that appears mid-session (`reloadConfig`, or the re-claim in
    ///    `claimTailscaleServe` itself). Without it a tab opened while the
    ///    address was unknown keeps the loop running.
    ///
    /// Only a *fact* may clear what we remember, which is why detection is
    /// three-way. QuikTerm launches at login, and can easily get there before
    /// `tailscaled` does; a Tailscale restart or a VPN toggle does the same
    /// mid-session. Treating that failure as "nothing serves us" would delete
    /// the cache, and the next launch would then seed nil, fail to recognise
    /// the tailnet URL a persisted browser tab still holds, and re-enter the
    /// loop -- reached by an ordinary login race rather than anything exotic.
    ///
    /// The asymmetry only points one way. A stale base costs one false refusal
    /// of one URL, explained in the pane and editable in the URL bar. A cleared
    /// base costs re-entering the loop that forced a force-quit. So `.unknown`
    /// changes nothing and lets the seeded value stand.
    func adoptServeBase(_ detection: RemotePublicURL.ServeDetection) {
        switch detection {
        case .served(let base):
            ownRemoteServeBase = base
            serveBaseCache.save(base)
        case .notServed:
            // A fact, so it may retract: a serve mapping that has genuinely
            // gone away must stop being refused rather than be refused forever.
            ownRemoteServeBase = nil
            serveBaseCache.save(nil)
        case .unknown:
            break
        }
        refuseOwnRemoteTabs()
    }

    /// Reads the remembered serve base into `ownRemoteServeBase`.
    ///
    /// Called before the restore loop, and only when the remote is on: with
    /// `remote.enabled` false nothing is listening, so refusing loopback (or a
    /// stale serve name) would be a bug rather than a guard -- and
    /// `isOwnRemoteURL` would ignore the value anyway.
    func seedOwnRemoteServeBase() {
        guard config.remote.enabled else { return }
        ownRemoteServeBase = serveBaseCache.load()
    }

    /// Re-checks every open browser tab against what is now known to be our own
    /// remote address, refusing any that has become one.
    func refuseOwnRemoteTabs() {
        for tab in tabManager?.tabs ?? [] {
            for pane in tab.panes {
                pane.paneBrowser?.refuseIfOwnRemote()
            }
        }
    }

    /// Whether `url` addresses *this* QuikTerm's own remote server, and so must
    /// not be loaded into a browser tab -- see `RemotePublicURL.isOwnRemote`
    /// for what the loop does and why it is refused.
    ///
    /// False outright when the remote is off: nothing is listening, so
    /// `http://127.0.0.1:7677/` is then somebody else's server (or nothing at
    /// all) and refusing it would be a bug, not a guard.
    func isOwnRemoteURL(_ url: URL) -> Bool {
        guard config.remote.enabled else { return false }
        return RemotePublicURL.isOwnRemote(url,
                                           bind: config.remote.bind,
                                           port: config.remote.port,
                                           serveBase: ownRemoteServeBase)
    }

    /// Tells the remote server whether attached sessions should currently
    /// ignore the browser's grid, per `[remote] resize_policy`.
    ///
    /// The default (`hidden_only`) makes the remote the grid's owner only
    /// while the panel is off-screen: attaching from a phone must not
    /// reflow the terminals the user is reading at his desk, and showing
    /// the panel snaps them back before the slide-in finishes.
    func applyRemoteResizePolicy(panelVisible: Bool) {
        remoteServer?.setRemoteGridSuppressed(
            config.remote.resizePolicy.suppressesRemoteGrid(panelVisible: panelVisible))
        remoteServer?.setHidePanelOnAttach(config.remote.hidePanelOnAttach)
    }

    /// Foreground commands change without any QuikTerm session event —
    /// launching `claude` in a shell fires nothing. A periodic heartbeat
    /// keeps the persisted snapshot current so a crash loses at most a few
    /// seconds of running-command state.
    func startSessionSaveHeartbeat() {
        sessionSaveTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.sessionStore.saveNow(self.snapshotSession(captureCommands: true))
        }
        timer.tolerance = 2
        sessionSaveTimer = timer
    }

    func refreshTabBar() {
        contentView.tabBar.update(
            tabs: tabManager.tabs,
            activeIndex: tabManager.activeIndex)
    }

    /// The active tab's browser pane, if it is a browser tab. Goes through
    /// `Tab.isBrowser` (which asserts the single-pane invariant) rather than
    /// `panes.first?.paneBrowser`, so a hypothetical multi-pane tab whose first
    /// pane is a browser cannot be mistaken for a browser tab -- and so the
    /// chord handler and `snapshotSession` agree on what one is.
    var activeBrowser: BrowserPaneView? {
        tabManager.activeTab.flatMap { $0.isBrowser ? $0.panes[0].paneBrowser : nil }
    }

    /// The clipboard selector cmd+<char> should dispatch, or nil for any
    /// other character. Pure and static so it can be unit tested without an
    /// event, a responder chain or a running app.
    static func clipboardAction(for chars: String) -> Selector? {
        switch chars {
        case "x": return #selector(NSText.cut(_:))
        case "c": return #selector(NSText.copy(_:))
        case "v": return #selector(NSText.paste(_:))
        case "a": return #selector(NSText.selectAll(_:))
        default: return nil
        }
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        // Arrow keys set .function and .numericPad — strip them so exact
        // modifier comparisons still match.
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.function, .numericPad])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        // Cut/Copy/Paste/Select All for the whole app, offered to the first
        // responder before anything else claims the keys.
        //
        // This MUST stay above the overlay early-returns below: those return
        // outright, and the palette's own handleKeyEquivalent answers false
        // for cmd+V, so a branch placed after them would never run for the
        // overlays that need it most.
        //
        // sendAction with a nil target walks the responder chain and returns
        // false when nothing implements the selector. WKWebView and the field
        // editor implement all four, so they paste. GhosttySurfaceView
        // implements none, so this returns false, the monitor hands the event
        // straight back, and libghostty's own `super+c=copy_to_clipboard`
        // bindings behave exactly as they did before this branch existed.
        //
        // An invisible NSApp.mainMenu was tried here first and is disproven:
        // see the note in the design spec. NSMenu.performKeyEquivalent
        // swallows the event even for a *disabled* item, which killed
        // copy/paste in every terminal pane.
        if flags == .command, let action = Self.clipboardAction(for: chars) {
            return NSApp.sendAction(action, to: nil, from: nil)
        }
        // While an overlay is open it owns the keyboard: it claims its
        // own shortcuts and everything else goes to its controls —
        // tab/pane shortcuts must not fire underneath it.
        if let help = helpView, help.isActive {
            return help.handleKeyEquivalent(event)
        }
        if let browser = fileBrowser, browser.isActive {
            return browser.handleKeyEquivalent(event)
        }
        if let picker = peerPicker, picker.isActive {
            return picker.handleKeyEquivalent(event)
        }
        if let palette = commandPalette, palette.isActive {
            return palette.handleKeyEquivalent(event)
        }
        if flags == [.command, .shift], chars == "p" {
            toggleCommandPalette()
            return true
        }
        if flags == [.command, .shift], chars == "s" {
            promptSaveTabAs()
            return true
        }
        if flags == [.command, .shift], chars == "f" {
            toggleFileBrowser()
            return true
        }
        if flags == [.command, .shift], chars == "t" {
            newBrowserTab(url: nil)
            return true
        }
        if flags == .command {
            switch chars {
            case "t": tabManager.newTab(cwd: inheritableCwd); return true
            case "w": closeActivePaneOrTab(); return true
            case "q": NSApp.terminate(nil); return true
            case "l":
                // Unclaimed outside a browser tab: nothing else binds cmd+l.
                guard let browser = activeBrowser else { return false }
                browser.focusURLBar()
                return true
            case "r":
                // Unclaimed outside a browser tab: cmd+r is otherwise free
                // (the status menu's "Reload Config" key equivalent only
                // matters while that menu is open, which is a separate
                // event-tracking loop from this monitor).
                guard let browser = activeBrowser else { return false }
                browser.reload()
                return true
            case "d":
                if let browser = activeBrowser {
                    // Same path as the ★ button (BrowserPaneView.requestBookmark):
                    // the raw, not-yet-token-stripped URL, so a peer token can
                    // still be reported as moved to the keychain from the
                    // keyboard too.
                    browser.requestBookmark()
                    return true
                }
                splitAndFocus(sideBySide: true)
                return true
            case "]", "[":
                if let browser = activeBrowser {
                    chars == "]" ? browser.goForward() : browser.goBack()
                    return true
                }
                guard let tab = tabManager.activeTab, let pane = tab.activePane
                else { return true }
                focusPane(tab.pane(after: pane, offset: chars == "]" ? 1 : -1))
                return true
            case "1", "2", "3", "4", "5", "6", "7", "8", "9":
                tabManager.select(index: Int(chars)! - 1); return true
            case "=", "+":
                if let browser = activeBrowser {
                    browser.zoom(steps: 1)
                    return true
                }
                zoomActivePane(steps: 1)
                return true
            case "-":
                if let browser = activeBrowser {
                    browser.zoom(steps: -1)
                    return true
                }
                zoomActivePane(steps: -1)
                return true
            case "0":
                if let browser = activeBrowser {
                    browser.zoom(steps: 0)
                    return true
                }
                zoomActivePane(steps: 0)
                return true
            case "h": toggleHelp(); return true
            default: return false
            }
        }
        if flags == [.command, .shift], chars == "=" || chars == "+" {
            // Same physical chord as cmd+= on most layouts, so it routes the
            // same way -- page zoom in a browser tab, font zoom otherwise.
            // Left on zoomActivePane it was a silent no-op in a browser tab.
            if let browser = activeBrowser {
                browser.zoom(steps: 1)
                return true
            }
            zoomActivePane(steps: 1)
            return true
        }
        if flags == [.command, .shift], chars == "d" {
            // splitAndFocus itself refuses when the active pane is a browser
            // (its `paneBrowser == nil` guard), so this can't splice a
            // terminal pane into a browser tab -- it just silently does
            // nothing there. cmd+d (above) already routes to bookmarking in
            // that case; cmd+shift+d has no browser meaning of its own.
            splitAndFocus(sideBySide: false)
            return true
        }
        if flags == [.command, .option], let direction = Self.arrowDirection(event) {
            focusPane(tabManager.activeTab?.neighbor(direction))
            return true
        }
        if flags == [.command, .control] {
            if let direction = Self.arrowDirection(event) {
                resizeActiveDivider(direction)
                return true
            }
            if chars == "=" {
                equalizeSplits()
                return true
            }
        }
        if flags == .control, event.keyCode == 48 { // tab key
            tabManager.selectNext(); return true
        }
        if flags == [.control, .shift], event.keyCode == 48 {
            tabManager.selectPrevious(); return true
        }
        return false
    }

    /// How far cmd+ctrl+arrow moves a divider. Named rather than inline
    /// because the mirrored path has to compute the SAME target as a ratio,
    /// and two spellings of "30" would silently disagree.
    static let dividerKeyStep: CGFloat = 30

    private static func arrowDirection(_ event: NSEvent) -> PaneDirection? {
        switch event.keyCode {
        case 123: return .left
        case 124: return .right
        case 125: return .down
        case 126: return .up
        default: return nil
        }
    }

    /// Zoom the focused pane's font; 0 steps means reset. Tracked here (not
    /// left to ghostty's own bindings) so the zoom persists in the session.
    func zoomActivePane(steps: Int) {
        guard let pane = tabManager.activeTab?.activePane?.paneSurface
        else { return }
        if steps == 0 {
            pane.resetFontSize()
        } else {
            pane.adjustFontSize(steps: steps)
        }
        persistSession()
    }

    func toggleCommandPalette() {
        if let palette = commandPalette, palette.isActive {
            palette.dismiss()
            return
        }
        ensureCommandPalette().present(
            commands: paletteCommands, savedTabs: savedTabs,
            actions: paletteActions(), bookmarks: bookmarkStore.load())
    }

    /// The menu bar's capabilities, mirrored as palette entries. Built
    /// fresh per presentation so state (current edge, login item) is
    /// live.
    func paletteActions() -> [PaletteAction] {
        var actions: [PaletteAction] = []
        actions.append(PaletteAction(
            name: "Hide Terminal",
            detail: "slide the panel away — the hotkey brings it back",
            run: { [weak self] in self?.togglePanel() }))
        actions.append(PaletteAction(
            name: "New Browser Tab",
            detail: "open a browser tab (cmd+shift+t)",
            run: { [weak self] in self?.newBrowserTab(url: nil) }))
        // **Desktop only, deliberately.** This is not added to
        // `AppControlFacade.paletteEntries()`, the allowlist a *remote*
        // client may run. A remote client is a different trust domain from
        // someone sitting at this Mac, and this action makes this Mac dial a
        // third machine using a Keychain credential the caller can neither
        // see nor supply — which is precisely the class of thing that list is
        // short for. Quit, Hide Panel and Edit Config are off it for the same
        // reason.
        actions.append(PaletteAction(
            name: "Add Remote Tab",
            detail: "mirror a tab from another QuikTerm",
            run: { [weak self] in self?.addRemoteTab() }))
        for edge in Edge.allCases {
            let current = edge == config.edge ? " ✓" : ""
            actions.append(PaletteAction(
                name: "Slide-In Edge: \(edge.rawValue.capitalized)\(current)",
                detail: "slide the terminal in from the \(edge.rawValue) edge",
                run: { [weak self] in self?.setEdge(edge) }))
        }
        for entry in screenChoiceEntries() {
            let current = entry.value == config.screen.configValue ? " ✓" : ""
            let detail: String
            switch entry.value {
            case ScreenChoice.main.configValue:
                detail = "put the terminal on the primary display"
            case ScreenChoice.mouse.configValue:
                detail = "put the terminal on whichever display has the pointer"
            default:
                detail = "put the terminal on \(entry.title)"
            }
            actions.append(PaletteAction(
                name: "Display: \(entry.title)\(current)",
                detail: detail,
                run: { [weak self] in
                    guard let choice = ScreenChoice(configValue: entry.value) else { return }
                    self?.setScreen(choice)
                }))
        }
        actions.append(PaletteAction(
            name: "Always on Top: \(config.alwaysOnTop ? "On" : "Off")",
            detail: config.alwaysOnTop
                ? "panel floats above every window — pick to turn off"
                : "panel is a normal window — pick to turn on",
            run: { [weak self] in self?.toggleAlwaysOnTop() }))
        actions.append(PaletteAction(
            name: "Show in Dock: \(config.showInDock ? "On" : "Off")",
            detail: config.showInDock
                ? "in the Dock and cmd+tab — pick to hide"
                : "menu-bar only — pick to add Dock icon and cmd+tab entry",
            run: { [weak self] in self?.toggleShowInDock() }))
        actions.append(PaletteAction(
            name: "Edit Config",
            detail: (QuikConfig.defaultURL.path as NSString)
                .abbreviatingWithTildeInPath,
            run: { [weak self] in self?.editConfig() }))
        if config.remote.enabled {
            // Gated exactly as the menu item is: present iff remote is on.
            actions.append(PaletteAction(
                name: "Copy Remote URL",
                detail: "copy this machine's remote address to the clipboard",
                run: { [weak self] in self?.copyRemoteURL() }))
        }
        actions.append(PaletteAction(
            name: "Install CLI",
            detail: "symlink the quikterm command into /usr/local/bin",
            run: { [weak self] in self?.installCLI() }))
        actions.append(PaletteAction(
            name: "Edit Ghostty Config",
            detail: (QuikConfig.ghosttyConfigURL().path as NSString)
                .abbreviatingWithTildeInPath,
            run: { [weak self] in self?.editGhosttyConfig() }))
        actions.append(PaletteAction(
            name: "Reload Config",
            detail: "re-read config.toml and apply it",
            run: { [weak self] in self?.reloadConfig() }))
        let loginOn = SMAppService.mainApp.status == .enabled
        actions.append(PaletteAction(
            name: "Launch at Login: \(loginOn ? "On" : "Off")",
            detail: "toggle starting QuikTerm when you log in",
            run: { [weak self] in self?.toggleLaunchAtLogin() }))
        actions.append(PaletteAction(
            name: "Confirm Before Quit: \(config.confirmQuit ? "On" : "Off")",
            detail: config.confirmQuit
                ? "cmd+q asks first — pick to quit without asking"
                : "cmd+q quits immediately — pick to ask first",
            run: { [weak self] in self?.toggleConfirmQuit() }))
        actions.append(PaletteAction(
            name: "Help",
            detail: "all shortcuts and features (cmd+h)",
            run: { [weak self] in self?.toggleHelp() }))
        actions.append(PaletteAction(
            name: "Quit QuikTerm",
            detail: config.confirmQuit
                ? "asks for confirmation first"
                : "quits immediately (confirm_quit = false)",
            run: { NSApp.terminate(nil) }))
        return actions
    }

    func ensureCommandPalette() -> CommandPaletteView {
        if let palette = commandPalette { return palette }
        let palette = CommandPaletteView()
        palette.frame = panelController.contentContainer.bounds
        palette.autoresizingMask = [.width, .height]
        panelController.contentContainer.addSubview(
            palette, positioned: .above, relativeTo: nil)
        palette.onRun = { [weak self] resolvedCommand in
            guard let pane = self?.tabManager.activeTab?.activePane?.paneSurface
            else { return }
            pane.run(command: resolvedCommand)
        }
        palette.onDismiss = { [weak self] in
            guard let self else { return }
            self.focusPane(self.tabManager.activeTab?.activePane)
        }
        palette.onCommandsChanged = { [weak self] commands in
            guard let self else { return }
            self.paletteCommands = commands
            self.commandStore.save(commands)
        }
        palette.onOpenTab = { [weak self] saved in
            self?.openSavedTab(saved)
        }
        palette.onSaveTab = { [weak self] name in
            self?.saveActiveTab(named: name)
        }
        palette.onOpenBookmark = { [weak self] mark in
            guard let self, let url = URL(string: mark.url) else { return }
            self.navigateOrOpenBookmark(url)
        }
        palette.currentTabName = { [weak self] in
            self?.tabManager.activeTab?.displayTitle
        }
        palette.onSavedTabsChanged = { [weak self] tabs in
            guard let self else { return }
            self.savedTabs = tabs
            self.savedTabStore.save(tabs)
        }
        commandPalette = palette
        return palette
    }

    /// Builds a tab from a persisted split layout, replaying each leaf's
    /// foreground command and zoom (shared by session restore and saved
    /// tabs).
    @discardableResult
    func openTab(from layout: PaneLayoutSession) -> Tab {
        let tab = tabManager.newTab(
            layout: layout.mapCwd { SessionStore.validatedCwd($0) })
        let commands = layout.leafCommands
        let zooms = layout.leafZooms
        let titles = layout.leafTitles
        let colors = layout.leafColors
        for (i, pane) in tab.panes.enumerated() {
            if let container = pane as? PaneContainer {
                if i < titles.count { container.customTitle = titles[i] }
                if i < colors.count { container.color = colors[i].flatMap(TabColor.init(rawValue:)) }
            }
            guard let surfaceView = pane.paneSurface else { continue }
            if i < commands.count, let command = commands[i] {
                surfaceView.runWhenReady(command)
            }
            if i < zooms.count {
                surfaceView.adjustFontSize(steps: zooms[i])
            }
        }
        return tab
    }

    /// Opens a new browser tab, optionally navigating it to `url`. Used for
    /// restoring a persisted browser tab, cmd+shift+t, the "New Browser Tab"
    /// menu item, and opening a bookmark when no browser tab is active.
    @discardableResult
    func newBrowserTab(url: URL?) -> Tab {
        let pane = BrowserPaneView(
            tokens: peerTokens,
            // Every navigation the pane makes -- typed, restored, bookmarked,
            // clicked -- is checked against our own remote address here, so
            // there is one wiring point rather than a guard per caller.
            isOwnRemote: { [weak self] url in self?.isOwnRemoteURL(url) ?? false })
        let tab = tabManager.newTab(pane: pane, cwd: nil)
        tab.title = "Browser"
        pane.onTitleChange = { [weak self, weak tab] title in
            guard let tab else { return }
            let new = (title?.isEmpty == false) ? title! : "Browser"
            // `refreshTabBar` tears down and rebuilds every tab item and its
            // Auto Layout, and a page is free to animate `document.title`
            // (unread counts, timers, spinners) as fast as it likes. The KVO
            // fires per assignment, not per distinct value, so the guard is
            // what keeps that off the tab bar.
            guard new != tab.title else { return }
            tab.title = new
            self?.refreshTabBar()
        }
        pane.onURLChange = { [weak self] _ in self?.browserURLPersist.fire() }
        pane.onBookmarkRequested = { [weak self] url, suggested in
            self?.presentBookmarkSheet(url: url, suggestedName: suggested)
        }
        pane.onShowBookmarks = { [weak self] in self?.showBookmarksMenu() }
        if let url {
            pane.load(url)
        } else {
            // A fresh browser tab with nothing to show belongs in the URL bar,
            // the way every browser opens a new tab. With a URL supplied
            // (restore, a bookmark, the CLI) the web view keeps focus, which
            // is what `tabsDidChange` has already given it.
            pane.focusURLBar()
        }
        refreshTabBar()
        return tab
    }

    /// Adding a bookmark: a sheet pre-filled with the page title, and an
    /// explicit line when a peer token was moved to the keychain so the
    /// stripping is never silent -- the URL bar itself already never shows
    /// a token (see `BrowserPaneView.observeWebView`), but a token silently
    /// dropped here without a word would be surprising in its own way.
    func presentBookmarkSheet(url: URL, suggestedName: String?) {
        let (bare, token) = PeerTokenURL.split(url)
        let alert = NSAlert()
        alert.messageText = "Add Bookmark"
        alert.informativeText = token == nil
            ? bare.absoluteString
            : "\(bare.absoluteString)\n\nThis QuikTerm's access token was saved to your keychain and left out of the bookmark."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = suggestedName ?? bare.host ?? bare.absoluteString
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        // Nothing is written until Add is clicked -- the keychain write used
        // to happen before the modal, so Cancel still stored the token.
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let token {
            peerTokens.setToken(token, for: PeerTokenURL.origin(of: bare))
        }
        addBookmark(named: field.stringValue, url: bare)
    }

    /// Adds a bookmark, replacing any existing one for the same URL -- the
    /// same upsert convention as `saveActiveTab`'s replace-by-name, so
    /// bookmarking the page you are already on renames it instead of leaving
    /// two identical rows in the menu and the palette.
    func addBookmark(named name: String, url: URL) {
        var marks = bookmarkStore.load()
        let mark = Bookmark(name: name, url: url.absoluteString)
        if let i = marks.firstIndex(where: { $0.url == mark.url }) {
            marks[i] = mark
        } else {
            marks.append(mark)
        }
        bookmarkStore.save(marks)
    }

    /// The bookmarks (book icon) button: a plain menu, navigating on click.
    /// Deletion is not implemented in v1 -- see `openBookmark`.
    func showBookmarksMenu() {
        let menu = NSMenu()
        for mark in bookmarkStore.load() {
            let item = NSMenuItem(title: mark.name, action: #selector(openBookmark(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = mark.url
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            menu.addItem(NSMenuItem(title: "No bookmarks yet", action: nil, keyEquivalent: ""))
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// Navigates the active browser pane if there is one, else opens a new
    /// browser tab -- shared by the book-icon menu and the palette's bookmark
    /// rows. Opening is the only thing either offers: removing a bookmark is
    /// not implemented in v1, so today it means editing bookmarks.json.
    @objc func openBookmark(_ sender: NSMenuItem) {
        guard let string = sender.representedObject as? String,
              let url = URL(string: string) else { return }
        navigateOrOpenBookmark(url)
    }

    func navigateOrOpenBookmark(_ url: URL) {
        if let browser = activeBrowser {
            browser.load(url)
        } else {
            newBrowserTab(url: url)
        }
    }

    /// Snapshots the active tab (splits, directories, running commands,
    /// zooms) under `name`, replacing a saved tab with the same name.
    /// The tab shows the name from now on.
    ///
    /// **Never a mirrored tab**, for two independent reasons:
    ///
    /// * `customName` WINS over `Tab.title` in `displayTitle`, and the mirror
    ///   only ever writes `title`. So the name would mask the peer's own
    ///   title *permanently* — not until the next push, like every other
    ///   local write this task routes, but for good.
    /// * `snapshotSavedTab` records mirrored panes as local cwd leaves and
    ///   `SavedTab` has no field able to mark one as a mirror, so reopening
    ///   the saved tab hands the user LOCAL shells where they expected their
    ///   peer's — commands typed at what looks like the peer's prompt would
    ///   run here.
    ///
    /// The same shape of reason `AppControlFacade.saveCurrentTab` already
    /// refuses a browser tab: the format cannot represent it. Guarded here,
    /// at the single write, so the keyboard, the palette form and the facade
    /// cannot diverge — which is exactly what they had done.
    func saveActiveTab(named name: String) {
        guard let tab = tabManager.activeTab, !tab.isMirrored else { return }
        let saved = snapshotSavedTab(tab, named: name)
        if let i = savedTabs.firstIndex(where: { $0.name == name }) {
            savedTabs[i] = saved
        } else {
            savedTabs.append(saved)
        }
        savedTabStore.save(savedTabs)
        tab.customName = name
        refreshTabBar()
        persistSession()
    }

    /// One tab as a `SavedTab`, browser or terminal.
    ///
    /// The browser branch mirrors `snapshotSession` exactly: `layout` stays
    /// required in the file format, so a browser tab records a `$HOME` leaf and
    /// is recognised by `browserURL` instead -- and that URL is the empty
    /// string, never nil, because a never-navigated tab must still come back as
    /// a browser rather than as a terminal at `$HOME`.
    ///
    /// `currentURL`, never `webView.url`: it is token-stripped, and a peer's
    /// auth token belongs in the keychain, not in `saved-tabs.json`.
    func snapshotSavedTab(_ tab: Tab, named name: String) -> SavedTab {
        if tab.isBrowser, let browser = tab.panes.first?.paneBrowser {
            return SavedTab(
                name: name,
                layout: .leaf(cwd: NSHomeDirectory(), command: nil, zoom: nil,
                              title: nil, color: nil),
                color: tab.color?.rawValue,
                browserURL: browser.currentURL?.absoluteString ?? "")
        }
        let layout = tab.layoutSnapshot(
            cwdFor: { $0.paneSurface?.currentPwd ?? tab.lastCwd },
            commandFor: { $0.paneSurface?.foregroundCommand },
            zoomFor: { $0.paneSurface?.zoomSteps ?? 0 },
            titleFor: { ($0 as? PaneContainer)?.customTitle },
            colorFor: { ($0 as? PaneContainer)?.color?.rawValue })
        return SavedTab(name: name, layout: layout, color: tab.color?.rawValue)
    }

    /// cmd+ctrl+arrow. A divider is a divider however it is moved: on a
    /// mirrored tab this names the SAME split a local resize would have
    /// moved (`Tab.splitForResize`) and asks the peer to put it there,
    /// rather than calling `setPosition` on a tree the peer alone writes.
    ///
    /// Left local, this was the drag path's bug with no drag: the divider
    /// moved, no message went out, and the local tree quietly disagreed with
    /// the peer until some unrelated push repainted it.
    ///
    /// **Repeats.** The divider does not move here, so a second press within
    /// the round trip computes from the same base and re-sends the same
    /// target. Harmless — the peer applies it once and its push moves the
    /// base — and it is the price of the one-writer rule, not a defect of it.
    func resizeActiveDivider(_ direction: PaneDirection) {
        guard let tab = tabManager.activeTab else { return }
        guard let host = tab.mirror else {
            tab.resizeActivePane(direction, by: Self.dividerKeyStep)
            return
        }
        guard let split = tab.splitForResize(direction), split.totalExtent > 0
        else { return }
        let target = split.dividerPosition
            + Tab.resizeDelta(direction, by: Self.dividerKeyStep)
        host.requestRatio(split: split, ratio: Double(target / split.totalExtent))
    }

    /// cmd+ctrl+=. On a mirrored tab this becomes one `set-ratio` per
    /// divider the wire can name — see `RemoteTabHost.requestEqualSplits`
    /// for why several messages rather than a refusal.
    func equalizeSplits() {
        guard let tab = tabManager.activeTab else { return }
        guard let host = tab.mirror else {
            tab.equalizeSplits()
            return
        }
        host.requestEqualSplits()
    }

    /// cmd+w. Two different acts wear the same chord on a mirrored tab, and
    /// they must not be confused:
    ///
    /// * one pane of several — the user pointed at that pane and asked for it
    ///   to go, so the peer is asked to close it (`close-tab` with a pane id)
    ///   and the pane leaves when the peer's push says it has;
    /// * the last pane — that is not a pane close at all, it is the user
    ///   closing their VIEW of the peer's tab. `TabManager.closeTab` runs
    ///   `mirror.close()`, which detaches every stream and sends no
    ///   `close-tab`, because the shell behind it is running on someone
    ///   else's machine and is not this Mac's to end.
    func closeActivePaneOrTab() {
        guard let tab = tabManager.activeTab, let host = tab.mirror else {
            tabManager.closeActivePaneOrTab()
            return
        }
        guard tab.panes.count > 1, let pane = tab.activePane else {
            tabManager.closeActiveTab()
            return
        }
        // No fall-through if the host does not know the pane: collapsing a
        // split the peer alone writes would diverge until the next push.
        host.requestClose(pane: pane)
    }

    /// Prompts for a pane's custom title; blank clears it back to the
    /// working-directory default.
    func renamePane(_ container: PaneContainer) {
        let alert = NSAlert()
        alert.messageText = "Rename Pane"
        alert.informativeText = "Leave blank to use the working directory."
        alert.addButton(withTitle: "Set")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = container.customTitle ?? ""
        alert.accessoryView = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        applyPaneRename(container, name: name.isEmpty ? nil : name)
    }

    /// The rename itself, once a name is in hand. Separate from the prompt
    /// because the prompt is a modal `NSAlert` that no test can drive, and
    /// this is where the mirrored fork lives: a mirrored pane's title is the
    /// peer's, so it is sent and waited for rather than written here.
    func applyPaneRename(_ container: PaneContainer, name: String?) {
        if let host = tabManager.tab(for: container)?.mirror {
            // Claimed either way, for the same reason as the colour route.
            host.requestRename(pane: container, name: name)
            return
        }
        container.customTitle = name
        persistSession()
    }

    /// cmd+h: overlay listing every shortcut and feature.
    @objc func toggleHelp() {
        if let help = helpView, help.isActive {
            help.dismiss()
            return
        }
        // Reachable from the menu bar while the panel is hidden.
        if !panelController.isShown { panelController.show() }
        if helpView == nil {
            let help = HelpView()
            help.frame = panelController.contentContainer.bounds
            help.autoresizingMask = [.width, .height]
            panelController.contentContainer.addSubview(
                help, positioned: .above, relativeTo: nil)
            help.onDismiss = { [weak self] in
                guard let self else { return }
                self.focusPane(self.tabManager.activeTab?.activePane)
            }
            helpView = help
        }
        helpView?.present(config: config)
    }

    /// cmd+shift+f: Finder-like list rooted at the focused pane's cwd.
    ///
    /// **On a mirrored tab that is the PEER's filesystem, not this Mac's.**
    /// The pane the user is looking at is a shell on another machine; a
    /// browser rooted here would list a machine they are not working on, and
    /// `cd`-ing from it could not reach the shell they can see. The peer's
    /// cwd is already known — `currentPwd` on a mirrored pane comes from the
    /// peer shell's OSC 7 (the same fact `AppControlFacade.defaultListingPath`
    /// documents from the other side) — so the first `fs-list` names it
    /// rather than making the peer guess from its own focus, which is very
    /// likely a different tab.
    ///
    /// Nothing here changes what a REMOTE CLIENT of this Mac gets from
    /// `fs-list`: that path is `RemoteBroker` → `AppControlFacade`, which
    /// this does not touch and must not.
    func toggleFileBrowser() {
        if let browser = fileBrowser, browser.isActive {
            browser.dismiss()
            return
        }
        guard let tab = tabManager.activeTab else { return }
        if let mirror = tab.mirror {
            // Two sources for one fact, in freshness order: the live shell's
            // OSC 7, then the peer's own `sessions` push. The second is not a
            // nicety — `currentPwd` is nil until that shell reaches a prompt,
            // so a mirror opened a moment ago has only the push — and falling
            // through to nil is materially worse than it looks: `fs-list`
            // names no tab, so the peer answers about *its own* focused tab
            // and every mirror of that peer is shown the same directory.
            // See `RemoteTabHost.peerCwd(forPane:)`.
            let pane = tab.activePane
            let cwd = pane?.paneSurface?.currentPwd
                ?? pane.flatMap { mirror.peerCwd(forPane: $0) }
            ensureFileBrowser().present(remote: mirror, path: cwd)
            return
        }
        let cwd = tab.activePane?.paneSurface?.currentPwd
            ?? tab.lastCwd
        ensureFileBrowser().present(
            root: URL(fileURLWithPath: SessionStore.validatedCwd(cwd)))
    }

    func ensureFileBrowser() -> FileBrowserView {
        if let browser = fileBrowser { return browser }
        let browser = FileBrowserView()
        browser.frame = panelController.contentContainer.bounds
        browser.autoresizingMask = [.width, .height]
        panelController.contentContainer.addSubview(
            browser, positioned: .above, relativeTo: nil)
        // **Both of these are the LOCAL half of the browser, and both check
        // it.** `FileBrowserView` never routes a peer's row through them —
        // remote rows `cd` over the wire and remote files are refused
        // outright — so these guards are unreachable today, and they are here
        // because of what they would cost if they were not: this Mac's opener
        // handed a peer's path opens whatever *this* machine has at that path
        // (`/Users/me/notes.md` exists on both), and the user edits the wrong
        // file believing they opened the peer's. One condition each, checked
        // where the damage would be done rather than trusted to a sibling
        // file staying exactly as it is today.
        browser.onOpenFile = { [weak self] url in
            guard let self, self.tabManager.activeTab?.isMirrored != true else { return }
            self.openExternally(url)
        }
        // The peer's file, already fetched to a temp copy **on this Mac**.
        // Deliberately NOT routed through `onOpenFile` above, and that guard
        // deliberately not loosened to admit it: the two carry different
        // things. That one carries a path the browser is showing, which for a
        // mirror is the peer's and must never reach this Mac's opener; this
        // one carries a local file whose bytes came from the peer, which is
        // exactly what the opener is for.
        //
        // `openExternally` honours `[open_with]`, and that is the intended
        // behaviour: the mapping is keyed on the file's *extension* — what
        // kind of file it is — and a fetched `.md` is as much a markdown file
        // as a local one. Where it came from is not something the user's
        // editor choice was ever about.
        browser.onOpenFetchedFile = { [weak self] url in
            self?.openExternally(url)
        }
        browser.onChangeDirectory = { [weak self] url in
            guard let self, self.tabManager.activeTab?.isMirrored != true,
                  let pane = self.tabManager.activeTab?.activePane?.paneSurface
            else { return }
            // cd only works at a prompt; don't type into vim/htop.
            guard pane.foregroundCommand == nil else {
                NSSound.beep()
                return
            }
            pane.run(command: "cd " + ForegroundCommand.quoted(url.path))
        }
        browser.onDismiss = { [weak self] in
            guard let self else { return }
            self.focusPane(self.tabManager.activeTab?.activePane)
        }
        fileBrowser = browser
        return browser
    }

    /// cmd+shift+s: open the palette directly on the Save Tab As form.
    ///
    /// Never for a mirrored tab — see `saveActiveTab`. Refused *here* rather
    /// than only at the write so the user is not offered a form that would
    /// silently do nothing; the write guards too, because the palette's form
    /// is not the only way in.
    func promptSaveTabAs() {
        if tabManager.activeTab?.isMirrored == true {
            NSLog("QuikTerm peer: a tab mirroring a peer QuikTerm cannot be saved "
                  + "— the saved format has no way to record a mirror, and the name "
                  + "would mask the peer's own title")
            return
        }
        let palette = ensureCommandPalette()
        if !palette.isActive {
            palette.present(commands: paletteCommands, savedTabs: savedTabs,
                            actions: paletteActions(), bookmarks: bookmarkStore.load())
        }
        palette.beginSaveTab(existing: nil)
    }

    func openSavedTab(_ saved: SavedTab) {
        // Already open (a tab carries this saved name)? Jump to it
        // instead of spawning a duplicate.
        if let existing = tabManager.tabs.firstIndex(
            where: { $0.customName == saved.name }) {
            tabManager.select(index: existing)
            return
        }
        // The same browser-or-terminal decision `restoreTab` makes, and for the
        // same reason: the *presence* of `browserURL` is what says this was a
        // browser tab, because `URL(string: "")` is non-nil on recent
        // Foundation and leaning on the optional would restore a
        // never-navigated one as a terminal at $HOME.
        //
        // A URL that points at our own remote is refused inside
        // `BrowserPaneView.load` -- the tab still opens, showing why.
        let tab: Tab
        if let string = saved.browserURL {
            tab = newBrowserTab(url: string.isEmpty ? nil : URL(string: string))
        } else {
            tab = openTab(from: saved.layout)
        }
        tab.customName = saved.name
        tab.color = saved.color.flatMap(TabColor.init(rawValue:))
        refreshTabBar()
        persistSession()
    }

    /// The only production caller of `TabManager.splitActivePane` — the
    /// guard lives here, not at each chord site, so cmd+d, cmd+shift+d, and
    /// any future caller all get it for free. This is how a browser tab is
    /// kept to exactly one pane without duplicating the `paneBrowser` check
    /// everywhere splitting can be requested (the other route in,
    /// `AppControlFacade.split`, carries the same check).
    func splitAndFocus(sideBySide: Bool) {
        // Says what it means: refuse a *browser* pane. The equivalent
        // `paneSurface != nil` read the same way in production but described
        // the wrong thing.
        guard let active = tabManager.activeTab?.activePane,
              active.paneBrowser == nil else { return }
        // A mirrored tab's shape is the peer's to write. Ask, and stop —
        // `AppControlFacade.split` REFUSES a mirrored pane on purpose (Task
        // 13), so this is a second route TO the peer, not a way around that
        // guard. Unconditionally: even a pane the host does not recognise
        // (the placeholder before the first push) must not be split locally,
        // because the peer's next push would wipe whatever was spliced in.
        if let host = tabManager.activeTab?.mirror {
            host.requestSplit(pane: active, sideBySide: sideBySide)
            return
        }
        let pane = tabManager.splitActivePane(
            cwd: inheritableCwd, sideBySide: sideBySide)
        // Defer one runloop tick so the new surface is attached to the
        // window before it takes first responder and ghostty focus.
        DispatchQueue.main.async { [weak self] in self?.focusPane(pane) }
    }

    func focusPane(_ pane: NSView?) {
        // `panelController` is an implicitly-unwrapped optional that's always
        // set in production (a real window exists before any pane can be
        // focused); nil-check it anyway so a test harness without one (no
        // window, no real focus to give) no-ops instead of crashing on the
        // deferred call from `splitAndFocus`.
        guard let pane, let panelController else { return }
        tabManager.activeTab?.activePane = pane
        panelController.preferredFirstResponder = pane
        panelController.panel.makeFirstResponderIfNeeded(pane)
        // makeFirstResponder no-ops when AppKit already considers the pane
        // first responder, skipping becomeFirstResponder — re-assert the
        // ghostty-level focus so keyboard input actually lands there.
        for other in tabManager.activeTab?.panes ?? [] {
            guard let surfaceView = other.paneSurface,
                  let surface = surfaceView.surface else { continue }
            ghostty_surface_set_focus(surface, other === pane)
        }
    }

    func paneDidFocus(_ view: GhosttySurfaceView) {
        guard let tab = tabManager.tab(for: view) else { return }
        let pane = tab.panes.first { $0.paneSurface === view } ?? view
        tab.activePane = pane
        panelController.preferredFirstResponder = view
        aiMonitor?.clearAttention(for: view)
        // `tab.mirror == nil`: the other writer of `lastCwd`, guarded for the
        // reason spelled out at `surfacePwdChanged` — a mirrored pane's
        // `currentPwd` is the peer's, and nothing local may adopt it.
        if tab === tabManager.activeTab, tab.mirror == nil,
           let pwd = view.currentPwd, pwd != tab.lastCwd {
            tab.lastCwd = pwd
            refreshTabBar()
            persistSession()
        }
    }

    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let toggleItem = NSMenuItem(title: "Show/Hide Terminal",
                                    action: #selector(togglePanel), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let browserItem = NSMenuItem(title: "New Browser Tab",
                                     action: #selector(newBrowserTabMenuAction),
                                     keyEquivalent: "")
        browserItem.target = self
        menu.addItem(browserItem)

        let edgeMenu = NSMenu()
        for edge in Edge.allCases {
            let item = NSMenuItem(title: edge.rawValue.capitalized,
                                  action: #selector(pickEdge(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = edge.rawValue
            edgeMenu.addItem(item)
        }
        let edgeItem = NSMenuItem(title: "Slide-In Edge", action: nil, keyEquivalent: "")
        edgeItem.submenu = edgeMenu
        menu.addItem(edgeItem)

        let displayMenu = NSMenu()
        displayMenu.delegate = self
        screenMenu = displayMenu
        populateScreenMenu(displayMenu)
        let displayItem = NSMenuItem(title: "Display", action: nil, keyEquivalent: "")
        displayItem.submenu = displayMenu
        menu.addItem(displayItem)

        let onTopItem = NSMenuItem(title: "Always on Top",
                                   action: #selector(toggleAlwaysOnTop),
                                   keyEquivalent: "")
        onTopItem.target = self
        menu.addItem(onTopItem)

        let dockItem = NSMenuItem(title: "Show in Dock",
                                  action: #selector(toggleShowInDock),
                                  keyEquivalent: "")
        dockItem.target = self
        menu.addItem(dockItem)

        let confirmItem = NSMenuItem(title: "Confirm Before Quit",
                                     action: #selector(toggleConfirmQuit),
                                     keyEquivalent: "")
        confirmItem.target = self
        menu.addItem(confirmItem)

        let editItem = NSMenuItem(title: "Edit Config…",
                                  action: #selector(editConfig), keyEquivalent: "")
        editItem.target = self
        menu.addItem(editItem)

        if config.remote.enabled {
            let remoteItem = NSMenuItem(title: "Copy Remote URL",
                                        action: #selector(copyRemoteURL), keyEquivalent: "")
            remoteItem.target = self
            menu.addItem(remoteItem)
        }

        let installCLIItem = NSMenuItem(title: "Install CLI…",
                                        action: #selector(installCLI), keyEquivalent: "")
        installCLIItem.target = self
        menu.addItem(installCLIItem)

        let editGhosttyItem = NSMenuItem(title: "Edit Ghostty Config…",
                                         action: #selector(editGhosttyConfig),
                                         keyEquivalent: "")
        editGhosttyItem.target = self
        menu.addItem(editGhosttyItem)

        let reloadItem = NSMenuItem(title: "Reload Config",
                                    action: #selector(reloadConfig), keyEquivalent: "r")
        reloadItem.target = self
        menu.addItem(reloadItem)

        let loginItem = NSMenuItem(title: "Launch at Login",
                                   action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)

        let helpItem = NSMenuItem(title: "QuikTerm Help",
                                  action: #selector(toggleHelp), keyEquivalent: "")
        helpItem.target = self
        menu.addItem(helpItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit QuikTerm",
                                action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))
        return menu
    }

    @objc func newBrowserTabMenuAction() {
        newBrowserTab(url: nil)
    }

    @objc func togglePanel() {
        if !panelController.isShown, tabManager.isEmpty {
            tabManager.newTab(cwd: nil)
        }
        panelController.toggle()
    }

    @objc func pickEdge(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let edge = Edge(rawValue: raw) else { return }
        setEdge(edge)
    }

    func setEdge(_ edge: Edge) {
        config.edge = edge
        applyConfig()
        writeConfigBack()
    }

    /// The Display submenu and the command palette index the same list, so
    /// the two cannot drift apart. Rebuilt on each call, so a monitor plugged
    /// in after launch appears in both.
    ///
    /// `isMode` marks the dynamic choices (main, follow-mouse) as against
    /// physical displays; the menu puts its separator on that boundary.
    func screenChoiceEntries() -> [(title: String, value: String, isMode: Bool)] {
        var entries: [(title: String, value: String, isMode: Bool)] = [
            ("Main Display", ScreenChoice.main.configValue, true),
            ("Follow Mouse", ScreenChoice.mouse.configValue, true),
        ]
        // Two identical monitors report the same localizedName; the name then
        // resolves to whichever comes first. Documented in the README.
        entries += NSScreen.screens.map { ($0.localizedName, $0.localizedName, false) }
        // A configured display that is not attached still has to be listed,
        // or the menu shows nothing checked and the most natural click --
        // "Main Display" -- silently overwrites the user's choice in
        // config.toml with no way back.
        if case .named(let name) = config.screen,
           !entries.contains(where: { $0.value == name }) {
            entries.append(("\(name) (not connected)", name, false))
        }
        return entries
    }

    /// Rebuilt on every open rather than once at launch, so a monitor plugged
    /// in after startup appears without a config reload.
    func populateScreenMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        var previousWasMode = false
        for (i, entry) in screenChoiceEntries().enumerated() {
            if i > 0, previousWasMode, !entry.isMode { menu.addItem(.separator()) }
            previousWasMode = entry.isMode
            let item = NSMenuItem(title: entry.title,
                                  action: #selector(pickScreen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.value
            menu.addItem(item)
        }
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === screenMenu else { return }
        populateScreenMenu(menu)
    }

    @objc func pickScreen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let choice = ScreenChoice(configValue: raw) else { return }
        setScreen(choice)
    }

    func setScreen(_ choice: ScreenChoice) {
        config.screen = choice
        applyConfig()
        writeConfigBack()
    }

    @objc func toggleAlwaysOnTop() {
        config.alwaysOnTop.toggle()
        applyConfig()
        writeConfigBack()
    }

    @objc func toggleShowInDock() {
        config.showInDock.toggle()
        applyConfig()
        writeConfigBack()
    }

    @objc func toggleConfirmQuit() {
        config.confirmQuit.toggle()
        writeConfigBack()
    }

    @objc func reloadConfig() {
        let loaded = QuikConfig.load(from: QuikConfig.defaultURL)
        config = loaded.config
        configError = loaded.error
        applyConfig()
        startRemoteServerIfEnabled()
    }

    /// Opens QuikTerm's config in the user's default editor, seeding it
    /// with the current settings when it doesn't exist yet.
    @objc func editConfig() {
        let url = QuikConfig.defaultURL
        if !FileManager.default.fileExists(atPath: url.path) {
            writeConfigBack()
        }
        openInEditor(url)
    }

    @objc func editGhosttyConfig() {
        openInEditor(QuikConfig.ghosttyConfigURL())
    }

    /// Copies a ready-to-paste `http://bind:port/#token` URL to the
    /// clipboard — the `#token` fragment never leaves the browser (it's
    /// not sent over the wire in a request line or Referer), so pasting
    /// this URL into a browser address bar authenticates without the user
    /// having to type or see the raw token.
    @objc func copyRemoteURL() {
        // Ask the running server for the token it verifies. Falling back to
        // a *read* of the file — never `RemoteAuth.token()`, which mints and
        // writes when the read fails — keeps a menu click from rotating the
        // credential and silently unpairing every device.
        guard let token = (try? remoteAuth?.token())
                ?? RemoteAuth.existingToken(at: QuikPaths.remoteToken())
        else { return }
        // Prefer a tailscale serve proxy when one fronts our port: with serve
        // in play the bind is loopback on purpose, so copying the bind would
        // hand over the one address no other device can reach.
        let serveBase = RemotePublicURL.detectServeBase(port: config.remote.port)
        let url = RemotePublicURL.url(serveBase: serveBase,
                                      bind: config.remote.bind,
                                      port: config.remote.port,
                                      token: token)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }

    /// A `host` fit to concatenate with `":port"`. An IPv6 literal (a
    /// Tailscale bind is `fd7a:...`) must be bracketed or the result is not
    /// a URL at all — the same rule `RemoteServer`'s Origin check applies
    /// when it reconstructs the expected origin.
    static func hostForURL(_ bind: String) -> String {
        bind.contains(":") ? "[\(bind)]" : bind
    }

    /// Symlinks the bundled CLI into /usr/local/bin as `quikterm`. Never
    /// escalates privileges itself — if the directory isn't writable
    /// (no admin rights), hand the user the sudo command instead.
    ///
    /// The bundle stores the binary as "QuikTermCLI", not lowercase
    /// "quikterm": the default case-insensitive/case-preserving APFS
    /// volume treats "QuikTerm" and "quikterm" as the same directory
    /// entry, so a lowercase copy in Contents/MacOS would silently
    /// clobber the GUI executable (see Makefile).
    @objc func installCLI() {
        let source = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/QuikTermCLI").path
        let dest = "/usr/local/bin/quikterm"
        let fm = FileManager.default
        try? fm.removeItem(atPath: dest)
        if (try? fm.createSymbolicLink(atPath: dest, withDestinationPath: source)) != nil {
            let alert = NSAlert()
            alert.messageText = "quikterm installed"
            alert.informativeText = "Symlinked \(dest) → the app bundle."
            alert.runModal()
        } else {
            // /usr/local/bin isn't always user-writable; hand over the command.
            let alert = NSAlert()
            alert.messageText = "Couldn't write \(dest)"
            alert.informativeText = "Run this in a terminal:\n\nsudo ln -sf \"\(source)\" \(dest)"
            alert.runModal()
        }
    }

    /// Opens a config file in an editor; extensionless files (like
    /// Ghostty's config) fall back to TextEdit. Creates the file first
    /// so the editor isn't opened on nothing.
    func openInEditor(_ url: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: Data())
        }
        openExternally(
            url, fallbackApp: URL(fileURLWithPath: "/System/Applications/TextEdit.app"))
    }

    /// Test seam: when set, replaces the real opener below. Nil in
    /// production, so production behaviour is untouched — it exists because
    /// `openExternally`'s callers otherwise reach `NSWorkspace`, which a test
    /// must never do on the machine actually running the suite (see the
    /// guards this backs in `wirePaneCallbacks` and `surfaceOpenURL`).
    var openExternallyOverride: ((URL) -> Void)?

    /// Opens a URL/document in the user's `[open_with]` override, else
    /// its default app, handing keyboard focus over. An always-on-top
    /// panel would cover the target, so it's hidden first; a
    /// normal-level panel stays put and the app opens above it.
    func openExternally(_ url: URL, fallbackApp: URL? = nil) {
        if let openExternallyOverride {
            openExternallyOverride(url)
            return
        }
        if panelController.isShown, config.alwaysOnTop {
            panelController.hide()
        }
        let appURL = AppOpener.overrideApp(for: url, openWith: config.openWith)
            ?? NSWorkspace.shared.urlForApplication(toOpen: url)
            ?? fallbackApp
        guard let appURL else {
            NSWorkspace.shared.open(url)
            return
        }
        // Cooperative activation (macOS 14): an already-running app
        // only comes frontmost if the active app — us — yields to it.
        if let bundleID = Bundle(url: appURL)?.bundleIdentifier {
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: bundleID)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: appURL,
                                configuration: configuration) { app, _ in
            DispatchQueue.main.async {
                app?.activate(options: [.activateAllWindows])
            }
        }
    }

    func applyConfig() {
        panelController.apply(config: config)
        aiMonitor?.aiNames = Set(config.aiCLIs)
        NSApp.setActivationPolicy(config.showInDock ? .regular : .accessory)
        // The Dock tile is rebuilt on the accessory→regular switch;
        // re-assert our icon so it never shows the generic one.
        if config.showInDock {
            NSApp.applicationIconImage = AppIcon.dockIcon()
        }
        contentView.placement = TabBarPlacement.resolve(edge: config.edge)
        contentView.slideEdge = config.edge
        contentView.needsLayout = true
        hotkeyManager.unregister()
        if let spec = HotkeySpec.parse(config.hotkey) {
            if !hotkeyManager.register(spec) {
                NSLog("QuikTerm: could not register hotkey \"\(config.hotkey)\" (in use by another app?)")
            }
        } else {
            NSLog("QuikTerm: could not parse hotkey \"\(config.hotkey)\"")
        }
        updateStatusIcon()
        // Rebuilds the whole menu (cheap — a dozen NSMenuItems) so
        // "Copy Remote URL" appears/disappears the moment `remote.enabled`
        // changes via "Reload Config", with no relaunch needed. Checkmark
        // state (edge/always-on-top/etc.) isn't baked into the built items
        // anyway — `validateMenuItem` re-derives it from `config` every
        // time the menu opens — so rebuilding here loses nothing.
        statusItem.menu = buildMenu()
    }

    /// Rewrites the config file from current state. Comments are not
    /// preserved (documented in README).
    func writeConfigBack() {
        let url = QuikConfig.defaultURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? config.tomlString().write(to: url, atomically: true, encoding: .utf8)
    }

    func updateStatusIcon() {
        statusItem.button?.image = configError == nil
            ? AppIcon.menuBarIcon()
            : NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                      accessibilityDescription: "QuikTerm config error")
        statusItem.button?.toolTip = configError ?? "QuikTerm"
    }

    @objc func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("QuikTerm: launch-at-login toggle failed: \(error)")
        }
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(pickEdge(_:)) {
            menuItem.state =
                (menuItem.representedObject as? String) == config.edge.rawValue
                ? .on : .off
        }
        if menuItem.action == #selector(pickScreen(_:)) {
            menuItem.state =
                (menuItem.representedObject as? String) == config.screen.configValue
                ? .on : .off
        }
        if menuItem.action == #selector(toggleLaunchAtLogin) {
            menuItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        }
        if menuItem.action == #selector(toggleAlwaysOnTop) {
            menuItem.state = config.alwaysOnTop ? .on : .off
        }
        if menuItem.action == #selector(toggleShowInDock) {
            menuItem.state = config.showInDock ? .on : .off
        }
        if menuItem.action == #selector(toggleConfirmQuit) {
            menuItem.state = config.confirmQuit ? .on : .off
        }
        return true
    }

    /// Dock icon clicked (only possible with show_in_dock).
    public func applicationShouldHandleReopen(
        _ sender: NSApplication, hasVisibleWindows flag: Bool
    ) -> Bool {
        if !panelController.isShown { panelController.show() }
        return false
    }

    /// cmd+tab to QuikTerm (or Dock activation) should reveal the
    /// terminal; no-op when the panel is already up or we activated
    /// ourselves while showing it.
    public func applicationDidBecomeActive(_ notification: Notification) {
        guard config.showInDock, !panelController.isShown else { return }
        panelController.show()
    }

    /// Edits to a peer's files that no mirrored tab has managed to deliver.
    var unpushedPeerEditCount: Int {
        tabManager.tabs.reduce(0) { $0 + ($1.mirror?.unpushedEditCount ?? 0) }
    }

    /// What the quit alert says, as a pure function so what the user reads is
    /// testable without a window.
    ///
    /// **The unsaved-edit warning outranks `confirm_quit`.** That preference is
    /// about "do not ask me every time"; this is about work that is about to
    /// stop having anything that could deliver it, which is the case macOS
    /// warns about for an unsaved document too. Nil means "nothing worth
    /// stopping for".
    static func quitWarning(unpushedPeerEdits: Int, confirmQuit: Bool) -> String? {
        guard unpushedPeerEdits > 0 else {
            return confirmQuit ? "All terminal sessions will be closed." : nil
        }
        let plural = unpushedPeerEdits == 1 ? "edit has" : "edits have"
        return "\(unpushedPeerEdits) \(plural) not reached the Mac they came from. "
            + "Quitting copies them to \(QuikPaths.rescuedPeerEdits().path), "
            + "but nothing will push them for you."
    }

    public func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        guard let warning = Self.quitWarning(unpushedPeerEdits: unpushedPeerEditCount,
                                             confirmQuit: config.confirmQuit)
        else { return .terminateNow }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Quit QuikTerm?"
        alert.informativeText = warning
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
            ? .terminateNow : .terminateCancel
    }

    public func applicationWillTerminate(_ notification: Notification) {
        sessionStore.saveNow(snapshotSession(captureCommands: true))
        // AFTER the snapshot, so nothing here can change what is restored.
        //
        // Closing every mirror is what runs the write-back sweep: an edit that
        // never reached its peer is copied somewhere the user owns, and one
        // that did is swept up with its temp directory. A notification would be
        // useless at this point — the app is going away and there is nobody to
        // show it to — so this is the *durable* half of the promise and the
        // alert in `applicationShouldTerminate` is the half the user reads.
        for tab in tabManager.tabs { tab.mirror?.close() }
        // And then get those detaches OUT. `close()` above only hands them to
        // each peer client's queue, which hands them to `NWConnection`, which
        // completes them later still — and this method returning is the end of
        // the process. Without the flush the peer holds every stream, and the
        // shell behind it, until its TCP connection dies of a keepalive tens of
        // seconds from now. Bounded, so a peer that has gone away cannot hold
        // the quit up; see `PeerConnections.shutdown`.
        peerConnections.shutdown()
        // And the local panes' sockets. `RemotePaneSession.close()` above
        // already unlinks a mirrored pane's; nothing had ever unlinked a local
        // one, so every ordinary quit left a `qtmux-*.sock` per pane behind
        // (`deinit` is not guaranteed to run at exit — AppKit tears the process
        // down long before ARC reaches the pane tree). The shells are
        // deliberately left alone; see `PtySession.releaseSocket`.
        for tab in tabManager.tabs {
            for pane in tab.panes { pane.paneSurface?.muxSession?.releaseSocket() }
        }
    }
}

extension AppDelegate: GhosttyRuntimeDelegate {
    /// A paste or a drop into a mirrored pane: the bytes go to the peer over the
    /// mirror's own authenticated channel, and the peer's paths come back to be
    /// typed. See `RemoteTabHost.sendFilesToPeer`.
    ///
    /// The surface asks the app layer because the transport belongs to the tab.
    /// A pane whose tab is not a mirror after all cannot be served here and is
    /// **refused**, never quietly allowed to fall back to a local path — that
    /// fallback is the whole bug.
    public func surfaceSendFilesToPeer(_ view: GhosttySurfaceView, paths: [String],
                                       completion: @escaping (PeerDropResult) -> Void) {
        guard let host = tabManager.tab(for: view)?.mirror else {
            completion(.failed("this pane's tab is no longer mirroring another Mac"))
            return
        }
        // Named while the paste runs so a big one does not look frozen. On the
        // mirrored tab's own status strip, where that tab already explains
        // itself; `RemotePaste` posts the slow-transfer notification.
        host.onDropProgress = { [weak host] index, count in
            guard count > 1, let host else { return }
            NSLog("QuikTerm peer: copying file %d of %d to %@", index + 1, count, host.peerName)
        }
        host.sendFilesToPeer(paths, completion: completion)
    }

    public func surfacePeerName(_ view: GhosttySurfaceView) -> String? {
        tabManager.tab(for: view)?.mirror?.peerName
    }

    public func surfaceTitleChanged(_ view: GhosttySurfaceView, title: String) {
        guard let tab = tabManager.tab(for: view), tab.activePane?.paneSurface === view else { return }
        // The third writer guarded for the reason spelled out at
        // `surfacePwdChanged` — and the one that matters most, because it
        // writes the field the other two only protect.
        //
        // A mirrored pane is a real ghostty surface being fed the PEER's
        // bytes, so this OSC 0/2 is the peer's shell talking. `Tab.title` on a
        // mirrored tab is not a shell title at all: `RemoteTabHost` owns it
        // and keeps "<peer> · <the peer's tab title>" there, which is the
        // ONLY thing that tells the user the tab they are typing into runs on
        // another machine — `displayTitle` returns it verbatim for exactly
        // that reason, and `customName` is forced nil so nothing can outrank
        // it. Letting the peer's shell overwrite it makes a mirrored tab
        // indistinguishable from a local one the first time anything on the
        // peer emits a title.
        //
        // Return, rather than fall through to `refreshTabBar`: nothing
        // changed. `remoteServer?.tabsChanged()` is skipped too, and must be —
        // `RemoteBroker.remoteVisibleTabs` filters mirrored tabs out of the
        // push anyway, so the only thing a broadcast from here could do is
        // burn a `sessions` fan-out per keystroke of the peer's title.
        guard tab.mirror == nil else { return }
        // Prompt integration re-emits the same title at every prompt — and a
        // TUI with a titlestring can re-emit per keystroke. Unchanged means
        // everything below is redundant: the tab-bar rebuild and the
        // `sessions` fan-out to every remote client. The browser sibling
        // (`newBrowserTab`'s `onTitleChange`) has had this guard from the
        // start, for the same reason.
        guard title != tab.title else { return }
        tab.title = title
        refreshTabBar()
        // `sessions` names titles explicitly and is pushed on every change,
        // so a title set by an SSH session or a TUI has to reach the web
        // client's tab strip too — not just the local tab bar.
        remoteServer?.tabsChanged()
    }

    public func surfacePwdChanged(_ view: GhosttySurfaceView, pwd: String) {
        guard let tab = tabManager.tab(for: view), tab.activePane?.paneSurface === view else { return }
        // A mirrored pane is a real ghostty surface being fed the peer's
        // bytes, so this OSC 7 names a directory on the PEER's disk. Recording
        // it would make `lastCwd` a laundered path: the tab bar would label
        // the tab with it, `snapshotSession` would persist it, and
        // `AppControlFacade.newTab`'s fallback would hand it to a LOCAL shell
        // in a brand-new tab that IS remote-visible. `Tab.displayTitle`
        // already states that a mirrored tab's `lastCwd` is nil; this is one
        // of the two writers that make the claim true rather than hopeful.
        guard tab.mirror == nil else { return }
        // Prompt integration re-emits the same pwd at every prompt.
        // Unchanged means everything below is redundant — and this line is
        // the most expensive of the three writers to leave unguarded: the
        // rebuild and the broadcast, plus a full session snapshot (one
        // sysctl per pane) per Enter press. `paneDidFocus` already guards
        // this same field.
        guard pwd != tab.lastCwd else { return }
        tab.lastCwd = pwd
        refreshTabBar()
        persistSession()
        remoteServer?.tabsChanged()
    }

    /// The surface asked to go away. The third door onto `closePane`,
    /// alongside ⌘W and `AppControlFacade.close` — and the only one that
    /// cannot tell whose intent it is carrying, because ghostty fires it for
    /// two unrelated reasons:
    ///
    /// * the user (its own `close_surface` binding, or a shell that exited);
    /// * the surface's process dying on its own — and for a mirrored pane
    ///   that process is `quikterm-relay`, **not** a shell.
    ///
    /// **User intent is routed.** A mirrored pane belongs to the peer, so it
    /// is asked, never taken. Closing it here would mutate a tree the peer
    /// alone writes — leaving the view in `RemoteTabHost.panesByPeerID`, so
    /// the next `reshape` re-adds it — and the teardown would run
    /// `remoteSession?.close()`, which detaches without notifying, stranding
    /// the stream and its id on the peer for the life of the socket.
    ///
    /// **A dead relay is not user intent, and must not become a `close-tab`.**
    /// The relay can die entirely on its own — `RemotePaneSession`'s 4 MB
    /// pending-write cap, an unrecoverable write, a crashed helper — and a
    /// `close-tab` in answer to that would end a shell running on someone
    /// else's machine because a helper on THIS one fell over: silent,
    /// destructive, and a straight contradiction of `RemoteTabController`'s
    /// detach-never-close rule. Such a pane has already been through
    /// `RemoteTabController.relayClosed` → `detach`, which sent the `detach`
    /// and gave the stream back, so `isPaneAttached` is false and there is
    /// nothing left here to ask the peer for.
    ///
    /// `processAlive` cannot make this distinction: libghostty derives it
    /// from `Surface.needsConfirmQuit`, which is false for a perfectly live
    /// process whenever `confirm-close-surface` is off or the cursor sits at
    /// a prompt.
    public func surfaceCloseRequested(_ view: GhosttySurfaceView, processAlive: Bool) {
        let pane = tabManager.tab(for: view)?.panes.first { $0.paneSurface === view } ?? view
        if let host = tabManager.tab(for: view)?.mirror {
            if host.isPaneAttached(pane) { host.requestClose(pane: pane) }
            return
        }
        tabManager.closePane(view)
    }

    public func surfaceBellRang(_ view: GhosttySurfaceView) {
        aiMonitor?.bell(pane: view)
    }

    /// OSC 9/777 desktop notification from a program in the terminal —
    /// forward it to Notification Center unless the user is watching
    /// that pane, and badge its tab.
    public func surfaceNotification(_ view: GhosttySurfaceView, title: String, body: String) {
        guard let tab = tabManager.tab(for: view) else { return }
        let watching = panelController.isShown
            && panelController.panel.isKeyWindow
            && tab === tabManager.activeTab && tab.activePane?.paneSurface === view
        guard !watching else { return }
        notificationPoster.post(
            title: title.isEmpty ? "Terminal" : title,
            body: body.isEmpty ? "Tab “\(tab.displayTitle)”" : body,
            tabID: tab.id)
        aiMonitor?.flagAttention(for: view)
    }

    /// cmd+click on a detected URL or OSC 8 hyperlink in the terminal.
    public func surfaceOpenURL(_ view: GhosttySurfaceView, url rawURL: String) {
        let url = URL(string: rawURL)
            ?? rawURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
                .flatMap(URL.init(string:))
        guard let url else {
            NSLog("QuikTerm: unopenable URL from terminal: \(rawURL)")
            return
        }
        // A `file:` URL names a path on whichever machine printed it. For a
        // mirrored pane that is the PEER, not this Mac — the same risk
        // `onOpenFile` above guards against, and the same fix: refuse rather
        // than hand this Mac's opener a path that belongs to another
        // machine. `http`/`https` are unaffected — they are already
        // machine-independent, which is why only `file` is checked here.
        if url.scheme?.lowercased() == "file",
           tabManager.tab(for: view)?.isMirrored == true {
            NSLog("QuikTerm peer: refusing to open \"%@\" — "
                  + "it is a path on the peer, not this Mac", rawURL)
            return
        }
        switch LinkRouting.destination(
            for: url,
            openInBrowserTab: config.openLinksInBrowserTab,
            openWith: config.openWith,
            isOwnRemote: isOwnRemoteURL
        ) {
        // `navigateOrOpenBookmark`'s reuse-the-active-browser arm never
        // fires from here: a cmd+click needs a focused terminal surface, so
        // the active tab is a terminal and `activeBrowser` is nil -- every
        // clicked link opens its own browser tab. That is the decided
        // behaviour, not an accident; the reuse rule exists for bookmarks,
        // which are invoked *from* a browser tab. Do not "fix" this by
        // adding reuse for clicked links.
        case .browserTab: navigateOrOpenBookmark(url)
        case .external: openExternally(url)
        }
    }

    public func newTabRequested() {
        tabManager.newTab(cwd: inheritableCwd)
    }
}
