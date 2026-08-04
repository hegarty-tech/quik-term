import Foundation
import QuikTermControl

/// A pane's appearance as the peer reports it.
struct PaneStyle: Equatable {
    var title: String?
    var color: String?

    init(title: String? = nil, color: String? = nil) {
        self.title = title
        self.color = color
    }
}

/// What a mirrored tab looks like — used for both sides of the diff, so a
/// test can build a "desired" state as easily as the code reads one off a
/// `TabInfo`.
struct MirrorState: Equatable {
    var paneIDs: Set<String>
    var layout: LayoutNode?
    var paneStyles: [String: PaneStyle]
    var tabTitle: String?
    var tabColor: String?

    init(paneIDs: Set<String>, layout: LayoutNode?,
         paneStyles: [String: PaneStyle],
         tabTitle: String?, tabColor: String?) {
        self.paneIDs = paneIDs
        self.layout = layout
        self.paneStyles = paneStyles
        self.tabTitle = tabTitle
        self.tabColor = tabColor
    }

    /// `TabInfo.layout` is nil for an unsplit tab. Normalising that to a
    /// single `.leaf` here means nothing downstream needs the special case.
    init(tab: TabInfo) {
        paneIDs = Set(tab.panes.map(\.id))
        layout = tab.layout ?? tab.panes.first.map { .leaf(pane: $0.id) }
        paneStyles = Dictionary(uniqueKeysWithValues: tab.panes.map {
            ($0.id, PaneStyle(title: $0.title, color: $0.color))
        })
        tabTitle = tab.title
        tabColor = tab.color
    }
}

enum MirrorOperation: Equatable {
    case createPane(String)
    case removePane(String)
    case reshape(LayoutNode)
    case retitlePane(id: String, title: String?, color: String?)
    case retitleTab(title: String?, color: String?)
}

/// Turns "what the peer says its tab looks like" into the ordered edits that
/// make the local tab match. Pure: no views, no sockets, no main thread —
/// which is why the ordering rules below are testable at all.
enum RemoteTabMirror {
    /// Order is load-bearing:
    ///
    /// 1. **create** before **reshape** — the tree names panes that must
    ///    already exist.
    /// 2. **reshape** before **remove** — removing while the old tree still
    ///    references a pane orphans its view.
    /// 3. **retitle** last, and never for a pane created in this same plan:
    ///    a new pane is built with its style already applied, so emitting
    ///    both would make the plan's length depend on ordering rather than
    ///    on what changed.
    ///
    /// `paneIDs` is a `Set`, whose iteration order is not stable across
    /// runs, so every place below that turns a set into ops sorts it first
    /// — otherwise the plan (and hence its tests) would be flaky.
    static func plan(current: MirrorState, desired: MirrorState) -> [MirrorOperation] {
        var ops: [MirrorOperation] = []

        let added = desired.paneIDs.subtracting(current.paneIDs).sorted()
        let removed = current.paneIDs.subtracting(desired.paneIDs).sorted()

        ops += added.map { .createPane($0) }

        if current.layout != desired.layout, let layout = desired.layout {
            ops.append(.reshape(layout))
        }

        ops += removed.map { .removePane($0) }

        for id in desired.paneIDs.subtracting(added).sorted() {
            let new = desired.paneStyles[id] ?? PaneStyle()
            guard current.paneStyles[id] ?? PaneStyle() != new else { continue }
            ops.append(.retitlePane(id: id, title: new.title, color: new.color))
        }

        if current.tabTitle != desired.tabTitle || current.tabColor != desired.tabColor {
            ops.append(.retitleTab(title: desired.tabTitle, color: desired.tabColor))
        }
        return ops
    }
}
