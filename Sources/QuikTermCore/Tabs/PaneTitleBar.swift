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

    public func update(title: String, color: TabColor?, active: Bool) {
        self.color = color
        label.stringValue = title
        label.textColor = active ? .labelColor : .secondaryLabelColor
        swatch.image = color.map { TabColorMenu.swatch($0.nsColor) }
        swatch.isHidden = color == nil
        let base = color?.nsColor ?? .separatorColor
        layer?.backgroundColor = base.withAlphaComponent(active ? 0.22 : 0.10).cgColor
    }

    public override func mouseDown(with event: NSEvent) {
        onFocusRequested?()
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let rename = NSMenuItem(title: "Rename…", action: nil, keyEquivalent: "")
        rename.target = self
        rename.action = #selector(renameClicked)
        menu.addItem(rename)
        menu.addItem(.separator())
        let colorMenu = TabColorMenu.menu(current: color) { [weak self] picked in
            self?.onColor?(picked)
        }
        for item in colorMenu.items {
            colorMenu.removeItem(item)   // reparent into our menu
            menu.addItem(item)
        }
        return menu
    }

    @objc private func renameClicked() { onRename?() }
}
