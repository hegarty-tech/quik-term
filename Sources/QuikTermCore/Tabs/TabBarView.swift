import AppKit

public final class TabBarView: NSView {
    public static let thickness: CGFloat = 30

    // PanelContentView re-assigns this every layout pass; only a real
    // change may rebuild, or an in-flight tab drag would be destroyed.
    public var placement: TabBarPlacement = .bottom {
        didSet { if placement != oldValue { rebuild() } }
    }
    public var onSelect: ((Int) -> Void)?
    public var onClose: ((Int) -> Void)?
    public var onNewTab: (() -> Void)?
    public var onSetColor: ((Int, TabColor?) -> Void)?
    public var onReorder: ((Int, Int) -> Void)?

    private var tabs: [(title: String, active: Bool, color: TabColor?,
                        attention: Bool, remote: Bool)] = []
    private let stack = NSStackView()
    private var axisConstraints: [NSLayoutConstraint] = []
    private var pressedItem: TabItemView?
    private var pressOriginIndex: Int?
    private var pendingUpdate = false
    private var pressPoint: CGFloat = 0  // pointer along the bar axis at press
    private var grabOffset: CGFloat = 0  // pointer offset within the item
    private var lifted = false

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
        let snapshot = tabs.enumerated().map {
            // `tabStripLabel`, not `displayTitle`: a mirrored tab's full
            // "<peer> · <tab>" belongs to `quikterm list`, notifications, and
            // the palette, which have no glyph to lean on. The strip already
            // carries `isMirrored`'s glyph, so here the peer prefix would
            // only cost the tab's own name — often the whole label on a
            // narrow, rotated vertical bar.
            ($0.element.tabStripLabel, $0.offset == activeIndex,
             $0.element.color, $0.element.needsAttention,
             // The one signal that a tab's panes execute on another machine.
             // Deliberately not derived from the title: the peer's own title
             // is free to contain " · " too, so matching on it would mark
             // local tabs remote as easily as it would strip a real prefix.
             $0.element.isMirrored)
        }
        // Every title/pwd/attention refresh lands here, per prompt under
        // shell integration: an update that changes nothing must not pay
        // the teardown-and-rebuild below. Mid-drag updates keep the existing
        // deferral (`rebuild` parks them behind `pendingUpdate`), and an
        // empty stack means the bar was never built — the "+" button is
        // owed even when the snapshot matches the initial empty state.
        if pressedItem == nil, !stack.arrangedSubviews.isEmpty,
           snapshot.count == self.tabs.count,
           zip(snapshot, self.tabs).allSatisfy({ $0 == $1 }) {
            return
        }
        self.tabs = snapshot
        rebuild()
    }

    private func rebuild() {
        // Rebuilding mid-drag would destroy the item tracking the mouse;
        // defer until the gesture ends.
        if pressedItem != nil {
            pendingUpdate = true
            return
        }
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

        pendingUpdate = false
        for (i, tab) in tabs.enumerated() {
            let item = TabItemView(
                index: i, title: tab.title, active: tab.active,
                placement: placement, color: tab.color,
                attention: tab.attention, remote: tab.remote)
            item.bar = self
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

    // MARK: Tab dragging

    fileprivate func beginPress(_ item: TabItemView, event: NSEvent) {
        pressedItem = item
        pressOriginIndex = item.index
        let point = stack.convert(event.locationInWindow, from: nil)
        pressPoint = placement.isHorizontal ? point.x : point.y
        grabOffset = placement.isHorizontal
            ? point.x - item.frame.minX : point.y - item.frame.minY
        lifted = false
    }

    /// Live-reorders the pressed item within the stack as the cursor
    /// crosses its neighbors' midpoints. The pressed tab visually follows
    /// the cursor; displaced neighbors slide into their new slots.
    fileprivate func dragged(_ item: TabItemView, event: NSEvent) {
        guard pressedItem === item else { return }
        let horizontal = placement.isHorizontal
        let point = stack.convert(event.locationInWindow, from: nil)
        let position = horizontal ? point.x : point.y

        if !lifted {
            guard abs(position - pressPoint) > 3 else { return }
            lifted = true
            item.layer?.zPosition = 100 // ride above the tabs it crosses
            item.alphaValue = 0.85
        }

        let items = stack.arrangedSubviews.compactMap { $0 as? TabItemView }
        guard let current = items.firstIndex(where: { $0 === item }) else { return }
        var target = current
        for (i, other) in items.enumerated() where other !== item {
            if horizontal {
                if i < current, point.x < other.frame.midX { target = min(target, i) }
                if i > current, point.x > other.frame.midX { target = max(target, i) }
            } else {
                // Vertical bars run top-to-bottom in unflipped coordinates.
                if i < current, point.y > other.frame.midY { target = min(target, i) }
                if i > current, point.y < other.frame.midY { target = max(target, i) }
            }
        }
        if target != current {
            // Shift the crossed neighbors instead of the pressed item —
            // pulling the tracked view out of the hierarchy would end its
            // mouse session. Animate them sliding into place.
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                ctx.allowsImplicitAnimation = true
                var slot = current
                let step = target > slot ? 1 : -1
                while slot != target {
                    let neighbor = stack.arrangedSubviews[slot + step]
                    neighbor.removeFromSuperview()
                    stack.insertArrangedSubview(neighbor, at: slot)
                    slot += step
                }
                stack.layoutSubtreeIfNeeded()
            }
        }

        // Pin the pressed tab under the cursor: its stack slot is laid out
        // by constraints, so ride a layer translation on top, clamped to
        // the bar.
        let itemExtent = horizontal ? item.frame.width : item.frame.height
        let stackExtent = horizontal ? stack.bounds.width : stack.bounds.height
        let desired = max(0, min(position - grabOffset, stackExtent - itemExtent))
        let delta = desired - (horizontal ? item.frame.minX : item.frame.minY)
        item.layer?.transform = CATransform3DMakeTranslation(
            horizontal ? delta : 0, horizontal ? 0 : delta, 0)
    }

    fileprivate func endPress(_ item: TabItemView) {
        guard pressedItem === item else { return }
        pressedItem = nil
        item.layer?.transform = CATransform3DIdentity
        item.layer?.zPosition = 0
        item.alphaValue = 1
        lifted = false
        let items = stack.arrangedSubviews.compactMap { $0 as? TabItemView }
        if let origin = pressOriginIndex,
           let final = items.firstIndex(where: { $0 === item }),
           final != origin {
            onReorder?(origin, final) // model reorder triggers the rebuild
        } else if pendingUpdate {
            rebuild()
        }
        pressOriginIndex = nil
    }
}

/// A single custom-drawn tab: flat rounded background, label, and an
/// integrated close ×. In vertical bars the label is rotated 90° clockwise
/// so it reads top-to-bottom; the × stays upright at the tab's bottom end.
final class TabItemView: NSView {
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onColor: ((Int, TabColor?) -> Void)?
    weak var bar: TabBarView?

    static let cross: CGFloat = 22       // size across the bar
    static let maxExtent: CGFloat = 160  // size along the bar
    static let leadPad: CGFloat = 9      // before the label
    static let closeZone: CGFloat = 20   // × hit area at the tail end
    static let font = NSFont.systemFont(ofSize: 11)
    // Never smaller than a 10-character label needs.
    private static let minExtent: CGFloat =
        ceil(measure(String(repeating: "0", count: 10)).width) + leadPad + closeZone

    let index: Int
    private let active: Bool
    private let placement: TabBarPlacement
    private let color: TabColor?
    private let attention: Bool
    let remote: Bool
    private let fittedTitle: String
    let textSize: NSSize
    let extent: CGFloat

    private var vertical: Bool { !placement.isHorizontal }
    // Room reserved at the lead end for the attention dot.
    private var dotPad: CGFloat { attention ? 10 : 0 }

    init(index: Int, title: String, active: Bool,
         placement: TabBarPlacement, color: TabColor?, attention: Bool = false,
         remote: Bool = false) {
        self.index = index
        self.active = active
        self.placement = placement
        self.color = color
        self.attention = attention
        self.remote = remote

        let dotPad: CGFloat = attention ? 10 : 0
        let chordWidth = Self.chord(for: index).map { Self.measure($0).width } ?? 0
        // Measured with a fixed colour: the run's *size* does not depend on
        // it, and the drawn colour has to resolve against the appearance in
        // `draw`, like `attrs` already does.
        let markSize = remote ? (Self.remoteMark(color: .labelColor)?.size() ?? .zero) : .zero
        // Taken out of the title's budget rather than added to the tab, so a
        // mirrored tab is exactly as long as a local one and nothing in the
        // stack shifts when a mirror opens or closes. The title truncates by
        // the glyph's width instead.
        let maxTextWidth = Self.maxExtent - Self.leadPad - dotPad - Self.closeZone
            - chordWidth - markSize.width
        var t = title
        var size = Self.measure(t)
        while size.width > maxTextWidth && t.count > 1 {
            t = String(t.dropLast(t.hasSuffix("…") ? 2 : 1)) + "…"
            size = Self.measure(t)
        }
        self.fittedTitle = t
        // `max` on the height so a glyph that renders a hair taller than the
        // text cannot be clipped by the cross-axis centring below.
        self.textSize = NSSize(width: markSize.width + chordWidth + size.width,
                               height: max(size.height, markSize.height))
        self.extent = min(Self.maxExtent,
                          max(Self.minExtent,
                              Self.leadPad + dotPad + textSize.width + Self.closeZone))
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    private static func measure(_ s: String) -> NSSize {
        (s as NSString).size(withAttributes: [.font: font])
    }

    /// The `cmd+N` that selects this tab, or nil past the ninth — `cmd+0`
    /// is pane zoom, so tab ten has no chord to advertise. Drawn, never
    /// stored: `Tab.displayTitle` feeds `quikterm list`, `TabInfo.title` on
    /// the wire, the palette's current-tab name and the pre-filled name
    /// when saving a tab, and a chord baked in there would surface in all
    /// four.
    static func chord(for index: Int) -> String? {
        index < 9 ? "\u{2318}\(index + 1) " : nil
    }

    /// The SF Symbol marking a tab whose panes execute on a peer QuikTerm.
    ///
    /// **Why this one.** The bar can be 30pt wide with the label rotated 90°,
    /// so the glyph is judged at 9pt in an arbitrary orientation:
    ///
    /// * **Stroke count.** `dot.radiowaves.left.and.right` is a centre dot and
    ///   two arcs a side. Its nearest rival,
    ///   `antenna.radiowaves.left.and.right`, packs a mast and five arcs into
    ///   the same cap height, and at this size those arcs close up into a
    ///   smudge.
    /// * **Symmetry.** It is symmetric about both axes, so it reads the same
    ///   under the +90° a left-hand bar applies and the -90° a right-hand one
    ///   does. `antenna…` points up, and lies on its side in both.
    /// * **It is not `wifi`.** `wifi` is legible this small, but it is the
    ///   system's own mark for *wireless signal strength* — sat beside a
    ///   mirrored tab whose peer is unreachable it would read as a claim that
    ///   the link is fine.
    static let remoteSymbol = "dot.radiowaves.left.and.right"

    /// The glyph as a run of the label, not a subview.
    ///
    /// An `NSTextAttachment` so it rides the same affine transform the
    /// rotated label does and takes part in the same truncation arithmetic —
    /// a separately-positioned image would need its own geometry for each of
    /// the three placements and would be the thing that clipped.
    ///
    /// Monochrome, in the label's own colour: a tab's background is already
    /// the user's per-tab colour and a second coloured mark would compete
    /// with it.
    ///
    /// Nil if the symbol is unavailable, in which case a mirrored tab draws
    /// like a local one rather than showing a placeholder box.
    static func remoteMark(color: NSColor) -> NSAttributedString? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: color))
        guard let image = NSImage(systemSymbolName: remoteSymbol,
                                  accessibilityDescription: "mirrors a peer QuikTerm")?
            .withSymbolConfiguration(configuration) else { return nil }
        let attachment = NSTextAttachment()
        attachment.image = image
        // Sat on the label's own baseline; `descender` is negative.
        attachment.bounds = NSRect(x: 0, y: font.descender,
                                   width: image.size.width, height: image.size.height)
        let mark = NSMutableAttributedString(attachment: attachment)
        mark.append(NSAttributedString(string: " ", attributes: [.font: font]))
        return mark
    }

    /// Exactly what `draw` renders, and the seam a test reads.
    ///
    /// Built here rather than in `init` so the colours resolve against the
    /// current appearance.
    ///
    /// **Order: chord, glyph, title.** The glyph goes *after* the ⌘N so every
    /// tab's chord starts at the same offset — leading with it would indent
    /// only the mirrored tabs' chords and break the column the eye reads down
    /// a vertical bar.
    var attributedLabel: NSAttributedString {
        let foreground = active ? NSColor.labelColor : NSColor.secondaryLabelColor
        let label = NSMutableAttributedString()
        if let chord = Self.chord(for: index) {
            label.append(NSAttributedString(string: chord, attributes: [
                .font: Self.font,
                .foregroundColor: NSColor.tertiaryLabelColor,
            ]))
        }
        if remote, let mark = Self.remoteMark(color: foreground) {
            label.append(mark)
        }
        label.append(NSAttributedString(string: fittedTitle, attributes: [
            .font: Self.font,
            .foregroundColor: foreground,
        ]))
        return label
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

        let label = attributedLabel
        // Center the label between the lead edge (plus attention dot)
        // and the × zone.
        let available = extent - Self.leadPad - dotPad - Self.closeZone
        let labelStart = Self.leadPad + dotPad
            + max(0, (available - textSize.width) / 2)

        if vertical {
            NSGraphicsContext.current?.saveGraphicsState()
            let transform = NSAffineTransform()
            if placement == .left {
                // Bar left of the terminal: rotate counterclockwise so the
                // letters' bottoms face the terminal (text reads bottom-up).
                transform.translateX(by: bounds.midX + textSize.height / 2,
                                     yBy: bounds.maxY - labelStart - textSize.width)
                transform.rotate(byDegrees: 90)
            } else {
                // Bar right of the terminal: clockwise, bottoms face left.
                transform.translateX(by: bounds.midX - textSize.height / 2,
                                     yBy: bounds.maxY - labelStart)
                transform.rotate(byDegrees: -90)
            }
            transform.concat()
            label.draw(at: .zero)
            NSGraphicsContext.current?.restoreGraphicsState()
        } else {
            label.draw(at: NSPoint(x: labelStart,
                                   y: (bounds.height - textSize.height) / 2))
        }

        drawCloseIcon()
        if attention { drawAttentionDot() }
    }

    /// Orange dot at the tab's lead end: an AI CLI here is waiting.
    private func drawAttentionDot() {
        let center = vertical
            ? NSPoint(x: bounds.midX, y: bounds.maxY - Self.leadPad)
            : NSPoint(x: bounds.minX + Self.leadPad, y: bounds.midY)
        let r: CGFloat = 3
        NSColor.systemOrange.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r,
                                    width: r * 2, height: r * 2)).fill()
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
            // Register the press before selecting: selection rebuilds the
            // bar, which must be deferred while a drag may follow.
            bar?.beginPress(self, event: event)
            onSelect?(index)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        bar?.dragged(self, event: event)
    }

    override func mouseUp(with event: NSEvent) {
        bar?.endPress(self)
    }

    // MARK: Color menu

    // Popped explicitly: in a borderless non-activating panel the default
    // menu(for:) path doesn't fire when the app is inactive.
    override func rightMouseDown(with event: NSEvent) {
        showColorMenu(with: event)
    }

    private func showColorMenu(with event: NSEvent) {
        NSMenu.popUpContextMenu(TabColorMenu.menu(current: color) { [weak self] picked in
            guard let self else { return }
            self.onColor?(self.index, picked)
        }, with: event, for: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        TabColorMenu.menu(current: color) { [weak self] picked in
            guard let self else { return }
            self.onColor?(self.index, picked)
        }
    }
}
