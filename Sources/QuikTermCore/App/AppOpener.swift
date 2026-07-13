import AppKit

/// Resolves which app should open a URL clicked in the terminal,
/// honoring the user's `[open_with]` config overrides.
public enum AppOpener {
    /// The override key for a URL: file URLs match by path extension,
    /// everything else by scheme.
    public static func overrideKey(for url: URL) -> String? {
        if url.isFileURL {
            let ext = url.pathExtension.lowercased()
            return ext.isEmpty ? nil : ext
        }
        return url.scheme?.lowercased()
    }

    /// The user's chosen app for `url`, if an `[open_with]` entry
    /// matches its scheme/extension and resolves to an installed app.
    public static func overrideApp(
        for url: URL, openWith: [String: String]
    ) -> URL? {
        guard let key = overrideKey(for: url),
              let spec = openWith[key] else { return nil }
        return resolveAppURL(spec)
    }

    /// `open_with` value → .app URL. Accepts an absolute or ~-relative
    /// path, a bundle identifier, or an app name looked up in the
    /// standard Applications folders.
    public static func resolveAppURL(
        _ spec: String,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL? {
        if spec.hasPrefix("/") || spec.hasPrefix("~") {
            let path = (spec as NSString).expandingTildeInPath
            return fileExists(path) ? URL(fileURLWithPath: path) : nil
        }
        if spec.contains("."),
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: spec) {
            return url
        }
        let name = spec.hasSuffix(".app") ? spec : spec + ".app"
        for dir in ["/Applications", "/System/Applications",
                    ("~/Applications" as NSString).expandingTildeInPath] {
            let path = "\(dir)/\(name)"
            if fileExists(path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }
}
