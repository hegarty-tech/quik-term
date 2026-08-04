import AppKit
import QuikTermControl

/// Which of a peer's tabs a `create-tab` produced.
///
/// **The protocol does not say.** `create-tab` has no reply — the peer makes
/// the tab and broadcasts `sessions` to every client — so the only evidence
/// is "which id is in this push that was not in the last one". That is
/// evidence, not proof: another client, or the person sitting at the peer's
/// own desk, can create a tab in the same instant, and then the push contains
/// two ids that are both new and nothing on the wire distinguishes them.
///
/// So this deliberately refuses to guess. One new id is ours; several is
/// `ambiguous`, which the picker turns back into a question for the user.
/// Picking the first, the last, the active one or the highest position would
/// all be a coin flip whose losing side silently mirrors a stranger's
/// brand-new shell — the worst failure this feature has, because it looks
/// exactly like success.
///
/// Zero is `waiting`, not a failure: `sessions` is broadcast for every change,
/// so a push provoked by something else entirely can easily arrive between
/// the `create-tab` going out and the peer acting on it.
enum NewPeerTab: Equatable {
    /// No new tab in this push. Keep listening.
    case waiting
    /// Exactly one tab appeared, so it is the one `create-tab` made.
    case identified(String)
    /// More than one appeared at once. Unresolvable from the wire; ask.
    case ambiguous([String])

    /// `knownBefore` is the set of ids as of the moment `create-tab` was
    /// sent — deliberately not "as of the last push", which would shrink to
    /// nothing as later pushes arrived and turn the second push into a
    /// `waiting` forever.
    static func resolve(knownBefore: Set<String>, push: [TabInfo]) -> NewPeerTab {
        let appeared = push.map(\.id).filter { !knownBefore.contains($0) }
        switch appeared.count {
        case 0: return .waiting
        case 1: return .identified(appeared[0])
        default: return .ambiguous(appeared)
        }
    }
}

/// The "Add Remote Tab" overlay: pick a peer, then pick one of its tabs.
///
/// **Desktop only.** This is reachable from the desktop command palette and
/// nowhere else; it is deliberately absent from
/// `AppControlFacade.paletteEntries()`, the list a *remote* client may run.
/// A remote client is a different trust domain from someone sitting at this
/// Mac, and an action that makes this machine dial a third machine using a
/// credential the caller cannot see is exactly what that list exists to keep
/// out — the same reasoning that keeps Quit, Hide Panel and Edit Config off
/// it.
///
/// Modelled on `CommandPaletteView` on purpose, down to reusing its row and
/// header views: this is the third overlay in the app and a user who can
/// drive the palette can drive this without being taught anything.
final class PeerPickerView: NSView, NSTextFieldDelegate {
    enum Mode: Equatable {
        /// The peer list, plus "Add peer…".
        case peers
        /// The add-peer form: name, address, token.
        case addPeer
        /// One peer's tabs, with "New tab" on top.
        case tabs
    }

    /// One row.
    enum Entry: Equatable {
        case peer(Peer)
        case addPeer
        case newTab(peerName: String)
        /// `isNew` marks a tab that appeared while the picker was open —
        /// see `NewPeerTab.ambiguous`, the only thing that sets it.
        case peerTab(TabInfo, isNew: Bool)

        var name: String {
            switch self {
            case .peer(let peer): return peer.name
            case .addPeer: return "Add peer…"
            case .newTab: return "New tab"
            case .peerTab(let tab, _):
                let trimmed = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? "untitled tab" : trimmed
            }
        }

        var detail: String {
            switch self {
            case .peer(let peer): return peer.origin
            case .addPeer:
                return "name, address and access token — the token is pasted once"
            case .newTab(let peerName):
                return "create a tab on \(peerName) and mirror it"
            case .peerTab(let tab, let isNew):
                let panes = tab.panes.count == 1 ? "1 pane" : "\(tab.panes.count) panes"
                return isNew ? "\(panes) — appeared just now" : panes
            }
        }

        /// What the filter field matches against.
        var haystack: String { "\(name) \(detail)" }
    }

    // MARK: - Callbacks

    var onPickPeer: ((Peer) -> Void)?
    /// Returns whether the peer could be stored — false leaves the form up
    /// with an error, which is the only sane answer to an address
    /// `PeerClient` could never connect to. The store and the Keychain write
    /// are the caller's (`AppDelegate.addPeer`), so that this view never
    /// touches a credential beyond handing the typed string over once.
    var onAddPeer: ((_ name: String, _ address: String, _ token: String) -> Bool)?
    /// Forget a peer: the row and its stored credential. As with `onAddPeer`,
    /// the store and the Keychain are the caller's — this view only says
    /// which row the user asked to be rid of.
    var onRemovePeer: ((Peer) -> Void)?
    var onPickTab: ((TabInfo) -> Void)?
    var onNewTab: (() -> Void)?
    var onDismiss: (() -> Void)?

    // MARK: - State

    private(set) var mode: Mode = .peers
    /// The peer whose tabs are on screen, in `.tabs` mode.
    private(set) var peer: Peer?
    private(set) var peers: [Peer] = []
    private(set) var tabs: [TabInfo] = []
    private(set) var newTabIDs: Set<String> = []
    /// Whether a `sessions` push has arrived for `peer` yet. Until it has
    /// there is no "New tab" row, because there is no snapshot of the peer's
    /// existing tabs to diff a `create-tab` against — see `NewPeerTab`.
    private(set) var hasListed = false
    /// The rows on screen, filtered, in display order.
    private(set) var entries: [Entry] = []
    private(set) var selectedIndex = 0
    /// The connection line: "connecting to studio…", a refusal, the
    /// disambiguation prompt. Empty for "nothing to say".
    private(set) var status = ""

    var isActive: Bool { !isHidden }

    // MARK: - Views

    private static let rowHeight: CGFloat = 40
    private static let maxVisibleRows = 8

    private let box = FlippedEffectView()
    private let titleLabel = NSTextField(labelWithString: "")
    let searchField = NSTextField()
    private let statusLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let listDocument = FlippedContentView()
    private var rowViews: [PaletteRowView] = []
    private let emptyLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    let nameField = NSTextField()
    let addressField = NSTextField()
    let tokenField = NSSecureTextField()
    private var formLabels: [NSTextField] = []
    private let saveButton = NSButton(title: "Add", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    override var isFlipped: Bool { true }

    init() {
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
        titleLabel.lineBreakMode = .byTruncatingTail
        box.addSubview(titleLabel)

        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 15)
        searchField.delegate = self
        box.addSubview(searchField)

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        box.addSubview(statusLabel)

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

        for (field, placeholder) in [(nameField, "Name (e.g. studio)"),
                                     (addressField, "Address — https://host:port"),
                                     (tokenField, "Access token")] as [(NSTextField, String)] {
            field.bezelStyle = .roundedBezel
            field.font = .systemFont(ofSize: 13)
            field.placeholderString = placeholder
            field.delegate = self
            box.addSubview(field)
        }
        for title in ["Name", "Address", "Token"] {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = .secondaryLabelColor
            formLabels.append(label)
            box.addSubview(label)
        }
        nameField.nextKeyView = addressField
        addressField.nextKeyView = tokenField
        tokenField.nextKeyView = nameField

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

    /// Step one: the peers this Mac knows about.
    func presentPeers(_ peers: [Peer]) {
        self.peers = peers
        peer = nil
        tabs = []
        newTabIDs = []
        hasListed = false
        status = ""
        mode = .peers
        titleLabel.stringValue = "Add Remote Tab"
        searchField.stringValue = ""
        refilter()
        show()
    }

    /// The answer to "add this peer" when that peer is already paired.
    ///
    /// **Re-present, concretely:** back to the peer list, with the existing
    /// peer's row *selected* and named in the status line, so the very next
    /// return key opens the machine the user was asking for. Not a modal
    /// error, which would make the user find the row themselves; not silence,
    /// which reads as "the Add button is broken"; and not a second row, which
    /// is the bug this exists to prevent — two rows for one machine, one of
    /// which will drift out of date and mirror the wrong thing.
    ///
    /// `peers` is passed in rather than reused from `self.peers` because the
    /// caller has just been to the store and this view's copy may predate the
    /// visit.
    func presentExistingPeer(_ peer: Peer, peers: [Peer]) {
        presentPeers(peers)
        if let index = entries.firstIndex(where: {
            if case .peer(let candidate) = $0 { return candidate.id == peer.id }
            return false
        }) {
            moveSelection(by: index - selectedIndex)
        }
        // After `presentPeers`, which clears the status it sets up.
        showStatus("\(peer.name) is already paired — ↩ opens it")
    }

    /// Step two, before the peer has answered. No rows yet — deliberately
    /// not even "New tab", see `hasListed`.
    func presentConnecting(peer: Peer) {
        self.peer = peer
        tabs = []
        newTabIDs = []
        hasListed = false
        status = "connecting to \(peer.name)…"
        mode = .tabs
        titleLabel.stringValue = peer.name
        searchField.stringValue = ""
        refilter()
        show()
    }

    /// Step two, answered: the peer's tabs, with "New tab" on top.
    ///
    /// The filter the user typed **survives an ordinary push** on purpose:
    /// `sessions` is broadcast for every change on the peer, and clearing the
    /// field on each one would rip the query out from under someone still
    /// typing it.
    ///
    /// It does **not** survive `newIDs`. See `clearFilter` — those are the
    /// rows the user is being asked to choose between.
    func presentTabs(peer: Peer, tabs: [TabInfo],
                     newIDs: Set<String> = [], status: String = "") {
        self.peer = peer
        self.tabs = tabs
        newTabIDs = newIDs
        hasListed = true
        self.status = status
        mode = .tabs
        titleLabel.stringValue = peer.name
        // Inside `presentTabs`, not at the one call site that passes `newIDs`
        // today, so a later caller cannot reintroduce the dead end by
        // forgetting it.
        if !newIDs.isEmpty { searchField.stringValue = "" }
        refilter()
        show()
    }

    /// Drops whatever the user typed into the filter.
    ///
    /// **The rule this exists for: when the picker asks the user to pick,
    /// every candidate must be on screen.** "New tab" is deliberately offered
    /// unfiltered — filtering it away would make it unreachable the moment
    /// you typed anything — so a filtered list is exactly the state a user
    /// can be in when they trigger the `.ambiguous` branch, and the two
    /// brand-new tabs it asks them to choose between are the rows most likely
    /// not to match a query typed before they existed. Being told to pick
    /// between two things that are not on screen is a dead end, and it would
    /// land on the one path where guessing was ruled out.
    ///
    /// Called from `presentTabs` when `newIDs` is non-empty, and from the
    /// `create-tab` timeout, whose message ("pick one below") makes exactly
    /// the same promise.
    func clearFilter() {
        guard !searchField.stringValue.isEmpty else { return }
        searchField.stringValue = ""
        refilter()
    }

    /// The connection line only — leaves the rows alone, so a peer that goes
    /// away mid-pick does not also take the list the user was reading.
    func showStatus(_ text: String) {
        status = text
        applyMode()
        needsLayout = true
    }

    func beginAddPeer() {
        mode = .addPeer
        titleLabel.stringValue = "Add Peer"
        status = ""
        nameField.stringValue = ""
        addressField.stringValue = ""
        tokenField.stringValue = ""
        applyMode()
        needsLayout = true
        window?.makeFirstResponder(nameField)
    }

    private func show() {
        isHidden = false
        needsLayout = true
        window?.makeFirstResponder(searchField)
    }

    func dismiss() {
        guard isActive else { return }
        isHidden = true
        // Never leave a typed token in a field a later present would reveal.
        tokenField.stringValue = ""
        onDismiss?()
    }

    // MARK: - Rows

    private func refilter() {
        let query = searchField.stringValue
        var rows: [Entry] = []
        switch mode {
        case .peers:
            rows = peers.map(Entry.peer).filter {
                CommandFilter.matches(query: query, haystack: $0.haystack)
            }
            // Always offered, filter or no filter: typing a name that matches
            // no peer is exactly when you want to add one.
            rows.append(.addPeer)
        case .tabs:
            if hasListed, let peer {
                rows.append(.newTab(peerName: peer.name))
            }
            rows += tabs
                .map { Entry.peerTab($0, isNew: newTabIDs.contains($0.id)) }
                .filter { CommandFilter.matches(query: query, haystack: $0.haystack) }
        case .addPeer:
            rows = []
        }
        entries = rows
        selectedIndex = 0
        rebuildRows()
        applyMode()
    }

    private func rebuildRows() {
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews = []
        for (index, entry) in entries.enumerated() {
            let row = PaletteRowView(index: index, name: entry.name,
                                     detail: entry.detail)
            row.isSelected = index == selectedIndex
            row.onClick = { [weak self] i in
                guard let self else { return }
                self.selectedIndex = i
                self.runSelected()
            }
            listDocument.addSubview(row)
            rowViews.append(row)
        }
        needsLayout = true
    }

    var selectedEntry: Entry? {
        entries.indices.contains(selectedIndex) ? entries[selectedIndex] : nil
    }

    func moveSelection(by offset: Int) {
        guard !entries.isEmpty else { return }
        selectedIndex = min(max(selectedIndex + offset, 0), entries.count - 1)
        for (i, row) in rowViews.enumerated() { row.isSelected = i == selectedIndex }
        scrollSelectionToVisible()
    }

    func runSelected() {
        switch selectedEntry {
        case .peer(let peer):
            onPickPeer?(peer)
        case .addPeer:
            beginAddPeer()
        case .newTab:
            onNewTab?()
        case .peerTab(let tab, _):
            onPickTab?(tab)
        case nil:
            break
        }
    }

    /// Forgets the selected peer, ⌘⌫ — the same chord and the same
    /// no-confirmation behaviour `CommandPaletteView.deleteSelected` uses for
    /// a saved command or a saved tab, because this is the same kind of list
    /// and a user who has learned one should not have to learn another.
    ///
    /// ⌘⌫ rather than plain ⌫: the filter field has the focus while this list
    /// is on screen, so a bare backspace is someone editing their query.
    ///
    /// Only `.peer` rows. "Add peer…" and "New tab" are not things that can
    /// be deleted, and a peer's *tabs* belong to another machine — deleting
    /// one from here would mean closing a stranger's shell, which the mirror
    /// never does either.
    func deleteSelected() {
        guard mode == .peers, case .peer(let peer)? = selectedEntry else { return }
        onRemovePeer?(peer)
        peers.removeAll { $0.id == peer.id }
        // Hold the cursor where it was, so deleting several in a row does not
        // send the selection back to the top between each one.
        let keep = selectedIndex
        refilter()
        selectedIndex = min(max(keep, 0), max(entries.count - 1, 0))
        for (i, row) in rowViews.enumerated() { row.isSelected = i == selectedIndex }
    }

    private func scrollSelectionToVisible() {
        guard rowViews.indices.contains(selectedIndex) else { return }
        listDocument.scrollToVisible(rowViews[selectedIndex].frame)
    }

    // MARK: - The add-peer form

    func saveForm() {
        guard mode == .addPeer else { return }
        let address = addressField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty else {
            NSSound.beep()
            return
        }
        // The token string goes straight out to the caller and is never held
        // here beyond the field.
        let stored = onAddPeer?(nameField.stringValue.trimmingCharacters(in: .whitespaces),
                                address, tokenField.stringValue) ?? false
        guard stored else {
            // Deliberately NOT cleared on this path: the *address* was wrong,
            // and making the user re-paste a 64-character token to fix a typo
            // somewhere else would be its own small cruelty.
            showStatus("that is not an address QuikTerm can reach — "
                       + "try https://host:port or ws://host:port")
            NSSound.beep()
            return
        }
        // Handed over, so let it go here rather than only in `dismiss`. The
        // form is about to be replaced by the peer's tab list, and a token
        // sitting in a hidden field until some later teardown is state with
        // no reader — hygiene, not a leak, but the comment above says the
        // field is the only place it lives, and this is what makes that true.
        tokenField.stringValue = ""
        // Nothing else to do: storing the peer is what makes the caller open
        // it, and that call replaces this form.
    }

    /// Back to the peer list, discarding whatever was typed.
    func exitForm() {
        tokenField.stringValue = ""
        presentPeers(peers)
    }

    @objc private func saveFormAction() { saveForm() }
    @objc private func cancelFormAction() { exitForm() }

    // MARK: - Keyboard

    /// Called from the app's key monitor while the picker is open. Claims
    /// every command chord so tab and pane shortcuts cannot fire underneath
    /// it, exactly as `FileBrowserView` does.
    func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.function, .numericPad])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        if flags == [.command, .shift], chars == "p" {
            // Hand the palette back its own chord.
            dismiss()
            return false
        }
        if flags == .command, chars == "n", mode == .peers {
            beginAddPeer()
            return true
        }
        // Matched on the key code, not the character: cmd+delete arrives as
        // U+007F, which is not something to compare string literals against.
        if flags == .command, event.keyCode == 51, mode == .peers {
            deleteSelected()
            return true
        }
        if flags.contains(.command) { return true }
        return false
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === searchField {
            refilter()
        }
    }

    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)):
            guard mode != .addPeer else { return false }
            moveSelection(by: -1)
            return true
        case #selector(NSResponder.moveDown(_:)):
            guard mode != .addPeer else { return false }
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if mode == .addPeer { saveForm() } else { runSelected() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if mode == .addPeer { exitForm() } else { dismiss() }
            return true
        default:
            return false
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // esc, with no field focused
            if mode == .addPeer { exitForm() } else { dismiss() }
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !box.frame.contains(point) { dismiss() }
    }

    // MARK: - Layout & drawing

    private func applyMode() {
        let inForm = mode == .addPeer
        searchField.isHidden = inForm
        searchField.placeholderString = mode == .tabs ? "Filter tabs…" : "Filter peers…"
        scrollView.isHidden = inForm || entries.isEmpty
        emptyLabel.isHidden = inForm || !entries.isEmpty
        statusLabel.isHidden = status.isEmpty
        statusLabel.stringValue = status
        nameField.isHidden = !inForm
        addressField.isHidden = !inForm
        tokenField.isHidden = !inForm
        formLabels.forEach { $0.isHidden = !inForm }
        saveButton.isHidden = !inForm
        cancelButton.isHidden = !inForm
        switch mode {
        case .peers:
            emptyLabel.stringValue = "No peers yet — press ⌘N to add one"
            hintLabel.stringValue = "↩ pick   ⌘N add peer   ⌘⌫ forget   esc close"
        case .tabs:
            emptyLabel.stringValue = status.isEmpty
                ? "No tabs to mirror" : status
            hintLabel.stringValue = "↩ mirror   esc close"
        case .addPeer:
            hintLabel.stringValue = "↩ add   ⇥ next field   esc back"
        }
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 12
        let boxWidth = min(560, bounds.width - 80)
        let innerWidth = boxWidth - pad * 2
        var y = pad

        titleLabel.frame = NSRect(x: pad, y: y, width: innerWidth, height: 18)
        y += 18 + 8

        if mode == .addPeer {
            for (label, field) in zip(formLabels, [nameField, addressField, tokenField]) {
                label.frame = NSRect(x: pad, y: y, width: innerWidth, height: 14)
                y += 16
                field.frame = NSRect(x: pad, y: y, width: innerWidth, height: 24)
                y += 24 + 8
            }
            if !status.isEmpty {
                statusLabel.frame = NSRect(x: pad, y: y, width: innerWidth, height: 28)
                y += 28 + 4
            }
            cancelButton.sizeToFit()
            saveButton.sizeToFit()
            saveButton.frame.origin = NSPoint(
                x: boxWidth - pad - saveButton.frame.width, y: y)
            cancelButton.frame.origin = NSPoint(
                x: saveButton.frame.minX - 8 - cancelButton.frame.width, y: y)
            y += max(saveButton.frame.height, 24) + 6
        } else {
            searchField.frame = NSRect(x: pad, y: y, width: innerWidth, height: 24)
            y += 24 + 6
            if !status.isEmpty {
                statusLabel.frame = NSRect(x: pad, y: y, width: innerWidth, height: 15)
                y += 15 + 6
            }
            let listHeight: CGFloat
            if entries.isEmpty {
                emptyLabel.frame = NSRect(x: pad, y: y + 10, width: innerWidth, height: 18)
                listHeight = 38
            } else {
                let contentHeight = Self.rowHeight * CGFloat(entries.count)
                listHeight = min(contentHeight,
                                 Self.rowHeight * CGFloat(Self.maxVisibleRows))
                scrollView.frame = NSRect(x: pad, y: y, width: innerWidth, height: listHeight)
                let contentWidth = scrollView.contentSize.width
                listDocument.frame = NSRect(
                    x: 0, y: 0, width: contentWidth, height: contentHeight)
                for (i, row) in rowViews.enumerated() {
                    row.frame = NSRect(x: 0, y: Self.rowHeight * CGFloat(i),
                                       width: contentWidth, height: Self.rowHeight)
                }
            }
            y += listHeight + 6
        }

        hintLabel.frame = NSRect(x: pad, y: y, width: innerWidth, height: 14)
        y += 14 + pad

        box.frame = NSRect(x: (bounds.width - boxWidth) / 2,
                           y: min(60, bounds.height * 0.1),
                           width: boxWidth, height: y)
        scrollSelectionToVisible()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.2).setFill()
        bounds.fill()
    }
}
