#import "include/QuikTermCrashGuard.h"

#import <objc/runtime.h>
#import <os/log.h>
#import <stdatomic.h>

static _Atomic unsigned long qtSwallowedCount = 0;

BOOL QTInstallCrashGuard(Class cls, SEL selector) {
    if (cls == Nil || selector == NULL) {
        return NO;
    }
    Method method = class_getInstanceMethod(cls, selector);
    if (method == NULL) {
        return NO;
    }
    void (*original)(id, SEL, id) =
        (void (*)(id, SEL, id))method_getImplementation(method);
    IMP guarded = imp_implementationWithBlock(^(id target, id argument) {
        @try {
            original(target, selector, argument);
        } @catch (NSException *exception) {
            atomic_fetch_add_explicit(&qtSwallowedCount, 1, memory_order_relaxed);
            os_log_error(
                OS_LOG_DEFAULT,
                "QuikTerm crash guard swallowed %{public}@ in %{public}@ [%{public}@]: %{public}@",
                exception.name, NSStringFromSelector(selector), NSStringFromClass(cls),
                exception.reason);
        }
    });
    method_setImplementation(method, guarded);
    return YES;
}

BOOL QTInstallRemoteViewCrashGuard(void) {
    static BOOL installed = NO;
    if (installed) {
        return YES;
    }
    installed = QTInstallCrashGuard(
        NSClassFromString(@"NSRemoteView"),
        NSSelectorFromString(@"containingWindowWillOrderOnScreen:"));
    return installed;
}

unsigned long QTCrashGuardSwallowedCount(void) {
    return atomic_load_explicit(&qtSwallowedCount, memory_order_relaxed);
}
