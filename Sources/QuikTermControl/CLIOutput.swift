import Foundation

/// Renders a response for humans; `--json` bypasses rendering entirely
/// so agents get the wire line untouched.
public enum CLIOutput {
    public static func render(
        _ response: ControlResponse, rawLine: String, json: Bool
    ) -> (text: String, exitCode: Int32) {
        if json { return (rawLine, exitCode(for: response)) }
        if !response.ok {
            let code = response.code ?? "error"
            var text = "error (\(code)): \(response.error ?? "unknown")"
            if let candidates = response.data?.candidates, !candidates.isEmpty {
                text += "\n" + candidates.map(candidateLine).joined(separator: "\n")
            }
            // A timed-out wait still carries the current screen — show it.
            if let screen = response.data?.text, !screen.isEmpty {
                text += "\n" + screen
            }
            return (text, exitCode(for: response))
        }
        return (renderData(response.data), 0)
    }

    private static func exitCode(for response: ControlResponse) -> Int32 {
        if response.ok { return 0 }
        return response.code == ControlErrorCode.waitTimeout.rawValue ? 2 : 1
    }

    private static func candidateLine(_ candidate: CandidateInfo) -> String {
        if candidate.kind == "tab" { return "  \(candidate.id)  \(candidate.name)" }
        let tabPrefix = candidate.tab.map { "\($0)/" } ?? ""
        return "  \(candidate.id)  \(tabPrefix)\(candidate.name)"
    }

    private static func renderData(_ data: ControlData?) -> String {
        guard let data else { return "ok" }
        if let tabs = data.tabs { return renderTabs(tabs) }
        if let version = data.version { return "QuikTerm \(version)" }
        if data.tab != nil || data.pane != nil {
            return [data.tab, data.pane].compactMap { $0 }.joined(separator: " ")
        }
        if let text = data.text { return text }
        // A browser tab's address, on its own line, for `browser --url`.
        if let url = data.url { return url }
        // Ahead of the bare "ok" but behind `text`, so a `panel` reply reads
        // as its resulting state rather than a shrug.
        if let visible = data.visible { return visible ? "shown" : "hidden" }
        return "ok"
    }

    private static func renderTabs(_ tabs: [TabInfo]) -> String {
        tabs.map { tab in
            let head = "\(tab.id)\(tab.active ? "*" : " ") \(tab.title)"
            let panes = tab.panes.map { pane in
                var result = "\(pane.id)\(pane.focused ? "*" : " ")"
                var fields: [String] = []
                if let name = pane.name { fields.append(name) }
                if let pwd = pane.pwd { fields.append(pwd) }
                if pane.busy { fields.append("busy") }
                if !fields.isEmpty {
                    result += (pane.focused ? " " : "  ") + fields.joined(separator: "  ")
                }
                return result.trimmingCharacters(in: .whitespaces)
            }
            return ([head] + panes.map { "  " + $0 }).joined(separator: "\n")
        }.joined(separator: "\n")
    }
}
