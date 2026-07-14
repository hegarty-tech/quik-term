import XCTest
import AppKit
@testable import QuikTermCore

final class AIActivityStateTests: XCTestCase {
    private func run(_ samples: [(ai: Bool, cpu: Bool)]) -> (state: AIPaneState, notifies: Int) {
        var state = AIPaneState()
        var notifies = 0
        for sample in samples {
            let step = AIActivity.step(state, aiRunning: sample.ai, cpuActive: sample.cpu)
            state = step.state
            if step.notify { notifies += 1 }
        }
        return (state, notifies)
    }

    func testNoAIStaysIdle() {
        let result = run([(false, false), (false, false)])
        XCTAssertEqual(result.state.phase, .idle)
        XCTAssertEqual(result.notifies, 0)
    }

    func testBusyThenQuietNotifiesOnce() {
        let result = run([
            (true, true), (true, true), (true, true),        // working
            (true, false), (true, false), (true, false),     // quiet
            (true, false), (true, false),                    // stays waiting
        ])
        XCTAssertEqual(result.state.phase, .waiting)
        XCTAssertEqual(result.notifies, 1)
    }

    func testFreshLaunchSittingAtPromptStaysSilent() {
        // AI appears but never does real work: waiting, no notification.
        let result = run([
            (true, false), (true, false), (true, false), (true, false),
        ])
        XCTAssertEqual(result.state.phase, .waiting)
        XCTAssertEqual(result.notifies, 0)
    }

    func testBriefStutterDoesNotNotify() {
        // Quiet gaps shorter than the threshold stay busy.
        let result = run([
            (true, true), (true, true),
            (true, false), (true, false),
            (true, true),
        ])
        XCTAssertEqual(result.state.phase, .busy)
        XCTAssertEqual(result.notifies, 0)
    }

    func testResumeWorkAfterWaitingThenQuietNotifiesAgain() {
        let result = run([
            (true, true), (true, true),
            (true, false), (true, false), (true, false),     // notify #1
            (true, true), (true, true),                      // user answered, working
            (true, false), (true, false), (true, false),     // notify #2
        ])
        XCTAssertEqual(result.notifies, 2)
    }

    func testAIExitResets() {
        var state = run([(true, true), (true, true)]).state
        let step = AIActivity.step(state, aiRunning: false, cpuActive: false)
        state = step.state
        XCTAssertEqual(state, AIPaneState())
        XCTAssertFalse(step.notify)
    }

    func testBellForcesWaitingAndNotifies() {
        let busy = run([(true, true), (true, true)]).state
        let step = AIActivity.bell(busy)
        XCTAssertEqual(step.state.phase, .waiting)
        XCTAssertTrue(step.notify)
    }

    func testBellWithoutAIIsIgnored() {
        let step = AIActivity.bell(AIPaneState())
        XCTAssertEqual(step.state.phase, .idle)
        XCTAssertFalse(step.notify)
    }
}

final class AIProcessNameTests: XCTestCase {
    func testDirectBinaryMatches() {
        let names = AIProcess.names(comm: "claude", argv: ["/usr/local/bin/claude"])
        XCTAssertTrue(names.contains("claude"))
    }

    func testInterpreterScriptMatches() {
        let names = AIProcess.names(
            comm: "node", argv: ["node", "/opt/homebrew/lib/gemini.js", "--flag"])
        XCTAssertTrue(names.contains("gemini"))
        XCTAssertTrue(names.contains("gemini.js"))
    }

    func testLoginShellDashStripped() {
        let names = AIProcess.names(comm: "zsh", argv: ["-zsh"])
        XCTAssertTrue(names.contains("zsh"))
        XCTAssertFalse(names.contains("-zsh"))
    }

    func testChainWalkFindsOwnProcess() {
        // The test runner itself, found by its own name from its own pid.
        let pid = getpid()
        guard let info = AIProcess.info(of: pid) else {
            return XCTFail("no process info for self")
        }
        let found = AIProcess.aiCLI(startingAt: pid,
                                    matching: [info.comm.lowercased()])
        XCTAssertEqual(found?.pid, pid)
    }

    func testChainWalkStopsWithoutMatch() {
        XCTAssertNil(AIProcess.aiCLI(startingAt: getpid(),
                                     matching: ["definitely-not-a-real-cli"]))
    }

    func testCPUTimeOfSelfIsPositive() {
        let time = AIProcess.cpuTimeNS(of: getpid())
        XCTAssertNotNil(time)
        XCTAssertGreaterThan(time ?? 0, 0)
    }
}

final class AIActivityMonitorTests: XCTestCase {
    private var monitor: AIActivityMonitor!
    private var pane = NSView()
    private var aiRunning = true
    private var cpuBusy = true
    private var notifications: [String] = []

    override func setUp() {
        super.setUp()
        monitor = AIActivityMonitor(aiNames: ["claude"])
        monitor.inspect = { [weak self] _ in
            (self?.aiRunning ?? false) ? ("claude", pid_t(999)) : nil
        }
        monitor.cpuActive = { [weak self] _ in self?.cpuBusy ?? false }
        monitor.onNotify = { [weak self] _, name in
            self?.notifications.append(name)
        }
    }

    private func tick(_ times: Int = 1) {
        for _ in 0..<times { monitor.tick(panes: [pane]) }
    }

    func testBusyThenQuietFlagsAttentionAndNotifies() {
        tick(2)                       // working
        cpuBusy = false
        tick(AIActivity.idleSamplesToWait)
        XCTAssertEqual(notifications, ["claude"])
        XCTAssertTrue(monitor.hasAttention(pane))
        XCTAssertTrue(monitor.hasAttention(anyOf: [NSView(), pane]))
    }

    func testResumingWorkKeepsAttentionUntilFocus() {
        tick(2)
        cpuBusy = false
        tick(AIActivity.idleSamplesToWait)
        XCTAssertTrue(monitor.hasAttention(pane))
        cpuBusy = true
        tick(3)                       // AI working again
        XCTAssertTrue(monitor.hasAttention(pane),
                      "badge persists through resumed work until the pane is focused")
        monitor.clearAttention(for: pane)   // focusing the pane is what clears it
        XCTAssertFalse(monitor.hasAttention(pane))
    }

    func testWatchingSuppressesNotificationAndBadge() {
        monitor.isUserWatching = { _ in true }
        tick(2)
        cpuBusy = false
        tick(AIActivity.idleSamplesToWait)
        XCTAssertTrue(notifications.isEmpty)
        XCTAssertFalse(monitor.hasAttention(pane))
    }

    func testClearAttentionFiresChangeCallback() {
        tick(2)
        cpuBusy = false
        tick(AIActivity.idleSamplesToWait)
        var changed = false
        monitor.onAttentionChanged = { changed = true }
        monitor.clearAttention(for: pane)
        XCTAssertFalse(monitor.hasAttention(pane))
        XCTAssertTrue(changed)
    }

    func testBellNotifiesImmediately() {
        tick(1)                       // AI known, still busy
        monitor.bell(pane: pane)
        XCTAssertEqual(notifications, ["claude"])
        XCTAssertTrue(monitor.hasAttention(pane))
    }

    func testBellOnNonAIPaneIgnored() {
        aiRunning = false
        tick(1)
        monitor.bell(pane: pane)
        XCTAssertTrue(notifications.isEmpty)
        XCTAssertFalse(monitor.hasAttention(pane))
    }

    func testAIExitClearsAttention() {
        tick(2)
        cpuBusy = false
        tick(AIActivity.idleSamplesToWait)
        XCTAssertTrue(monitor.hasAttention(pane))
        aiRunning = false
        tick()
        XCTAssertFalse(monitor.hasAttention(pane))
    }

    func testRemovedPaneIsPruned() {
        tick(2)
        cpuBusy = false
        tick(AIActivity.idleSamplesToWait)
        XCTAssertTrue(monitor.hasAttention(pane))
        monitor.tick(panes: [])       // pane closed
        XCTAssertFalse(monitor.hasAttention(pane))
    }

    func testFlagAttentionDirectly() {
        monitor.flagAttention(for: pane)
        XCTAssertTrue(monitor.hasAttention(pane))
        XCTAssertTrue(notifications.isEmpty)
    }
}

final class AIConfigTests: XCTestCase {
    func testDefaults() {
        let config = QuikConfig.default
        XCTAssertTrue(config.aiNotify)
        XCTAssertTrue(config.aiCLIs.contains("claude"))
    }

    func testParseOverrides() throws {
        let config = try QuikConfig.parse(toml: """
        ai_notify = false
        ai_clis = ["claude", "myagent"]
        """)
        XCTAssertFalse(config.aiNotify)
        XCTAssertEqual(config.aiCLIs, ["claude", "myagent"])
    }

    func testTomlStringRoundTrips() throws {
        var config = QuikConfig.default
        config.aiNotify = false
        config.aiCLIs = ["claude", "codex"]
        let reparsed = try QuikConfig.parse(toml: config.tomlString())
        XCTAssertEqual(reparsed, config)
    }
}
