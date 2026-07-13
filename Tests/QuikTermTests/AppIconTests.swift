import XCTest
import AppKit
@testable import QuikTermCore

final class AppIconTests: XCTestCase {
    private func bitmap(_ image: NSImage, side: Int = 128) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .calibratedRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    func testDockIconRendersInsideMarginAndColorful() {
        let rep = bitmap(AppIcon.dockIcon())
        // Center is opaque, the grid margin corner is transparent.
        XCTAssertGreaterThan(rep.colorAt(x: 64, y: 64)!.alphaComponent, 0.9)
        XCTAssertLessThan(rep.colorAt(x: 2, y: 2)!.alphaComponent, 0.05)
        // Opposite corners of the gradient differ — it's colorful, not flat.
        let a = rep.colorAt(x: 30, y: 30)!
        let b = rep.colorAt(x: 98, y: 98)!
        let distance = abs(a.redComponent - b.redComponent)
            + abs(a.greenComponent - b.greenComponent)
            + abs(a.blueComponent - b.blueComponent)
        XCTAssertGreaterThan(distance, 0.3)
    }

    func testMenuBarIconIsColorfulNonTemplate() {
        let icon = AppIcon.menuBarIcon()
        XCTAssertFalse(icon.isTemplate)
        XCTAssertEqual(icon.size, NSSize(width: 18, height: 18))
        let rep = bitmap(icon, side: 36)
        XCTAssertGreaterThan(rep.colorAt(x: 18, y: 18)!.alphaComponent, 0.9)
    }
}
