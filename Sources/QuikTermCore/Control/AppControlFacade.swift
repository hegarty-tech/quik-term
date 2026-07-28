import AppKit
import QuikTermControl

/// Anything a pane view can be asked for a user-set title. Lets
/// `paneCustomTitle` be exercised in tests with a bare fake view instead of
/// a real `PaneContainer` (which needs a live ghostty surface to build).
protocol CustomTitledPane: AnyObject {
    var customTitle: String? { get }
}

extension PaneContainer: CustomTitledPane {}

/// Pure so it's testable without AppKit view-tree ceremony: the pane's
/// user-set title (browser parity with the desktop title strip), or nil for
/// panes without one.
func paneCustomTitle(_ pane: NSView) -> String? {
    (pane as? CustomTitledPane)?.customTitle
}

/// Live AppFacade over TabManager. Handle registries live here so ids
/// stay stable for the app's lifetime regardless of tab order.
final class AppControlFacade: AppFacade {
    private let tabManager: TabManager
    private let version: String
    private let focusPane: (NSView) -> Void
    private let persist: () -> Void
    private let paneIDs = ControlIDRegistry<NSView>(prefix: "%")
    private let tabIDs = ControlIDRegistry<Tab>(prefix: "@")

    init(tabManager: TabManager, appVersion: String,
         focusPane: @escaping (NSView) -> Void,
         persist: @escaping () -> Void) {
        self.tabManager = tabManager
        self.version = appVersion
        self.focusPane = focusPane
        self.persist = persist
    }

    func appVersion() -> String { version }

    func listTabs() -> [TabInfo] {
        tabManager.tabs.enumerated().map { index, tab in
            TabInfo(
                id: tabIDs.id(for: tab),
                position: index + 1,
                title: tab.customName ?? tab.title,
                active: index == tabManager.activeIndex,
                panes: tab.panes.map { pane in
                    let surface = pane.paneSurface
                    return PaneInfo(
                        id: paneIDs.id(for: pane),
                        name: paneCustomTitle(pane),
                        pwd: surface?.currentPwd,
                        busy: surface.map(isBusy) ?? false,
                        focused: index == tabManager.activeIndex && pane === tab.activePane,
                        width: Int(pane.frame.width),
                        height: Int(pane.frame.height),
                        title: paneCustomTitle(pane))
                },
                color: tab.color?.rawValue,
                layout: tab.view.subviews.first.map(layoutNode))
        }
    }

    /// Walks the live pane/split view tree into the wire `LayoutNode`
    /// shape; leaf ids come from the same `paneIDs` registry `listTabs()`
    /// uses, so they match the panes reported alongside the layout.
    private func layoutNode(_ node: NSView) -> LayoutNode {
        if let split = node as? PaneSplitView, split.arrangedSubviews.count == 2 {
            let extent = split.totalExtent
            let ratio = extent > 0 ? Double(split.dividerPosition / extent) : 0.5
            return .split(sideBySide: split.isVertical, ratio: ratio,
                          first: layoutNode(split.arrangedSubviews[0]),
                          second: layoutNode(split.arrangedSubviews[1]))
        }
        return .leaf(pane: paneIDs.id(for: node))
    }

    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) {
        let tab = tabManager.newTab(cwd: cwd ?? tabManager.activeTab?.lastCwd)
        if let title { tab.customName = title }
        persist()
        return (tabIDs.id(for: tab),
                // Tab.init guarantees >=1 pane; fallback is unreachable.
                tab.panes.first.map { paneIDs.id(for: $0) } ?? "%0")
    }

    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        switch resolvePane(pane) {
        case .failure(let failure): return .failure(failure)
        case .success(let target):
            guard let newPane = tabManager.split(
                pane: target, cwd: target.paneSurface?.currentPwd, sideBySide: sideBySide)
            else { return .failure(.init(code: .notFound, message: "pane vanished")) }
            if let name, let container = newPane as? PaneContainer {
                container.customTitle = name
            }
            persist()
            return .success(paneIDs.id(for: newPane))
        }
    }

    func focus(target: String) -> ControlFailure? {
        if target.hasPrefix("@") {
            guard let tab = tabIDs.object(for: target),
                  let index = tabManager.tabs.firstIndex(where: { $0 === tab })
            else { return notFound(target) }
            tabManager.select(index: index)
            return nil
        }
        guard let pane = paneIDs.object(for: target),
              let tab = tabManager.tab(for: pane),
              let index = tabManager.tabs.firstIndex(where: { $0 === tab })
        else { return notFound(target) }
        tabManager.select(index: index)
        tab.activePane = pane
        focusPane(pane)
        return nil
    }

    func close(target: String) -> ControlFailure? {
        if target.hasPrefix("@") {
            guard let tab = tabIDs.object(for: target),
                  let index = tabManager.tabs.firstIndex(where: { $0 === tab })
            else { return notFound(target) }
            tabManager.closeTab(at: index)
        } else {
            guard let pane = paneIDs.object(for: target) else { return notFound(target) }
            tabManager.closePane(pane)
        }
        persist()
        return nil
    }

    func namePane(_ pane: String?, name: String) -> ControlFailure? {
        switch resolvePane(pane) {
        case .failure(let failure): return failure
        case .success(let target):
            guard let container = target as? PaneContainer else {
                return ControlFailure(code: .notFound, message: "pane has no title bar")
            }
            container.customTitle = name
            persist()
            return nil
        }
    }

    func titleTab(_ tab: String, title: String) -> ControlFailure? {
        guard let target = tabIDs.object(for: tab) else { return notFound(tab) }
        target.customName = title
        tabManager.onChange?() // repaint the tab bar
        persist()
        return nil
    }

    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> {
        resolvePane(pane).map { $0.paneSurface.map(isBusy) ?? false }
    }

    func run(pane: String?, command: String) -> ControlFailure? {
        switch resolvePane(pane) {
        case .failure(let failure): return failure
        case .success(let target):
            guard let surface = target.paneSurface else {
                return ControlFailure(code: .notFound, message: "pane has no surface")
            }
            surface.run(command: command)
            return nil
        }
    }

    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> {
        resolvePane(pane).flatMap { target in
            guard let surface = target.paneSurface,
                  let text = surface.readScreenText(historyLines: history)
            else { return .failure(.init(code: .notFound, message: "pane has no surface")) }
            return .success(text)
        }
    }

    func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
        resolvePane(target).flatMap { pane in
            guard let session = pane.paneSurface?.muxSession else {
                return .failure(.init(code: .notFound,
                                      message: "pane has no mux session"))
            }
            return .success(session)
        }
    }

    // MARK: - Helpers

    /// nil handle = focused pane of the active tab.
    private func resolvePane(_ handle: String?) -> Result<NSView, ControlFailure> {
        if let handle {
            guard let pane = paneIDs.object(for: handle) else {
                return .failure(.init(code: .notFound, message: "no pane \(handle)"))
            }
            return .success(pane)
        }
        guard let pane = tabManager.activeTab?.activePane else {
            return .failure(.init(code: .notFound, message: "no focused pane"))
        }
        return .success(pane)
    }

    private func isBusy(_ surface: GhosttySurfaceView) -> Bool {
        surface.foregroundCommand != nil
    }

    private func notFound(_ handle: String) -> ControlFailure {
        ControlFailure(code: .notFound, message: "no \(handle.hasPrefix("@") ? "tab" : "pane") \(handle)")
    }
}
