import QuikTermControl

/// Which namespace a command's target may match.
enum TargetKind { case pane, tab, either }

/// A resolved control target: a %pane or @tab id.
enum ResolvedTarget: Equatable {
    case pane(String)
    case tab(String)

    var id: String {
        switch self {
        case .pane(let id), .tab(let id): return id
        }
    }
}

/// Name-resolution failure; the router maps these onto wire responses.
enum ResolveFailure: Error, Equatable {
    case badRequest(String)
    case notFound(String)
    case ambiguous(message: String, candidates: [CandidateInfo])
}

/// Turns a target string (id, bare name, or tab/pane path) into a %/@ id
/// against a listTabs() snapshot. Pure — all state comes in as arguments.
/// Matching is case-insensitive exact; sigils bypass matching entirely.
enum ControlNameResolver {
    static func resolve(
        target: String, kind: TargetKind, tabs: [TabInfo]
    ) -> Result<ResolvedTarget, ResolveFailure> {
        guard !target.isEmpty else { return .failure(.badRequest("empty target")) }
        if target.hasPrefix("%") { return .success(.pane(target)) }
        if target.hasPrefix("@") { return .success(.tab(target)) }
        // Tab titles may contain "/" — only pane-capable kinds read paths.
        if kind != .tab, target.contains("/") {
            return resolvePath(target, tabs: tabs)
        }

        let panes: [CandidateInfo] =
            kind == .tab ? [] : paneCandidates(named: target, in: tabs)
        let tabMatches: [CandidateInfo] =
            kind == .pane ? [] : tabCandidates(titled: target, in: tabs)

        if kind == .either, panes.count == 1 {
            return .success(.pane(panes[0].id)) // pane wins over tab matches
        }
        let all = panes + tabMatches
        switch all.count {
        case 0:
            return .failure(.notFound(notFoundMessage(target, kind: kind)))
        case 1:
            return .success(all[0].kind == "tab" ? .tab(all[0].id) : .pane(all[0].id))
        default:
            return .failure(.ambiguous(
                message: "\"\(target)\" is ambiguous — matches:", candidates: all))
        }
    }

    /// tab/pane path: the FIRST "/" splits, so pane names may contain "/".
    private static func resolvePath(
        _ target: String, tabs: [TabInfo]
    ) -> Result<ResolvedTarget, ResolveFailure> {
        let slash = target.firstIndex(of: "/")!
        let tabPart = String(target[..<slash])
        let panePart = String(target[target.index(after: slash)...])
        guard !tabPart.isEmpty, !panePart.isEmpty else {
            return .failure(.badRequest("path form needs tab/pane, got \"\(target)\""))
        }
        let matchingTabs = tabs.filter { $0.title.lowercased() == tabPart.lowercased() }
        guard !matchingTabs.isEmpty else {
            return .failure(.notFound("no tab titled \"\(tabPart)\""))
        }
        let panes = matchingTabs.flatMap { tab in
            tab.panes
                .filter { ($0.name ?? "").lowercased() == panePart.lowercased() }
                .map { CandidateInfo(id: $0.id, kind: "pane", tab: tab.title, name: $0.name ?? "") }
        }
        switch panes.count {
        case 0:
            return .failure(.notFound("no pane named \"\(panePart)\" in tab \"\(tabPart)\""))
        case 1:
            return .success(.pane(panes[0].id))
        default:
            return .failure(.ambiguous(
                message: "\"\(target)\" is ambiguous — matches:", candidates: panes))
        }
    }

    private static func paneCandidates(named name: String, in tabs: [TabInfo]) -> [CandidateInfo] {
        let needle = name.lowercased()
        return tabs.flatMap { tab in
            tab.panes
                .filter { ($0.name ?? "").lowercased() == needle }
                .map { CandidateInfo(id: $0.id, kind: "pane", tab: tab.title, name: $0.name ?? "") }
        }
    }

    private static func tabCandidates(titled title: String, in tabs: [TabInfo]) -> [CandidateInfo] {
        let needle = title.lowercased()
        return tabs
            .filter { $0.title.lowercased() == needle }
            .map { CandidateInfo(id: $0.id, kind: "tab", tab: nil, name: $0.title) }
    }

    private static func notFoundMessage(_ target: String, kind: TargetKind) -> String {
        switch kind {
        case .pane: return "no pane named \"\(target)\""
        case .tab: return "no tab titled \"\(target)\""
        case .either: return "no pane or tab named \"\(target)\""
        }
    }
}
