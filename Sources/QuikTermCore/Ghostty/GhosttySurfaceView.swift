import AppKit
import GhosttyKit

public final class GhosttySurfaceView: NSView {
    public private(set) var surface: ghostty_surface_t?
    weak var runtime: GhosttyRuntime?
    public var title: String = "Terminal"
    public var currentPwd: String?
    /// Fired when this surface becomes first responder — pane focus tracking.
    public var onFocus: (() -> Void)?
    /// Fired after `currentPwd` changes — lets a pane refresh its title strip.
    public var onPwdChanged: (() -> Void)?

    public init(runtime: GhosttyRuntime, workingDirectory: String?,
                command: String? = nil, environment: [String: String] = [:]) {
        self.runtime = runtime
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        // Accept files, text, and images dropped from Finder, browsers, etc.
        registerForDraggedTypes(Array(Self.dropTypes))

        guard let app = runtime.app else { return }
        var cfg = ghostty_surface_config_new()
        cfg.userdata = Unmanaged.passUnretained(self).toOpaque()
        cfg.platform_tag = GHOSTTY_PLATFORM_MACOS
        cfg.platform = ghostty_platform_u(
            macos: ghostty_platform_macos_s(
                nsview: Unmanaged.passUnretained(self).toOpaque()))
        cfg.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2.0)
        cfg.context = GHOSTTY_SURFACE_CONTEXT_TAB

        // C-string lifetimes: everything must outlive ghostty_surface_new, and
        // the count/content are dynamic — strdup + free beats withCString nesting.
        var cStrings: [UnsafeMutablePointer<CChar>] = []
        defer { cStrings.forEach { free($0) } }
        func keep(_ s: String) -> UnsafePointer<CChar> {
            let dup = strdup(s)!
            cStrings.append(dup)
            return UnsafePointer(dup)
        }
        if let wd = workingDirectory { cfg.working_directory = keep(wd) }
        if let command { cfg.command = keep(command) }
        var envVars = environment.map {
            ghostty_env_var_s(key: keep($0.key), value: keep($0.value))
        }
        if !envVars.isEmpty {
            envVars.withUnsafeMutableBufferPointer { buf in
                cfg.env_vars = buf.baseAddress
                cfg.env_var_count = buf.count
                self.surface = ghostty_surface_new(app, &cfg)
            }
        } else {
            self.surface = ghostty_surface_new(app, &cfg)
        }
        // libghostty installs its own layer on this NSView and renders on
        // its own thread; we never touch wantsLayer here.
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    /// Test seam: a view with no libghostty runtime, and therefore no
    /// `surface`. Nothing in production builds one — every real pane comes
    /// from `init(runtime:…)`, whose `runtime` stays non-optional precisely
    /// so a production caller cannot reach this state by accident. It exists
    /// because `swift test` cannot stand up a ghostty app headlessly, and
    /// the rules that involve no libghostty call at all (`foregroundSource`,
    /// `remoteSession`'s teardown) still need pinning.
    init(surfacelessForTesting: Void) {
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    }

    deinit {
        // Terminate the shell EXPLICITLY rather than relying on ARC to do
        // it: the remote broker holds a strong `PtySession` for every
        // attached connection, so dropping this view alone would leave the
        // shell running with no UI anywhere — invisible to `listTabs()`,
        // yet still fully interactive for the remote peer. "I closed that
        // tab" must mean "that shell is gone".
        //
        // deinit is the right hook because it is the one point every close
        // path funnels through: `TabManager.closePane` (pane collapse),
        // `closeTab` (whole tab), `AppControlFacade.closePane`, and window
        // teardown all just drop the view out of the hierarchy.
        // `terminate()` is idempotent and the broker's `onExit` fan-out
        // notifies any attached client.
        //
        // A MIRRORED pane inverts that rule, and both lines have to coexist:
        // `close()` DETACHES. The shell behind a mirrored pane is running on
        // another machine and belongs to that machine's owner, so closing
        // this view of it must no more kill it than closing a browser tab
        // kills the web server. The two are mutually exclusive in practice
        // (a pane is local or a mirror), so at most one of these does
        // anything.
        muxSession?.terminate()
        remoteSession?.close()
        if let surface { ghostty_surface_free(surface) }
    }

    public override var acceptsFirstResponder: Bool { true }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncSurfaceSize()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let surface else { return }
        let scale = window?.backingScaleFactor ?? 2.0
        ghostty_surface_set_content_scale(surface, Double(scale), Double(scale))
        syncSurfaceSize()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let surface, let screen = window?.screen,
              let number = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return }
        ghostty_surface_set_display_id(surface, number.uint32Value)
        syncSurfaceSize()
    }

    private func syncSurfaceSize() {
        guard let surface, bounds.width > 0, bounds.height > 0 else { return }
        let backing = convertToBacking(bounds.size)
        ghostty_surface_set_size(surface, UInt32(backing.width), UInt32(backing.height))
    }

    public override func becomeFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, true) }
        onFocus?()
        return super.becomeFirstResponder()
    }

    public override func resignFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, false) }
        return super.resignFirstResponder()
    }

    public func setOccluded(_ occluded: Bool) {
        if let surface { ghostty_surface_set_occlusion(surface, !occluded) }
    }

    /// Net font-zoom steps applied to this surface (0 = default size).
    /// Tracked here because libghostty exposes no font-size getter.
    public private(set) var zoomSteps: Int = 0

    /// Zooms the terminal font by `steps` points (positive = larger).
    public func adjustFontSize(steps: Int) {
        guard let surface, steps != 0 else { return }
        let action = steps > 0 ? "increase_font_size:1" : "decrease_font_size:1"
        for _ in 0..<abs(steps) {
            _ = action.withCString {
                ghostty_surface_binding_action(surface, $0, UInt(strlen($0)))
            }
        }
        zoomSteps += steps
    }

    public func resetFontSize() {
        guard let surface else { return }
        _ = "reset_font_size".withCString {
            ghostty_surface_binding_action(surface, $0, UInt(strlen($0)))
        }
        zoomSteps = 0
    }

    /// The app-owned pty session behind this pane (nil only if mux spawn
    /// failed and the pane fell back to a ghostty-spawned shell).
    public var muxSession: PtySession?

    /// The peer-backed session behind a *mirrored* pane. Mutually exclusive
    /// with `muxSession`: a pane is either local or a mirror, and a mirror
    /// leaves `muxSession` nil — already a supported state, see above.
    ///
    /// Deliberately a second property rather than a protocol over
    /// `PtySession`: the only thing the pane factory wants from either is
    /// `socketPath`, and every *other* question (kill the shell? what pid is
    /// in the foreground?) has an opposite answer for the two, which a shared
    /// protocol would invite callers to paper over.
    var remoteSession: RemotePaneSession?

    /// Shell-quoted command line of whatever is running in the foreground,
    /// or nil when the shell is idle.
    public var foregroundCommand: String? {
        guard let pid = foregroundProcessID else { return nil }
        return ForegroundCommand.capture(pid: UInt64(pid))
    }

    /// Where `foregroundProcessID` gets its answer. Split out from the
    /// property so the *rule* is testable: the property's last branch calls
    /// libghostty, which a headless `swift test` has no surface for, and a
    /// test that could only observe "nil" would pass just as happily with
    /// the mirror case deleted.
    enum ForegroundSource: Equatable {
        /// A local pane whose shell this app forked (`PtySession`).
        case mux
        /// A mirrored pane. There is NO local process to name: the shell
        /// runs on the peer, and the only local process is `quikterm-relay`.
        case mirror
        /// A pane ghostty spawned itself — ask libghostty.
        case surface
    }

    /// `mirror` is checked before `surface` on purpose. Falling through to
    /// `ghostty_surface_foreground_pid` for a mirrored pane returns a real,
    /// live pid — the RELAY HELPER — so nothing crashes and everything
    /// downstream is quietly wrong: `foregroundCommand` reads
    /// "quikterm-relay", the AI-activity monitor watches a process that is
    /// never busy, and the ssh-paste heuristic asks whether the foreground
    /// process is `ssh` of something that never is.
    var foregroundSource: ForegroundSource {
        if muxSession != nil { return .mux }
        if remoteSession != nil { return .mirror }
        return .surface
    }

    public var foregroundProcessID: pid_t? {
        switch foregroundSource {
        case .mux:
            return muxSession?.foregroundPID
        case .mirror:
            return nil
        case .surface:
            guard let surface else { return nil }
            let pid = ghostty_surface_foreground_pid(surface)
            guard pid > 0, pid <= UInt64(Int32.max) else { return nil }
            return pid_t(pid)
        }
    }

    private var pendingCommand: String?

    /// Queues a command to be typed into the shell once it is ready
    /// (first pwd report), with a timeout fallback for shells without
    /// integration.
    public func runWhenReady(_ command: String) {
        pendingCommand = command
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.flushPendingCommand()
        }
    }

    func flushPendingCommand() {
        guard let command = pendingCommand, surface != nil else { return }
        pendingCommand = nil
        run(command: command)
    }

    private static func ghosttyMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var mods = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
        return ghostty_input_mods_e(rawValue: mods)
    }

    // MARK: Keyboard input & IME composition

    /// In-progress IME composition (preedit) text, e.g. Japanese kana
    /// awaiting kanji conversion. Mirrors upstream Ghostty's SurfaceView.
    var markedText = NSMutableAttributedString()

    /// Non-nil while inside keyDown: collects text the input method commits
    /// via insertText during interpretKeyEvents.
    private var keyTextAccumulator: [String]?

    public override func keyDown(with event: NSEvent) {
        guard surface != nil else {
            interpretKeyEvents([event])
            return
        }
        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        let markedTextBefore = markedText.length > 0

        // Route through the text input system so IMEs (CJK, dead keys,
        // press-and-hold) can intercept and compose. IMPORTANT: pass the
        // original event object — Korean input relies on event identity.
        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }
        interpretKeyEvents([event])

        syncPreedit(clearIfNeeded: markedTextBefore)

        // Also composing when the marked text just got cleared: that key
        // (e.g. backspace cancelling kana) belongs to the IME, not the
        // terminal.
        let composing = markedText.length > 0 || markedTextBefore

        if let committed = keyTextAccumulator, !committed.isEmpty {
            // The input method committed text (composed characters, or
            // plain keys it passed through).
            for text in committed {
                if composing, Self.isBareControlChar(text) { continue }
                handleKey(event, action: action, text: text, composing: false)
            }
        } else {
            if composing, Self.isBareControlChar(event.characters) { return }
            let text = event.modifierFlags.contains(.command)
                ? nil
                : Self.ghosttyKeyText(
                    event.characters,
                    controlStripped: event.characters(byApplyingModifiers:
                        event.modifierFlags.subtracting(.control)))
            handleKey(event, action: action,
                      text: composing ? nil : text, composing: composing)
        }
    }

    public override func keyUp(with event: NSEvent) {
        handleKey(event, action: GHOSTTY_ACTION_RELEASE, text: nil, composing: false)
    }

    /// Prevents the NSBeep for selectors we don't implement (arrow keys,
    /// escape, etc. reach here via interpretKeyEvents); the raw key event
    /// is still encoded through ghostty_surface_key afterward.
    public override func doCommand(by selector: Selector) {}

    private func handleKey(_ event: NSEvent, action: ghostty_input_action_e,
                           text: String?, composing: Bool) {
        guard let surface else { return }
        var key = ghostty_input_key_s()
        key.action = action
        key.mods = Self.ghosttyMods(event.modifierFlags)
        key.keycode = UInt32(event.keyCode)
        key.composing = composing
        key.unshifted_codepoint =
            event.charactersIgnoringModifiers?.unicodeScalars.first?.value ?? 0

        if let text, !text.isEmpty, action != GHOSTTY_ACTION_RELEASE {
            text.withCString { ptr in
                key.text = ptr
                _ = ghostty_surface_key(surface, key)
            }
        } else {
            _ = ghostty_surface_key(surface, key)
        }
    }

    /// Decides what text, if any, to hand libghostty for a key event.
    /// Mirrors upstream `NSEvent.ghosttyCharacters`.
    ///
    /// Two single-character cases must NOT be sent as text, because
    /// Ghostty's KeyEncoder derives the correct bytes from the keycode
    /// (respecting terminal modes such as application-cursor-keys):
    ///   - C0 control characters (< U+0020): return the characters with
    ///     the control modifier stripped, letting the encoder apply the
    ///     control mapping itself.
    ///   - Private Use Area codepoints (U+F700–U+F8FF): function keys
    ///     (arrows, Home/End, F-keys). Return nil — sending the PUA
    ///     codepoint as text made these unreliable inside full-screen TUI
    ///     apps that flip cursor-key mode.
    ///
    /// - Parameter controlStripped: the event's characters with the
    ///   control modifier removed, evaluated only for control input.
    static func ghosttyKeyText(_ characters: String?,
                               controlStripped: @autoclosure () -> String?) -> String? {
        guard let characters else { return nil }
        if characters.count == 1, let scalar = characters.unicodeScalars.first {
            if scalar.value < 0x20 { return controlStripped() }
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF { return nil }
        }
        return characters
    }

    /// A single C0 control character (U+0000–U+001F), which an IME may
    /// leak while composing (e.g. ctrl+h cancelling composition).
    static func isBareControlChar(_ text: String?) -> Bool {
        guard let text, text.unicodeScalars.count == 1,
              let scalar = text.unicodeScalars.first else { return false }
        return scalar.value < 0x20
    }

    /// Pushes the marked-text state to libghostty so it renders the
    /// preedit inline at the cursor.
    func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let str = markedText.string
            let len = str.utf8CString.count
            if len > 1 {
                str.withCString { ptr in
                    ghostty_surface_preedit(surface, ptr, UInt(len - 1))
                }
            }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    /// Raw text injection (paste-like), bypassing key encoding.
    func sendText(_ text: String) {
        guard let surface, !text.isEmpty else { return }
        text.withCString { ptr in
            ghostty_surface_text(surface, ptr, UInt(strlen(ptr)))
        }
    }

    /// Types `command` into the shell and presses return. The return is a
    /// synthetic Enter key event — a "\r" appended to the injected text is
    /// paste-like and bracketed paste keeps it from executing.
    public func run(command: String) {
        sendText(command)
        sendEnterKey()
    }

    /// Plain-text dump for the control CLI. Default (`historyLines` nil):
    /// the visible screen. `--history N` returns the last N rows of
    /// screen+scrollback — i.e. the full SCREEN-space text (scrollback
    /// plus the visible area), trimmed to its last N lines.
    func readScreenText(historyLines: Int?) -> String? {
        guard let surface else { return nil }
        var selection = ghostty_selection_s()
        selection.rectangle = false
        if historyLines != nil {
            // SCREEN space = scrollback + active area from the very top.
            selection.top_left = ghostty_point_s(
                tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
        } else {
            selection.top_left = ghostty_point_s(
                tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
        }
        selection.bottom_right = ghostty_point_s(
            tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let ptr = text.text else { return nil }
        let full = String(decoding: UnsafeRawBufferPointer(start: ptr, count: Int(text.text_len)),
                          as: UTF8.self)
        guard let historyLines else { return full }
        let lines = full.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(historyLines).joined(separator: "\n")
    }

    func sendEnterKey() {
        guard let surface else { return }
        var key = ghostty_input_key_s()
        key.action = GHOSTTY_ACTION_PRESS
        key.mods = GHOSTTY_MODS_NONE
        key.keycode = 36 // kVK_Return
        key.composing = false
        key.unshifted_codepoint = 0x0D
        "\r".withCString { ptr in
            key.text = ptr
            _ = ghostty_surface_key(surface, key)
        }
        key.action = GHOSTTY_ACTION_RELEASE
        key.text = nil
        _ = ghostty_surface_key(surface, key)
    }

    public override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self))
        super.updateTrackingAreas()
    }

    private func sendMouseButton(
        _ event: NSEvent, state: ghostty_input_mouse_state_e,
        button: ghostty_input_mouse_button_e
    ) {
        guard let surface else { return }
        _ = ghostty_surface_mouse_button(
            surface, state, button, Self.ghosttyMods(event.modifierFlags))
    }

    /// cmd+click landed on a plain file path (no URL scheme needed) —
    /// the word under the pointer resolved, via the pane's cwd, to
    /// something that exists on disk.
    public var onOpenFile: ((URL) -> Void)?
    private var swallowNextMouseUp = false

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.modifierFlags.contains(.command),
           let url = clickedFileURL(event) {
            // Consume the click and its release: the file opens
            // externally, ghostty shouldn't also start a selection.
            swallowNextMouseUp = true
            onOpenFile?(url)
            return
        }
        sendMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
    }
    public override func mouseUp(with event: NSEvent) {
        if swallowNextMouseUp {
            swallowNextMouseUp = false
            return
        }
        sendMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
    }

    /// The word under the click, interpreted as a file path. URLs and
    /// non-paths return nil and fall through to ghostty's own link
    /// handling.
    private func clickedFileURL(_ event: NSEvent) -> URL? {
        guard let surface else { return nil }
        // Sync ghostty's pointer to the click before asking for the
        // word under it (the panel may appear without a mouse move).
        sendMousePos(event)
        var text = ghostty_text_s()
        guard ghostty_surface_quicklook_word(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let ptr = text.text, text.text_len > 0 else { return nil }
        let word = String(decoding: UnsafeRawBufferPointer(
            start: ptr, count: Int(text.text_len)), as: UTF8.self)
        // Resolve against the shell's reported pwd first, then the
        // foreground process's real cwd — the latter rescues relative
        // paths (which coding CLIs print constantly) when the shell isn't
        // emitting OSC 7 pwd reports.
        return Self.resolveFilePath(
            word, cwdCandidates: [currentPwd, foregroundProcessCwd])
    }

    /// The working directory of the process running in the foreground of
    /// this pane, read straight from the kernel. Used as a fallback base
    /// for resolving clicked relative paths when the shell doesn't report
    /// its pwd via OSC 7. Returns nil if there is no foreground process or
    /// the kernel query fails (e.g. the process exited).
    private var foregroundProcessCwd: String? {
        guard let pid = foregroundProcessID else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let written = withUnsafeMutablePointer(to: &info) {
            proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, $0, size)
        }
        guard written == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw -> String in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        return path.isEmpty ? nil : path
    }

    /// Interprets a clicked word as a filesystem path: trims wrapping
    /// quotes/brackets, `ls -F` markers, and trailing punctuation,
    /// drops a compiler-style :line(:col) suffix, expands ~, resolves
    /// relative names against `cwd`, and answers only when the result
    /// exists on disk (file or directory).
    static func resolveFilePath(
        _ word: String, cwd: String?,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL? {
        var s = word.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = s.first, "\"'`([{<".contains(first) { s.removeFirst() }
        while let last = s.last, "\"'`)]}>,;*@:.".contains(last) { s.removeLast() }
        if let range = s.range(of: #":\d+(:\d+)?$"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        guard !s.isEmpty else { return nil }

        let expanded: String
        if s.hasPrefix("~") {
            expanded = (s as NSString).expandingTildeInPath
        } else if s.hasPrefix("/") {
            expanded = s
        } else if let cwd, !cwd.isEmpty {
            expanded = cwd + "/" + s
        } else {
            return nil
        }
        let path = (expanded as NSString).standardizingPath
        guard fileExists(path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Resolves `word` against several candidate working directories in
    /// order, returning the first that names something on disk. A relative
    /// click needs a base directory; the shell's OSC 7 pwd is the first
    /// choice, but it is nil when shell integration isn't reporting and
    /// stale when the foreground app has changed directory — so the
    /// foreground process's real cwd is offered as a fallback.
    static func resolveFilePath(
        _ word: String, cwdCandidates: [String?],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL? {
        // Absolute/tilde words ignore the base, so a nil candidate still
        // resolves them; dedupe so we don't re-check the same base.
        var tried = Set<String>()
        for cwd in cwdCandidates {
            if let cwd, !tried.insert(cwd).inserted { continue }
            if let url = resolveFilePath(word, cwd: cwd, fileExists: fileExists) {
                return url
            }
        }
        return nil
    }
    public override func rightMouseDown(with event: NSEvent) {
        sendMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT)
    }
    public override func rightMouseUp(with event: NSEvent) {
        sendMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT)
    }

    private func sendMousePos(_ event: NSEvent) {
        guard let surface else { return }
        let pos = convert(event.locationInWindow, from: nil)
        // libghostty expects top-left-origin coordinates.
        ghostty_surface_mouse_pos(
            surface, pos.x, frame.height - pos.y,
            Self.ghosttyMods(event.modifierFlags))
    }

    public override func mouseMoved(with event: NSEvent) { sendMousePos(event) }
    public override func mouseDragged(with event: NSEvent) { sendMousePos(event) }

    /// Maps `NSEvent.Phase` (an AppKit bit-flag `OptionSet`) to the sequential
    /// momentum values `ghostty_input_mouse_momentum_e` expects.
    private static func ghosttyMomentum(_ phase: NSEvent.Phase) -> Int32 {
        let momentum: ghostty_input_mouse_momentum_e
        switch phase {
        case .began: momentum = GHOSTTY_MOUSE_MOMENTUM_BEGAN
        case .stationary: momentum = GHOSTTY_MOUSE_MOMENTUM_STATIONARY
        case .changed: momentum = GHOSTTY_MOUSE_MOMENTUM_CHANGED
        case .ended: momentum = GHOSTTY_MOUSE_MOMENTUM_ENDED
        case .cancelled: momentum = GHOSTTY_MOUSE_MOMENTUM_CANCELLED
        case .mayBegin: momentum = GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
        default: momentum = GHOSTTY_MOUSE_MOMENTUM_NONE
        }
        return Int32(momentum.rawValue)
    }

    /// Builds `ghostty_input_scroll_mods_t`, a packed bitmask matching Ghostty
    /// core's `ScrollMods`: bit 0 is the high-precision flag, bits 1-3 are the
    /// momentum phase. Ghostty core itself multiplies non-precision deltas by
    /// the cell height, so we must NOT pre-scale the raw deltas here.
    private static func ghosttyScrollMods(_ event: NSEvent, precision: Bool) -> ghostty_input_scroll_mods_t {
        var mods: Int32 = precision ? 0b0000_0001 : 0
        mods |= ghosttyMomentum(event.momentumPhase) << 1
        return ghostty_input_scroll_mods_t(mods)
    }

    public override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        var x = event.scrollingDeltaX
        var y = event.scrollingDeltaY
        let precision = event.hasPreciseScrollingDeltas
        if precision {
            // Matches upstream Ghostty's 2x speed multiplier for high-precision
            // (trackpad/Magic Mouse) deltas. Non-precision deltas are left
            // unscaled: Ghostty core multiplies them by cell height itself.
            x *= 2
            y *= 2
        }
        ghostty_surface_mouse_scroll(surface, x, y, Self.ghosttyScrollMods(event, precision: precision))
    }
}

// MARK: - NSTextInputClient

/// IME (CJK, dead keys, press-and-hold) support: macOS drives composition
/// through these callbacks; the preedit renders inline via libghostty.
/// Mirrors upstream Ghostty's SurfaceView conformance, simplified.
extension GhosttySurfaceView: NSTextInputClient {
    public func hasMarkedText() -> Bool {
        markedText.length > 0
    }

    public func markedRange() -> NSRange {
        guard markedText.length > 0 else { return NSRange() }
        return NSRange(location: 0, length: markedText.length)
    }

    public func selectedRange() -> NSRange {
        NSRange()
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange,
                              replacementRange: NSRange) {
        switch string {
        case let v as NSAttributedString:
            markedText = NSMutableAttributedString(attributedString: v)
        case let v as String:
            markedText = NSMutableAttributedString(string: v)
        default:
            break
        }
        // Outside keyDown (e.g. keyboard layout switched mid-composition)
        // push the preedit immediately; keyDown syncs after
        // interpretKeyEvents returns.
        if keyTextAccumulator == nil { syncPreedit() }
    }

    public func unmarkText() {
        if markedText.length > 0 {
            markedText.mutableString.setString("")
            syncPreedit()
        }
    }

    public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    public func attributedSubstring(forProposedRange range: NSRange,
                                    actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    public func characterIndex(for point: NSPoint) -> Int {
        0
    }

    /// Where the IME candidate window should appear, in screen coordinates.
    public func firstRect(forCharacterRange range: NSRange,
                          actualRange: NSRangePointer?) -> NSRect {
        guard let surface else {
            return NSRect(x: frame.origin.x, y: frame.origin.y, width: 0, height: 0)
        }
        var x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        // libghostty reports top-left-origin coordinates; AppKit wants
        // bottom-left.
        let viewRect = NSRect(x: x, y: frame.size.height - y,
                              width: width, height: height)
        let winRect = convert(viewRect, to: nil)
        guard let window else { return winRect }
        return window.convertToScreen(winRect)
    }

    public func insertText(_ string: Any, replacementRange: NSRange) {
        // Must be tied to an actual input event (mirrors upstream).
        guard NSApp.currentEvent != nil else { return }
        let chars: String
        switch string {
        case let v as NSAttributedString: chars = v.string
        case let v as String: chars = v
        default: return
        }

        // insertText means any composition is over.
        unmarkText()

        // Inside keyDown: accumulate so the text is encoded as a key event.
        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(chars)
            return
        }

        // Outside keyDown (candidate picked by mouse, dictation): raw text.
        sendText(chars)
    }
}

// MARK: - Drag & drop destination

/// Dropping a file (from Finder), text, or an image (from a browser or a
/// screenshot) injects it into the terminal: files and images become
/// shell-escaped paths, text is pasted verbatim. Images are what let a
/// user drop a picture straight into a CLI like Claude that reads image
/// files by path.
extension GhosttySurfaceView {
    static let dropTypes: Set<NSPasteboard.PasteboardType> = [
        .fileURL, .string, .png, .tiff,
    ]

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let types = sender.draggingPasteboard.types,
              !Set(types).isDisjoint(with: Self.dropTypes) else { return [] }
        return .copy
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let items = ClipboardPaste.resolve(from: sender.draggingPasteboard)
        guard let localText = ClipboardPaste.joined(items) else { return false }
        // Defer to the next tick: mutating terminal state inside the drag
        // callback can reenter AppKit's drag session. Nothing is typed
        // until a remote transfer (if any) finishes.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.remotePasteText(items: items, localText: localText) { [weak self] text in
                self?.sendText(text)
            }
        }
        return true
    }

    /// Runs the remote-paste decision for this pane and completes (always on
    /// main) with the text to inject.
    ///
    /// Three cases, and every door that can put bytes into a pane comes through
    /// here so none of them can differ: an **ssh** pane transfers over `scp` and
    /// types the remote paths; a **mirrored** pane sends the bytes to its peer
    /// over the mirror's own channel and types the peer's paths; an ordinary
    /// pane types the local text unchanged. Failure and progress notices go
    /// through the runtime delegate's notification path.
    func remotePasteText(items: [ClipboardPaste.Item], localText: String,
                         completion: @escaping (String) -> Void) {
        // `foregroundSource`, not `foregroundProcessID == nil`: a pane with an
        // idle shell has no foreground pid either, and treating *it* as a
        // mirror would break every ordinary local paste. The source is the fact
        // about what kind of pane this is.
        let mirrored = foregroundSource == .mirror
        RemotePaste.finalText(
            items: items,
            localText: localText,
            foregroundPid: foregroundProcessID,
            isMirroredPane: mirrored,
            // Only built for a mirror. A nil here is what `RemotePaste` reads as
            // "no way to reach that machine", and it refuses rather than typing
            // a local path — so a delegate that has gone away fails safe.
            sendToPeer: mirrored ? { [weak self] paths, done in
                guard let self, let delegate = self.runtime?.delegate else {
                    done(.failed("this pane is no longer connected to its Mac"))
                    return
                }
                delegate.surfaceSendFilesToPeer(self, paths: paths, completion: done)
            } : nil,
            peerName: (runtime?.delegate?.surfacePeerName(self)).flatMap {
                $0.isEmpty ? nil : $0
            } ?? "the other Mac",
            notify: { [weak self] title, body in
                guard let self else { return }
                self.runtime?.delegate?.surfaceNotification(
                    self, title: title, body: body)
            },
            completion: completion)
    }
}
