import AppKit

/// Programmatic app artwork in the hegarty.tech brand palette: a
/// glass-styled squircle running charcoal into the logo's deep orange
/// and amber, with glass glows and sheen, a white prompt chevron, and
/// a charcoal cursor. Drawn vector-style so any size is sharp; used
/// for the Dock/icns (see `make icon`) and the menu bar (colorful,
/// non-template).
public enum AppIcon {
    /// Full icon for the Dock / app switcher. Content sits inside the
    /// HIG icon-grid margin so it matches other Dock icons.
    public static func dockIcon(size: CGFloat = 1024) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            draw(in: rect, margin: rect.width * 0.098, cornerFraction: 0.2237)
            return true
        }
    }

    /// Small colorful menu bar icon (deliberately not a template image).
    public static func menuBarIcon(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size),
                            flipped: false) { rect in
            draw(in: rect, margin: 0.5, cornerFraction: 0.28)
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func draw(in rect: NSRect, margin: CGFloat,
                             cornerFraction: CGFloat) {
        let square = rect.insetBy(dx: margin, dy: margin)
        let radius = square.width * cornerFraction
        let squircle = NSBezierPath(roundedRect: square,
                                    xRadius: radius, yRadius: radius)

        func at(_ fx: CGFloat, _ fy: CGFloat) -> NSPoint {
            NSPoint(x: square.minX + fx * square.width,
                    y: square.minY + fy * square.height)
        }

        NSGraphicsContext.current?.saveGraphicsState()
        squircle.addClip()

        // Base: hegarty.tech brand — charcoal melting into the logo's
        // deep orange (#EE6633) and amber (#EE9944).
        NSGradient(colorsAndLocations:
            (NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1), 0.0),
            (NSColor(calibratedRed: 0.30, green: 0.16, blue: 0.10, alpha: 1), 0.30),
            (NSColor(calibratedRed: 0.93, green: 0.40, blue: 0.20, alpha: 1), 0.62),
            (NSColor(calibratedRed: 0.93, green: 0.60, blue: 0.27, alpha: 1), 1.0)
        )?.draw(in: square, angle: -60)

        // Glass glows: a faint cool light top left, hot amber from
        // the bottom right.
        NSGradient(colorsAndLocations:
            (NSColor(calibratedWhite: 1, alpha: 0.12), 0.0),
            (NSColor(calibratedWhite: 1, alpha: 0.0), 1.0)
        )?.draw(fromCenter: at(0.28, 0.78), radius: 0,
                toCenter: at(0.28, 0.78), radius: square.width * 0.7,
                options: [])
        NSGradient(colorsAndLocations:
            (NSColor(calibratedRed: 1.0, green: 0.65, blue: 0.25, alpha: 0.50), 0.0),
            (NSColor(calibratedRed: 1.0, green: 0.65, blue: 0.25, alpha: 0.0), 1.0)
        )?.draw(fromCenter: at(0.85, 0.12), radius: 0,
                toCenter: at(0.85, 0.12), radius: square.width * 0.65,
                options: [])

        // Specular sheen across the upper half.
        let sheen = NSBezierPath()
        sheen.move(to: at(0.0, 1.0))
        sheen.line(to: at(1.0, 1.0))
        sheen.line(to: at(1.0, 0.62))
        sheen.curve(to: at(0.0, 0.52),
                    controlPoint1: at(0.65, 0.50),
                    controlPoint2: at(0.30, 0.62))
        sheen.close()
        NSGradient(colorsAndLocations:
            (NSColor(calibratedWhite: 1, alpha: 0.16), 0.0),
            (NSColor(calibratedWhite: 1, alpha: 0.02), 1.0)
        )?.draw(in: sheen, angle: -90)

        // Prompt glyph: "› _" with a soft drop shadow.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = square.width * 0.035
        shadow.shadowOffset = NSSize(width: 0, height: -square.width * 0.02)
        shadow.set()

        let chevron = NSBezierPath()
        chevron.lineWidth = square.width * 0.085
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        chevron.move(to: at(0.27, 0.67))
        chevron.line(to: at(0.47, 0.50))
        chevron.line(to: at(0.27, 0.33))
        NSColor.white.setStroke()
        chevron.stroke()

        let cursorHeight = square.height * 0.075
        let cursor = NSBezierPath(
            roundedRect: NSRect(x: at(0.54, 0).x, y: at(0, 0.30).y,
                                width: square.width * 0.21,
                                height: cursorHeight),
            xRadius: cursorHeight / 2, yRadius: cursorHeight / 2)
        NSColor(calibratedRed: 0.13, green: 0.13, blue: 0.13, alpha: 1).setFill()
        cursor.fill()

        NSGraphicsContext.current?.restoreGraphicsState()

        // Glassy hairline rim.
        let rim = NSBezierPath(
            roundedRect: square.insetBy(dx: rect.width * 0.004,
                                        dy: rect.width * 0.004),
            xRadius: radius, yRadius: radius)
        rim.lineWidth = max(0.5, rect.width * 0.006)
        NSColor(calibratedWhite: 1, alpha: 0.35).setStroke()
        rim.stroke()
    }
}
