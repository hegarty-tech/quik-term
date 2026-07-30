import AppKit

/// A built-in app action exposed through the palette (the menu bar's
/// capabilities: hide, edge, config, quit, …).
public struct PaletteAction {
    public let name: String
    public let detail: String
    public let run: () -> Void

    public init(name: String, detail: String, run: @escaping () -> Void) {
        self.name = name
        self.detail = detail
        self.run = run
    }
}

/// One row in the command palette: a user command, a saved tab to
/// reopen, the built-in "save the current tab" action, an app action, or
/// a bookmark.
///
/// Bookmarks are a case here and *only* here — never added to the wire
/// `PalettePayload` that `AppControlFacade.paletteEntries()` builds — so a
/// remote client's inability to see them is true by construction rather
/// than a filter someone has to remember to keep applying.
enum PaletteEntry {
    case command(PaletteCommand)
    case openTab(SavedTab)
    case saveTab
    case action(PaletteAction)
    case bookmark(Bookmark)

    var name: String {
        switch self {
        case .command(let command): return command.name
        case .openTab(let tab): return tab.name
        case .saveTab: return "Save Tab As…"
        case .action(let action): return action.name
        case .bookmark(let mark): return mark.name
        }
    }

    var detail: String {
        switch self {
        case .command(let command): return command.command
        case .openTab(let tab):
            // A saved browser tab's directories are a `$HOME` placeholder --
            // the URL is the only thing worth showing. Desktop-only: the wire
            // payload keeps the directory summary precisely so a page address
            // never enters it (see `AppControlFacade.savedTabDetail`).
            if let url = tab.browserURL {
                return "open saved tab — \(url.isEmpty ? "browser" : url)"
            }
            let dirs = tab.layout.leafCwds
                .map { ($0 as NSString).lastPathComponent }
                .joined(separator: " · ")
            return "open saved tab — \(dirs)"
        case .saveTab:
            return "name the current tab and remember its splits"
        case .action(let action): return action.detail
        case .bookmark(let mark): return "open bookmark — \(mark.url)"
        }
    }
}

/// Overlay command palette (cmd+shift+p). List mode filters the user's
/// saved commands and tabs and runs the selection; edit mode is an
/// inline form for adding or changing a command; params mode prompts
/// for a templated command's `{placeholder}` values; save-tab mode
/// names the current tab. Keyboard-first: type to filter, arrows to
/// select, return to run, esc to close, cmd+n new, cmd+e edit,
/// cmd+delete remove.
public final class CommandPaletteView: NSView, NSTextFieldDelegate {
    enum Mode: Equatable {
        case list
        case edit(existing: UUID?)
        case params(PaletteCommand)
        case saveTab(existing: UUID?)
    }

    /// Called with the final command text, placeholders already filled.
    public var onRun: ((String) -> Void)?
    public var onDismiss: (() -> Void)?
    public var onCommandsChanged: (([PaletteCommand]) -> Void)?
    /// Reopen a saved tab.
    public var onOpenTab: ((SavedTab) -> Void)?
    /// Save the current tab under this name. The "Save Tab As…" entry
    /// only appears when this is set.
    public var onSaveTab: ((String) -> Void)?
    /// Current tab's display name — pre-fills the Save Tab As form.
    public var currentTabName: (() -> String?)?
    public var onSavedTabsChanged: (([SavedTab]) -> Void)?
    /// Navigate to a bookmark — the active browser pane if there is one,
    /// else a new browser tab (mirrors the book-icon bookmarks menu).
    public var onOpenBookmark: ((Bookmark) -> Void)?

    public private(set) var commands: [PaletteCommand] = []
    public private(set) var savedTabs: [SavedTab] = []
    public private(set) var actions: [PaletteAction] = []
    public private(set) var bookmarks: [Bookmark] = []
    /// Filtered entries grouped for display: the user's own commands,
    /// their saved tabs, and QuikTerm's built-in commands.
    private(set) var groups: [(title: String, entries: [PaletteEntry])] = []
    private(set) var filtered: [PaletteEntry] = []
    private(set) var selectedIndex = 0
    private(set) var mode: Mode = .list

    public var isActive: Bool { !isHidden }

    private static let rowHeight: CGFloat = 40
    private static let maxVisibleRows = 8

    private let box = FlippedEffectView()
    let searchField = NSTextField()
    private let scrollView = NSScrollView()
    private let listDocument = FlippedContentView()
    private var rowViews: [PaletteRowView] = []
    /// Rows and section headers in display order, with their heights.
    private var orderedListViews: [(view: NSView, height: CGFloat)] = []
    private let emptyLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    private let formTitle = NSTextField(labelWithString: "")
    let nameField = NSTextField()
    let commandField = NSTextField()
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private(set) var paramRows: [(label: NSTextField, field: NSTextField)] = []

    public override var isFlipped: Bool { true }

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

        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 15)
        searchField.placeholderString = "Run command…"
        searchField.delegate = self
        box.addSubview(searchField)

        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = listDocument
        box.addSubview(scrollView)

        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        box.addSubview(emptyLabel)

        hintLabel.font = .systemFont(ofSize: 10)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .center
        box.addSubview(hintLabel)

        formTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        box.addSubview(formTitle)
        for field in [nameField, commandField] {
            field.bezelStyle = .roundedBezel
            field.font = .systemFont(ofSize: 13)
            field.delegate = self
            box.addSubview(field)
        }
        nameField.placeholderString = "Name"
        commandField.placeholderString = "Command to run"
        nameField.nextKeyView = commandField
        commandField.nextKeyView = nameField
        saveButton.bezelStyle = .rounded
        saveButton.target = self
        saveButton.action = #selector(saveFormAction)
        box.addSubview(saveButton)
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelFormAction)
        box.addSubview(cancelButton)

        applyMode()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    // MARK: - Presentation

    public func present(commands: [PaletteCommand], savedTabs: [SavedTab] = [],
                        actions: [PaletteAction] = [], bookmarks: [Bookmark] = []) {
        self.commands = commands
        self.savedTabs = savedTabs
        self.actions = actions
        self.bookmarks = bookmarks
        mode = .list
        searchField.stringValue = ""
        refilter()
        isHidden = false
        needsLayout = true
        window?.makeFirstResponder(searchField)
    }

    public func dismiss() {
        guard isActive else { return }
        isHidden = true
        onDismiss?()
    }

    /// Called from the app's key monitor while the palette is open —
    /// claims the palette's own shortcuts; anything unclaimed falls
    /// through to the palette's text fields.
    public func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.function, .numericPad])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        if flags == [.command, .shift], chars == "p" {
            dismiss()
            return true
        }
        if flags == [.command, .shift], chars == "s", offersSaveTab {
            // Only from the list — switching forms mid-edit would drop
            // whatever's typed there. Swallowed either way *when this branch
            // is taken*: when nothing is wired to `onSaveTab` the whole `if`
            // is skipped, this returns false below, and
            // `AppDelegate.handleShortcut` gets the event instead --
            // harmless today since nothing else binds cmd+shift+s while the
            // palette is open.
            if mode == .list { beginSaveTab(existing: nil) }
            return true
        }
        guard mode == .list else { return false }
        if flags == .command {
            switch chars {
            case "n":
                beginEdit(nil)
                return true
            case "e":
                switch selectedEntry {
                case .command(let command): beginEdit(command)
                case .openTab(let tab): beginSaveTab(existing: tab)
                default: break
                }
                return true
            default:
                break
            }
            if event.keyCode == 51 { // delete/backspace
                deleteSelected()
                return true
            }
        }
        return false
    }

    // MARK: - List behavior

    /// Whether "Save Tab As…" is on offer right now -- i.e. wired up at all.
    /// There is no per-tab gate any more: a browser tab saves its URL like a
    /// terminal tab saves its directories, so ⌘⇧S applies to every tab.
    var offersSaveTab: Bool { onSaveTab != nil }

    var selectedEntry: PaletteEntry? {
        filtered.indices.contains(selectedIndex) ? filtered[selectedIndex] : nil
    }

    func refilter() {
        let query = searchField.stringValue
        let mine = CommandFilter.apply(query: query, to: commands)
            .map(PaletteEntry.command)
        let tabs = savedTabs.map(PaletteEntry.openTab).filter {
            CommandFilter.matches(query: query,
                                  haystack: "tab \($0.name) \($0.detail)")
        }
        let marks = bookmarks.map(PaletteEntry.bookmark).filter {
            CommandFilter.matches(query: query,
                                  haystack: "bookmark \($0.name) \($0.detail)")
        }
        var builtIn: [PaletteEntry] = []
        if offersSaveTab {
            let action = PaletteEntry.saveTab
            if CommandFilter.matches(query: query,
                                     haystack: "\(action.name) \(action.detail)") {
                builtIn.append(action)
            }
        }
        builtIn += actions.map(PaletteEntry.action).filter {
            CommandFilter.matches(query: query,
                                  haystack: "\($0.name) \($0.detail)")
        }
        groups = []
        if !mine.isEmpty { groups.append(("Your Commands", mine)) }
        if !tabs.isEmpty { groups.append(("Saved Tabs", tabs)) }
        if !marks.isEmpty { groups.append(("Bookmarks", marks)) }
        if !builtIn.isEmpty { groups.append(("App Commands", builtIn)) }
        filtered = groups.flatMap(\.entries)
        selectedIndex = 0
        rebuildRows()
        applyMode()
    }

    func moveSelection(by offset: Int) {
        guard !filtered.isEmpty else { return }
        selectedIndex = min(max(selectedIndex + offset, 0), filtered.count - 1)
        for (i, row) in rowViews.enumerated() { row.isSelected = i == selectedIndex }
        scrollSelectionToVisible()
    }

    func runSelected() {
        switch selectedEntry {
        case .command(let selected):
            if CommandTemplate.parameters(in: selected.command).isEmpty {
                dismiss()
                onRun?(selected.command)
            } else {
                beginParams(selected)
            }
        case .openTab(let tab):
            dismiss()
            onOpenTab?(tab)
        case .saveTab:
            beginSaveTab(existing: nil)
        case .action(let action):
            dismiss()
            action.run()
        case .bookmark(let mark):
            dismiss()
            onOpenBookmark?(mark)
        case nil:
            break
        }
    }

    func deleteSelected() {
        switch selectedEntry {
        case .command(let command):
            commands.removeAll { $0.id == command.id }
            onCommandsChanged?(commands)
        case .openTab(let tab):
            savedTabs.removeAll { $0.id == tab.id }
            onSavedTabsChanged?(savedTabs)
        case .saveTab, .action, .bookmark, nil:
            return
        }
        let keep = selectedIndex
        refilter()
        selectedIndex = min(max(keep, 0), max(filtered.count - 1, 0))
        for (i, row) in rowViews.enumerated() { row.isSelected = i == selectedIndex }
    }

    private func rebuildRows() {
        orderedListViews.forEach { $0.view.removeFromSuperview() }
        orderedListViews = []
        rowViews = []
        var index = 0
        for group in groups {
            // A lone group needs no label; headers exist to separate
            // the user's commands from the app's built-ins.
            if groups.count > 1 {
                let header = PaletteHeaderView(title: group.title)
                listDocument.addSubview(header)
                orderedListViews.append((header, PaletteHeaderView.height))
            }
            for entry in group.entries {
                let row = PaletteRowView(index: index, name: entry.name,
                                         detail: entry.detail)
                row.isSelected = index == selectedIndex
                row.onClick = { [weak self] i in
                    guard let self else { return }
                    self.selectedIndex = i
                    self.runSelected()
                }
                listDocument.addSubview(row)
                orderedListViews.append((row, Self.rowHeight))
                rowViews.append(row)
                index += 1
            }
        }
        needsLayout = true
    }

    private func scrollSelectionToVisible() {
        guard rowViews.indices.contains(selectedIndex) else { return }
        listDocument.scrollToVisible(rowViews[selectedIndex].frame)
    }

    // MARK: - Edit / save-tab forms

    func beginEdit(_ existing: PaletteCommand?) {
        mode = .edit(existing: existing?.id)
        formTitle.stringValue = existing == nil ? "New Command" : "Edit Command"
        nameField.stringValue = existing?.name ?? ""
        commandField.stringValue = existing?.command ?? ""
        applyMode()
        needsLayout = true
        window?.makeFirstResponder(nameField)
    }

    func beginSaveTab(existing: SavedTab?) {
        mode = .saveTab(existing: existing?.id)
        formTitle.stringValue = existing == nil ? "Save Tab As" : "Rename Saved Tab"
        nameField.stringValue = existing?.name ?? currentTabName?() ?? ""
        applyMode()
        needsLayout = true
        window?.makeFirstResponder(nameField)
        nameField.currentEditor()?.selectAll(nil)
    }

    func saveForm() {
        switch mode {
        case .edit(let existingID):
            let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
            let command = commandField.stringValue.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !command.isEmpty else {
                NSSound.beep()
                return
            }
            if let existingID, let i = commands.firstIndex(where: { $0.id == existingID }) {
                commands[i].name = name
                commands[i].command = command
            } else {
                commands.append(PaletteCommand(name: name, command: command))
            }
            onCommandsChanged?(commands)
            exitForm()
        case .saveTab(let existingID):
            let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else {
                NSSound.beep()
                return
            }
            if let existingID, let i = savedTabs.firstIndex(where: { $0.id == existingID }) {
                savedTabs[i].name = name
                onSavedTabsChanged?(savedTabs)
                exitForm()
            } else {
                dismiss()
                onSaveTab?(name)
            }
        default:
            break
        }
    }

    func exitForm() {
        mode = .list
        searchField.stringValue = ""
        refilter()
        needsLayout = true
        window?.makeFirstResponder(searchField)
    }

    @objc private func saveFormAction() {
        if case .params = mode { runWithParams() } else { saveForm() }
    }

    @objc private func cancelFormAction() {
        if case .params = mode { exitParams() } else { exitForm() }
    }

    // MARK: - Parameter prompt

    func beginParams(_ command: PaletteCommand) {
        clearParamRows()
        mode = .params(command)
        formTitle.stringValue = command.name
        paramRows = CommandTemplate.parameters(in: command.command).map { param in
            let label = NSTextField(labelWithString: param.name)
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = .secondaryLabelColor
            let field = NSTextField()
            field.bezelStyle = .roundedBezel
            field.font = .systemFont(ofSize: 13)
            field.stringValue = param.defaultValue
            field.delegate = self
            box.addSubview(label)
            box.addSubview(field)
            return (label, field)
        }
        for (row, next) in zip(paramRows, paramRows.dropFirst()) {
            row.field.nextKeyView = next.field
        }
        paramRows.last?.field.nextKeyView = paramRows.first?.field
        applyMode()
        needsLayout = true
        window?.makeFirstResponder(paramRows.first?.field)
        paramRows.first?.field.currentEditor()?.selectAll(nil)
    }

    func runWithParams() {
        guard case .params(let command) = mode else { return }
        var values: [String: String] = [:]
        for row in paramRows {
            values[row.label.stringValue] = row.field.stringValue
        }
        let resolved = CommandTemplate.fill(command.command, values: values)
        exitParams()
        dismiss()
        onRun?(resolved)
    }

    func exitParams() {
        clearParamRows()
        mode = .list
        applyMode()
        needsLayout = true
        window?.makeFirstResponder(searchField)
    }

    private func clearParamRows() {
        paramRows.forEach {
            $0.label.removeFromSuperview()
            $0.field.removeFromSuperview()
        }
        paramRows = []
    }

    private func applyMode() {
        let inList = mode == .list
        var inEdit = false
        if case .edit = mode { inEdit = true }
        var inSaveTab = false
        if case .saveTab = mode { inSaveTab = true }
        searchField.isHidden = !inList
        scrollView.isHidden = !inList || filtered.isEmpty
        emptyLabel.isHidden = !inList || !filtered.isEmpty
        hintLabel.isHidden = false
        formTitle.isHidden = inList
        nameField.isHidden = !(inEdit || inSaveTab)
        commandField.isHidden = !inEdit
        saveButton.isHidden = inList
        cancelButton.isHidden = inList
        switch mode {
        case .list:
            emptyLabel.stringValue = commands.isEmpty && savedTabs.isEmpty
                ? "No commands yet — press ⌘N to add one"
                : "No matching commands"
            hintLabel.stringValue =
                "↩ run   ⌘N new command   ⌘E edit   ⌘⌫ delete   esc close"
        case .edit, .saveTab:
            saveButton.title = "Save"
            hintLabel.stringValue = "↩ save   esc cancel"
        case .params:
            saveButton.title = "Run"
            hintLabel.stringValue = "↩ run   esc back"
        }
    }

    // MARK: - Text field plumbing

    public func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === searchField {
            refilter()
        }
    }

    public func control(_ control: NSControl, textView: NSTextView,
                        doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)):
            guard mode == .list else { return false }
            moveSelection(by: -1)
            return true
        case #selector(NSResponder.moveDown(_:)):
            guard mode == .list else { return false }
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            switch mode {
            case .list: runSelected()
            case .edit, .saveTab: saveForm()
            case .params: runWithParams()
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            switch mode {
            case .list: dismiss()
            case .edit, .saveTab: exitForm()
            case .params: exitParams()
            }
            return true
        default:
            return false
        }
    }

    // MARK: - Layout & drawing

    public override func layout() {
        super.layout()
        let pad: CGFloat = 12
        let boxWidth = min(560, bounds.width - 80)
        let innerWidth = boxWidth - pad * 2
        var y = pad

        if mode == .list {
            searchField.frame = NSRect(x: pad, y: y, width: innerWidth, height: 24)
            y += 24 + 8
            let listHeight: CGFloat
            if filtered.isEmpty {
                emptyLabel.frame = NSRect(x: pad, y: y + 10, width: innerWidth, height: 18)
                listHeight = 38
            } else {
                let contentHeight = orderedListViews.reduce(0) { $0 + $1.height }
                listHeight = min(contentHeight,
                                 Self.rowHeight * CGFloat(Self.maxVisibleRows))
                scrollView.frame = NSRect(x: pad, y: y, width: innerWidth, height: listHeight)
                let contentWidth = scrollView.contentSize.width
                listDocument.frame = NSRect(
                    x: 0, y: 0, width: contentWidth, height: contentHeight)
                var rowY: CGFloat = 0
                for (view, height) in orderedListViews {
                    view.frame = NSRect(x: 0, y: rowY,
                                        width: contentWidth, height: height)
                    rowY += height
                }
            }
            y += listHeight + 6
        } else {
            formTitle.frame = NSRect(x: pad, y: y, width: innerWidth, height: 18)
            y += 18 + 10
            if case .params = mode {
                for row in paramRows {
                    row.label.frame = NSRect(x: pad, y: y, width: innerWidth, height: 14)
                    y += 16
                    row.field.frame = NSRect(x: pad, y: y, width: innerWidth, height: 24)
                    y += 24 + 8
                }
                y += 2
            } else {
                nameField.frame = NSRect(x: pad, y: y, width: innerWidth, height: 24)
                y += 24 + 8
                if case .edit = mode {
                    commandField.frame = NSRect(x: pad, y: y, width: innerWidth, height: 24)
                    y += 24 + 8
                }
                y += 2
            }
            cancelButton.sizeToFit()
            saveButton.sizeToFit()
            saveButton.frame.origin = NSPoint(
                x: boxWidth - pad - saveButton.frame.width, y: y)
            cancelButton.frame.origin = NSPoint(
                x: saveButton.frame.minX - 8 - cancelButton.frame.width, y: y)
            y += max(saveButton.frame.height, 24) + 6
        }

        hintLabel.frame = NSRect(x: pad, y: y, width: innerWidth, height: 14)
        y += 14 + pad

        box.frame = NSRect(x: (bounds.width - boxWidth) / 2,
                           y: min(60, bounds.height * 0.1),
                           width: boxWidth, height: y)
        scrollSelectionToVisible()
    }

    public override func draw(_ dirtyRect: NSRect) {
        // Dim the terminal behind the palette so it reads as modal.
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
        if event.keyCode == 53 { // esc, when no field has focus
            switch mode {
            case .list: dismiss()
            case .edit, .saveTab: exitForm()
            case .params: exitParams()
            }
            return
        }
        super.keyDown(with: event)
    }
}

final class FlippedContentView: NSView {
    override var isFlipped: Bool { true }
}

final class FlippedEffectView: NSVisualEffectView {
    override var isFlipped: Bool { true }
}

/// Section label separating the user's own commands from the app's
/// built-ins.
final class PaletteHeaderView: NSView {
    static let height: CGFloat = 24

    // Flipped with a fixed label frame — flexible margins would shove
    // the label outside when the view is resized from its initial zero
    // frame, drawing it over the neighboring row.
    override var isFlipped: Bool { true }

    init(title: String) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: title.uppercased())
        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        label.frame = NSRect(x: 12, y: Self.height - 17, width: 300, height: 14)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }
}

/// One palette result: name over the detail text, accent highlight when
/// selected, click to run.
final class PaletteRowView: NSView {
    let index: Int
    var onClick: ((Int) -> Void)?
    var isSelected = false {
        didSet { needsDisplay = true }
    }

    private let nameLabel: NSTextField
    private let detailLabel: NSTextField

    override var isFlipped: Bool { true }

    init(index: Int, name: String, detail: String) {
        self.index = index
        nameLabel = NSTextField(labelWithString: name)
        detailLabel = NSTextField(labelWithString: detail)
        super.init(frame: .zero)
        nameLabel.font = .systemFont(ofSize: 13, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        detailLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        addSubview(nameLabel)
        addSubview(detailLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    override func layout() {
        super.layout()
        nameLabel.frame = NSRect(x: 12, y: 5, width: bounds.width - 24, height: 16)
        detailLabel.frame = NSRect(x: 12, y: 22, width: bounds.width - 24, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1),
                     xRadius: 6, yRadius: 6).fill()
    }

    override func mouseDown(with event: NSEvent) {
        onClick?(index)
    }
}
