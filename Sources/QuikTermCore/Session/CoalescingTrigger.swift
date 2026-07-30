import Foundation

/// Collapses a burst of "do this now" requests into at most two runs per
/// `interval`: one immediately (leading edge), and one more when the window
/// closes if anything was suppressed while it was open.
///
/// Leading-edge, deliberately: a plain trailing debounce would delay every
/// single request, and under a request *per frame* it would starve and never
/// run at all. This runs the first request of a burst at once -- so an
/// isolated event is as prompt as calling the action directly -- and caps a
/// storm at two runs per window instead of sixty.
///
/// `schedule` is injectable so tests can drive the window boundary by hand
/// rather than sleeping.
final class CoalescingTrigger {
    private let interval: TimeInterval
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let action: () -> Void
    private var windowOpen = false
    private var suppressed = false

    /// Runs so far. Exposed so a caller's wiring can be pinned by a test
    /// without reaching for a clock.
    private(set) var runCount = 0

    init(interval: TimeInterval,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         },
         action: @escaping () -> Void) {
        self.interval = interval
        self.schedule = schedule
        self.action = action
    }

    func fire() {
        guard !windowOpen else {
            suppressed = true
            return
        }
        windowOpen = true
        runCount += 1
        action()
        schedule(interval) { [weak self] in self?.closeWindow() }
    }

    private func closeWindow() {
        windowOpen = false
        guard suppressed else { return }
        suppressed = false
        // Re-entering `fire` (rather than calling `action` here) is what
        // opens a fresh window, so a request that never stops still costs one
        // run per interval instead of one per request.
        fire()
    }
}
