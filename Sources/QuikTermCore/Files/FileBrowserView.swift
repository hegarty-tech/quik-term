import AppKit

/// Finder-like tree overlay (cmd+shift+f), rooted at the focused
/// pane's directory. Arrows navigate, right/left expand/collapse,
/// return on a folder cds the terminal there, return on a file opens
/// it (open_with aware), cmd+up re-roots at the parent, esc closes.
public final class FileBrowserView: NSView, NSOutlineViewDataSource,
                                    NSOutlineViewDelegate {
    public var onOpenFile: ((URL) -> Void)?
    public var onChangeDirectory: ((URL) -> Void)?
    public var onDismiss: (() -> Void)?

    public var isActive: Bool { !isHidden }
    public private(set) var rootURL: URL?

    final class FileNode {
        let url: URL
        let isDirectory: Bool
        var children: [FileNode]?

        init(url: URL) {
            self.url = url
            self.isDirectory = (try? url.resourceValues(
                forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        }
    }

    private let box = FlippedEffectView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    let outline = FileBrowserOutlineView()
    private let column = NSTableColumn(identifier: .init("file"))
    private let hintLabel = NSTextField(labelWithString: "")
    private var rootNodes: [FileNode] = []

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

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingHead
        box.addSubview(titleLabel)

        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = 20
        outline.focusRingType = .none
        // Finder list-view look: alternating rows, small icons.
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.onActivate = { [weak self] in self?.activateSelection() }
        outline.onCancel = { [weak self] in self?.dismiss() }

        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = outline
        box.addSubview(scrollView)

        hintLabel.font = .systemFont(ofSize: 10)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .center
        hintLabel.stringValue =
            "↩ cd / open   →← expand   ⌘↑ parent   esc close"
        box.addSubview(hintLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    // MARK: - Presentation

    public func present(root: URL) {
        rootURL = root
        rootNodes = Self.loadChildren(of: root)
        titleLabel.stringValue = (root.path as NSString).abbreviatingWithTildeInPath
        outline.reloadData()
        if outline.numberOfRows > 0 {
            outline.selectRowIndexes([0], byExtendingSelection: false)
            outline.scrollRowToVisible(0)
        }
        isHidden = false
        needsLayout = true
        window?.makeFirstResponder(outline)
    }

    public func dismiss() {
        guard isActive else { return }
        isHidden = true
        onDismiss?()
    }

    /// Claims the browser's own shortcuts from the app's key monitor;
    /// swallows other command shortcuts so tab/pane bindings can't
    /// fire underneath. Plain keys (arrows, type-select, esc, return)
    /// pass through to the outline view.
    public func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.function, .numericPad])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        if flags == [.command, .shift], chars == "f" {
            dismiss()
            return true
        }
        if flags == [.command, .shift], chars == "p" || chars == "s" {
            // Hand over to the palette shortcuts.
            dismiss()
            return false
        }
        if flags == .command, event.keyCode == 126 { // cmd+up: parent dir
            goUp()
            return true
        }
        if flags == .command, event.keyCode == 125 { // cmd+down: Finder "open"
            activateSelection()
            return true
        }
        if flags.contains(.command) { return true }
        return false
    }

    // MARK: - Actions

    func activateSelection() {
        let row = outline.selectedRow
        guard row >= 0, let node = outline.item(atRow: row) as? FileNode
        else { return }
        dismiss()
        if node.isDirectory {
            onChangeDirectory?(node.url)
        } else {
            onOpenFile?(node.url)
        }
    }

    func goUp() {
        guard let rootURL, rootURL.path != "/" else { return }
        present(root: rootURL.deletingLastPathComponent())
    }

    @objc private func doubleClicked() {
        activateSelection()
    }

    // MARK: - Tree data

    static func loadChildren(of url: URL) -> [FileNode] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])) ?? []
        return items.map(FileNode.init).sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.url.lastPathComponent
                .localizedCaseInsensitiveCompare(b.url.lastPathComponent)
                == .orderedAscending
        }
    }

    private func children(of item: Any?) -> [FileNode] {
        guard let node = item as? FileNode else { return rootNodes }
        if node.children == nil {
            node.children = Self.loadChildren(of: node.url)
        }
        return node.children ?? []
    }

    public func outlineView(_ outlineView: NSOutlineView,
                            numberOfChildrenOfItem item: Any?) -> Int {
        children(of: item).count
    }

    public func outlineView(_ outlineView: NSOutlineView,
                            child index: Int, ofItem item: Any?) -> Any {
        children(of: item)[index]
    }

    public func outlineView(_ outlineView: NSOutlineView,
                            isItemExpandable item: Any) -> Bool {
        (item as? FileNode)?.isDirectory ?? false
    }

    public func outlineView(_ outlineView: NSOutlineView,
                            viewFor tableColumn: NSTableColumn?,
                            item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("file-cell")
        let cell = outlineView.makeView(withIdentifier: id, owner: nil)
            as? NSTableCellView ?? Self.makeCell(id: id)
        cell.imageView?.image = NSWorkspace.shared.icon(forFile: node.url.path)
        cell.textField?.stringValue = node.url.lastPathComponent
        return cell
    }

    private static func makeCell(id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let icon = NSImageView(frame: NSRect(x: 0, y: 2, width: 16, height: 16))
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.frame = NSRect(x: 20, y: 2, width: 200, height: 16)
        label.autoresizingMask = [.width]
        cell.addSubview(icon)
        cell.addSubview(label)
        cell.imageView = icon
        cell.textField = label
        return cell
    }

    // MARK: - Layout & drawing

    public override func layout() {
        super.layout()
        let pad: CGFloat = 12
        let boxWidth = min(640, bounds.width - 80)
        let boxHeight = min(460, bounds.height - 100)
        let innerWidth = boxWidth - pad * 2
        var y = pad
        titleLabel.frame = NSRect(x: pad, y: y, width: innerWidth, height: 18)
        y += 18 + 8
        let listHeight = boxHeight - y - 14 - 6 - pad
        scrollView.frame = NSRect(x: pad, y: y, width: innerWidth, height: listHeight)
        column.width = scrollView.contentSize.width - 4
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
        if event.keyCode == 53 { // esc when the outline isn't focused
            dismiss()
            return
        }
        super.keyDown(with: event)
    }
}

/// Outline that turns return/esc into browser actions instead of beeps.
final class FileBrowserOutlineView: NSOutlineView {
    var onActivate: (() -> Void)?
    var onCancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: // return / keypad enter
            onActivate?()
        case 53: // esc
            onCancel?()
        default:
            super.keyDown(with: event)
        }
    }
}
