import AppKit
import XCTest
@testable import QuikTermCore

/// The picker's own rungs: the duplicate-origin guard, forgetting a peer, and
/// the keyboard hand-off through `AppDelegate.handleShortcut`.
///
/// Separate from `RemoteTabPickerTests`, which is the end-to-end walk from the
/// palette action to a mirrored tab and needs a fake socket for all of it.
/// Nothing here connects to anything: these are the paths that must work
/// before a socket is ever opened.
final class PeerPickerTests: XCTestCase {
    private var base: URL!

    override func setUp() {
        super.setUp()
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-picker-\(UUID().uuidString)")
    }

    override func tearDown() {
        if let base { try? FileManager.default.removeItem(at: base) }
        super.tearDown()
    }

    private static let origin = "http://studio.example:7677"
    private static let token = String(repeating: "a1b2c3d4", count: 8) // 64 hex

    private func makeDelegate() -> AppDelegate {
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        delegate.contentView = PanelContentView(tabBar: TabBarView())
        delegate.panelController = PanelController(config: .default,
                                                   thickness: (450, 650))
        // Nothing here may touch the developer's real peers.json or the real
        // login Keychain — `peerConnections` is lazy and reads both.
        BrowserTabWiringTests.redirectStores(delegate, base: base)
        _ = delegate.tabManager.newTab(cwd: nil)
        return delegate
    }

    private func keyEvent(_ chars: String, _ flags: NSEvent.ModifierFlags,
                          keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: keyCode)!
    }

    // MARK: - The duplicate-origin guard (pure part)

    /// The two differences that carry no meaning get folded…
    func testOriginNormalisationFoldsTrailingSlashAndAuthorityCase() {
        XCTAssertEqual(PeerStore.normalizedOrigin("HTTPS://Studio.Example:7677/"),
                       PeerStore.normalizedOrigin("https://studio.example:7677"))
        XCTAssertEqual(PeerStore.normalizedOrigin(" ws://studio:7677/// "),
                       "ws://studio:7677")
    }

    /// …and the one that does is left alone: a path is case-sensitive, so two
    /// proxies at `/QuikTerm/ws` and `/quikterm/ws` stay two peers. Folding
    /// them would refuse a legitimate machine as a duplicate, which is worse
    /// than the duplicate row — there would be no way to add it at all.
    func testOriginNormalisationKeepsPathCase() {
        XCTAssertNotEqual(PeerStore.normalizedOrigin("https://studio:7677/QuikTerm/ws"),
                          PeerStore.normalizedOrigin("https://studio:7677/quikterm/ws"))
        XCTAssertEqual(PeerStore.normalizedOrigin("https://Studio:7677/QuikTerm/ws"),
                       "https://studio:7677/QuikTerm/ws")
    }

    func testMatchingPeerIsFoundThroughNormalisation() {
        let peers = [Peer(name: "studio", origin: Self.origin),
                     Peer(name: "laptop", origin: "ws://laptop.example:7677")]
        XCTAssertEqual(PeerStore.peer(matching: "HTTP://Studio.Example:7677/",
                                      in: peers)?.name, "studio")
        XCTAssertNil(PeerStore.peer(matching: "http://other.example:7677", in: peers))
    }

    // MARK: - The duplicate-origin guard (through the form)

    /// One machine, one row. The address is retyped in a different case with a
    /// trailing slash — the shape a pasted "Copy Remote URL" actually has next
    /// to a hand-typed one.
    func testAddingAnAlreadyPairedPeerRepresentsItInsteadOfDuplicating() throws {
        let delegate = makeDelegate()
        let existing = delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.peerTokens.setToken(Self.token, for: Self.origin)
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)

        picker.beginAddPeer()
        picker.nameField.stringValue = "studio again"
        picker.addressField.stringValue = "HTTP://Studio.Example:7677/"
        picker.tokenField.stringValue = String(repeating: "9f9f9f9f", count: 8)
        picker.saveForm()

        // One row, still the original one, still named what the user named it.
        XCTAssertEqual(delegate.peerStore.load().map(\.name), ["studio"])
        XCTAssertEqual(delegate.peerStore.load().map(\.id), [existing.id])
        // Re-presented: the form is gone, the existing row is on screen AND
        // selected, and the status says why.
        XCTAssertEqual(picker.mode, .peers)
        XCTAssertEqual(picker.selectedEntry, .peer(existing))
        XCTAssertTrue(picker.status.contains("already paired"), picker.status)
        // Handed over and done with, exactly as on the stored path.
        XCTAssertEqual(picker.tokenField.stringValue, "")
    }

    /// The credential half of the same rule: "Add" must not quietly become
    /// "replace this machine's token". A user rotating a token does it by
    /// forgetting the peer first — one visible destructive step.
    func testARepeatedAddNeverOverwritesTheStoredToken() throws {
        let delegate = makeDelegate()
        delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.peerTokens.setToken(Self.token, for: Self.origin)
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)

        picker.beginAddPeer()
        picker.addressField.stringValue = Self.origin
        picker.tokenField.stringValue = String(repeating: "9f9f9f9f", count: 8)
        picker.saveForm()

        XCTAssertEqual(delegate.peerTokens.token(for: Self.origin), Self.token)
    }

    /// A genuinely different machine is still added — the guard must not be a
    /// blanket refusal to add a second peer.
    func testADifferentOriginIsStillAdded() throws {
        let delegate = makeDelegate()
        delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)

        picker.beginAddPeer()
        picker.nameField.stringValue = "laptop"
        picker.addressField.stringValue = "http://laptop.example:7677"
        picker.saveForm()

        XCTAssertEqual(delegate.peerStore.load().map(\.name), ["studio", "laptop"])
    }

    // MARK: - Forgetting a peer

    /// ⌘⌫ on a peer row: the row, the stored peer and the Keychain item go
    /// together. Driven through `handleShortcut` so the whole rung — app
    /// monitor, picker, `PeerStore.remove`, `removeToken` — is what is tested,
    /// not just the view method.
    func testForgettingAPeerRemovesTheRowTheStoredPeerAndItsToken() throws {
        let delegate = makeDelegate()
        delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.peerStore.add(name: "laptop", origin: "ws://laptop.example:7677")
        delegate.peerTokens.setToken(Self.token, for: Self.origin)
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)
        XCTAssertEqual(picker.entries.map(\.name), ["studio", "laptop", "Add peer…"])

        // Row 0 is "studio", selected on presentation.
        XCTAssertTrue(delegate.handleShortcut(
            keyEvent("\u{7F}", .command, keyCode: 51)))

        XCTAssertEqual(delegate.peerStore.load().map(\.name), ["laptop"])
        XCTAssertNil(delegate.peerTokens.token(for: Self.origin))
        XCTAssertEqual(picker.entries.map(\.name), ["laptop", "Add peer…"])
        XCTAssertTrue(picker.isActive, "forgetting a peer must not close the picker")
        // The cursor stays put, so forgetting several in a row does not send
        // the selection back to the top between each one.
        XCTAssertEqual(picker.selectedIndex, 0)
    }

    /// "Add peer…" is not a thing that can be forgotten, and neither is a
    /// peer's *tab* — deleting one of those would mean closing a stranger's
    /// shell, which the mirror never does either.
    func testForgetIsAPeerRowOnly() throws {
        let delegate = makeDelegate()
        delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)

        picker.moveSelection(by: 1) // "Add peer…"
        XCTAssertEqual(picker.selectedEntry, .addPeer)
        XCTAssertTrue(delegate.handleShortcut(
            keyEvent("\u{7F}", .command, keyCode: 51)))
        XCTAssertEqual(delegate.peerStore.load().map(\.name), ["studio"])

        // And the form has no list to delete from at all.
        picker.beginAddPeer()
        picker.deleteSelected()
        XCTAssertEqual(delegate.peerStore.load().map(\.name), ["studio"])
    }

    // MARK: - The keyboard rung
    //
    // Modelled on `FileBrowserTests.testCommandShortcutsSwallowedOrHandedOver`
    // and `testCmdShiftFTogglesViaAppShortcut`: the view's own answers first,
    // then the same chords through the real `AppDelegate.handleShortcut`, so
    // the branch that routes to the picker is covered and not just the method
    // it routes to.

    func testCommandShortcutsSwallowedOrHandedOver() throws {
        let delegate = makeDelegate()
        delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)

        // Tab shortcuts must not fire underneath the picker.
        XCTAssertTrue(picker.handleKeyEquivalent(keyEvent("t", .command)))
        XCTAssertTrue(picker.isActive)
        // Plain keys stay with the filter field.
        XCTAssertFalse(picker.handleKeyEquivalent(keyEvent("a", [])))
        // The palette gets its own chord back, and the picker steps aside.
        XCTAssertFalse(picker.handleKeyEquivalent(
            keyEvent("p", [.command, .shift])))
        XCTAssertFalse(picker.isActive)
    }

    func testThePickerOwnsTheKeyboardViaTheAppShortcut() throws {
        let delegate = makeDelegate()
        delegate.peerStore.add(name: "studio", origin: Self.origin)
        delegate.addRemoteTab()
        let picker = try XCTUnwrap(delegate.peerPicker)

        // ⌘T is "new tab" for the app; while the picker is up it must be
        // swallowed and no tab may appear.
        XCTAssertTrue(delegate.handleShortcut(keyEvent("t", .command)))
        XCTAssertEqual(delegate.tabManager.tabs.count, 1)
        XCTAssertTrue(picker.isActive)

        // ⌘N is the picker's own, and reaches it through the same rung.
        XCTAssertTrue(delegate.handleShortcut(keyEvent("n", .command)))
        XCTAssertEqual(picker.mode, .addPeer)
        // …and only in the peer list: in the form it is swallowed, not acted
        // on, so it cannot reset what the user has typed.
        picker.nameField.stringValue = "studio"
        XCTAssertTrue(delegate.handleShortcut(keyEvent("n", .command)))
        XCTAssertEqual(picker.nameField.stringValue, "studio")

        // ⌘⇧P closes the picker and passes through to the palette.
        picker.exitForm()
        XCTAssertFalse(delegate.handleShortcut(keyEvent("p", [.command, .shift])))
        XCTAssertFalse(picker.isActive)
        // Closed, so the rung no longer claims anything: ⌘⇧F now reaches the
        // app itself.
        XCTAssertTrue(delegate.handleShortcut(keyEvent("f", [.command, .shift])))
        XCTAssertEqual(delegate.fileBrowser?.isActive, true)
    }
}
