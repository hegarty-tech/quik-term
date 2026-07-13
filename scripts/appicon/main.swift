// Renders AppIcon into an .iconset folder (all Dock sizes). Compiled
// together with Sources/QuikTermCore/App/AppIcon.swift by `make icon`,
// which then packs it into Resources/AppIcon.icns via iconutil.
import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: appicon <out.iconset>\n".utf8))
    exit(1)
}
let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func write(points: Int, scale: Int) throws {
    let pixels = points * scale
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .calibratedRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    AppIcon.dockIcon(size: CGFloat(pixels))
        .draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 1 ? "" : "@\(scale)x"
    try rep.representation(using: .png, properties: [:])!
        .write(to: outDir.appendingPathComponent(
            "icon_\(points)x\(points)\(suffix).png"))
}

for points in [16, 32, 128, 256, 512] {
    try write(points: points, scale: 1)
    try write(points: points, scale: 2)
}
