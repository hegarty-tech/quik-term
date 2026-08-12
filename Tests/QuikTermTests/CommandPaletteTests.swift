import XCTest
import AppKit
@testable import QuikTermCore

final class CommandStoreTests: XCTestCase {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
            .appendingPathComponent("commands.json")
    }

    func testRoundTrip() {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(
            at: url.deletingLastPathComponent()) }
        let store = CommandStore(url: url)
        let commands = [
            PaletteCommand(name: "Status", command: "git status"),
            PaletteCommand(name: "Top", command: "htop"),
        ]
        store.save(commands)
        XCTAssertEqual(store.load(), commands)
    }

    func testMissingFileLoadsEmpty() {
        XCTAssertEqual(CommandStore(url: temporaryURL()).load(), [])
    }
}

final class CommandFilterTests: XCTestCase {
    private let commands = [
        PaletteCommand(name: "Git Status", command: "git status"),
        PaletteCommand(name: "Disk Usage", command: "du -sh ."),
        PaletteCommand(name: "Fetch All", command: "git fetch --all"),
    ]

    func testEmptyQueryMatchesAll() {
        XCTAssertEqual(CommandFilter.apply(query: "", to: commands).count, 3)
        XCTAssertEqual(CommandFilter.apply(query: "   ", to: commands).count, 3)
    }

    func testCaseInsensitiveSubstring() {
        XCTAssertEqual(
            CommandFilter.apply(query: "STATUS", to: commands).map(\.name),
            ["Git Status"])
    }

    func testAllTokensMustMatch() {
        XCTAssertEqual(
            CommandFilter.apply(query: "git fetch", to: commands).map(\.name),
            ["Fetch All"])
        XCTAssertTrue(CommandFilter.apply(query: "git zsh", to: commands).isEmpty)
    }

    func testMatchesCommandTextToo() {
        XCTAssertEqual(
            CommandFilter.apply(query: "du -sh", to: commands).map(\.name),
            ["Disk Usage"])
    }
}

final class CommandTemplateTests: XCTestCase {
    func testNoPlaceholders() {
        XCTAssertTrue(CommandTemplate.parameters(in: "git status").isEmpty)
    }

    func testParametersInOrderWithDefaults() {
        let params = CommandTemplate.parameters(
            in: "git checkout {branch:main} && git rebase {onto}")
        XCTAssertEqual(params, [
            CommandParameter(name: "branch", defaultValue: "main"),
            CommandParameter(name: "onto"),
        ])
    }

    func testDuplicatePlaceholderListedOnce() {
        let params = CommandTemplate.parameters(in: "echo {msg} {msg}")
        XCTAssertEqual(params, [CommandParameter(name: "msg")])
    }

    func testShellSyntaxIsNotAPlaceholder() {
        XCTAssertTrue(CommandTemplate.parameters(in: "echo ${HOME}").isEmpty)
        XCTAssertTrue(CommandTemplate.parameters(in: "awk '{print $1}'").isEmpty)
    }

    func testDefaultMayContainColons() {
        let params = CommandTemplate.parameters(in: "curl {url:http://x:8080}")
        XCTAssertEqual(params, [
            CommandParameter(name: "url", defaultValue: "http://x:8080"),
        ])
    }

    func testFillReplacesAllOccurrences() {
        XCTAssertEqual(
            CommandTemplate.fill("echo {msg} {msg}", values: ["msg": "hi"]),
            "echo hi hi")
    }

    func testFillFallsBackToDefault() {
        XCTAssertEqual(
            CommandTemplate.fill("git checkout {branch:main}", values: [:]),
            "git checkout main")
    }

    func testFillLeavesShellSyntaxAlone() {
        XCTAssertEqual(
            CommandTemplate.fill("echo ${HOME} {x}", values: ["x": "y"]),
            "echo ${HOME} y")
    }
}

final class CommandPaletteViewTests: XCTestCase {
    private var palette: CommandPaletteView!
    private let commands = [
        PaletteCommand(name: "Status", command: "git status"),
        PaletteCommand(name: "Pull", command: "git pull"),
        PaletteCommand(name: "Top", command: "htop"),
    ]

    override func setUp() {
        super.setUp()
        palette = CommandPaletteView()
        palette.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        palette.present(commands: commands)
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

    func testPresentShowsAllCommands() {
        XCTAssertTrue(palette.isActive)
        XCTAssertEqual(palette.filtered.count, 3)
        XCTAssertEqual(palette.selectedIndex, 0)
    }

    func testTypingFilters() {
        palette.searchField.stringValue = "git"
        palette.refilter()
        XCTAssertEqual(palette.filtered.map(\.name), ["Status", "Pull"])
        XCTAssertEqual(palette.selectedIndex, 0)
    }

    func testSelectionMovesAndClamps() {
        sendCommand(#selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(palette.selectedIndex, 1)
        sendCommand(#selector(NSResponder.moveDown(_:)))
        sendCommand(#selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(palette.selectedIndex, 2)
        sendCommand(#selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(palette.selectedIndex, 1)
    }

    func testEnterRunsSelectedAndDismisses() {
        var ran: String?
        palette.onRun = { ran = $0 }
        sendCommand(#selector(NSResponder.moveDown(_:)))
        sendCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(ran, "git pull")
        XCTAssertFalse(palette.isActive)
    }

    func testEscapeDismisses() {
        var dismissed = false
        palette.onDismiss = { dismissed = true }
        sendCommand(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(palette.isActive)
        XCTAssertTrue(dismissed)
    }

    func testCmdShiftPDismisses() {
        XCTAssertTrue(palette.handleKeyEquivalent(
            keyEvent("p", flags: [.command, .shift])))
        XCTAssertFalse(palette.isActive)
    }

    func testDeleteSelectedNotifiesChange() {
        var changed: [PaletteCommand]?
        palette.onCommandsChanged = { changed = $0 }
        XCTAssertTrue(palette.handleKeyEquivalent(
            keyEvent("\u{7F}", flags: .command, keyCode: 51)))
        XCTAssertEqual(changed?.map(\.name), ["Pull", "Top"])
        XCTAssertEqual(palette.filtered.count, 2)
    }

    func testAddCommandViaForm() {
        var changed: [PaletteCommand]?
        palette.onCommandsChanged = { changed = $0 }
        XCTAssertTrue(palette.handleKeyEquivalent(
            keyEvent("n", flags: .command)))
        XCTAssertEqual(palette.mode, .edit(existing: nil))
        palette.nameField.stringValue = "List"
        palette.commandField.stringValue = "ls -la"
        palette.saveForm()
        XCTAssertEqual(palette.mode, .list)
        XCTAssertEqual(changed?.last?.name, "List")
        XCTAssertEqual(palette.filtered.count, 4)
    }

    func testEditSelectedCommandKeepsID() {
        var changed: [PaletteCommand]?
        palette.onCommandsChanged = { changed = $0 }
        XCTAssertTrue(palette.handleKeyEquivalent(
            keyEvent("e", flags: .command)))
        XCTAssertEqual(palette.mode, .edit(existing: commands[0].id))
        palette.commandField.stringValue = "git status -sb"
        palette.saveForm()
        XCTAssertEqual(changed?.first?.id, commands[0].id)
        XCTAssertEqual(changed?.first?.command, "git status -sb")
    }

    func testEmptyFormFieldsDoNotSave() {
        var changed = false
        palette.onCommandsChanged = { _ in changed = true }
        palette.beginEdit(nil)
        palette.nameField.stringValue = "OnlyName"
        palette.saveForm()
        XCTAssertFalse(changed)
        XCTAssertEqual(palette.mode, .edit(existing: nil))
    }

    func testEscapeInFormReturnsToList() {
        palette.beginEdit(nil)
        _ = palette.control(palette.nameField, textView: NSTextView(),
                            doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(palette.mode, .list)
        XCTAssertTrue(palette.isActive)
    }

    func testPaletteShortcutsInactiveInFormMode() {
        palette.beginEdit(nil)
        XCTAssertFalse(palette.handleKeyEquivalent(
            keyEvent("n", flags: .command)))
    }

    func testTemplatedCommandPromptsForParams() {
        let templated = PaletteCommand(
            name: "Checkout", command: "git checkout {branch:main}")
        palette.present(commands: [templated])
        var ran: String?
        palette.onRun = { ran = $0 }

        sendCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(palette.mode, .params(templated))
        XCTAssertTrue(palette.isActive)
        XCTAssertNil(ran)
        XCTAssertEqual(palette.paramRows.map(\.label.stringValue), ["branch"])
        XCTAssertEqual(palette.paramRows.map(\.field.stringValue), ["main"])

        palette.paramRows[0].field.stringValue = "feature/x"
        palette.runWithParams()
        XCTAssertEqual(ran, "git checkout feature/x")
        XCTAssertFalse(palette.isActive)
        XCTAssertEqual(palette.mode, .list)
    }

    func testEscapeInParamsReturnsToList() {
        let templated = PaletteCommand(name: "Echo", command: "echo {msg}")
        palette.present(commands: [templated])
        var ran: String?
        palette.onRun = { ran = $0 }

        sendCommand(#selector(NSResponder.insertNewline(_:)))
        guard case .params = palette.mode else {
            return XCTFail("expected params mode")
        }
        _ = palette.control(palette.paramRows[0].field, textView: NSTextView(),
                            doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(palette.mode, .list)
        XCTAssertTrue(palette.isActive)
        XCTAssertNil(ran)
        XCTAssertTrue(palette.paramRows.isEmpty)
    }

    func testEnterInParamsFieldRuns() {
        let templated = PaletteCommand(name: "Echo", command: "echo {msg:hi}")
        palette.present(commands: [templated])
        var ran: String?
        palette.onRun = { ran = $0 }

        sendCommand(#selector(NSResponder.insertNewline(_:)))
        _ = palette.control(palette.paramRows[0].field, textView: NSTextView(),
                            doCommandBy: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(ran, "echo hi")
    }
}

final class CommandPaletteActionTests: XCTestCase {
    private var palette: CommandPaletteView!
    private var ran: [String] = []

    override func setUp() {
        super.setUp()
        ran = []
        palette = CommandPaletteView()
        palette.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        palette.present(
            commands: [PaletteCommand(name: "Status", command: "git status")],
            savedTabs: [],
            actions: [
                PaletteAction(name: "Hide Terminal", detail: "slide away") {
                    [weak self] in self?.ran.append("hide")
                },
                PaletteAction(name: "Reload Config", detail: "re-read config") {
                    [weak self] in self?.ran.append("reload")
                },
            ])
        palette.layoutSubtreeIfNeeded()
    }

    private func sendCommand(_ selector: Selector) {
        _ = palette.control(palette.searchField, textView: NSTextView(),
                            doCommandBy: selector)
    }

    func testActionsListedAfterCommands() {
        XCTAssertEqual(palette.filtered.map(\.name),
                       ["Status", "Hide Terminal", "Reload Config"])
    }

    func testEntriesGroupedByOrigin() {
        XCTAssertEqual(palette.groups.map(\.title),
                       ["Your Commands", "App Commands"])
        XCTAssertEqual(palette.groups[0].entries.map(\.name), ["Status"])
        XCTAssertEqual(palette.groups[1].entries.map(\.name),
                       ["Hide Terminal", "Reload Config"])
    }

    func testSingleGroupWhenFilterNarrows() {
        palette.searchField.stringValue = "re-read"
        palette.refilter()
        XCTAssertEqual(palette.groups.map(\.title), ["App Commands"])
    }

    func testEnterRunsActionAndDismisses() {
        sendCommand(#selector(NSResponder.moveDown(_:)))
        sendCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(ran, ["hide"])
        XCTAssertFalse(palette.isActive)
    }

    func testFilterFindsActionByDetail() {
        palette.searchField.stringValue = "re-read"
        palette.refilter()
        XCTAssertEqual(palette.filtered.map(\.name), ["Reload Config"])
    }

    func testDeleteAndEditIgnoredOnActions() {
        sendCommand(#selector(NSResponder.moveDown(_:)))
        palette.deleteSelected()
        XCTAssertEqual(palette.filtered.count, 3)
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "e", charactersIgnoringModifiers: "e",
            isARepeat: false, keyCode: 14)!
        XCTAssertTrue(palette.handleKeyEquivalent(event))
        XCTAssertEqual(palette.mode, .list)
    }
}

/// Bookmarks in the palette (Task 9). `CommandPaletteView.PaletteEntry` is
/// the desktop-only enum -- distinct from the wire `PalettePayload` that
/// `AppControlFacade.paletteEntries()` builds -- so these tests exercise the
/// view directly rather than anything remote-reachable.
final class CommandPaletteBookmarkTests: XCTestCase {
    private var palette: CommandPaletteView!
    private let marks = [
        Bookmark(name: "Docs", url: "https://example.test/docs"),
        Bookmark(name: "Status Page", url: "https://status.example.test"),
    ]

    override func setUp() {
        super.setUp()
        palette = CommandPaletteView()
        palette.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        palette.present(commands: [PaletteCommand(name: "Status", command: "git status")],
                        bookmarks: marks)
        palette.layoutSubtreeIfNeeded()
    }

    private func sendCommand(_ selector: Selector) {
        _ = palette.control(palette.searchField, textView: NSTextView(),
                            doCommandBy: selector)
    }

    func testBookmarksListedInTheirOwnGroup() {
        XCTAssertEqual(palette.groups.map(\.title), ["Your Commands", "Bookmarks"])
        XCTAssertEqual(palette.groups[1].entries.map(\.name), ["Docs", "Status Page"])
    }

    func testBookmarkDetailShowsTheURL() {
        let entry = palette.groups[1].entries[0]
        XCTAssertEqual(entry.detail, "open bookmark — https://example.test/docs")
    }

    func testFilterMatchesBookmarksByNameOrURL() {
        palette.searchField.stringValue = "status.example"
        palette.refilter()
        XCTAssertEqual(palette.filtered.map(\.name), ["Status Page"])
    }

    func testSelectingABookmarkDismissesAndCallsOnOpenBookmark() {
        var opened: Bookmark?
        palette.onOpenBookmark = { opened = $0 }
        sendCommand(#selector(NSResponder.moveDown(_:))) // off "Status" onto "Docs"
        sendCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(opened, marks[0])
        XCTAssertFalse(palette.isActive)
    }

    /// Bookmarks aren't authored in the palette, so cmd+delete on one is a
    /// no-op rather than silently deleting from `bookmarkStore`. Removing a
    /// bookmark is not implemented anywhere in v1 -- neither here nor in the
    /// book-icon menu, which only opens them -- so today it means editing
    /// bookmarks.json by hand.
    func testDeletingABookmarkIsANoOp() {
        sendCommand(#selector(NSResponder.moveDown(_:)))
        palette.deleteSelected()
        XCTAssertEqual(palette.groups.last?.entries.map(\.name), ["Docs", "Status Page"])
    }
}

final class PaletteActionCoverageTests: XCTestCase {
    func testPaletteActionsCoverAllMenuCapabilities() {
        let delegate = AppDelegate()
        let names = delegate.paletteActions().map(\.name)
        XCTAssertTrue(names.contains("Hide Terminal"))
        XCTAssertTrue(names.contains("New Browser Tab"))
        XCTAssertTrue(names.contains("Install CLI"))
        for edge in ["Top", "Bottom", "Left", "Right"] {
            XCTAssertTrue(
                names.contains { $0.hasPrefix("Slide-In Edge: \(edge)") },
                "missing edge action for \(edge)")
        }
        XCTAssertTrue(names.contains("Edit Config"))
        XCTAssertTrue(names.contains("Edit Ghostty Config"))
        XCTAssertTrue(names.contains("Reload Config"))
        XCTAssertTrue(names.contains { $0.hasPrefix("Launch at Login:") })
        XCTAssertTrue(names.contains { $0.hasPrefix("Always on Top:") })
        XCTAssertTrue(names.contains { $0.hasPrefix("Show in Dock:") })
        XCTAssertTrue(names.contains { $0.hasPrefix("Confirm Before Quit:") })
        XCTAssertTrue(names.contains("Help"))
        XCTAssertTrue(names.contains("Quit QuikTerm"))
        // Desktop-only, and deliberately absent from the remote payload --
        // see RemoteTabPickerTests and MenuPaletteParityTests.
        XCTAssertTrue(names.contains("Add Remote Tab"))
        for name in ["Main Display", "Follow Mouse"] {
            XCTAssertTrue(
                names.contains { $0.hasPrefix("Display: \(name)") },
                "missing display action for \(name)")
        }
        // 17 with remote disabled (the default here); Copy Remote URL joins
        // only while config.remote.enabled -- see MenuPaletteParityTests.
        // Display entries are excluded because their number follows the
        // attached monitors, not a deliberate choice; they are asserted
        // individually just above.
        XCTAssertEqual(
            names.filter { !$0.hasPrefix("Display: ") }.count, 17)
    }

    func testCurrentEdgeIsMarked() {
        let delegate = AppDelegate()
        let names = delegate.paletteActions().map(\.name)
        XCTAssertTrue(names.contains("Slide-In Edge: Top ✓"),
                      "default edge (top) should carry the checkmark")
    }

    func testCurrentScreenIsMarked() {
        let delegate = AppDelegate()
        let names = delegate.paletteActions().map(\.name)
        XCTAssertTrue(names.contains("Display: Main Display ✓"),
                      "default screen (main) should carry the checkmark")
    }

    /// A third dynamic mode must be a test failure, not a silently misplaced
    /// menu separator.
    func testDynamicModesAreTheFirstTwoScreenEntries() {
        let delegate = AppDelegate()
        XCTAssertEqual(
            delegate.screenChoiceEntries().filter(\.isMode).map(\.title),
            ["Main Display", "Follow Mouse"])
    }

    /// Undocked with a named display configured: the entry must still be
    /// listed and marked, or clicking "Main Display" silently destroys the
    /// user's setting.
    func testAnUnattachedConfiguredScreenIsStillListedAndMarked() {
        let delegate = AppDelegate()
        delegate.config.screen = .named("Nonexistent Display")
        let names = delegate.paletteActions().map(\.name)
        XCTAssertTrue(
            names.contains("Display: Nonexistent Display (not connected) ✓"),
            "an unattached configured display must still be listed and marked")
    }
}

/// Owner decision 2: "Save Tab As…" applies to every tab.
///
/// This suite used to pin the opposite -- a `canSaveTab` gate that hid the
/// entry (and swallowed cmd+shift+s inside the palette) for a browser tab,
/// because `SavedTab` could not represent one. `SavedTab.browserURL` fixed the
/// cause, so the gate is gone and only "wired up at all" remains.
final class PaletteSaveTabGateTests: XCTestCase {
    private func palette(wired: Bool) -> CommandPaletteView {
        let palette = CommandPaletteView()
        palette.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        if wired { palette.onSaveTab = { _ in } }
        palette.present(commands: [])
        return palette
    }

    func testSaveTabEntryIsOfferedWheneverItIsWiredUp() {
        XCTAssertEqual(palette(wired: true).filtered.map(\.name),
                       ["Save Tab As…"])
    }

    /// The only remaining reason to hide it: nothing is listening. (No
    /// production caller leaves it unwired; this pins the contract rather than
    /// a user-visible state.)
    func testSaveTabEntryIsAbsentWhenNothingIsWiredUp() {
        XCTAssertEqual(palette(wired: false).filtered.map(\.name), [])
    }

    func testCmdShiftSInsideThePaletteOpensTheFormWhenWiredUp() {
        let palette = palette(wired: true)
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "s", charactersIgnoringModifiers: "s",
            isARepeat: false, keyCode: 1)!
        XCTAssertTrue(palette.handleKeyEquivalent(event))
        XCTAssertEqual(palette.mode, .saveTab(existing: nil))
    }

    func testCmdShiftSInsideThePaletteIsIgnoredWhenNothingIsWiredUp() {
        let palette = palette(wired: false)
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "s", charactersIgnoringModifiers: "s",
            isARepeat: false, keyCode: 1)!
        XCTAssertFalse(palette.handleKeyEquivalent(event))
        XCTAssertEqual(palette.mode, .list)
    }
}

final class CommandPaletteIntegrationTests: XCTestCase {
    func testCmdShiftPTogglesPalette() {
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        // The palette reads the bookmark store on present; never the
        // developer's real bookmarks.json.
        BrowserTabWiringTests.redirectStores(delegate)
        _ = delegate.tabManager.newTab(cwd: nil)
        delegate.panelController = PanelController(
            config: .default, thickness: (450, 650))

        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "P", charactersIgnoringModifiers: "P",
            isARepeat: false, keyCode: 35)!
        XCTAssertTrue(delegate.handleShortcut(event))
        XCTAssertEqual(delegate.commandPalette?.isActive, true)

        // Second cmd+shift+p is claimed by the open palette and closes it.
        XCTAssertTrue(delegate.handleShortcut(event))
        XCTAssertEqual(delegate.commandPalette?.isActive, false)

        // Normal shortcuts flow again once the palette is gone.
        XCTAssertTrue(delegate.handleShortcut(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: 0, windowNumber: 0, context: nil,
            characters: "t", charactersIgnoringModifiers: "t",
            isARepeat: false, keyCode: 17)!))
        XCTAssertEqual(delegate.tabManager.tabs.count, 2)
    }
}
