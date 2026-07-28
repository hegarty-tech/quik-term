import XCTest
import AppKit
@testable import QuikTermCore

/// Regression guard for Task 15's "Copy Remote URL" menu item: it must be
/// a deterministic function of `config.remote.enabled`, present or absent
/// with no relaunch needed (see `applyConfig()`'s `statusItem.menu =
/// buildMenu()` rebuild on every config-mutating action, including
/// "Reload Config").
final class RemoteMenuTests: XCTestCase {
    private func makeDelegate() -> AppDelegate {
        let delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in NSView() })
        _ = delegate.tabManager.newTab(cwd: nil)
        return delegate
    }

    func testCopyRemoteURLItemAbsentWhenRemoteDisabled() {
        let delegate = makeDelegate()
        delegate.config.remote.enabled = false
        let menu = delegate.buildMenu()
        XCTAssertNil(menu.item(withTitle: "Copy Remote URL"))
    }

    func testCopyRemoteURLItemPresentWhenRemoteEnabled() {
        let delegate = makeDelegate()
        delegate.config.remote.enabled = true
        let menu = delegate.buildMenu()
        let item = menu.item(withTitle: "Copy Remote URL")
        XCTAssertNotNil(item)
        XCTAssertEqual(item?.action, #selector(AppDelegate.copyRemoteURL))
        XCTAssertTrue(item?.target === delegate)
    }

    /// The exact regression this test exists for: flipping `enabled` and
    /// rebuilding the menu (what `applyConfig()` does on every reload)
    /// toggles the item with no relaunch — building the menu once and
    /// reusing it would never pick up the change.
    func testMenuRebuildReflectsToggledRemoteEnabled() {
        let delegate = makeDelegate()
        delegate.config.remote.enabled = false
        XCTAssertNil(delegate.buildMenu().item(withTitle: "Copy Remote URL"))

        delegate.config.remote.enabled = true
        XCTAssertNotNil(delegate.buildMenu().item(withTitle: "Copy Remote URL"))

        delegate.config.remote.enabled = false
        XCTAssertNil(delegate.buildMenu().item(withTitle: "Copy Remote URL"))
    }

    /// The URL the menu item copies is `http://<host>:<port>/#<token>`, so
    /// an IPv6 bind (a Tailscale address is `fd7a:...`) has to be bracketed
    /// or the result isn't a URL at all — the same rule the server's Origin
    /// check applies when it reconstructs the expected origin.
    func testHostForURLBracketsIPv6Literals() {
        XCTAssertEqual(AppDelegate.hostForURL("127.0.0.1"), "127.0.0.1")
        XCTAssertEqual(AppDelegate.hostForURL("0.0.0.0"), "0.0.0.0")
        XCTAssertEqual(AppDelegate.hostForURL("quik.example.com"), "quik.example.com")
        XCTAssertEqual(AppDelegate.hostForURL("fd7a:115c:a1e0::1"), "[fd7a:115c:a1e0::1]")
        XCTAssertEqual(AppDelegate.hostForURL("::1"), "[::1]")
    }
}
