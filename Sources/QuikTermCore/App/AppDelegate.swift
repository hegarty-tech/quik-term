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
            return GhosttySurfaceView(runtime: self.ghostty, workingDirectory: cwd)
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
        tabBar.onTogglePin = { [weak self] in
            guard let self else { return }
            self.panelController.isPinned.toggle()
            self.refreshTabBar()
        }

        tabManager.onChange = { [weak self] in self?.tabsDidChange() }
        ghostty.delegate = self

        if session.tabs.isEmpty {
            _ = tabManager.newTab(cwd: nil)
        } else {
            for tabSession in session.tabs {
                _ = tabManager.newTab(cwd: SessionStore.validatedCwd(tabSession.cwd))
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

        panelController.onFocusLost = { [weak self] in
            guard let self else { return }
            guard self.config.autoHide, !self.panelController.isPinned else { return }
            self.panelController.hide()
        }

        panelController.onVisibilityChanged = { [weak self] visible in
            guard let self, let active = self.tabManager.activeTab?.view as? GhosttySurfaceView else { return }
            active.setOccluded(!visible)
            if let surface = active.surface { ghostty_surface_set_focus(surface, visible) }
        }

        // Test seam: lets headless verification drive the show path.
        if ProcessInfo.processInfo.environment["QUIKTERM_AUTOSHOW"] == "1" {
            togglePanel()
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
            (tab.view as? GhosttySurfaceView)?
                .setOccluded(isActive ? !panelController.isShown : true)
        }
        contentView.setTerminalView(tabManager.activeTab?.view)
        panelController.preferredFirstResponder = tabManager.activeTab?.view
        refreshTabBar()
        persistSession()
    }

    func snapshotSession() -> SessionState {
        var state = SessionState.default
        state.tabs = tabManager.tabs.map {
            TabSession(cwd: $0.lastCwd ?? NSHomeDirectory())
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
            activeIndex: tabManager.activeIndex,
            pinned: panelController.isPinned)
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers ?? ""
        if flags == .command {
            switch chars {
            case "t": tabManager.newTab(cwd: tabManager.activeTab?.lastCwd); return true
            case "w": tabManager.closeActiveTab(); return true
            case "1", "2", "3", "4", "5", "6", "7", "8", "9":
                tabManager.select(index: Int(chars)! - 1); return true
            default: return false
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

    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let toggleItem = NSMenuItem(title: "Show/Hide Terminal",
                                    action: #selector(togglePanel), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let pinItem = NSMenuItem(title: "Pin (Ignore Focus Loss)",
                                 action: #selector(togglePin), keyEquivalent: "")
        pinItem.target = self
        menu.addItem(pinItem)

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

    @objc func togglePin() {
        panelController.isPinned.toggle()
        refreshTabBar()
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
        if menuItem.action == #selector(togglePin) {
            menuItem.state = panelController.isPinned ? .on : .off
        }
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

    public func applicationWillTerminate(_ notification: Notification) {
        sessionStore.saveNow(snapshotSession())
    }
}

extension AppDelegate: GhosttyRuntimeDelegate {
    public func surfaceTitleChanged(_ view: GhosttySurfaceView, title: String) {
        tabManager.tab(for: view)?.title = title
        refreshTabBar()
    }

    public func surfacePwdChanged(_ view: GhosttySurfaceView, pwd: String) {
        tabManager.tab(for: view)?.lastCwd = pwd
        persistSession()
    }

    public func surfaceCloseRequested(_ view: GhosttySurfaceView, processAlive: Bool) {
        guard let tab = tabManager.tab(for: view),
              let index = tabManager.tabs.firstIndex(where: { $0 === tab }) else { return }
        tabManager.closeTab(at: index)
    }

    public func newTabRequested() {
        tabManager.newTab(cwd: tabManager.activeTab?.lastCwd)
    }
}
