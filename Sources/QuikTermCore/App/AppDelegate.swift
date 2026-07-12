import AppKit
import GhosttyKit
import ServiceManagement

public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    var statusItem: NSStatusItem!
    var ghostty: GhosttyRuntime!
    var panelController: PanelController!
    var hotkeyManager = HotkeyManager()
    var config = QuikConfig.default
    var configError: String?
    var sessionStore = SessionStore(url: SessionStore.defaultURL)
    var tabManager: TabManager!
    var contentView: PanelContentView!
    var keyMonitor: Any?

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

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: "terminal.fill", accessibilityDescription: "QuikTerm")
        statusItem.menu = buildMenu()

        let loaded = QuikConfig.load(from: QuikConfig.defaultURL)
        config = loaded.config
        configError = loaded.error

        let session = sessionStore.load()
        panelController = PanelController(
            config: config,
            thickness: (CGFloat(session.horizontalThickness),
                        CGFloat(session.verticalThickness)))

        tabManager = TabManager(viewFactory: { [weak self] cwd in
            guard let self else { return NSView() }
            let surfaceView = GhosttySurfaceView(runtime: self.ghostty, workingDirectory: cwd)
            surfaceView.onFocus = { [weak self, weak surfaceView] in
                guard let self, let surfaceView else { return }
                self.paneDidFocus(surfaceView)
            }
            return surfaceView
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

        tabBar.onSelect = { [weak self] i in self?.tabManager.select(index: i) }
        tabBar.onClose = { [weak self] i in self?.tabManager.closeTab(at: i) }
        tabBar.onNewTab = { [weak self] in
            guard let self else { return }
            _ = self.tabManager.newTab(
                cwd: self.tabManager.activeTab?.lastCwd)
        }
        tabBar.onReorder = { [weak self] from, to in
            self?.tabManager.moveTab(from: from, to: to)
        }
        tabBar.onSetColor = { [weak self] i, color in
            guard let self, self.tabManager.tabs.indices.contains(i) else { return }
            self.tabManager.tabs[i].color = color
            self.refreshTabBar()
            self.persistSession()
        }

        tabManager.onChange = { [weak self] in self?.tabsDidChange() }
        ghostty.delegate = self

        if session.tabs.isEmpty {
            _ = tabManager.newTab(cwd: nil)
        } else {
            for tabSession in session.tabs {
                let tab: Tab
                if let layout = tabSession.layout {
                    tab = tabManager.newTab(
                        layout: layout.mapCwd { SessionStore.validatedCwd($0) })
                    tab.lastCwd = SessionStore.validatedCwd(tabSession.cwd)
                    let commands = layout.leafCommands
                    let zooms = layout.leafZooms
                    for (i, pane) in tab.panes.enumerated() {
                        guard let surfaceView = pane as? GhosttySurfaceView
                        else { continue }
                        if i < commands.count, let command = commands[i] {
                            surfaceView.runWhenReady(command)
                        }
                        if i < zooms.count {
                            surfaceView.adjustFontSize(steps: zooms[i])
                        }
                    }
                } else {
                    tab = tabManager.newTab(cwd: SessionStore.validatedCwd(tabSession.cwd))
                }
                tab.color = tabSession.color.flatMap(TabColor.init(rawValue:))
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

        panelController.onThicknessChanged = { [weak self] _, _ in self?.persistSession() }

        panelController.onVisibilityChanged = { [weak self] visible in
            guard let self, let tab = self.tabManager.activeTab else { return }
            for pane in tab.panes {
                guard let surfaceView = pane as? GhosttySurfaceView else { continue }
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

        // Test seam: lets headless verification drive the show path.
        if ProcessInfo.processInfo.environment["QUIKTERM_AUTOSHOW"] == "1" {
            togglePanel()
        }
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
            return
        }
        for tab in tabManager.tabs {
            let isActive = tab === tabManager.activeTab
            for pane in tab.panes {
                (pane as? GhosttySurfaceView)?
                    .setOccluded(isActive ? !panelController.isShown : true)
            }
        }
        contentView.setTerminalView(tabManager.activeTab?.view,
                                    focus: tabManager.activeTab?.activePane)
        panelController.preferredFirstResponder = tabManager.activeTab?.activePane
        refreshTabBar()
        persistSession()
    }

    /// `captureCommands` records each pane's foreground process for
    /// relaunch; only done for the final save at quit (it costs a sysctl
    /// per pane).
    func snapshotSession(captureCommands: Bool = false) -> SessionState {
        var state = SessionState.default
        state.tabs = tabManager.tabs.map { tab in
            let layout = tab.layoutSnapshot(
                cwdFor: { ($0 as? GhosttySurfaceView)?.currentPwd ?? tab.lastCwd },
                commandFor: { pane in
                    captureCommands
                        ? (pane as? GhosttySurfaceView)?.foregroundCommand
                        : nil
                },
                zoomFor: { ($0 as? GhosttySurfaceView)?.zoomSteps ?? 0 })
            let keepLayout = tab.panes.count > 1 || layout.hasCommand || layout.hasZoom
            return TabSession(
                cwd: tab.lastCwd ?? NSHomeDirectory(),
                color: tab.color?.rawValue,
                layout: keepLayout ? layout : nil)
        }
        state.activeTabIndex = tabManager.activeIndex
        state.horizontalThickness = Double(panelController.thickness(for: .top))
        state.verticalThickness = Double(panelController.thickness(for: .left))
        return state
    }

    func persistSession() {
        sessionStore.scheduleSave(snapshotSession())
    }

    func refreshTabBar() {
        contentView.tabBar.update(
            tabs: tabManager.tabs,
            activeIndex: tabManager.activeIndex)
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        // Arrow keys set .function and .numericPad — strip them so exact
        // modifier comparisons still match.
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.function, .numericPad])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        if flags == .command {
            switch chars {
            case "t": tabManager.newTab(cwd: tabManager.activeTab?.lastCwd); return true
            case "w": tabManager.closeActivePaneOrTab(); return true
            case "q": NSApp.terminate(nil); return true
            case "d":
                splitAndFocus(sideBySide: true)
                return true
            case "]", "[":
                guard let tab = tabManager.activeTab, let pane = tab.activePane
                else { return true }
                focusPane(tab.pane(after: pane, offset: chars == "]" ? 1 : -1))
                return true
            case "1", "2", "3", "4", "5", "6", "7", "8", "9":
                tabManager.select(index: Int(chars)! - 1); return true
            case "=", "+": zoomActivePane(steps: 1); return true
            case "-": zoomActivePane(steps: -1); return true
            case "0": zoomActivePane(steps: 0); return true
            default: return false
            }
        }
        if flags == [.command, .shift], chars == "=" || chars == "+" {
            zoomActivePane(steps: 1)
            return true
        }
        if flags == [.command, .shift], chars == "d" {
            splitAndFocus(sideBySide: false)
            return true
        }
        if flags == [.command, .option], let direction = Self.arrowDirection(event) {
            focusPane(tabManager.activeTab?.neighbor(direction))
            return true
        }
        if flags == [.command, .control] {
            if let direction = Self.arrowDirection(event) {
                tabManager.activeTab?.resizeActivePane(direction, by: 30)
                return true
            }
            if chars == "=" {
                tabManager.activeTab?.equalizeSplits()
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
        guard let pane = tabManager.activeTab?.activePane as? GhosttySurfaceView
        else { return }
        if steps == 0 {
            pane.resetFontSize()
        } else {
            pane.adjustFontSize(steps: steps)
        }
        persistSession()
    }

    func splitAndFocus(sideBySide: Bool) {
        let pane = tabManager.splitActivePane(
            cwd: tabManager.activeTab?.lastCwd, sideBySide: sideBySide)
        // Defer one runloop tick so the new surface is attached to the
        // window before it takes first responder and ghostty focus.
        DispatchQueue.main.async { [weak self] in self?.focusPane(pane) }
    }

    func focusPane(_ pane: NSView?) {
        guard let pane else { return }
        tabManager.activeTab?.activePane = pane
        panelController.preferredFirstResponder = pane
        panelController.panel.makeFirstResponder(pane)
        // makeFirstResponder no-ops when AppKit already considers the pane
        // first responder, skipping becomeFirstResponder — re-assert the
        // ghostty-level focus so keyboard input actually lands there.
        for other in tabManager.activeTab?.panes ?? [] {
            guard let surfaceView = other as? GhosttySurfaceView,
                  let surface = surfaceView.surface else { continue }
            ghostty_surface_set_focus(surface, other === pane)
        }
    }

    func paneDidFocus(_ view: GhosttySurfaceView) {
        guard let tab = tabManager.tab(for: view) else { return }
        tab.activePane = view
        panelController.preferredFirstResponder = view
        if tab === tabManager.activeTab, let pwd = view.currentPwd, pwd != tab.lastCwd {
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

        let reloadItem = NSMenuItem(title: "Reload Config",
                                    action: #selector(reloadConfig), keyEquivalent: "r")
        reloadItem.target = self
        menu.addItem(reloadItem)

        let loginItem = NSMenuItem(title: "Launch at Login",
                                   action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit QuikTerm",
                                action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))
        return menu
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
        config.edge = edge
        applyConfig()
        writeConfigBack()
    }

    @objc func reloadConfig() {
        let loaded = QuikConfig.load(from: QuikConfig.defaultURL)
        config = loaded.config
        configError = loaded.error
        applyConfig()
    }

    func applyConfig() {
        panelController.apply(config: config)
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
        let name = configError == nil
            ? "terminal.fill"
            : "exclamationmark.triangle.fill"
        statusItem.button?.image = NSImage(
            systemSymbolName: name, accessibilityDescription: "QuikTerm")
        statusItem.button?.toolTip = configError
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
        if menuItem.action == #selector(toggleLaunchAtLogin) {
            menuItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        }
        return true
    }

    public func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Quit QuikTerm?"
        alert.informativeText = "All terminal sessions will be closed."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
            ? .terminateNow : .terminateCancel
    }

    public func applicationWillTerminate(_ notification: Notification) {
        sessionStore.saveNow(snapshotSession(captureCommands: true))
    }
}

extension AppDelegate: GhosttyRuntimeDelegate {
    public func surfaceTitleChanged(_ view: GhosttySurfaceView, title: String) {
        guard let tab = tabManager.tab(for: view), tab.activePane === view else { return }
        tab.title = title
        refreshTabBar()
    }

    public func surfacePwdChanged(_ view: GhosttySurfaceView, pwd: String) {
        guard let tab = tabManager.tab(for: view), tab.activePane === view else { return }
        tab.lastCwd = pwd
        refreshTabBar()
        persistSession()
    }

    public func surfaceCloseRequested(_ view: GhosttySurfaceView, processAlive: Bool) {
        tabManager.closePane(view)
    }

    public func newTabRequested() {
        tabManager.newTab(cwd: tabManager.activeTab?.lastCwd)
    }
}
