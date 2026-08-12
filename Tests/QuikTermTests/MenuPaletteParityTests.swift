import XCTest
import AppKit
import QuikTermControl
@testable import QuikTermCore

/// The palette should be a complete index of what the menu can do. This
/// caught nothing when it was written as prose in a plan -- New Browser Tab
/// was specified for the menu, the palette and cmd+shift+T, and only two of
/// the three landed.
final class MenuPaletteParityTests: XCTestCase {
    /// Menu titles whose palette wording differs on purpose.
    private let allowed: [String: String] = [
        "Show/Hide Terminal": "Hide Terminal",
        "QuikTerm Help": "Help",
    ]

    private func makeDelegate() -> AppDelegate {
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        _ = delegate.tabManager.newTab(cwd: nil)
        return delegate
    }

    /// A menu title's palette counterpart is either the same name or the
    /// stem of a "Name: state" entry -- "Always on Top" matches "Always on
    /// Top: Off", and the "Slide-In Edge" submenu parent matches its
    /// children's "Slide-In Edge: Top ✓" entries. Exact-or-stem rather than
    /// a loose hasPrefix, so a short palette name can't accidentally
    /// satisfy an unrelated menu item.
    private func hasCounterpart(_ title: String, in names: [String]) -> Bool {
        names.contains { $0 == title || $0.hasPrefix(title + ": ") }
    }

    func testEveryMenuItemHasAPaletteCounterpart() {
        let delegate = makeDelegate()
        // Copy Remote URL only exists while remote is on; turn it on so
        // parity covers the conditional item too.
        delegate.config.remote.enabled = true
        let names = delegate.paletteActions().map(\.name)
        var missing: [String] = []

        // Top-level items only, deliberately: the two submenus today are
        // Slide-In Edge and Display, whose children are covered through
        // their parent by the stem rule ("Slide-In Edge" matches
        // "Slide-In Edge: Top ✓", "Display" matches "Display: Studio
        // Display ✓"). A future submenu whose children are not
        // "Parent: state" palette entries would slip past this walk
        // unchecked -- descend into `item.submenu` when that day comes.
        for item in delegate.buildMenu().items {
            guard !item.isSeparatorItem, !item.title.isEmpty else { continue }
            // macOS spells "this opens something" with a trailing ellipsis;
            // the palette drops it.
            let title = item.title.hasSuffix("…")
                ? String(item.title.dropLast()) : item.title
            if hasCounterpart(title, in: names) { continue }
            if let alias = allowed[item.title],
               hasCounterpart(alias, in: names) { continue }
            missing.append(item.title)
        }

        XCTAssertEqual(missing, [],
                       "menu items with no palette entry: \(missing)")
    }

    /// The palette's Copy Remote URL is a function of `config.remote.enabled`,
    /// exactly as the menu item is (see RemoteMenuTests).
    func testCopyRemoteURLPaletteEntryFollowsRemoteEnabled() {
        let delegate = makeDelegate()
        delegate.config.remote.enabled = false
        XCTAssertFalse(
            delegate.paletteActions().map(\.name).contains("Copy Remote URL"))
        delegate.config.remote.enabled = true
        XCTAssertTrue(
            delegate.paletteActions().map(\.name).contains("Copy Remote URL"))
    }

    /// The remote's action list is a deliberate allowlist, not a filtered
    /// view of the desktop's. Desktop-only actions must stay desktop-only.
    func testTheNewActionsDoNotReachTheRemotePalette() {
        let tabManager = TabManager(viewFactory: { _ in NSView() })
        _ = tabManager.newTab(cwd: nil)
        let remote = makeFacade(tabManager).paletteEntries().actions.map(\.name)
        XCTAssertFalse(remote.contains("New Browser Tab"))
        XCTAssertFalse(remote.contains("Copy Remote URL"))
        XCTAssertFalse(remote.contains("Install CLI"))
        // The sharpest of them: a remote client that could run this would make
        // this Mac dial a *third* machine with a Keychain credential it can
        // neither see nor supply. See `PeerPickerView`.
        XCTAssertFalse(remote.contains("Add Remote Tab"))
    }

    private func makeFacade(_ tabManager: TabManager) -> AppControlFacade {
        AppControlFacade(
            tabManager: tabManager, appVersion: "test",
            focusPane: { _ in }, persist: {},
            commandStore: CommandStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/commands.json")),
            savedTabStore: SavedTabStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("quikterm-tests-\(UUID().uuidString)/saved-tabs.json")),
            openSavedTab: { _ in }, saveActiveTab: { _ in },
            reloadConfig: {}, openExternally: { _ in },
            isOwnRemoteURL: { _ in false })
    }
}
