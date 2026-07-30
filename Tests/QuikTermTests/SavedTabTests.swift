import XCTest
import AppKit
@testable import QuikTermCore

final class SavedTabStoreTests: XCTestCase {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
            .appendingPathComponent("saved-tabs.json")
    }

    func testRoundTrip() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(
            at: url.deletingLastPathComponent()) }
        let store = SavedTabStore(url: url)
        let tabs = [SavedTab(
            name: "work",
            layout: .split(sideBySide: true, ratio: 0.5,
                           first: .leaf(cwd: "/tmp", command: "vim", zoom: 1,
                                       title: nil, color: nil),
                           second: .leaf(cwd: "/", command: nil, zoom: nil,
                                        title: nil, color: nil)),
            color: "red")]
        store.save(tabs)
        XCTAssertEqual(store.load(), tabs)
    }

    func testMissingFileLoadsEmpty() {
        XCTAssertEqual(SavedTabStore(url: temporaryURL()).load(), [])
    }

    // MARK: - Owner decision 2: a saved tab round-trips a browser tab

    func testBrowserURLRoundTrips() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(
            at: url.deletingLastPathComponent()) }
        let store = SavedTabStore(url: url)
        let tabs = [SavedTab(
            name: "docs",
            layout: .leaf(cwd: NSHomeDirectory(), command: nil, zoom: nil,
                          title: nil, color: nil),
            browserURL: "https://example.com/docs")]
        store.save(tabs)
        XCTAssertEqual(store.load(), tabs)
        XCTAssertEqual(store.load().first?.browserURL, "https://example.com/docs")
    }

    /// The owner has a real `saved-tabs.json`. `browserURL` is additive and
    /// optional, exactly like `TabSession.browserURL`, so an existing file
    /// must decode unchanged -- and read back as a terminal tab, not a
    /// never-navigated browser one.
    func testAnExistingFileWithoutBrowserURLDecodesUnchanged() throws {
        let json = #"""
        [{"color":"red","id":"3B2E1F0A-0000-4000-8000-000000000001",
          "layout":{"leaf":{"cwd":"/tmp"}},"name":"work"}]
        """#
        let tabs = try JSONDecoder().decode([SavedTab].self, from: Data(json.utf8))

        XCTAssertEqual(tabs.count, 1)
        XCTAssertEqual(tabs[0].name, "work")
        XCTAssertEqual(tabs[0].color, "red")
        XCTAssertNil(tabs[0].browserURL, "an old file is a terminal tab")
    }

    /// Browser-ness is the key's *presence*, never its value: a
    /// never-navigated browser tab saves as "" and must not come back as a
    /// terminal at $HOME. Same rule `TabSession.browserURL` follows.
    func testAnEmptyBrowserURLIsStillABrowserTab() throws {
        let saved = SavedTab(
            name: "blank",
            layout: .leaf(cwd: NSHomeDirectory(), command: nil, zoom: nil,
                          title: nil, color: nil),
            browserURL: "")
        let decoded = try JSONDecoder().decode(
            [SavedTab].self, from: JSONEncoder().encode([saved]))
        XCTAssertEqual(decoded.first?.browserURL, "")
        XCTAssertNotNil(decoded.first?.browserURL)
    }
}

final class TabCustomNameTests: XCTestCase {
    func testDisplayTitlePrefersCustomName() {
        let manager = TabManager(viewFactory: { _ in NSView() })
        let tab = manager.newTab(cwd: "/tmp/project")
        XCTAssertEqual(tab.displayTitle, "project")
        tab.customName = "work"
        XCTAssertEqual(tab.displayTitle, "work")
        tab.customName = nil
        XCTAssertEqual(tab.displayTitle, "project")
    }

    func testTabSessionNameRoundTrips() throws {
        var state = SessionState.default
        state.tabs = [TabSession(cwd: "/tmp", name: "work")]
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(SessionState.self, from: data)
        XCTAssertEqual(decoded.tabs.first?.name, "work")
    }

    func testOldSessionFileWithoutNameDecodes() throws {
        let json = #"{"tabs":[{"cwd":"/tmp"}],"activeTabIndex":0,"# +
            #""horizontalThickness":450,"verticalThickness":650}"#
        let decoded = try JSONDecoder().decode(
            SessionState.self, from: Data(json.utf8))
        XCTAssertNil(decoded.tabs.first?.name)
    }
}

final class CommandPaletteSavedTabTests: XCTestCase {
    private var palette: CommandPaletteView!
    private var opened: [SavedTab] = []
    private var savedNames: [String] = []
    private var changedTabs: [[SavedTab]] = []
    private let work = SavedTab(
        name: "work",
        layout: .split(sideBySide: true, ratio: 0.5,
                       first: .leaf(cwd: "/tmp/api", command: nil, zoom: nil,
                                   title: nil, color: nil),
                       second: .leaf(cwd: "/tmp/web", command: nil, zoom: nil,
                                    title: nil, color: nil)))

    override func setUp() {
        super.setUp()
        opened = []
        savedNames = []
        changedTabs = []
        palette = CommandPaletteView()
        palette.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        palette.onOpenTab = { [weak self] in self?.opened.append($0) }
        palette.onSaveTab = { [weak self] in self?.savedNames.append($0) }
        palette.onSavedTabsChanged = { [weak self] in self?.changedTabs.append($0) }
        palette.present(
            commands: [PaletteCommand(name: "Status", command: "git status")],
            savedTabs: [work])
        palette.layoutSubtreeIfNeeded()
    }

    private func sendCommand(_ selector: Selector) {
        _ = palette.control(palette.searchField, textView: NSTextView(),
                            doCommandBy: selector)
    }

    private func keyEvent(_ chars: String, flags: NSEvent.ModifierFlags,
                          keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: keyCode)!
    }

    func testEntriesIncludeTabsAndSaveAction() {
        XCTAssertEqual(palette.filtered.map(\.name),
                       ["Status", "work", "Save Tab As…"])
        XCTAssertEqual(palette.groups.map(\.title),
                       ["Your Commands", "Saved Tabs", "App Commands"])
    }

    func testSectionHeadersDoNotOverlapRows() {
        palette.layoutSubtreeIfNeeded()
        let document = palette.subviews
            .flatMap { $0.subviews }
            .compactMap { $0 as? NSScrollView }
            .first!.documentView!
        var listViews = document.subviews
            .filter { $0 is PaletteHeaderView || $0 is PaletteRowView }
        listViews.sort { $0.frame.minY < $1.frame.minY }
        XCTAssertEqual(listViews.count, 6) // 3 headers + 3 rows
        // Frames tile without gaps or overlap, and each header keeps
        // its label inside its own bounds (regression: flexible margins
        // pushed it over the neighboring row).
        var y: CGFloat = 0
        for view in listViews {
            XCTAssertEqual(view.frame.minY, y, accuracy: 0.5)
            y = view.frame.maxY
            if let header = view as? PaletteHeaderView {
                let label = header.subviews.first!
                XCTAssertTrue(header.bounds.contains(label.frame),
                              "header label escaped its bounds")
            }
        }
    }

    func testSaveActionAbsentWithoutHandler() {
        let bare = CommandPaletteView()
        bare.present(commands: [], savedTabs: [work])
        XCTAssertEqual(bare.filtered.map(\.name), ["work"])
    }

    func testFilterFindsSavedTabByNameAndDirs() {
        palette.searchField.stringValue = "web"
        palette.refilter()
        XCTAssertEqual(palette.filtered.map(\.name), ["work"])
        palette.searchField.stringValue = "tab"
        palette.refilter()
        XCTAssertEqual(palette.filtered.map(\.name), ["work", "Save Tab As…"])
    }

    func testEnterOpensSavedTabAndDismisses() {
        sendCommand(#selector(NSResponder.moveDown(_:)))
        sendCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(opened.map(\.name), ["work"])
        XCTAssertFalse(palette.isActive)
    }

    func testSaveTabFlow() {
        sendCommand(#selector(NSResponder.moveDown(_:)))
        sendCommand(#selector(NSResponder.moveDown(_:)))
        sendCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(palette.mode, .saveTab(existing: nil))
        palette.nameField.stringValue = "review setup"
        palette.saveForm()
        XCTAssertEqual(savedNames, ["review setup"])
        XCTAssertFalse(palette.isActive)
    }

    func testEmptyNameDoesNotSaveTab() {
        palette.beginSaveTab(existing: nil)
        palette.nameField.stringValue = "   "
        palette.saveForm()
        XCTAssertTrue(savedNames.isEmpty)
        XCTAssertEqual(palette.mode, .saveTab(existing: nil))
    }

    func testRenameSavedTabViaCmdE() {
        sendCommand(#selector(NSResponder.moveDown(_:)))
        XCTAssertTrue(palette.handleKeyEquivalent(
            keyEvent("e", flags: .command)))
        XCTAssertEqual(palette.mode, .saveTab(existing: work.id))
        palette.nameField.stringValue = "renamed"
        palette.saveForm()
        XCTAssertEqual(changedTabs.last?.map(\.name), ["renamed"])
        XCTAssertEqual(palette.mode, .list)
        XCTAssertTrue(palette.isActive)
        XCTAssertTrue(savedNames.isEmpty)
    }

    func testSaveTabFormPrefillsCurrentTabName() {
        palette.currentTabName = { "quik-term" }
        palette.beginSaveTab(existing: nil)
        XCTAssertEqual(palette.nameField.stringValue, "quik-term")
        // Renaming still shows the saved tab's own name.
        palette.beginSaveTab(existing: work)
        XCTAssertEqual(palette.nameField.stringValue, "work")
    }

    func testCmdShiftSOpensSaveTabForm() {
        XCTAssertTrue(palette.handleKeyEquivalent(
            keyEvent("s", flags: [.command, .shift])))
        XCTAssertEqual(palette.mode, .saveTab(existing: nil))
    }

    func testCmdShiftSSwallowedButInertInEditForm() {
        palette.beginEdit(nil)
        XCTAssertTrue(palette.handleKeyEquivalent(
            keyEvent("s", flags: [.command, .shift])))
        XCTAssertEqual(palette.mode, .edit(existing: nil))
    }

    func testCmdShiftSIgnoredWithoutHandler() {
        let bare = CommandPaletteView()
        bare.present(commands: [], savedTabs: [])
        XCTAssertFalse(bare.handleKeyEquivalent(
            keyEvent("s", flags: [.command, .shift])))
    }

    func testDeleteSavedTab() {
        sendCommand(#selector(NSResponder.moveDown(_:)))
        XCTAssertTrue(palette.handleKeyEquivalent(
            keyEvent("\u{7F}", flags: .command, keyCode: 51)))
        XCTAssertEqual(changedTabs.last, [])
        XCTAssertEqual(palette.filtered.map(\.name), ["Status", "Save Tab As…"])
    }
}

final class SavedTabIntegrationTests: XCTestCase {
    private func makeDelegate() -> AppDelegate {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        delegate.contentView = PanelContentView(tabBar: TabBarView())
        delegate.panelController = PanelController(
            config: .default, thickness: (450, 650))
        delegate.sessionStore = SessionStore(
            url: base.appendingPathComponent("session.json"))
        delegate.savedTabStore = SavedTabStore(
            url: base.appendingPathComponent("saved-tabs.json"))
        // cmd+shift+s presents the palette, which loads bookmarks; keep that
        // off the developer's real bookmarks.json.
        BrowserTabWiringTests.redirectStores(delegate, base: base)
        return delegate
    }

    func testSaveActiveTabNamesTabAndUpsertsByName() {
        let delegate = makeDelegate()
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        delegate.saveActiveTab(named: "work")
        XCTAssertEqual(delegate.tabManager.activeTab?.customName, "work")
        XCTAssertEqual(delegate.tabManager.activeTab?.displayTitle, "work")
        XCTAssertEqual(delegate.savedTabs.map(\.name), ["work"])
        XCTAssertEqual(delegate.savedTabStore.load().map(\.name), ["work"])

        delegate.saveActiveTab(named: "work")
        XCTAssertEqual(delegate.savedTabs.count, 1)
    }

    func testCmdShiftSShortcutOpensPaletteInSaveForm() {
        let delegate = makeDelegate()
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "S", charactersIgnoringModifiers: "S",
            isARepeat: false, keyCode: 1)!
        XCTAssertTrue(delegate.handleShortcut(event))
        XCTAssertEqual(delegate.commandPalette?.isActive, true)
        XCTAssertEqual(delegate.commandPalette?.mode, .saveTab(existing: nil))
    }

    func testOpenSavedTabSelectsExistingInsteadOfDuplicating() {
        let delegate = makeDelegate()
        let saved = SavedTab(
            name: "dev",
            layout: .leaf(cwd: NSHomeDirectory(), command: nil, zoom: nil,
                         title: nil, color: nil))
        delegate.openSavedTab(saved)
        XCTAssertEqual(delegate.tabManager.tabs.count, 1)

        // Move away, open again: selects the existing tab, no new one.
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        XCTAssertEqual(delegate.tabManager.activeIndex, 1)
        delegate.openSavedTab(saved)
        XCTAssertEqual(delegate.tabManager.tabs.count, 2)
        XCTAssertEqual(delegate.tabManager.activeIndex, 0)
        XCTAssertEqual(delegate.tabManager.activeTab?.customName, "dev")
    }

    func testOpenSavedTabFindsTabNamedBySaveActiveTab() {
        let delegate = makeDelegate()
        _ = delegate.tabManager.newTab(cwd: "/tmp")
        delegate.saveActiveTab(named: "work")
        let saved = delegate.savedTabs[0]
        delegate.openSavedTab(saved)
        XCTAssertEqual(delegate.tabManager.tabs.count, 1)
    }

    func testOpenSavedTabRebuildsSplitsWithName() {
        let delegate = makeDelegate()
        let layout = PaneLayoutSession.split(
            sideBySide: true, ratio: 0.5,
            first: .leaf(cwd: NSHomeDirectory(), command: nil, zoom: nil,
                        title: nil, color: nil),
            second: .leaf(cwd: NSHomeDirectory(), command: nil, zoom: nil,
                         title: nil, color: nil))
        delegate.openSavedTab(SavedTab(name: "dev", layout: layout, color: "red"))
        let tab = delegate.tabManager.activeTab
        XCTAssertEqual(tab?.customName, "dev")
        XCTAssertEqual(tab?.displayTitle, "dev")
        XCTAssertEqual(tab?.panes.count, 2)
        XCTAssertEqual(tab?.color, .red)
    }
}
