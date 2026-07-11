import AppKit

public final class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var ghostty: GhosttyRuntime!
    var panelController: PanelController!
    var hotkeyManager = HotkeyManager()
    var config = QuikConfig.default
    var configError: String?
    var sessionStore = SessionStore(url: SessionStore.defaultURL)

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

        // Temporary single surface until tabs land (Task 10).
        let surfaceView = GhosttySurfaceView(runtime: ghostty, workingDirectory: nil)
        surfaceView.frame = panelController.contentContainer.bounds
        surfaceView.autoresizingMask = [.width, .height]
        panelController.contentContainer.addSubview(surfaceView)
        panelController.preferredFirstResponder = surfaceView

        if let spec = HotkeySpec.parse(config.hotkey) {
            hotkeyManager.onHotkey = { [weak self] in self?.panelController.toggle() }
            hotkeyManager.register(spec)
        } else {
            NSLog("QuikTerm: could not parse hotkey \"\(config.hotkey)\"")
        }

        if ProcessInfo.processInfo.environment["QUIKTERM_AUTOSHOW"] == "1" {
            panelController.show()
        }
    }

    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let toggleItem = NSMenuItem(title: "Show/Hide Terminal",
                                    action: #selector(togglePanel), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit QuikTerm",
                                action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))
        return menu
    }

    @objc func togglePanel() { panelController.toggle() }
}
