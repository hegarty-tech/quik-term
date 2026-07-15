import AppKit

/// Turns pasteboard contents into the text to inject into the terminal,
/// shared by ⌘V paste (`GhosttyRuntime.read_clipboard_cb`) and Finder /
/// image drag-and-drop (`GhosttySurfaceView`).
///
/// A terminal can only feed a program text over the pty — there is no way
/// to hand it raw image bytes. So the universal way to "paste an image"
/// into a CLI (Claude Code, etc.) is to materialize the image to a file
/// and paste its path, which the tool then loads. That is what this does:
/// file URLs and images become shell-escaped paths; plain text passes
/// through.
enum ClipboardPaste {

    /// One pasteboard item reduced to the flavors we can paste. Resolution
    /// order per item: an existing file path, then a materialized image
    /// path, then plain text.
    struct Item: Equatable {
        var fileURLPath: String?
        var imagePath: String?
        var string: String?
    }

    // MARK: Pure assembly

    /// Joins the resolved items into one paste string (space-separated,
    /// matching upstream `getOpinionatedStringContents`). Returns nil when
    /// nothing is paste-worthy so the caller can fall through instead of
    /// pasting an empty string.
    static func joined(_ items: [Item]) -> String? {
        let parts = items.compactMap { item -> String? in
            if let p = item.fileURLPath { return shellEscape(p) }
            if let p = item.imagePath { return shellEscape(p) }
            return item.string
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// POSIX single-quote escaping so a path survives the shell intact
    /// regardless of spaces or metacharacters.
    static func shellEscape(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Normalizes clipboard image data to PNG (Claude and most tools want
    /// PNG): passes PNG through, transcodes TIFF, else nil.
    static func pngData(png: Data?, tiff: Data?) -> Data? {
        if let png { return png }
        guard let tiff, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: AppKit-backed reads

    /// Reads `pasteboard` into the text to inject. File URLs and plain
    /// strings are preferred; only when neither is present is an image
    /// materialized via `writeImage` (injected for testing). Returns nil
    /// when there is nothing paste-worthy.
    static func pasteText(
        from pasteboard: NSPasteboard,
        writeImage: (Data) -> String? = writeTempPNG
    ) -> String? {
        joined(resolve(from: pasteboard, writeImage: writeImage))
    }

    /// Resolves every pasteboard item, including the materialized-image
    /// fallback (only attempted when no file/text item joined — same
    /// precedence `pasteText` always had). Exposed separately so the ssh
    /// remote-paste path can transfer the local paths before joining.
    static func resolve(
        from pasteboard: NSPasteboard,
        writeImage: (Data) -> String? = writeTempPNG
    ) -> [Item] {
        var items = (pasteboard.pasteboardItems ?? []).map { item in
            Item(
                fileURLPath: item.propertyList(forType: .fileURL)
                    .flatMap { NSURL(pasteboardPropertyList: $0, ofType: .fileURL) as URL? }
                    .flatMap { $0.isFileURL ? $0.path : nil },
                imagePath: nil,
                string: item.string(forType: .string))
        }
        if joined(items) == nil,
           let data = pngData(png: pasteboard.data(forType: .png),
                              tiff: pasteboard.data(forType: .tiff)),
           let path = writeImage(data) {
            items.append(Item(fileURLPath: nil, imagePath: path, string: nil))
        }
        return items
    }

    /// The transferable local paths, in the order `joined` emits them
    /// (fileURLPath wins over imagePath — mirror that here).
    static func localPaths(_ items: [Item]) -> [String] {
        items.compactMap { $0.fileURLPath ?? $0.imagePath }
    }

    /// The same items with each transferable path replaced, in order, by
    /// the corresponding entry of `remotePaths`. Text items pass through.
    static func substituting(_ items: [Item], remotePaths: [String]) -> [Item] {
        var remaining = remotePaths[...]
        return items.map { item in
            var item = item
            if item.fileURLPath != nil, let r = remaining.popFirst() {
                item.fileURLPath = r
            } else if item.imagePath != nil, let r = remaining.popFirst() {
                item.imagePath = r
            }
            return item
        }
    }

    /// Writes PNG bytes to a uniquely named file under a QuikTerm subfolder
    /// of the temp directory and returns its path, or nil on failure. The
    /// path is what gets pasted; the OS reclaims the temp dir.
    static func writeTempPNG(_ data: Data) -> String? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuikTerm", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("paste-\(UUID().uuidString).png")
            try data.write(to: url)
            return url.path
        } catch {
            return nil
        }
    }
}
