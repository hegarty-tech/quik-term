import AppKit
import QuikTermControl
import QuikTermCrashGuard
import GhosttyKit

public enum QuikTermMain {
    static let crashLogURL = QuikPaths.crashLog()

    /// Records the last uncaught ObjC exception to disk before the process
    /// aborts. Purely diagnostic — it cannot stop the abort — but it turns
    /// an otherwise-silent disappearance (e.g. AppKit/ViewBridge status-item
    /// asserts, which skip crash-report generation and the quit dialog) into
    /// something we can read after the fact. The handler is @convention(c)
    /// and cannot capture state, so it derives the log path itself.
    static func installExceptionLogger() {
        NSSetUncaughtExceptionHandler { exception in
            let entry = QuikTermMain.crashLogEntry(
                name: exception.name.rawValue,
                reason: exception.reason,
                symbols: exception.callStackSymbols,
                date: Date())
            QuikTermMain.appendCrashLog(entry, to: QuikTermMain.crashLogURL)
        }
    }

    /// One human-readable crash record. Pure so it can be tested directly.
    static func crashLogEntry(
        name: String, reason: String?, symbols: [String], date: Date
    ) -> String {
        """
        ---
        \(ISO8601DateFormatter().string(from: date))
        \(name): \(reason ?? "(no reason)")
        \(symbols.joined(separator: "\n"))

        """
    }

    /// Appends `entry` to `url`, creating the file (and its directory) if
    /// absent, so successive crashes accumulate rather than overwrite.
    static func appendCrashLog(_ entry: String, to url: URL) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = entry.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    /// AppKit tunables registered (not set) so a user-persisted value
    /// still wins. NSAutoFillHeuristicControllerEnabled=false keeps
    /// macOS 26's AutoFill heuristic from attaching its completion-list
    /// remote view to the terminal — the view whose ViewBridge assertion
    /// ("notified of NSStatusBarWindow but expected (null)") crashed the
    /// app, and the source of email/SMS autofill popups over shell input.
    /// Ghostty's own macOS app registers the same default.
    ///
    /// macOS 27 betas attach that remote view through the text-input stack
    /// regardless of this key, so the key alone no longer prevents the
    /// crash — QTInstallRemoteViewCrashGuard in run() catches the
    /// assertion itself. The key stays for macOS 26 and for suppressing
    /// the autofill popups.
    static func registerSystemDefaults(into defaults: UserDefaults = .standard) {
        defaults.register(defaults: [
            "NSAutoFillHeuristicControllerEnabled": false,
        ])
    }

    public static func run() {
        installExceptionLogger()
        if !QTInstallRemoteViewCrashGuard() {
            NSLog("QuikTerm: NSRemoteView crash guard unavailable — class or selector missing")
        }
        registerSystemDefaults()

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
