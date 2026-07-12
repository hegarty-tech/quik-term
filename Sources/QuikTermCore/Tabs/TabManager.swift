import AppKit

public final class Tab {
    public let id = UUID()
    public var title: String = "Terminal"
    public var lastCwd: String?
    public let view: NSView

    init(view: NSView, cwd: String?) {
        self.view = view
        self.lastCwd = cwd
    }

    /// Label shown in the tab bar: just the current directory's name,
    /// never the user@host shell title.
    public var displayTitle: String {
        if let cwd = lastCwd, !cwd.isEmpty {
            return Tab.directoryLabel(cwd)
        }
        // Shells that don't emit OSC 7 still put a path in the title,
        // e.g. "user@host: ~/work" — salvage the trailing path.
        if let range = title.range(of: ": ", options: .backwards) {
            let path = String(title[range.upperBound...])
            if path.hasPrefix("/") || path.hasPrefix("~") {
                return Tab.directoryLabel(path)
            }
        }
        return "Terminal"
    }

    private static func directoryLabel(_ path: String) -> String {
        if path == "~" || path == NSHomeDirectory() { return "~" }
        return (path as NSString).lastPathComponent
    }
}

public final class TabManager {
    private let viewFactory: (String?) -> NSView
    public private(set) var tabs: [Tab] = []
    public private(set) var activeIndex: Int = 0
    public var onChange: (() -> Void)?

    public init(viewFactory: @escaping (String?) -> NSView) {
        self.viewFactory = viewFactory
    }

    public var isEmpty: Bool { tabs.isEmpty }

    public var activeTab: Tab? {
        guard !tabs.isEmpty, tabs.indices.contains(activeIndex) else { return nil }
        return tabs[activeIndex]
    }

    @discardableResult
    public func newTab(cwd: String?) -> Tab {
        let tab = Tab(view: viewFactory(cwd), cwd: cwd)
        tabs.append(tab)
        activeIndex = tabs.count - 1
        onChange?()
        return tab
    }

    public func closeTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        tabs.remove(at: index)
        if tabs.isEmpty {
            activeIndex = 0
        } else if activeIndex >= tabs.count {
            activeIndex = tabs.count - 1
        } else if index < activeIndex {
            activeIndex -= 1
        }
        onChange?()
    }

    public func closeActiveTab() {
        guard !tabs.isEmpty else { return }
        closeTab(at: activeIndex)
    }

    public func select(index: Int) {
        guard tabs.indices.contains(index), index != activeIndex else { return }
        activeIndex = index
        onChange?()
    }

    public func selectNext() {
        guard tabs.count > 1 else { return }
        select(index: (activeIndex + 1) % tabs.count)
    }

    public func selectPrevious() {
        guard tabs.count > 1 else { return }
        select(index: (activeIndex + tabs.count - 1) % tabs.count)
    }

    public func tab(for view: NSView) -> Tab? {
        tabs.first { $0.view === view }
    }
}
