import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// The two places a mirrored tab has to *look* different, because the user
/// could not tell one from a local tab at all.
///
/// **Colour is not available as a signal.** The tab strip can be vertical and
/// ~30pt wide with the label rotated, and per-tab colours already mean
/// whatever the user decided they mean — so the marker is a glyph in the
/// label and a peer prefix on the pane's strip, and neither may disturb the
/// colour or the geometry around it.
///
/// **What these tests can and cannot do.** None of this can be *seen* here:
/// there is no way to assert "reads well at 9pt rotated". What is asserted is
/// everything underneath that — that a mirror carries the mark and a local
/// tab does not, that the mark rides the label (so the rotation carries it
/// for free), that the tab does not change size because of it, and that the
/// pane strip is both composed with the peer and actually *shows* it.
final class RemoteIndicatorTests: XCTestCase {
    private var manager: TabManager!
    private var client: RecordingPeerClient!
    private var host: RemoteTabHost!

    override func setUp() {
        super.setUp()
        manager = TabManager(viewFactory: { _ in
            PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
        })
        _ = manager.newTab(cwd: "/tmp")                  // tab 0: ordinary
        client = RecordingPeerClient()
        host = RemoteTabHost.open(
            in: manager, client: client, peerName: "studio",
            peerTabID: "@1", peerTabTitle: "build",
            makePane: { _ in
                PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
            })                                           // tab 1: mirrored
    }

    override func tearDown() {
        host?.close()
        host = nil
        client = nil
        manager = nil
        super.tearDown()
    }

    private func pushPanes(_ panes: [String], layout: LayoutNode? = nil) {
        host.apply([TabInfo(id: "@1", position: 1, title: "build", active: true,
                            panes: panes.map {
                                PaneInfo(id: $0, name: nil, pwd: "/peer", busy: false,
                                         focused: $0 == panes.first,
                                         width: 80, height: 24)
                            },
                            layout: layout ?? .leaf(pane: panes[0]))])
    }

    /// The bar's own items, in order — the real views `rebuild` made, not a
    /// re-derivation of them.
    private func items(_ placement: TabBarPlacement) -> [TabItemView] {
        let bar = TabBarView()
        bar.placement = placement
        bar.frame = placement.isHorizontal
            ? NSRect(x: 0, y: 0, width: 600, height: TabBarView.thickness)
            : NSRect(x: 0, y: 0, width: TabBarView.thickness, height: 600)
        bar.update(tabs: manager.tabs, activeIndex: 0)
        bar.layoutSubtreeIfNeeded()
        return bar.subviews.first?.subviews.compactMap { $0 as? TabItemView } ?? []
    }

    // MARK: - The tab strip glyph

    func testAMirroredTabsLabelCarriesTheGlyphAndALocalOnesDoesNot() {
        let items = items(.bottom)
        XCTAssertEqual(items.count, 2)
        XCTAssertFalse(items[0].attributedLabel.containsAttachments,
                       "an ordinary tab is unmarked")
        XCTAssertTrue(items[1].attributedLabel.containsAttachments,
                      "a mirrored tab carries the remote glyph")
    }

    /// The mark is a run of the label rather than a separately-placed image,
    /// which is what makes it survive the 90° rotation a vertical bar applies
    /// with no geometry of its own. Asserted for BOTH vertical placements,
    /// because they rotate in opposite directions.
    func testTheGlyphRidesTheLabelInBothVerticalBars() {
        for placement in [TabBarPlacement.left, .right] {
            let items = items(placement)
            XCTAssertEqual(items.count, 2, "\(placement)")
            XCTAssertTrue(items[1].attributedLabel.containsAttachments,
                          "the glyph is inside the rotated label for \(placement)")
            XCTAssertGreaterThan(items[1].textSize.height, 0, "\(placement)")
        }
    }

    /// The glyph costs the tab its own width and not a pixel more — tabs
    /// already size to their titles, so a mirrored one being a glyph longer is
    /// the bar's existing behaviour rather than a new kind of movement.
    func testTheGlyphCostsExactlyItsOwnWidth() throws {
        let mark = try XCTUnwrap(TabItemView.remoteMark(color: .labelColor))
        let marked = TabItemView(index: 0, title: "studio · build", active: true,
                                 placement: .left, color: nil, remote: true)
        let plain = TabItemView(index: 0, title: "studio · build", active: true,
                                placement: .left, color: nil, remote: false)
        XCTAssertEqual(marked.extent - plain.extent, mark.size().width, accuracy: 0.01)
        XCTAssertLessThanOrEqual(marked.extent, TabItemView.maxExtent)
        XCTAssertTrue(marked.attributedLabel.string.contains("build"),
                      "the label is intact, not sacrificed to the glyph")
    }

    /// Past the cap the title truncates further to make room, rather than the
    /// tab growing or the label overrunning the × zone. This is the case that
    /// would shove a vertical bar's other tabs along if it were wrong.
    func testALongMirroredTitleTruncatesInsteadOfGrowingTheTab() throws {
        let mark = try XCTUnwrap(TabItemView.remoteMark(color: .labelColor))
        let long = String(repeating: "deployment", count: 6)
        let marked = TabItemView(index: 0, title: long, active: true,
                                 placement: .left, color: nil, remote: true)
        let plain = TabItemView(index: 0, title: long, active: true,
                                placement: .left, color: nil, remote: false)
        XCTAssertLessThanOrEqual(marked.extent, TabItemView.maxExtent,
                                 "the glyph never pushes a tab past the cap")
        // Truncation is by whole characters, so the two land a character apart
        // rather than exactly equal — but never further apart than the glyph.
        XCTAssertLessThanOrEqual(marked.extent - plain.extent,
                                 mark.size().width + 0.01)
        XCTAssertTrue(marked.attributedLabel.string.contains("…"),
                      "the title truncates for the glyph")
    }

    /// The glyph must not become a second colour signal: the tab background
    /// is already the user's per-tab colour, so the mark is monochrome and
    /// identical whatever the tab is painted.
    func testTheGlyphDoesNotChangeWithTheTabColour() {
        let uncoloured = TabItemView(index: 1, title: "build", active: true,
                                     placement: .left, color: nil, remote: true)
        let coloured = TabItemView(index: 1, title: "build", active: true,
                                   placement: .left, color: .red, remote: true)
        XCTAssertEqual(uncoloured.extent, coloured.extent, accuracy: 0.01)
        XCTAssertEqual(uncoloured.attributedLabel.string,
                       coloured.attributedLabel.string)
    }

    /// The symbol has to exist, or `remoteMark` silently returns nil and
    /// every assertion above about "carries the glyph" would be checking a
    /// mark that never draws on the user's machine either.
    func testTheChosenSymbolResolves() {
        XCTAssertNotNil(NSImage(systemSymbolName: TabItemView.remoteSymbol,
                                accessibilityDescription: nil),
                        "\(TabItemView.remoteSymbol) is not an SF Symbol here")
        XCTAssertNotNil(TabItemView.remoteMark(color: .labelColor))
    }

    // MARK: - The tab strip label drops the peer prefix

    /// The fix under test: the strip already has `remote`'s glyph to say
    /// "this tab is on another machine" (see the tests above), so repeating
    /// "studio · " in the label only costs the one thing that tells two
    /// mirrored tabs apart — the peer's own tab title — on a bar that can be
    /// 30pt wide with the label rotated. `displayTitle` (below) is untouched:
    /// it is what `quikterm list`, notifications, and the palette read, and
    /// none of those has a glyph to lean on instead.
    func testAMirroredTabsStripLabelDropsThePeerPrefix() {
        XCTAssertEqual(manager.tabs[1].tabStripLabel, "build",
                       "the strip label is the peer's tab title, unprefixed")
        XCTAssertEqual(manager.tabs[1].displayTitle, "studio · build",
                       "quikterm list / notifications / the palette keep the full string")

        let rendered = items(.bottom)[1].attributedLabel.string
        XCTAssertTrue(rendered.contains("build"), "the peer's tab title still shows")
        XCTAssertFalse(rendered.contains("studio"),
                       "the peer prefix is gone from the strip now the glyph carries that fact")
    }

    /// Companion to the test above: the room the tab strip does not have,
    /// the pane's title bar does, and this change leaves that strip alone —
    /// see `testAMirroredPanesStripNamesThePeer` for the fuller case.
    func testThePaneTitleBarStillCarriesThePeerNameAfterTheStripDropsIt() throws {
        pushPanes(["%p1"])
        let pane = try XCTUnwrap(manager.tabs[1].panes.first as? PaneContainer)
        XCTAssertEqual(pane.titleBarRenderedTitle(), "studio · Terminal",
                       "the pane strip still names the peer even though the tab strip lost it")
    }

    // MARK: - The pane's title bar

    func testAMirroredPanesStripNamesThePeer() throws {
        pushPanes(["%p1"])
        let pane = try XCTUnwrap(manager.tabs[1].panes.first as? PaneContainer)
        XCTAssertEqual(pane.peerName, "studio",
                       "the host marks the pane it built")
        XCTAssertEqual(pane.titleBarRenderedTitle(), "studio · Terminal",
                       "the strip shows whose machine this pane is")
    }

    /// The peer prefix rides in front of whatever the pane is currently
    /// called, including a title the peer itself pushed.
    func testThePeerPrefixSitsInFrontOfThePeersOwnPaneTitle() throws {
        host.apply([TabInfo(id: "@1", position: 1, title: "build", active: true,
                            panes: [PaneInfo(id: "%p1", name: nil, pwd: "/peer",
                                             busy: false, focused: true,
                                             width: 80, height: 24,
                                             title: "logs", color: nil)],
                            layout: .leaf(pane: "%p1"))])
        let pane = try XCTUnwrap(manager.tabs[1].panes.first as? PaneContainer)
        XCTAssertEqual(pane.titleBarRenderedTitle(), "studio · logs")
    }

    func testALocalPanesStripIsUnchanged() throws {
        let pane = try XCTUnwrap(manager.tabs[0].panes.first as? PaneContainer)
        XCTAssertNil(pane.peerName)
        XCTAssertEqual(pane.titleBarRenderedTitle(), "Terminal",
                       "a local pane's strip gains nothing")
    }

    /// A mirrored tab is very often a single pane, and the strip is otherwise
    /// shown only for a split — which would leave exactly the common case
    /// with no marker inside the tab at all.
    func testAnUnsplitMirroredPaneStillShowsItsStrip() throws {
        pushPanes(["%p1"])
        let pane = try XCTUnwrap(manager.tabs[1].panes.first as? PaneContainer)
        XCTAssertEqual(manager.tabs[1].panes.count, 1, "precondition: unsplit")
        XCTAssertTrue(pane.showsTitleBar)

        let local = try XCTUnwrap(manager.tabs[0].panes.first as? PaneContainer)
        XCTAssertFalse(local.showsTitleBar,
                       "an unsplit local pane still has no strip")
    }

    /// Composition on its own, with no window: the peer is prefixed only when
    /// there is one, and an empty name is not a stray "· ".
    func testTheComposedTitleAddsThePeerOnlyForAMirror() {
        XCTAssertEqual(
            PaneTitleBar.composedTitle(title: "work", peerName: "studio", active: true)
                .string, "studio · work")
        XCTAssertEqual(
            PaneTitleBar.composedTitle(title: "work", peerName: nil, active: true)
                .string, "work")
        XCTAssertEqual(
            PaneTitleBar.composedTitle(title: "work", peerName: "", active: false)
                .string, "work")
    }
}
