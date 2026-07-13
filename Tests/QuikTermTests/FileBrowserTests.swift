import XCTest
import AppKit
@testable import QuikTermCore

final class FileBrowserTests: XCTestCase {
    private var root: URL!
    private var browser: FileBrowserView!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-fb-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("b_dir"),
                               withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("a_dir"),
                               withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("zeta.txt"))
        try Data().write(to: root.appendingPathComponent("Alpha.md"))
        try Data().write(to: root.appendingPathComponent(".hidden"))
        browser = FileBrowserView()
        browser.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func name(atRow row: Int) -> String? {
        (browser.outline.item(atRow: row) as? FileBrowserView.FileNode)?
            .url.lastPathComponent
    }

    private func keyEvent(_ chars: String, _ flags: NSEvent.ModifierFlags,
                          keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: keyCode)!
    }

    func testListSortsDirsFirstAndSkipsHidden() {
        browser.present(root: root)
        XCTAssertEqual(browser.outline.numberOfRows, 4)
        XCTAssertEqual((0..<4).compactMap(name(atRow:)),
                       ["a_dir", "b_dir", "Alpha.md", "zeta.txt"])
        XCTAssertEqual(browser.outline.selectedRow, 0)
    }

    func testEnterOnDirectoryChangesTerminalDirectory() {
        var cd: URL?
        var opened: URL?
        browser.onChangeDirectory = { cd = $0 }
        browser.onOpenFile = { opened = $0 }
        browser.present(root: root) // row 0 = a_dir
        browser.activateSelection()
        XCTAssertEqual(cd?.lastPathComponent, "a_dir")
        XCTAssertNil(opened)
        XCTAssertFalse(browser.isActive)
    }

    func testEnterOnFileOpensIt() {
        var cd: URL?
        var opened: URL?
        browser.onChangeDirectory = { cd = $0 }
        browser.onOpenFile = { opened = $0 }
        browser.present(root: root)
        browser.outline.selectRowIndexes([2], byExtendingSelection: false)
        browser.activateSelection()
        XCTAssertEqual(opened?.lastPathComponent, "Alpha.md")
        XCTAssertNil(cd)
        XCTAssertFalse(browser.isActive)
    }

    func testExpandDirectoryShowsChildrenInline() throws {
        try Data().write(to: root.appendingPathComponent("a_dir/inner.txt"))
        browser.present(root: root)
        browser.outline.expandItem(browser.outline.item(atRow: 0))
        XCTAssertEqual(browser.outline.numberOfRows, 5)
        XCTAssertEqual(name(atRow: 1), "inner.txt")
    }

    func testGoUpReRootsAtParent() {
        browser.present(root: root.appendingPathComponent("a_dir"))
        browser.goUp()
        XCTAssertEqual(browser.rootURL?.path, root.path)
        XCTAssertEqual(browser.outline.numberOfRows, 4)
    }

    func testCommandShortcutsSwallowedOrHandedOver() {
        browser.present(root: root)
        // Terminal shortcuts must not fire underneath the browser.
        XCTAssertTrue(browser.handleKeyEquivalent(keyEvent("t", .command)))
        XCTAssertTrue(browser.isActive)
        // Plain keys stay with the outline view.
        XCTAssertFalse(browser.handleKeyEquivalent(keyEvent("a", [])))
        // Palette shortcut closes the browser and passes through.
        XCTAssertFalse(browser.handleKeyEquivalent(
            keyEvent("p", [.command, .shift])))
        XCTAssertFalse(browser.isActive)
    }

    func testCmdShiftFDismisses() {
        browser.present(root: root)
        XCTAssertTrue(browser.handleKeyEquivalent(
            keyEvent("f", [.command, .shift])))
        XCTAssertFalse(browser.isActive)
    }

    func testCmdShiftFTogglesViaAppShortcut() {
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        let tab = delegate.tabManager.newTab(cwd: root.path)
        tab.lastCwd = root.path
        delegate.panelController = PanelController(
            config: .default, thickness: (450, 650))

        let event = keyEvent("F", [.command, .shift], keyCode: 3)
        XCTAssertTrue(delegate.handleShortcut(event))
        XCTAssertEqual(delegate.fileBrowser?.isActive, true)
        XCTAssertEqual(delegate.fileBrowser?.rootURL?.path, root.path)

        XCTAssertTrue(delegate.handleShortcut(event))
        XCTAssertEqual(delegate.fileBrowser?.isActive, false)
    }
}
