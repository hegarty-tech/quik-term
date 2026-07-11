import AppKit

public final class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var ghostty: GhosttyRuntime!
    var debugWindow: NSWindow?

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

        if ProcessInfo.processInfo.environment["QUIKTERM_DEBUG_WINDOW"] == "1" {
            openDebugWindow()
        }
    }

    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let debugItem = NSMenuItem(title: "Debug Terminal Window",
                                   action: #selector(openDebugWindow), keyEquivalent: "")
        debugItem.target = self
        menu.addItem(debugItem)
        menu.addItem(NSMenuItem(title: "Quit QuikTerm",
                                action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))
        return menu
    }

    @objc func openDebugWindow() {
        let surfaceView = GhosttySurfaceView(runtime: ghostty, workingDirectory: nil)
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 900, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        window.title = "QuikTerm Debug"
        window.contentView = surfaceView
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(surfaceView)
        NSApp.activate(ignoringOtherApps: true)
        debugWindow = window
    }
}
