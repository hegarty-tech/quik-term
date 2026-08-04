import AppKit

/// The other machine behind a **remote** file browser — `RemoteTabHost` in
/// production, so the browser depends on the two questions it asks and not on
/// the whole mirror.
///
/// Both calls are the peer's answers, not this Mac's: nothing here may be
/// served from the local filesystem, because a path from a peer names a file
/// on *that* machine and this Mac may well have a different file at the same
/// path.
/// What one `fs-list` came back as.
///
/// A plain enum rather than `Result<FsListing, some Error>`: every failure
/// here — the peer said no, the peer is not reachable, the peer said nothing
/// for long enough — is a sentence to put in front of the user, and there is
/// nothing to `throw` it at.
enum PeerListingResult: Equatable {
    case listing(FsListing)
    case failed(String)
}

protocol RemoteDirectorySource: AnyObject {
    /// The peer's display name, for the title and for every message the
    /// browser shows about it.
    var peerName: String { get }

    /// One directory from the peer. `path` nil lets the peer choose. The
    /// completion fires on main; its failure is a sentence to show the user.
    func listPeerDirectory(path: String?,
                           completion: @escaping (PeerListingResult) -> Void)

    /// `cd` in the peer's focused pane. Nil when the request went out, else
    /// why it did not.
    func changePeerDirectory(to path: String) -> String?

    /// Fetches one of the peer's files into a local, read-only temp copy.
    ///
    /// Both callbacks fire on main. `progress` may fire many times and
    /// `completion` exactly once; a fetch that cannot even start reports that
    /// through `completion` rather than by failing to call back, so no caller
    /// can be left waiting.
    ///
    /// At most one fetch at a time, like `listPeerDirectory`: the desktop has
    /// one file browser and it opens one file at a time. Starting a second
    /// cancels the first.
    func fetchPeerFile(path: String,
                       progress: @escaping (PeerFetchProgress) -> Void,
                       completion: @escaping (PeerFetchResult) -> Void)

    /// Stops an in-flight fetch, if any. Idempotent, and safe to call when
    /// there is nothing running.
    func cancelPeerFileFetch()
}

/// Finder-like tree overlay (cmd+shift+f), rooted at the focused
/// pane's directory. Arrows navigate, right/left expand/collapse,
/// return on a folder cds the terminal there, return on a file opens
/// it (open_with aware), cmd+up re-roots at the parent, esc closes.
///
/// **Two modes, one view.** `present(root:)` browses THIS Mac, synchronously,
/// through `FileManager`. `present(remote:path:)` browses a PEER, over the
/// wire, one directory at a time — for a mirrored tab, whose panes are shells
/// on that peer, where listing this Mac's own home would be an answer about a
/// machine the user is not looking at. The differences are deliberate and
/// confined to three places: rows come from an `fs-listing` instead of
/// `contentsOfDirectory`, → re-roots into a remote directory instead of
/// expanding it in place (there is one round trip per directory, and a
/// lazily-expanding tree would be one per *row*, with no request id on the
/// wire to tell two answers apart), and a remote file is **fetched to a local
/// temp copy before it is opened**, because the peer's path means something
/// else on this Mac — see `activateRemote`. Everything else is the same view:
/// ↩ still cds the pane the user is looking at, ⌘↑ still re-roots at the
/// parent.
public final class FileBrowserView: NSView, NSOutlineViewDataSource,
                                    NSOutlineViewDelegate {
    public var onOpenFile: ((URL) -> Void)?
    public var onChangeDirectory: ((URL) -> Void)?
    public var onDismiss: (() -> Void)?

    public var isActive: Bool { !isHidden }
    /// Where a LOCAL browse is rooted. Deliberately nil for a remote one —
    /// see `remotePath`.
    public private(set) var rootURL: URL?

    /// Where a REMOTE browse is rooted, as the peer spells it, or nil when
    /// this is a local browse (or the first listing has not landed yet).
    ///
    /// Separate from `rootURL` on purpose, and this is the whole of the
    /// safety argument for the remote mode: a peer's path is a string about
    /// another machine, and anything that took it for a local `URL` — the
    /// external opener, `NSWorkspace.icon(forFile:)`, a `cd` typed into a
    /// local shell — would be answering about whatever this Mac happens to
    /// have at that path. Nothing that browses locally reads this, and
    /// `rootURL` stays nil while it is set.
    public private(set) var remotePath: String?

    final class FileNode {
        let url: URL
        let isDirectory: Bool
        /// This row came off a peer's `fs-listing`. See `remotePath`.
        let isRemote: Bool
        var children: [FileNode]?

        init(url: URL) {
            self.url = url
            self.isDirectory = (try? url.resourceValues(
                forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            self.isRemote = false
        }

        /// A row from another machine. Nothing is stat'ed and nothing is
        /// asked of `FileManager`: the peer already said whether this is a
        /// directory, and this Mac's answer would be about a different file
        /// that happens to share the path.
        init(remotePath: String, isDirectory: Bool) {
            self.url = URL(fileURLWithPath: remotePath)
            self.isDirectory = isDirectory
            self.isRemote = true
        }
    }

    private let box = FlippedEffectView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    let outline = FileBrowserOutlineView()
    private let column = NSTableColumn(identifier: .init("file"))
    private let hintLabel = NSTextField(labelWithString: "")
    /// One line under the path: "Loading…", or why the last thing the user
    /// tried did not happen. Hidden (and its space given back to the list)
    /// when there is nothing to say.
    let statusLabel = NSTextField(labelWithString: "")
    private var rootNodes: [FileNode] = []

    // MARK: - Remote browsing state

    /// **Weak.** A tab owns its `RemoteTabHost`, `PeerConnections` holds it
    /// weakly, and `prune()` drops a peer's socket once no live host is left
    /// — a strong reference from an overlay that outlives the tab would keep
    /// a closed mirror, and its connection, alive for the life of the app.
    private weak var source: RemoteDirectorySource?

    /// The listing on screen, kept for its `parent` (⌘↑) and its `path`
    /// (which is what child paths are built from).
    private var listing: FsListing?

    /// Which request the browser is waiting for. A listing, a failure or a
    /// deadline that belongs to an older one is ignored: ⌘↑ and → can be held
    /// down, and the peer answers in the order it feels like.
    private var request = 0

    /// Whether this browse is of a peer rather than of this Mac.
    var isRemote: Bool { source != nil }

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
        outline.onCancel = { [weak self] in self?.cancelOrDismiss() }
        // Claimed only while browsing a peer, where there is nothing to
        // expand or collapse; a local browse leaves both arrows to the
        // outline view's own expand/collapse.
        outline.onRight = { [weak self] in
            guard let self, self.isRemote else { return false }
            self.descendIntoSelection()
            return true
        }
        outline.onLeft = { [weak self] in
            guard let self, self.isRemote else { return false }
            self.goUp()
            return true
        }

        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = outline
        box.addSubview(scrollView)

        hintLabel.font = .systemFont(ofSize: 10)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .center
        hintLabel.stringValue = Self.localHint
        box.addSubview(hintLabel)

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isHidden = true
        box.addSubview(statusLabel)
    }

    private static let localHint =
        "↩ cd / open   →← expand   ⌘↑ parent   esc close"
    /// → enters a directory rather than expanding it, and ↩ on a file fetches
    /// it before opening: see the type's note and `activateRemote`.
    private static let remoteHint =
        "↩ cd / fetch & open   → enter   ⌘↑ ← parent   esc cancel / close"

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    // MARK: - Presentation

    public func present(root: URL) {
        // Every trace of a previous remote browse, or the next `⌘↑` walks up
        // the peer's tree while the rows are this Mac's. The fetch goes first,
        // while there is still a source to cancel it through.
        stopFetch()
        source = nil
        listing = nil
        remotePath = nil
        request += 1
        hintLabel.stringValue = Self.localHint
        setStatus(nil)
        rootURL = root
        rootNodes = Self.loadChildren(of: root)
        titleLabel.stringValue = (root.path as NSString).abbreviatingWithTildeInPath
        show()
    }

    /// Browses `source`'s machine instead of this one. `path` is where to
    /// start — the mirrored pane's `currentPwd`, which is already the peer's
    /// — or nil to let the peer choose.
    ///
    /// Returns before anything is on screen: the first rows are a round trip
    /// away, so the browser opens on "Loading…" and fills in (or says why it
    /// cannot). It never sits there indefinitely — the source bounds its own
    /// wait, and answers with a reason.
    func present(remote source: RemoteDirectorySource, path: String?) {
        stopFetch()
        rootURL = nil
        rootNodes = []
        listing = nil
        remotePath = nil
        self.source = source
        hintLabel.stringValue = Self.remoteHint
        titleLabel.stringValue = "\(source.peerName): \(path ?? "…")"
        show()
        load(path: path)
    }

    /// The half of `present` that is the same either way, once the rows and
    /// the title are decided.
    private func show() {
        outline.reloadData()
        if outline.numberOfRows > 0 {
            outline.selectRowIndexes([0], byExtendingSelection: false)
            outline.scrollRowToVisible(0)
        }
        isHidden = false
        needsLayout = true
        window?.makeFirstResponder(outline)
    }

    /// What esc means. **A running fetch is what it stops** — closing the
    /// overlay instead would leave the transfer running behind a window that
    /// is gone, and the user's only signal that they had cancelled anything
    /// would be its absence. With nothing in flight it is the ordinary close.
    func cancelOrDismiss() {
        guard isFetching else {
            dismiss()
            return
        }
        stopFetch()
        setStatus("Cancelled.")
    }

    /// Ends a fetch without saying anything: for the paths that are closing or
    /// replacing the whole browse and have their own story to tell.
    private func stopFetch() {
        guard isFetching else { return }
        // Cleared first: the `.cancelled` completion lands synchronously from
        // inside `cancelPeerFileFetch`, and the handler ignores a result that
        // arrives once this browse has stopped waiting for one.
        isFetching = false
        source?.cancelPeerFileFetch()
    }

    public func dismiss() {
        guard isActive else { return }
        // Before the source is released below — there is nothing to cancel a
        // transfer through afterwards, and a fetch left running would go on
        // filling a temp file for a browser nobody can see.
        stopFetch()
        isHidden = true
        // Nothing in flight may draw over the next browse. The source is
        // released here rather than in `present` for the reason it is weak:
        // an overlay holding a mirror's host is a mirror that cannot be
        // collected, and the browser is dismissed far more often than it is
        // opened.
        request += 1
        source = nil
        listing = nil
        onDismiss?()
    }

    // MARK: - Remote listings

    /// Asks the peer for a directory and shows what comes back. Requests are
    /// generation-tagged: only the newest one may draw.
    private func load(path: String?) {
        guard let source else { return }
        request += 1
        let generation = request
        setStatus("Loading \(path ?? "the peer's directory")…")
        source.listPeerDirectory(path: path) { [weak self] result in
            guard let self, self.request == generation, self.isActive else { return }
            switch result {
            case .listing(let listing): self.apply(listing)
            case .failed(let reason): self.setStatus(reason)
            }
        }
    }

    /// Rows from an `fs-listing`.
    ///
    /// Sorted again even though the peer sorts: this view is what decides
    /// what order it shows things in, and matching the local tree's order
    /// must not depend on a remote build's agreeing about it.
    private func apply(_ listing: FsListing) {
        self.listing = listing
        remotePath = listing.path
        titleLabel.stringValue = "\(source?.peerName ?? ""): \(listing.path)"
        rootNodes = listing.entries.map {
            FileNode(remotePath: Self.join(listing.path, $0.name), isDirectory: $0.dir)
        }.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.url.lastPathComponent
                .localizedCaseInsensitiveCompare(b.url.lastPathComponent)
                == .orderedAscending
        }
        setStatus(listing.entries.isEmpty ? "Empty directory." : nil)
        outline.reloadData()
        if outline.numberOfRows > 0 {
            outline.selectRowIndexes([0], byExtendingSelection: false)
            outline.scrollRowToVisible(0)
        }
        needsLayout = true
    }

    /// A peer's path joined to a child name. String work, never `URL`
    /// arithmetic — the path belongs to another machine (see `remotePath`).
    static func join(_ base: String, _ name: String) -> String {
        if base.isEmpty || base == "/" { return "/" + name }
        return base.hasSuffix("/") ? base + name : base + "/" + name
    }

    private func setStatus(_ text: String?) {
        statusLabel.stringValue = text ?? ""
        statusLabel.isHidden = text == nil
        needsLayout = true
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
        if node.isRemote {
            activateRemote(node)
            return
        }
        dismiss()
        if node.isDirectory {
            onChangeDirectory?(node.url)
        } else {
            onOpenFile?(node.url)
        }
    }

    /// ↩ on a row from a peer.
    ///
    /// A directory `cd`s the peer's pane — the pane the user is looking at is
    /// a shell on that machine, so this is the same act as the local case,
    /// performed by the peer.
    ///
    /// **A file is fetched first, and only then opened.** Handing the peer's
    /// path straight to this Mac's opener was never an option:
    /// `/Users/me/notes.md` very likely exists here too, so the user would be
    /// shown — and would edit — *this* machine's file while believing they had
    /// opened the peer's. (Asking the peer to open it with `fs-open` is not it
    /// either: the peer would open a window on a screen the user is not
    /// sitting at.) So the bytes come *here*, into a local temp copy, and it
    /// is that copy — a real file on this Mac — that this Mac's opener is
    /// given. The overlay stays up while it transfers, showing progress, and
    /// esc cancels.
    private func activateRemote(_ node: FileNode) {
        guard let source else { return }
        guard node.isDirectory else {
            fetchRemote(node)
            return
        }
        if let reason = source.changePeerDirectory(to: node.url.path) {
            setStatus(reason)
            return
        }
        dismiss()
    }

    /// Whether a fetch is running, which is what makes esc mean "cancel" and
    /// what stops a second ↩ starting a race with the first.
    private(set) var isFetching = false

    /// Handed the local temp copy of a peer's file, once it has fully arrived.
    ///
    /// **A separate callback from `onOpenFile` on purpose.** That one carries
    /// a path the browser is looking at, and its handler refuses outright when
    /// the active tab is a mirror — precisely because such a path is the
    /// peer's. This one carries a file that is genuinely on this Mac, so it
    /// must not be routed through that guard, and the guard must not be
    /// loosened to let it through.
    public var onOpenFetchedFile: ((URL) -> Void)?

    private func fetchRemote(_ node: FileNode) {
        guard let source, !isFetching else { return }
        let name = node.url.lastPathComponent
        isFetching = true
        setStatus("Fetching \(name) from \(source.peerName)…  esc cancels")
        source.fetchPeerFile(
            path: node.url.path,
            progress: { [weak self] progress in
                guard let self, self.isFetching else { return }
                self.setStatus(Self.fetchStatus(name: name, peer: source.peerName,
                                                progress: progress))
            },
            completion: { [weak self] result in
                guard let self, self.isFetching else { return }
                self.isFetching = false
                switch result {
                case .file(let url):
                    self.dismiss()
                    self.onOpenFetchedFile?(url)
                case .failed(let reason):
                    // Stays open, like every other remote refusal: an overlay
                    // that closed on failure would look like it had worked.
                    self.setStatus(reason)
                case .cancelled:
                    self.setStatus("Cancelled.")
                }
            })
    }

    /// The progress line, as a pure function so what the user reads is
    /// testable without a peer.
    static func fetchStatus(name: String, peer: String,
                            progress: PeerFetchProgress) -> String {
        let received = RemoteFileTransfer.describe(bytes: progress.received)
        guard let fraction = progress.fraction else {
            return "Fetching \(name) from \(peer)… \(received)  esc cancels"
        }
        return "Fetching \(name) from \(peer)… \(received) of "
            + "\(RemoteFileTransfer.describe(bytes: progress.total)) "
            + "(\(Int(fraction * 100))%)  esc cancels"
    }

    /// → on a remote directory: list it, in place, instead of `cd`-ing to it.
    /// Nothing in local mode, where the outline expands the row itself.
    func descendIntoSelection() {
        guard isRemote else { return }
        let row = outline.selectedRow
        guard row >= 0, let node = outline.item(atRow: row) as? FileNode,
              node.isDirectory else { return }
        load(path: node.url.path)
    }

    func goUp() {
        if isRemote {
            // The peer says what the parent is (and says nothing at its own
            // root, which is where this stops).
            guard let parent = listing?.parent else { return }
            load(path: parent)
            return
        }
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
        // A remote row is never expanded (`isItemExpandable` says so), and
        // must never be *listed* locally either — that would read this Mac's
        // directory of the same name.
        if node.isRemote { return [] }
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
        guard let node = item as? FileNode else { return false }
        // Remote directories are entered with →, not expanded: see the type's
        // note for why there is no lazily-expanding tree over the wire.
        return node.isDirectory && !node.isRemote
    }

    public func outlineView(_ outlineView: NSOutlineView,
                            viewFor tableColumn: NSTableColumn?,
                            item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("file-cell")
        let cell = outlineView.makeView(withIdentifier: id, owner: nil)
            as? NSTableCellView ?? Self.makeCell(id: id)
        // A remote path is not asked about locally — `icon(forFile:)` would
        // answer for whatever this Mac has there, or hand back a generic icon
        // for a path it does not have. Generic folder/document, from what the
        // peer said the row is.
        cell.imageView?.image = node.isRemote
            ? NSImage(named: node.isDirectory ? NSImage.folderName
                                              : NSImage.multipleDocumentsName)
            : NSWorkspace.shared.icon(forFile: node.url.path)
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
        if !statusLabel.isHidden {
            statusLabel.frame = NSRect(x: pad, y: y, width: innerWidth, height: 15)
            y += 15 + 6
        }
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
            cancelOrDismiss()
            return
        }
        super.keyDown(with: event)
    }
}

/// Outline that turns return/esc into browser actions instead of beeps.
final class FileBrowserOutlineView: NSOutlineView {
    var onActivate: (() -> Void)?
    var onCancel: (() -> Void)?
    /// ← / →, answering **true** when the browser took the key. False falls
    /// through to `NSOutlineView`'s own collapse/expand, which is what a
    /// local browse wants and what a remote one has nothing to do with.
    var onLeft: (() -> Bool)?
    var onRight: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: // return / keypad enter
            onActivate?()
        case 53: // esc
            onCancel?()
        case 123: // left arrow
            if onLeft?() != true { super.keyDown(with: event) }
        case 124: // right arrow
            if onRight?() != true { super.keyDown(with: event) }
        default:
            super.keyDown(with: event)
        }
    }
}
