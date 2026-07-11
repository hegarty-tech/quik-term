import AppKit

public final class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var ghostty: GhosttyRuntime!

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
    }

    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Quit QuikTerm",
                                action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))
        return menu
    }
}
