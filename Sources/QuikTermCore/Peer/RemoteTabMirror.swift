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
    /// — otherwise the plan (and hence its tests) would be flaky. The sort
    /// is `sortedPaneIDs`, not `sorted()`; see there for why.
    static func plan(current: MirrorState, desired: MirrorState) -> [MirrorOperation] {
        var ops: [MirrorOperation] = []

        let added = sortedPaneIDs(desired.paneIDs.subtracting(current.paneIDs))
        let removed = sortedPaneIDs(current.paneIDs.subtracting(desired.paneIDs))

        ops += added.map { .createPane($0) }

        // **No layout means no reshape, deliberately.** `MirrorState.init(tab:)`
        // leaves `layout` nil only when the peer reports a tab with zero panes
        // — a tab mid-teardown, seen between the last pane closing and the tab
        // itself disappearing. There is no tree to describe in that state, and
        // synthesising one (an empty split? a leaf naming a pane that is gone?)
        // would be a lie the very next push has to undo. The `removePane` ops
        // below carry the whole change: `RemoteTabHost.removePane` drops each
        // view from the tab directly rather than waiting for a reshape,
        // precisely so this case leaves nothing stranded on screen.
        if let layout = desired.layout, current.layout != layout {
            ops.append(.reshape(layout))
        }

        ops += removed.map { .removePane($0) }

        for id in sortedPaneIDs(desired.paneIDs.subtracting(added)) {
            let new = desired.paneStyles[id] ?? PaneStyle()
            guard current.paneStyles[id] ?? PaneStyle() != new else { continue }
            ops.append(.retitlePane(id: id, title: new.title, color: new.color))
        }

        if current.tabTitle != desired.tabTitle || current.tabColor != desired.tabColor {
            ops.append(.retitleTab(title: desired.tabTitle, color: desired.tabColor))
        }
        return ops
    }

    /// The one ordering for pane ids in this feature — used by every
    /// `.sorted()` this planner would otherwise do, and by
    /// `RemoteTabController.retryUnbuiltPanes`.
    ///
    /// A plain `sorted()` is *lexicographic*, which puts `%10` before `%2`.
    /// That is not a cosmetic complaint: these ids drive the order panes are
    /// created in, which is the order streams are allocated in, so at the
    /// 16-stream cap the panes that get built are whichever ones happen to
    /// sort first — and "the peer's tenth pane outranks its second" is
    /// arbitrary in a way the user has no way to predict. Ordering by the
    /// numeric suffix makes it the peer's own creation order instead.
    static func sortedPaneIDs<S: Sequence>(_ ids: S) -> [String] where S.Element == String {
        ids.sorted(by: paneIDPrecedes)
    }

    /// Numbered ids first and in numeric order; anything without a numeric
    /// suffix (nothing produces one today, but the ids come off the wire)
    /// falls back to lexicographic, which keeps this a total order rather
    /// than something `sorted(by:)` can trap on.
    static func paneIDPrecedes(_ a: String, _ b: String) -> Bool {
        switch (paneNumber(a), paneNumber(b)) {
        case let (x?, y?): return x == y ? a < b : x < y
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return a < b
        }
    }

    /// The trailing run of digits, as a number. Nil when there is none, or
    /// when it is too long to be an `Int` — both fall back to lexicographic.
    private static func paneNumber(_ id: String) -> Int? {
        let digits = id.reversed().prefix { $0.isNumber }.reversed()
        return digits.isEmpty ? nil : Int(String(digits))
    }
}
