import AppKit

public final class TabBarView: NSView {
    public static let thickness: CGFloat = 30

    public var placement: TabBarPlacement = .bottom {
        didSet { rebuild() }
    }
    public var onSelect: ((Int) -> Void)?
    public var onClose: ((Int) -> Void)?
    public var onNewTab: (() -> Void)?
    public var onSetColor: ((Int, TabColor?) -> Void)?

    private var tabs: [(title: String, active: Bool, color: TabColor?)] = []
    private let stack = NSStackView()
    private var axisConstraints: [NSLayoutConstraint] = []

    public init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.blended(
            withFraction: 0.15, of: .black)?.cgColor
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.spacing = 4
        addSubview(stack)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public func update(tabs: [Tab], activeIndex: Int) {
        self.tabs = tabs.enumerated().map {
            ($0.element.displayTitle, $0.offset == activeIndex, $0.element.color)
        }
        rebuild()
    }

    private func rebuild() {
        NSLayoutConstraint.deactivate(axisConstraints)
        if placement.isHorizontal {
            stack.orientation = .horizontal
            stack.alignment = .centerY
            axisConstraints = [
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            ]
        } else {
            stack.orientation = .vertical
            stack.alignment = .centerX
            axisConstraints = [
                stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
                stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6),
                stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            ]
        }
        NSLayoutConstraint.activate(axisConstraints)

        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        for (i, tab) in tabs.enumerated() {
            let item = TabItemView(
                index: i, title: tab.title, active: tab.active,
                vertical: !placement.isHorizontal, color: tab.color)
            item.onSelect = { [weak self] i in self?.onSelect?(i) }
            item.onClose = { [weak self] i in self?.onClose?(i) }
            item.onColor = { [weak self] i, c in self?.onSetColor?(i, c) }
            stack.addArrangedSubview(item)
        }

        let image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")!
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))!
        let addButton = NSButton(image: image, target: self, action: #selector(addClicked))
        addButton.isBordered = false
        addButton.contentTintColor = .secondaryLabelColor
        stack.addArrangedSubview(addButton)
    }

    @objc private func addClicked() { onNewTab?() }
}

/// A single custom-drawn tab: flat rounded background, label, and an
/// integrated close ×. In vertical bars the label is rotated 90° clockwise
/// so it reads top-to-bottom; the × stays upright at the tab's bottom end.
private final class TabItemView: NSView {
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onColor: ((Int, TabColor?) -> Void)?

    private static let cross: CGFloat = 22       // size across the bar
    private static let maxExtent: CGFloat = 160  // size along the bar
    private static let leadPad: CGFloat = 9      // before the label
    private static let closeZone: CGFloat = 20   // × hit area at the tail end
    private static let font = NSFont.systemFont(ofSize: 11)
    // Never smaller than a 10-character label needs.
    private static let minExtent: CGFloat =
        ceil(measure(String(repeating: "0", count: 10)).width) + leadPad + closeZone

    private let index: Int
    private let active: Bool
    private let vertical: Bool
    private let color: TabColor?
    private let fittedTitle: String
    private let textSize: NSSize
    private let extent: CGFloat

    init(index: Int, title: String, active: Bool, vertical: Bool, color: TabColor?) {
        self.index = index
        self.active = active
        self.vertical = vertical
        self.color = color

        let maxTextWidth = Self.maxExtent - Self.leadPad - Self.closeZone
        var t = title
        var size = Self.measure(t)
        while size.width > maxTextWidth && t.count > 1 {
            t = String(t.dropLast(t.hasSuffix("…") ? 2 : 1)) + "…"
            size = Self.measure(t)
        }
        self.fittedTitle = t
        self.textSize = size
        self.extent = min(Self.maxExtent,
                          max(Self.minExtent, Self.leadPad + size.width + Self.closeZone))
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    private static func measure(_ s: String) -> NSSize {
        (s as NSString).size(withAttributes: [.font: font])
    }

    override var intrinsicContentSize: NSSize {
        vertical ? NSSize(width: Self.cross, height: extent)
                 : NSSize(width: extent, height: Self.cross)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let bg = NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5)
        let fill = color.map { $0.nsColor.withAlphaComponent(active ? 0.55 : 0.25) }
            ?? NSColor.labelColor.withAlphaComponent(active ? 0.18 : 0.05)
        fill.setFill()
        bg.fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: active ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ]
        // Center the label in the space between the lead edge and the × zone.
        let available = extent - Self.leadPad - Self.closeZone
        let labelStart = Self.leadPad + max(0, (available - textSize.width) / 2)

        if vertical {
            NSGraphicsContext.current?.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: bounds.midX - textSize.height / 2,
                                 yBy: bounds.maxY - labelStart)
            transform.rotate(byDegrees: -90)
            transform.concat()
            (fittedTitle as NSString).draw(at: .zero, withAttributes: attrs)
            NSGraphicsContext.current?.restoreGraphicsState()
        } else {
            (fittedTitle as NSString).draw(
                at: NSPoint(x: labelStart, y: (bounds.height - textSize.height) / 2),
                withAttributes: attrs)
        }

        drawCloseIcon()
    }

    private func drawCloseIcon() {
        let center = closeCenter()
        let r: CGFloat = 3.5
        let path = NSBezierPath()
        path.lineWidth = 1.2
        path.lineCapStyle = .round
        path.move(to: NSPoint(x: center.x - r, y: center.y - r))
        path.line(to: NSPoint(x: center.x + r, y: center.y + r))
        path.move(to: NSPoint(x: center.x - r, y: center.y + r))
        path.line(to: NSPoint(x: center.x + r, y: center.y - r))
        NSColor.secondaryLabelColor.setStroke()
        path.stroke()
    }

    private func closeCenter() -> NSPoint {
        vertical
            ? NSPoint(x: bounds.midX, y: bounds.minY + Self.closeZone / 2)
            : NSPoint(x: bounds.maxX - Self.closeZone / 2, y: bounds.midY)
    }

    private func closeRect() -> NSRect {
        let c = closeCenter()
        let half = Self.closeZone / 2
        return NSRect(x: c.x - half, y: c.y - half,
                      width: Self.closeZone, height: Self.closeZone)
    }

    // MARK: Interaction

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            showColorMenu(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if closeRect().contains(point) || event.modifierFlags.contains(.option) {
            onClose?(index)
        } else {
            onSelect?(index)
        }
    }

    // MARK: Color menu

    // Popped explicitly: in a borderless non-activating panel the default
    // menu(for:) path doesn't fire when the app is inactive.
    override func rightMouseDown(with event: NSEvent) {
        showColorMenu(with: event)
    }

    private func showColorMenu(with event: NSEvent) {
        NSMenu.popUpContextMenu(colorMenu(), with: event, for: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? { colorMenu() }

    private func colorMenu() -> NSMenu {
        let menu = NSMenu()
        for c in TabColor.allCases {
            let item = NSMenuItem(title: c.rawValue.capitalized,
                                  action: #selector(colorPicked(_:)), keyEquivalent: "")
            item.target = self
            item.image = Self.swatch(c.nsColor)
            item.representedObject = c.rawValue
            item.state = c == color ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let none = NSMenuItem(title: "No Color",
                              action: #selector(colorPicked(_:)), keyEquivalent: "")
        none.target = self
        none.state = color == nil ? .on : .off
        menu.addItem(none)
        return menu
    }

    @objc private func colorPicked(_ sender: NSMenuItem) {
        onColor?(index, (sender.representedObject as? String).flatMap(TabColor.init(rawValue:)))
    }

    private static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }
}
