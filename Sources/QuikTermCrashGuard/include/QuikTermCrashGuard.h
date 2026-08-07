#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Wraps the private -[NSRemoteView containingWindowWillOrderOnScreen:] in an
/// ObjC @try/@catch. macOS 27 betas (26A5378n/26A5388g) let a windowless
/// AutoFill completion-list remote view observe window-order notifications
/// globally; its ViewBridge assertion ("notified of <NSStatusBarWindow> but
/// expected (null)") then escapes as an uncaught NSInternalInconsistencyException
/// and kills the host app. Apple has acknowledged the bug (fix promised in a
/// future OS update); until then the swallow keeps QuikTerm alive — the remote
/// view's window tracking is already stale, so ignoring the notification loses
/// nothing.
///
/// Returns YES when the wrapper is (or already was) installed, NO when the
/// private class or selector is missing — in that case nothing was touched.
FOUNDATION_EXPORT BOOL QTInstallRemoteViewCrashGuard(void);

/// The mechanism behind QTInstallRemoteViewCrashGuard, exposed so tests can
/// exercise the guard against a class they control (the real NSRemoteView
/// cannot be safely instantiated outside a ViewBridge service context).
/// Wraps `selector`'s implementation on `cls` in @try/@catch; a repeated
/// install wraps again, so callers install at most once per method.
/// The guarded selector must take exactly one object argument and return void.
FOUNDATION_EXPORT BOOL QTInstallCrashGuard(Class _Nullable cls, SEL _Nullable selector);

/// Diagnostic: how many exceptions all guards have swallowed in this process.
FOUNDATION_EXPORT unsigned long QTCrashGuardSwallowedCount(void);

NS_ASSUME_NONNULL_END
