import Foundation

/// Label for a pane's title strip: the user-set title when present, else the
/// working directory's basename (home shows as "~"), else "Terminal". Mirrors
/// `Tab.displayTitle` but for an individual pane. The live terminal/OSC title
/// is intentionally not used.
public func paneDisplayTitle(customTitle: String?, cwd: String?) -> String {
    if let customTitle, !customTitle.trimmingCharacters(in: .whitespaces).isEmpty {
        return customTitle
    }
    if let cwd, !cwd.isEmpty {
        if cwd == "~" || cwd == NSHomeDirectory() { return "~" }
        return (cwd as NSString).lastPathComponent
    }
    return "Terminal"
}
