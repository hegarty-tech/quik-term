import AppKit

public final class TabBarView: NSView {
    public static let thickness: CGFloat = 30

    public var placement: TabBarPlacement = .bottom {
        didSet { rebuild() }
    }
    public var onSelect: ((Int) -> Void)?
    public var onClose: ((Int) -> Void)?
    public var onNewTab: (() -> Void)?
    public var onTogglePin: (() -> Void)?

    private var tabs: [(title: String, active: Bool)] = []
    private var pinned = false
    private let stack = NSStackView()

    public init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.blended(
            withFraction: 0.15, of: .black)?.cgColor
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 6)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public func update(tabs: [Tab], activeIndex: Int, pinned: Bool) {
        self.tabs = tabs.enumerated().map { ($0.element.title, $0.offset == activeIndex) }
        self.pinned = pinned
        rebuild()
    }

    private func rebuild() {
        stack.orientation = placement.isHorizontal ? .horizontal : .vertical
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        for (i, tab) in tabs.enumerated() {
            let button = NSButton(
                title: truncated(tab.title), target: self, action: #selector(tabClicked(_:)))
            button.tag = i
            button.bezelStyle = .accessoryBarAction
            button.state = tab.active ? .on : .off
            button.font = .systemFont(ofSize: 11)
            stack.addArrangedSubview(button)
        }

        let addButton = NSButton(
            title: "+", target: self, action: #selector(addClicked))
        addButton.bezelStyle = .accessoryBarAction
        stack.addArrangedSubview(addButton)

        let pinButton = NSButton(
            image: NSImage(systemSymbolName: pinned ? "pin.fill" : "pin",
                           accessibilityDescription: "Pin")!,
            target: self, action: #selector(pinClicked))
        pinButton.bezelStyle = .accessoryBarAction
        pinButton.state = pinned ? .on : .off
        stack.addArrangedSubview(pinButton)
    }

    private func truncated(_ s: String) -> String {
        s.count > 24 ? String(s.prefix(23)) + "…" : s
    }

    @objc private func tabClicked(_ sender: NSButton) {
        // Middle-click or option-click closes; plain click selects.
        if NSEvent.modifierFlags.contains(.option) {
            onClose?(sender.tag)
        } else {
            onSelect?(sender.tag)
        }
    }

    @objc private func addClicked() { onNewTab?() }
    @objc private func pinClicked() { onTogglePin?() }
}
