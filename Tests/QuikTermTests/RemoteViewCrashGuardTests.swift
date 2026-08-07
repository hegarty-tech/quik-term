import AppKit
import QuikTermCrashGuard
import XCTest

/// macOS 27 betas (26A5378n/26A5388g) ship a ViewBridge bug: an AutoFill
/// completion-list NSRemoteView with no containing window observes
/// window-order notifications globally, and asserts ("notified of
/// <NSStatusBarWindow> but expected (null)") when any unrelated window
/// orders on screen. The uncaught NSInternalInconsistencyException kills
/// the app — that took down v1.0.7 (macOS 26) and v1.2.1 (macOS 27),
/// and on 27 the NSAutoFillHeuristicControllerEnabled opt-out no longer
/// prevents the view from attaching. QTInstallRemoteViewCrashGuard wraps
/// the one asserting method so the exception dies there instead of us.
///
/// NSRemoteView itself cannot be safely instantiated outside a ViewBridge
/// service context (-init asserts, +alloc alone segfaults on first
/// message), so the guard behavior is verified through QTInstallCrashGuard
/// on probe classes and only the real installation on NSRemoteView.
final class RemoteViewCrashGuardTests: XCTestCase {
    func testInstallSucceedsAndIsIdempotent() {
        XCTAssertTrue(QTInstallRemoteViewCrashGuard())
        XCTAssertTrue(QTInstallRemoteViewCrashGuard())
    }

    func testInstallOnMissingClassOrSelectorFailsCleanly() {
        XCTAssertFalse(QTInstallCrashGuard(nil, NSSelectorFromString("description")))
        XCTAssertFalse(
            QTInstallCrashGuard(ThrowingProbe.self, NSSelectorFromString("qtNoSuchSelector:")))
    }

    /// The production scenario in miniature: the guarded method raises the
    /// same NSInternalInconsistencyException the ViewBridge assertion does.
    /// Without the guard the exception escapes and this test fails.
    func testGuardSwallowsExceptionFromGuardedMethod() {
        XCTAssertTrue(
            QTInstallCrashGuard(ThrowingProbe.self, #selector(ThrowingProbe.poke(_:))))
        let before = QTCrashGuardSwallowedCount()
        ThrowingProbe().poke(nil)
        XCTAssertEqual(QTCrashGuardSwallowedCount(), before + 1)
    }

    func testGuardPassesThroughWhenNothingThrows() {
        XCTAssertTrue(
            QTInstallCrashGuard(QuietProbe.self, #selector(QuietProbe.poke(_:))))
        let before = QTCrashGuardSwallowedCount()
        let probe = QuietProbe()
        probe.poke("payload")
        XCTAssertEqual(probe.received as? String, "payload")
        XCTAssertEqual(QTCrashGuardSwallowedCount(), before)
    }
}

/// Raises the exception class the ViewBridge assertion produces.
private class ThrowingProbe: NSObject {
    @objc dynamic func poke(_ argument: Any?) {
        NSException(
            name: .internalInconsistencyException,
            reason: "assertion failed: test stand-in for NSRemoteView",
            userInfo: nil
        ).raise()
    }
}

/// Records its argument so the pass-through path is observable.
private class QuietProbe: NSObject {
    var received: Any?
    @objc dynamic func poke(_ argument: Any?) {
        received = argument
    }
}
