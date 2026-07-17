import AppKit

/// The color-swatch context menu shared by tab items and pane title strips.
/// Builds one `NSMenu` of the `TabColor` palette plus a "No Color" clear item,
/// checking the current color and reporting picks (nil = clear) via `onPick`.
public enum TabColorMenu {
    public static func menu(current: TabColor?,
                            onPick: @escaping (TabColor?) -> Void) -> NSMenu {
        let menu = NSMenu()
        let target = Target(onPick: onPick)
        // Retain the target for the menu's lifetime.
        objc_setAssociatedObject(menu, &Target.key, target, .OBJC_ASSOCIATION_RETAIN)
        for c in TabColor.allCases {
            let item = NSMenuItem(title: c.rawValue.capitalized,
                                  action: #selector(Target.pick(_:)), keyEquivalent: "")
            item.target = target
            item.image = swatch(c.nsColor)
            item.representedObject = c.rawValue
            item.state = c == current ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let none = NSMenuItem(title: "No Color",
                              action: #selector(Target.pick(_:)), keyEquivalent: "")
        none.target = target
        none.state = current == nil ? .on : .off
        menu.addItem(none)
        return menu
    }

    public static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }

    private final class Target: NSObject {
        static var key = 0
        let onPick: (TabColor?) -> Void
        init(onPick: @escaping (TabColor?) -> Void) { self.onPick = onPick }
        @objc func pick(_ sender: NSMenuItem) {
            onPick((sender.representedObject as? String).flatMap(TabColor.init(rawValue:)))
        }
    }
}
