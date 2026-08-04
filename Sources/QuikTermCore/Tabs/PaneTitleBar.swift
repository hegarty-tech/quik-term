import AppKit

/// Thin per-pane header shown only while a tab is split. Displays the pane's
/// title, tints to the pane color, dims when its pane isn't active, focuses
/// the pane on left-click, and offers rename + color on right-click.
public final class PaneTitleBar: NSView {
    public static let height: CGFloat = 20

    public var onFocusRequested: (() -> Void)?
    public var onRename: (() -> Void)?
    public var onColor: ((TabColor?) -> Void)?

    private let label = NSTextField(labelWithString: "")
    private let swatch = NSImageView()
    private var color: TabColor?

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        swatch.translatesAutoresizingMaskIntoConstraints = false
        addSubview(swatch)
        addSubview(label)
        NSLayoutConstraint.activate([
            swatch.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            swatch.centerYAnchor.constraint(equalTo: centerYAnchor),
            swatch.widthAnchor.constraint(equalToConstant: 8),
            swatch.heightAnchor.constraint(equalToConstant: 8),
            label.leadingAnchor.constraint(equalTo: swatch.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public func update(title: String, color: TabColor?, active: Bool,
                       peerName: String? = nil) {
        self.color = color
        label.attributedStringValue = Self.composedTitle(
            title: title, peerName: peerName, active: active)
        swatch.image = color.map { TabColorMenu.swatch($0.nsColor) }
        swatch.isHidden = color == nil
        let base = color?.nsColor ?? .separatorColor
        layer?.backgroundColor = base.withAlphaComponent(active ? 0.22 : 0.10).cgColor
    }

    /// What the strip is actually showing. Test seam, and the reason it reads
    /// the live label rather than re-composing: the composition being right
    /// and the strip being *given* it are two different claims, and this
    /// feature has already shipped the first without the second.
    var renderedTitle: String { label.stringValue }

    /// "<peer> · <pane title>" for a mirrored pane, the bare title otherwise.
    ///
    /// **The same shape as a mirrored tab's label** (`RemoteTabHost`'s
    /// "<peer> · <the peer's tab title>"), on purpose: the tab strip's glyph
    /// says *some* tab is remote, and this is where the user looks once they
    /// are focused inside a pane. Two different spellings of the same fact
    /// would be two things to learn.
    ///
    /// The peer runs in `secondaryLabelColor` and the pane's own title keeps
    /// the strip's normal colour, so the prefix reads as context rather than
    /// as part of the name. Nothing is coloured by peer: the strip is already
    /// tinted to the pane's colour, which is the user's to mean what they
    /// like.
    ///
    /// Static and pure so the composition is testable without a window, and
    /// with `active` passed in rather than read, because it is what decides
    /// the title's colour.
    static func composedTitle(title: String, peerName: String?,
                              active: Bool) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let titleColor: NSColor = active ? .labelColor : .secondaryLabelColor
        let composed = NSMutableAttributedString()
        if let peerName, !peerName.isEmpty {
            composed.append(NSAttributedString(string: "\(peerName) · ", attributes: [
                .font: font,
                .foregroundColor: active
                    ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor,
            ]))
        }
        composed.append(NSAttributedString(string: title, attributes: [
            .font: font, .foregroundColor: titleColor,
        ]))
        return composed
    }

    public override func mouseDown(with event: NSEvent) {
        onFocusRequested?()
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        makeContextMenu()
    }

    // Popped explicitly: in a borderless non-activating panel the default
    // menu(for:) path doesn't fire when the app is inactive.
    public override func rightMouseDown(with event: NSEvent) {
        NSMenu.popUpContextMenu(makeContextMenu(), with: event, for: self)
    }

    /// Builds the right-click menu: Rename… + the shared color picker. Kept as
    /// its own method so a test can exercise it without a live right-click.
    func makeContextMenu() -> NSMenu {
        let menu = TabColorMenu.menu(current: color) { [weak self] picked in
            self?.onColor?(picked)
        }
        let rename = NSMenuItem(title: "Rename…",
                                action: #selector(renameClicked), keyEquivalent: "")
        rename.target = self
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(rename, at: 0)
        return menu
    }

    @objc private func renameClicked() { onRename?() }
}
