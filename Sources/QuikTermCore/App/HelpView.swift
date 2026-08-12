import AppKit

/// Help overlay (cmd+h): every shortcut and feature in one scrollable
/// sheet, rendered in the palette's visual style. Esc closes.
public final class HelpView: NSView {
    public var onDismiss: (() -> Void)?
    public var isActive: Bool { !isHidden }

    struct Section {
        let title: String
        let items: [(key: String, text: String)]
    }

    /// Built from the live config so per-user settings (hotkey, edge,
    /// open_with mappings, AI CLI list, …) show their actual values.
    static func sections(config: QuikConfig) -> [Section] {
        var links: [(key: String, text: String)] = [
            ("cmd+click", "open URLs, OSC 8 hyperlinks, and plain file paths (resolved against the pane's directory; compiler file:line refs work); http(s) links "
                + (config.openLinksInBrowserTab
                    ? "open in a browser tab (open_links_in_browser_tab = true)"
                    : "open in the default browser (open_links_in_browser_tab = true keeps them in a browser tab)")),
        ]
        if config.openWith.isEmpty {
            links.append(("[open_with] config",
                          "map schemes/extensions to a specific app"))
        } else {
            links.append(("[open_with]", config.openWith.keys.sorted()
                .map { "\($0) → \(config.openWith[$0]!)" }
                .joined(separator: ", ")))
        }
        return [
            Section(title: "Panel", items: [
                (config.hotkey, "show / hide the terminal (global hotkey)"),
                ("slide-in edge", "currently \(config.edge.rawValue) — change in the menu or palette"),
                ("always_on_top", config.alwaysOnTop
                    ? "on — the panel floats above every window"
                    : "off — apps opened from the terminal appear above the panel"),
                ("show_in_dock", config.showInDock
                    ? "on — QuikTerm appears in the Dock and cmd+tab"
                    : "off — menu-bar only"),
                ("drag inner edge", "resize the panel; size is remembered"),
                ("cmd+c / cmd+x", "copy the selection (selecting with the mouse already copies)"),
                ("cmd+q", config.confirmQuit
                    ? "quit (asks to confirm)"
                    : "quit immediately (confirm_quit = false)"),
                ("cmd+h", "this help"),
            ]),
            Section(title: "Tabs", items: [
                ("cmd+t", "new tab (inherits current directory)"),
                ("cmd+w", "close pane, then tab when it's the last pane"),
                ("cmd+1…9", "jump to tab by position"),
                ("ctrl+tab / ctrl+shift+tab", "next / previous tab"),
                ("drag tab", "reorder (cmd+numbers follow the order)"),
                ("right-click tab", "set a tab color"),
                ("option-click tab", "close it"),
            ]),
            Section(title: "Splits", items: [
                ("cmd+d / cmd+shift+d", "split right / split down"),
                ("cmd+opt+arrows", "focus pane in that direction"),
                ("cmd+] / cmd+[", "next / previous pane"),
                ("cmd+ctrl+arrows", "move the divider (or drag it)"),
                ("cmd+ctrl+=", "equalize all splits"),
                ("cmd+= / cmd+- / cmd+0", "font zoom in / out / reset (remembered)"),
            ]),
            Section(title: "Browser tab", items: [
                ("cmd+shift+t", "new browser tab (menu bar → New Browser Tab)"),
                ("cmd+l", "focus the URL bar"),
                ("cmd+] / cmd+[", "forward / back (instead of next/previous pane)"),
                ("cmd+r", "reload the page"),
                ("cmd+d", "bookmark this page (splits a terminal tab instead)"),
                ("cmd+= / cmd+- / cmd+0", "page zoom in / out / reset"),
                ("right-click → Inspect", "web inspector (there is no key equivalent: QuikTerm has no main menu to carry one)"),
                ("★ / book icon", "bookmark this page / open the bookmarks menu"),
                ("palette → Bookmarks", "open a bookmark in the active browser pane, or a new tab"),
            ]),
            Section(title: "Command palette — cmd+shift+p", items: [
                ("sections", "Your Commands (created by you, typed into the shell), Saved Tabs, and App Commands (built into QuikTerm)"),
                ("type", "filter across every section"),
                ("return", "run the selection — your commands run in the focused pane; App Commands act on QuikTerm itself"),
                ("cmd+n / cmd+e / cmd+delete", "create / edit / delete your commands and saved tabs (App Commands are fixed)"),
                ("{branch} or {branch:main}", "placeholders in your commands prompt for values before running"),
                ("App Commands", "every menu bar item — hide, edges, configs, browser tab, remote URL, install CLI, dock, help, quit"),
            ]),
            Section(title: "Saved tabs", items: [
                ("cmd+shift+s", "save the current tab under a name — splits, dirs, running commands, zoom; a browser tab saves its URL"),
                ("palette entry", "reopen it — or jump to it if already open"),
            ]),
            Section(title: "Control CLI", items: [
                ("quikterm", "bundled CLI drives QuikTerm (menu bar → Install CLI…)"),
                ("list / new-tab / split / run / read / panel / browser", "agents can open, name, drive, and inspect panes — and the panel and browser tabs"),
                ("names as targets", "run logs …, read build/logs — %N/@N ids always work"),
                ("--json", "machine-readable output for scripts and AI agents"),
            ]),
            Section(title: "File browser — cmd+shift+f", items: [
                ("arrows / typing", "move selection / jump to a name"),
                ("right / left", "expand / collapse a folder inline"),
                ("return", "cd the terminal to a folder, or open a file"),
                ("cmd+up", "re-root at the parent directory"),
            ]),
            Section(title: "Links & files", items: links),
            Section(title: "AI CLIs", items: [
                ("automatic", "when an AI CLI in a pane finishes or waits for input: macOS notification + orange tab dot"),
                ("watched", config.aiCLIs.joined(separator: ", ")),
                ("notifications", config.aiNotify
                    ? "on — ai_notify = false disables them"
                    : "off — ai_notify = true enables them"),
            ]),
            Section(title: "Config — ~/.config/quik-term/config.toml", items: [
                ("to edit this file", "menu bar → Edit Config; after saving, menu bar → Reload Config applies it"),
                ("fonts & theme", "not set here — set them in Ghostty's own config (menu bar → Edit Ghostty Config)"),
                ("edge = \"\(config.edge.rawValue)\"",
                 "screen edge the terminal slides from: top, bottom, left, right"),
                ("hotkey = \"\(config.hotkey)\"",
                 "global show/hide hotkey, e.g. \"cmd+shift+t\" or \"f12\""),
                ("screen = \"\(config.screen.configValue)\"",
                 "display to appear on: main, or mouse (the one with the pointer), or a display name"),
                ("animation_duration = \(config.animationDuration)",
                 "slide animation length in seconds"),
                ("always_on_top = \(config.alwaysOnTop)",
                 "float above every window; false lets other apps cover the panel"),
                ("show_in_dock = \(config.showInDock)",
                 "Dock icon and cmd+tab entry; activating the app shows the terminal"),
                ("confirm_quit = \(config.confirmQuit)",
                 "ask before quitting; false makes cmd+q quit immediately"),
                ("ai_notify = \(config.aiNotify)",
                 "macOS notification when a watched AI CLI finishes or waits"),
                ("ai_clis = [\"claude\", …]",
                 "process names watched as AI CLIs (\(config.aiCLIs.count) configured — listed above)"),
                ("open_links_in_browser_tab = \(config.openLinksInBrowserTab)",
                 "cmd+clicked http(s) links open in a QuikTerm browser tab; an [open_with] entry for the scheme still wins, and other schemes are unaffected"),
                ("[open_with]",
                 "table of scheme/extension → app overrides, e.g. md = \"Typora\" (\(config.openWith.count) configured)"),
            ]),
        ]
    }

    private let box = FlippedEffectView()
    private let titleLabel = NSTextField(labelWithString: "QuikTerm Help")
    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private let hintLabel = NSTextField(labelWithString: "esc close")

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public init() {
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true

        box.material = .menu
        box.blendingMode = .withinWindow
        box.state = .active
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        box.layer?.masksToBounds = true
        box.layer?.borderWidth = 1
        box.layer?.borderColor = NSColor.separatorColor.cgColor
        addSubview(box)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        box.addSubview(titleLabel)

        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 0, height: 4)
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        box.addSubview(scrollView)

        hintLabel.font = .systemFont(ofSize: 10)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .center
        box.addSubview(hintLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public func present(config: QuikConfig) {
        textView.textStorage?.setAttributedString(
            Self.attributedHelp(config: config))
        isHidden = false
        needsLayout = true
        window?.makeFirstResponder(self)
    }

    public func dismiss() {
        guard isActive else { return }
        isHidden = true
        onDismiss?()
    }

    /// cmd+h toggles; other command shortcuts are swallowed so nothing
    /// fires underneath the overlay.
    public func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.function, .numericPad])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        if flags == .command, chars == "h" {
            dismiss()
            return true
        }
        if flags.contains(.command) { return true }
        return false
    }

    static func attributedHelp(config: QuikConfig) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let keyStyle = NSMutableParagraphStyle()
        keyStyle.tabStops = [NSTextTab(textAlignment: .left, location: 210)]
        keyStyle.headIndent = 210
        keyStyle.paragraphSpacing = 3
        let headerStyle = NSMutableParagraphStyle()
        headerStyle.paragraphSpacingBefore = 14
        headerStyle.paragraphSpacing = 6

        for section in sections(config: config) {
            result.append(NSAttributedString(
                string: section.title + "\n",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .bold),
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: headerStyle,
                ]))
            for item in section.items {
                result.append(NSAttributedString(
                    string: item.key + "\t",
                    attributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
                        .foregroundColor: NSColor.labelColor,
                        .paragraphStyle: keyStyle,
                    ]))
                result.append(NSAttributedString(
                    string: item.text + "\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11),
                        .foregroundColor: NSColor.secondaryLabelColor,
                        .paragraphStyle: keyStyle,
                    ]))
            }
        }
        return result
    }

    // MARK: - Layout & interaction

    public override func layout() {
        super.layout()
        let pad: CGFloat = 14
        let boxWidth = min(680, bounds.width - 80)
        let boxHeight = min(520, bounds.height - 100)
        let innerWidth = boxWidth - pad * 2
        var y = pad
        titleLabel.frame = NSRect(x: pad, y: y, width: innerWidth, height: 18)
        y += 18 + 6
        let listHeight = boxHeight - y - 14 - 6 - pad
        scrollView.frame = NSRect(x: pad, y: y, width: innerWidth, height: listHeight)
        let contentWidth = scrollView.contentSize.width
        textView.minSize = NSSize(width: contentWidth, height: listHeight)
        textView.maxSize = NSSize(width: contentWidth, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.textContainer?.containerSize = NSSize(
            width: contentWidth, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.frame.size.width = contentWidth
        y += listHeight + 6
        hintLabel.frame = NSRect(x: pad, y: y, width: innerWidth, height: 14)
        box.frame = NSRect(x: (bounds.width - boxWidth) / 2,
                           y: min(60, bounds.height * 0.1),
                           width: boxWidth, height: boxHeight)
    }

    public override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.2).setFill()
        bounds.fill()
    }

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !box.frame.contains(point) {
            dismiss()
        }
    }

    public override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // esc
            dismiss()
        case 125, 126: // arrows scroll
            let delta: CGFloat = event.keyCode == 125 ? 60 : -60
            let point = scrollView.contentView.bounds.origin
            scrollView.contentView.scroll(
                to: NSPoint(x: point.x, y: max(0, point.y + delta)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        default:
            super.keyDown(with: event)
        }
    }
}
