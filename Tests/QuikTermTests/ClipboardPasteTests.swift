import AppKit
import XCTest
@testable import QuikTermCore

/// Covers the paste/drop content resolution shared by ⌘V and drag-and-drop:
/// text, file URLs, and images-as-paths.
final class ClipboardPasteTests: XCTestCase {

    // MARK: joined — item assembly

    func testPlainTextSingleItem() {
        XCTAssertEqual(
            ClipboardPaste.joined([.init(fileURLPath: nil, imagePath: nil, string: "hi")]),
            "hi")
    }

    func testEmptyReturnsNil() {
        XCTAssertNil(ClipboardPaste.joined([]))
        XCTAssertNil(ClipboardPaste.joined([.init(fileURLPath: nil, imagePath: nil, string: nil)]))
    }

    func testFileURLBecomesShellEscapedPath() {
        XCTAssertEqual(
            ClipboardPaste.joined([.init(fileURLPath: "/tmp/my file.txt", imagePath: nil, string: nil)]),
            "'/tmp/my file.txt'")
    }

    func testImagePathBecomesShellEscapedPath() {
        XCTAssertEqual(
            ClipboardPaste.joined([.init(fileURLPath: nil, imagePath: "/tmp/a b.png", string: nil)]),
            "'/tmp/a b.png'")
    }

    func testResolutionOrderFileBeatsImageBeatsString() {
        XCTAssertEqual(
            ClipboardPaste.joined([.init(fileURLPath: "/f", imagePath: "/i.png", string: "s")]),
            "'/f'")
        XCTAssertEqual(
            ClipboardPaste.joined([.init(fileURLPath: nil, imagePath: "/i.png", string: "s")]),
            "'/i.png'")
    }

    func testMultipleItemsJoinWithSpaces() {
        XCTAssertEqual(
            ClipboardPaste.joined([
                .init(fileURLPath: "/a b", imagePath: nil, string: nil),
                .init(fileURLPath: nil, imagePath: nil, string: "text"),
            ]),
            "'/a b' text")
    }

    func testShellEscapeEscapesEmbeddedSingleQuote() {
        XCTAssertEqual(ClipboardPaste.shellEscape("it's"), "'it'\\''s'")
    }

    // MARK: pngData — normalize clipboard image to PNG

    func testPNGDataPassesPNGThrough() {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        XCTAssertEqual(ClipboardPaste.pngData(png: png, tiff: nil), png)
    }

    func testPNGDataTranscodesTIFF() {
        let tiff = Self.makeTIFF()
        let out = ClipboardPaste.pngData(png: nil, tiff: tiff)
        XCTAssertNotNil(out)
        // PNG 8-byte signature.
        XCTAssertEqual(Array(out!.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }

    func testPNGDataNilWhenNoImage() {
        XCTAssertNil(ClipboardPaste.pngData(png: nil, tiff: nil))
        XCTAssertNil(ClipboardPaste.pngData(png: nil, tiff: Data([0x00, 0x01])))
    }

    // MARK: writeTempPNG — materialize to disk

    func testWriteTempPNGCreatesReadableFile() throws {
        let png = ClipboardPaste.pngData(png: nil, tiff: Self.makeTIFF())!
        let path = try XCTUnwrap(ClipboardPaste.writeTempPNG(png))
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(path.hasSuffix(".png"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), png)
    }

    // MARK: pasteText — end-to-end over a real (test-scoped) pasteboard

    private func makePasteboard() -> NSPasteboard {
        let pb = NSPasteboard(name: NSPasteboard.Name("com.quikterm.test.\(UUID().uuidString)"))
        pb.clearContents()
        return pb
    }

    func testPasteTextReturnsPlainText() {
        let pb = makePasteboard()
        pb.setString("hello world", forType: .string)
        XCTAssertEqual(
            ClipboardPaste.pasteText(from: pb, writeImage: { _ in "/never" }),
            "hello world")
    }

    func testPasteTextMaterializesImageWhenNoText() {
        let pb = makePasteboard()
        pb.setData(Self.makeTIFF(), forType: .tiff)
        var handedBytes: Data?
        let result = ClipboardPaste.pasteText(from: pb, writeImage: { data in
            handedBytes = data
            return "/tmp/pasted.png"
        })
        XCTAssertEqual(result, "'/tmp/pasted.png'")
        // The bytes handed to writeImage are PNG, not the raw TIFF.
        XCTAssertEqual(Array(handedBytes!.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }

    func testPasteTextPrefersTextOverImage() {
        let pb = makePasteboard()
        pb.setString("text wins", forType: .string)
        pb.setData(Self.makeTIFF(), forType: .tiff)
        XCTAssertEqual(
            ClipboardPaste.pasteText(from: pb, writeImage: { _ in "/img.png" }),
            "text wins")
    }

    func testPasteTextNilWhenEmpty() {
        XCTAssertNil(ClipboardPaste.pasteText(from: makePasteboard(), writeImage: { _ in "/x" }))
    }

    // MARK: helpers

    /// A minimal valid TIFF: a 2×2 solid-color bitmap.
    private static func makeTIFF() -> Data {
        let image = NSImage(size: NSSize(width: 2, height: 2))
        image.lockFocus()
        NSColor.red.drawSwatch(in: NSRect(x: 0, y: 0, width: 2, height: 2))
        image.unlockFocus()
        return image.tiffRepresentation!
    }
}

final class ClipboardPasteRemoteHelpersTests: XCTestCase {
    func testLocalPathsPrefersFileURLThenImage() {
        let items = [
            ClipboardPaste.Item(fileURLPath: "/a/report.pdf", imagePath: nil, string: nil),
            ClipboardPaste.Item(fileURLPath: nil, imagePath: "/tmp/p.png", string: nil),
            ClipboardPaste.Item(fileURLPath: nil, imagePath: nil, string: "hello"),
        ]
        XCTAssertEqual(ClipboardPaste.localPaths(items), ["/a/report.pdf", "/tmp/p.png"])
    }

    func testSubstitutingReplacesInOrderAndSkipsText() {
        let items = [
            ClipboardPaste.Item(fileURLPath: "/a/report.pdf", imagePath: nil, string: nil),
            ClipboardPaste.Item(fileURLPath: nil, imagePath: nil, string: "hello"),
            ClipboardPaste.Item(fileURLPath: nil, imagePath: "/tmp/p.png", string: nil),
        ]
        let out = ClipboardPaste.substituting(
            items, remotePaths: ["/tmp/qt/report.pdf", "/tmp/qt/p.png"])
        XCTAssertEqual(ClipboardPaste.joined(out),
                       "'/tmp/qt/report.pdf' hello '/tmp/qt/p.png'")
    }

    func testResolveMatchesPasteTextForImageFallback() {
        // An image-only pasteboard: resolve() must contain exactly the
        // materialized image item, and joined(resolve()) == pasteText().
        let pb = NSPasteboard(name: NSPasteboard.Name("qt-test-resolve"))
        pb.clearContents()
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
            .representation(using: .png, properties: [:])!
        pb.setData(png, forType: .png)

        let items = ClipboardPaste.resolve(from: pb, writeImage: { _ in "/tmp/fake.png" })
        XCTAssertEqual(ClipboardPaste.localPaths(items), ["/tmp/fake.png"])
        XCTAssertEqual(ClipboardPaste.joined(items),
                       ClipboardPaste.pasteText(from: pb, writeImage: { _ in "/tmp/fake.png" }))
    }
}
