import AppKit
import GhosttyKit

public enum QuikTermMain {
    public static func run() {
        // Must be the first libghostty call in the process.
        if ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) != GHOSTTY_SUCCESS {
            let alert = NSAlert()
            alert.messageText = "QuikTerm failed to start"
            alert.informativeText = "ghostty_init failed. The GhosttyKit build may be broken."
            alert.runModal()
            exit(1)
        }
        let info = ghostty_info()
        let version = String(
            decoding: UnsafeRawBufferPointer(start: info.version, count: Int(info.version_len)),
            as: UTF8.self)
        NSLog("QuikTerm starting with libghostty \(version)")

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
