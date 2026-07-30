import XCTest
import AppKit
@testable import QuikTermCore

final class HelpViewTests: XCTestCase {
    private func keyEvent(_ chars: String, _ flags: NSEvent.ModifierFlags,
                          keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: keyCode)!
    }

    private func haystack(_ config: QuikConfig) -> String {
        HelpView.sections(config: config).map { section in
            section.title + " " + section.items
                .map { $0.key + " " + $0.text }.joined(separator: " ")
        }.joined(separator: " ")
    }

    func testSectionsCoverAllFeatures() {
        let hay = haystack(.default)
        // Every config key must appear in the reference section.
        for needle in ["cmd+shift+p", "cmd+shift+f", "cmd+shift+s",
                       "cmd+d", "cmd+click", "open_with", "ai_notify",
                       "cmd+t", "cmd+ctrl+arrows", "Edit Ghostty Config",
                       "Your Commands", "App Commands",
                       "edge = ", "hotkey = ", "screen = ",
                       "animation_duration = ", "always_on_top = ",
                       "show_in_dock = ", "confirm_quit = ",
                       "ai_clis = ", "[open_with]",
                       "open_links_in_browser_tab = "] {
            XCTAssertTrue(hay.contains(needle), "help is missing \(needle)")
        }
    }

    /// Every chord Task 9 wired up (cmd+l, cmd+r, cmd+shift+t, and cmd+d's
    /// contextual meaning) must be documented -- an undocumented contextual
    /// chord is a trap.
    func testBrowserSectionDocumentsEveryChord() {
        let hay = haystack(.default)
        for needle in ["cmd+shift+t", "cmd+l", "cmd+r",
                       "bookmark this page"] {
            XCTAssertTrue(hay.contains(needle), "help is missing \(needle)")
        }
    }

    /// The inspector is reached from the web view's context menu
    /// (`isInspectable = true`); there is no key equivalent, because Safari's
    /// cmd+opt+i comes from its Develop *menu* and QuikTerm is LSUIElement
    /// with no main menu. Help used to claim the chord -- worse than leaving
    /// it undocumented.
    func testWebInspectorIsDocumentedAsAContextMenuNotAChord() {
        let hay = haystack(.default)
        XCTAssertTrue(hay.contains("web inspector"))
        XCTAssertTrue(hay.contains("right-click → Inspect"))
        XCTAssertFalse(hay.contains("cmd+opt+i"),
                       "nothing implements cmd+opt+i, so help must not promise it")
    }

    /// Owner decision 2: cmd+shift+s applies to every tab again. Help used to
    /// say the chord "doesn't apply to a browser tab" and beeps -- true of the
    /// code at the time, and the code was what was wrong.
    func testSaveTabIsDocumentedAsApplyingToBrowserTabsToo() {
        let hay = haystack(.default)
        XCTAssertTrue(hay.contains("cmd+shift+s"))
        XCTAssertFalse(hay.contains("doesn't apply to a browser tab"),
                       "cmd+shift+s saves a browser tab now, so help must not deny it")
        XCTAssertTrue(hay.contains("a browser tab saves its URL"),
                      "help must say what a browser tab's save records")
    }

    func testSectionsReflectUserConfig() {
        var config = QuikConfig.default
        config.hotkey = "cmd+f12"
        config.edge = .left
        config.alwaysOnTop = false
        config.aiNotify = false
        config.aiCLIs = ["claude", "myagent"]
        config.openWith = ["md": "Typora"]
        config.showInDock = true

        let sections = HelpView.sections(config: config)
        XCTAssertEqual(sections.first?.items.first?.key, "cmd+f12")
        let hay = haystack(config)
        XCTAssertTrue(hay.contains("currently left"))
        XCTAssertTrue(hay.contains("off — apps opened from the terminal"))
        XCTAssertTrue(hay.contains("claude, myagent"))
        XCTAssertTrue(hay.contains("off — ai_notify = true enables them"))
        XCTAssertTrue(hay.contains("md → Typora"))
        XCTAssertTrue(hay.contains("on — QuikTerm appears in the Dock"))
        // Config reference shows live values.
        XCTAssertTrue(hay.contains("edge = \"left\""))
        XCTAssertTrue(hay.contains("hotkey = \"cmd+f12\""))
        XCTAssertTrue(hay.contains("always_on_top = false"))
        XCTAssertFalse(hay.contains("ctrl+`"))
    }

    func testAttributedHelpRenders() {
        let text = HelpView.attributedHelp(config: .default).string
        XCTAssertTrue(text.contains("ctrl+`"))
        XCTAssertTrue(text.contains("Command palette"))
        XCTAssertTrue(text.contains("File browser"))
    }

    func testHandleKeyEquivalentTogglesAndSwallows() {
        let help = HelpView()
        help.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        help.present(config: .default)
        XCTAssertTrue(help.isActive)
        // Terminal shortcuts are swallowed while help is up.
        XCTAssertTrue(help.handleKeyEquivalent(keyEvent("t", .command)))
        XCTAssertTrue(help.isActive)
        // Plain keys pass through (scrolling, etc.).
        XCTAssertFalse(help.handleKeyEquivalent(keyEvent("a", [])))
        // cmd+h closes it again.
        XCTAssertTrue(help.handleKeyEquivalent(keyEvent("h", .command)))
        XCTAssertFalse(help.isActive)
    }

    func testCmdHTogglesViaAppShortcut() {
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        _ = delegate.tabManager.newTab(cwd: nil)
        delegate.panelController = PanelController(
            config: .default, thickness: (450, 650))

        let event = keyEvent("h", .command, keyCode: 4)
        XCTAssertTrue(delegate.handleShortcut(event))
        XCTAssertEqual(delegate.helpView?.isActive, true)

        XCTAssertTrue(delegate.handleShortcut(event))
        XCTAssertEqual(delegate.helpView?.isActive, false)
    }
}
