import AppKit
import Darwin

/// Per-pane AI activity phase. `idle` means no AI CLI in the pane;
/// `busy` means one is running and doing work; `waiting` means it went
/// quiet — task finished or input needed.
public struct AIPaneState: Equatable {
    public enum Phase: Equatable { case idle, busy, waiting }
    public var phase: Phase = .idle
    public var busySamples = 0
    public var idleSamples = 0
    public init() {}
}

/// Pure busy/waiting state machine, stepped once per sample tick.
/// CPU quiet for `idleSamplesToWait` consecutive ticks flips busy →
/// waiting; `minBusySamples` of real work gate the notification so an
/// AI CLI sitting at its prompt since launch stays silent.
public enum AIActivity {
    public static let idleSamplesToWait = 3
    public static let minBusySamples = 2

    public struct Step: Equatable {
        public var state: AIPaneState
        public var notify: Bool
    }

    public static func step(_ state: AIPaneState,
                            aiRunning: Bool, cpuActive: Bool) -> Step {
        var s = state
        guard aiRunning else { return Step(state: AIPaneState(), notify: false) }
        switch s.phase {
        case .idle:
            s.phase = .busy
            s.busySamples = cpuActive ? 1 : 0
            s.idleSamples = cpuActive ? 0 : 1
            return Step(state: s, notify: false)
        case .busy:
            if cpuActive {
                s.busySamples += 1
                s.idleSamples = 0
                return Step(state: s, notify: false)
            }
            s.idleSamples += 1
            if s.idleSamples >= idleSamplesToWait {
                s.phase = .waiting
                return Step(state: s, notify: s.busySamples >= minBusySamples)
            }
            return Step(state: s, notify: false)
        case .waiting:
            if cpuActive {
                s.phase = .busy
                s.busySamples = 1
                s.idleSamples = 0
            }
            return Step(state: s, notify: false)
        }
    }

    /// A terminal bell from a pane running an AI CLI is an explicit
    /// "needs attention" — skip the idle heuristic.
    public static func bell(_ state: AIPaneState) -> Step {
        var s = state
        guard s.phase != .idle else { return Step(state: s, notify: false) }
        s.phase = .waiting
        s.idleSamples = idleSamplesToWait
        return Step(state: s, notify: true)
    }
}

/// Process-tree inspection for AI CLI detection (sysctl/libproc).
enum AIProcess {
    struct Info {
        var ppid: pid_t
        var comm: String
    }

    static func info(of pid: pid_t) -> Info? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var proc = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &proc, &size, nil, 0) == 0, size > 0 else { return nil }
        let comm = withUnsafeBytes(of: proc.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return Info(ppid: proc.kp_eproc.e_ppid, comm: comm)
    }

    /// Interpreters whose script name (argv[1]) identifies the real CLI —
    /// e.g. the gemini CLI runs as "node …/gemini.js".
    static let interpreters: Set<String> = [
        "node", "bun", "deno", "python", "python3", "ruby",
    ]

    /// Names that could identify the program: kernel comm plus argv
    /// basenames (pure logic, testable).
    static func names(comm: String, argv: [String]?) -> Set<String> {
        var names: Set<String> = [comm.lowercased()]
        if var first = (argv?.first.map { ($0 as NSString).lastPathComponent.lowercased() }) {
            if first.hasPrefix("-") { first.removeFirst() }
            names.insert(first)
            if interpreters.contains(first), let argv, argv.count > 1 {
                let script = (argv[1] as NSString).lastPathComponent.lowercased()
                names.insert(script)
                names.insert((script as NSString).deletingPathExtension)
            }
        }
        return names
    }

    /// Walks up the parent chain from `pid` looking for an AI CLI,
    /// stopping at the pane's shell. Covers both the CLI being the
    /// foreground process and it having spawned a foreground child.
    ///
    /// The shell check runs on comm alone, BEFORE the argv fetch: the
    /// 1.5s tick pays this walk for every pane, the common case is an
    /// idle shell, and `ForegroundCommand.argv` is the expensive half of
    /// a step (the KERN_PROCARGS2 sysctl pair, a buffer, a decode) — all
    /// of it spent, in that case, to learn what comm already said. The
    /// trade this buys: a process whose comm is a shell no longer has its
    /// argv consulted at all, so a copy of an AI CLI masquerading under a
    /// shell's comm is not found. Nothing real launches that way.
    ///
    /// `info`/`argv` default to the real sysctl probes; tests inject both
    /// to pin the ordering, which no assertion on the result alone could.
    static func aiCLI(startingAt pid: pid_t,
                      matching aiNames: Set<String>,
                      info: (pid_t) -> Info? = info(of:),
                      argv: (pid_t) -> [String]? = ForegroundCommand.argv(of:))
        -> (name: String, pid: pid_t)? {
        var current = pid
        for _ in 0..<6 {
            guard current > 1, let info = info(current) else { return nil }
            if ForegroundCommand.shells.contains(info.comm) { return nil }
            let candidates = names(comm: info.comm, argv: argv(current))
            if let match = candidates.first(where: { aiNames.contains($0) }) {
                return (match, current)
            }
            current = info.ppid
        }
        return nil
    }

    private static let timebase: mach_timebase_info_data_t = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return tb
    }()

    /// Cumulative user+system CPU time in nanoseconds.
    static func cpuTimeNS(of pid: pid_t) -> UInt64? {
        var usage = rusage_info_current()
        let ok = withUnsafeMutablePointer(to: &usage) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, $0) == 0
            }
        }
        guard ok else { return nil }
        let mach = usage.ri_user_time + usage.ri_system_time
        return mach * UInt64(timebase.numer) / UInt64(timebase.denom)
    }
}

/// Watches panes for AI CLIs (claude, codex, aider, …) and reports when
/// one stops working and waits for input: `onNotify` once per busy →
/// waiting transition, and a per-pane attention flag for the tab badge.
/// Drive it with `tick(panes:)` on a timer; `bell(pane:)` for explicit
/// terminal-bell signals.
public final class AIActivityMonitor {
    public var aiNames: Set<String>
    public var onNotify: ((NSView, String) -> Void)?
    public var onAttentionChanged: (() -> Void)?
    /// True while the user is already looking at the pane — suppresses
    /// both the notification and the badge.
    public var isUserWatching: (NSView) -> Bool = { _ in false }

    /// Test seams; nil uses the real process-tree/CPU probes.
    var inspect: ((NSView) -> (name: String, pid: pid_t)?)?
    var cpuActive: ((pid_t) -> Bool)?

    /// CPU time an AI process must burn per tick to count as working
    /// (15 ms ≈ 1% of the 1.5 s tick).
    static let cpuActiveThresholdNS: UInt64 = 15_000_000

    private var states: [ObjectIdentifier: AIPaneState] = [:]
    private var attentionSet: Set<ObjectIdentifier> = []
    private var lastCPUTime: [pid_t: UInt64] = [:]

    public init(aiNames: Set<String>) {
        self.aiNames = aiNames
    }

    public func tick(panes: [NSView]) {
        var seen = Set<ObjectIdentifier>()
        var seenPids = Set<pid_t>()
        var changed = false
        for pane in panes {
            let id = ObjectIdentifier(pane)
            seen.insert(id)
            let found = doInspect(pane)
            if let found { seenPids.insert(found.pid) }
            let active = found.map { doCPUActive($0.pid) } ?? false
            let step = AIActivity.step(states[id] ?? AIPaneState(),
                                       aiRunning: found != nil, cpuActive: active)
            states[id] = step.state
            // Clear the badge only when the AI CLI is gone. Resumed work
            // (waiting → busy) keeps it: the badge persists until the user
            // focuses the pane (clearAttention) or the pane closes.
            if step.state.phase == .idle, attentionSet.remove(id) != nil {
                changed = true
            }
            if step.notify, let found {
                deliver(pane: pane, id: id, name: found.name, changed: &changed)
            }
        }
        states = states.filter { seen.contains($0.key) }
        lastCPUTime = lastCPUTime.filter { seenPids.contains($0.key) }
        let stale = attentionSet.subtracting(seen)
        if !stale.isEmpty {
            attentionSet.subtract(stale)
            changed = true
        }
        if changed { onAttentionChanged?() }
    }

    public func bell(pane: NSView) {
        let id = ObjectIdentifier(pane)
        guard let state = states[id] else { return }
        let step = AIActivity.bell(state)
        states[id] = step.state
        guard step.notify, !attentionSet.contains(id),
              let found = doInspect(pane) else { return }
        var changed = false
        deliver(pane: pane, id: id, name: found.name, changed: &changed)
        if changed { onAttentionChanged?() }
    }

    /// Marks a pane as needing attention without a notification of our
    /// own (used for OSC desktop notifications the terminal sends).
    public func flagAttention(for pane: NSView) {
        if attentionSet.insert(ObjectIdentifier(pane)).inserted {
            onAttentionChanged?()
        }
    }

    public func clearAttention(for pane: NSView) {
        if attentionSet.remove(ObjectIdentifier(pane)) != nil {
            onAttentionChanged?()
        }
    }

    public func hasAttention(_ pane: NSView) -> Bool {
        attentionSet.contains(ObjectIdentifier(pane))
    }

    public func hasAttention(anyOf panes: [NSView]) -> Bool {
        panes.contains { hasAttention($0) }
    }

    private func deliver(pane: NSView, id: ObjectIdentifier,
                         name: String, changed: inout Bool) {
        guard !isUserWatching(pane) else { return }
        if attentionSet.insert(id).inserted { changed = true }
        onNotify?(pane, name)
    }

    private func doInspect(_ pane: NSView) -> (name: String, pid: pid_t)? {
        if let inspect { return inspect(pane) }
        guard let surfaceView = pane.paneSurface,
              let pid = surfaceView.foregroundProcessID else { return nil }
        return AIProcess.aiCLI(startingAt: pid, matching: aiNames)
    }

    private func doCPUActive(_ pid: pid_t) -> Bool {
        if let cpuActive { return cpuActive(pid) }
        guard let now = AIProcess.cpuTimeNS(of: pid) else { return false }
        defer { lastCPUTime[pid] = now }
        guard let prev = lastCPUTime[pid] else { return true }
        return now &- prev > Self.cpuActiveThresholdNS
    }
}
