import XCTest
import QuikTermControl
@testable import QuikTermCore

final class RemoteTabMirrorTests: XCTestCase {
    private func state(_ ids: [String], layout: LayoutNode? = nil,
                       styles: [String: PaneStyle] = [:],
                       tabTitle: String? = nil,
                       tabColor: String? = nil) -> MirrorState {
        MirrorState(paneIDs: Set(ids), layout: layout, paneStyles: styles,
                    tabTitle: tabTitle, tabColor: tabColor)
    }

    func testIdenticalStatesPlanNothing() {
        let s = state(["%1"], layout: .leaf(pane: "%1"))
        XCTAssertTrue(RemoteTabMirror.plan(current: s, desired: s).isEmpty)
    }

    func testANewPeerPaneIsCreatedBeforeTheReshape() {
        let current = state(["%1"], layout: .leaf(pane: "%1"))
        let desired = state(["%1", "%2"],
                            layout: .split(sideBySide: true, ratio: 0.5,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%2")))
        let ops = RemoteTabMirror.plan(current: current, desired: desired)
        guard let createIndex = ops.firstIndex(of: .createPane("%2")),
              let reshapeIndex = ops.firstIndex(where: {
                  if case .reshape = $0 { return true } else { return false } })
        else { return XCTFail("expected a create and a reshape, got \(ops)") }
        XCTAssertLessThan(createIndex, reshapeIndex,
                          "a pane must exist before the tree referencing it is built")
    }

    /// Removal must follow the reshape: tearing a pane down while the old
    /// tree still references it would orphan the view.
    func testAVanishedPaneIsRemovedAfterTheReshape() {
        let current = state(["%1", "%2"],
                            layout: .split(sideBySide: true, ratio: 0.5,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%2")))
        let desired = state(["%1"], layout: .leaf(pane: "%1"))
        let ops = RemoteTabMirror.plan(current: current, desired: desired)
        guard let removeIndex = ops.firstIndex(of: .removePane("%2")),
              let reshapeIndex = ops.firstIndex(where: {
                  if case .reshape = $0 { return true } else { return false } })
        else { return XCTFail("expected a remove and a reshape, got \(ops)") }
        XCTAssertLessThan(reshapeIndex, removeIndex)
    }

    func testARatioChangeAlonePlansOnlyAReshape() {
        let current = state(["%1", "%2"],
                            layout: .split(sideBySide: true, ratio: 0.5,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%2")))
        let desired = state(["%1", "%2"],
                            layout: .split(sideBySide: true, ratio: 0.7,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%2")))
        XCTAssertEqual(RemoteTabMirror.plan(current: current, desired: desired),
                       [.reshape(desired.layout!)])
    }

    func testAPaneTitleChangePlansARetitle() {
        let current = state(["%1"], layout: .leaf(pane: "%1"),
                            styles: ["%1": PaneStyle(title: "old", color: nil)])
        let desired = state(["%1"], layout: .leaf(pane: "%1"),
                            styles: ["%1": PaneStyle(title: "new", color: "teal")])
        XCTAssertEqual(RemoteTabMirror.plan(current: current, desired: desired),
                       [.retitlePane(id: "%1", title: "new", color: "teal")])
    }

    func testATabTitleOrColourChangePlansARetitleTab() {
        let current = state(["%1"], layout: .leaf(pane: "%1"), tabTitle: "a")
        let desired = state(["%1"], layout: .leaf(pane: "%1"),
                            tabTitle: "b", tabColor: "red")
        XCTAssertEqual(RemoteTabMirror.plan(current: current, desired: desired),
                       [.retitleTab(title: "b", color: "red")])
    }

    /// A new pane must not also generate a retitle — its style is applied
    /// when it is built, and a duplicate would make the plan's length depend
    /// on ordering rather than on what actually changed.
    func testANewPaneDoesNotAlsoPlanARetitle() {
        let current = state(["%1"], layout: .leaf(pane: "%1"))
        let desired = state(["%1", "%2"],
                            layout: .split(sideBySide: false, ratio: 0.5,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%2")),
                            styles: ["%2": PaneStyle(title: "new", color: nil)])
        let ops = RemoteTabMirror.plan(current: current, desired: desired)
        XCTAssertFalse(ops.contains { if case .retitlePane(let id, _, _) = $0 {
            return id == "%2" } else { return false } })
    }

    func testMirrorStateReadsATabInfo() {
        let tab = TabInfo(
            id: "@1", position: 1, title: "build", active: true,
            panes: [PaneInfo(id: "%1", name: nil, pwd: nil, busy: false,
                             focused: true, width: 80, height: 24,
                             title: "src", color: "blue")],
            color: "red", layout: .leaf(pane: "%1"))
        let s = MirrorState(tab: tab)
        XCTAssertEqual(s.paneIDs, ["%1"])
        XCTAssertEqual(s.layout, .leaf(pane: "%1"))
        XCTAssertEqual(s.paneStyles["%1"], PaneStyle(title: "src", color: "blue"))
        XCTAssertEqual(s.tabTitle, "build")
        XCTAssertEqual(s.tabColor, "red")
    }

    /// A tab with no layout is a single unsplit pane; the mirror must not
    /// need a special case for it downstream.
    func testATabWithoutALayoutBecomesASingleLeaf() {
        let tab = TabInfo(id: "@1", position: 1, title: "t", active: true,
                          panes: [PaneInfo(id: "%9", name: nil, pwd: nil,
                                           busy: false, focused: true,
                                           width: 80, height: 24)])
        XCTAssertEqual(MirrorState(tab: tab).layout, .leaf(pane: "%9"))
    }

    // MARK: - Ordering rules, pinned by index rather than mere presence

    /// Two creates and two ratio-changing reshapes in one plan: every create
    /// must precede every reshape, not just "a" create before "a" reshape.
    func testAllCreatesPrecedeAllReshapesWhenMultipleAreEmitted() {
        let current = state(["%1"], layout: .leaf(pane: "%1"))
        let desired = state(["%1", "%2", "%3"],
                            layout: .split(sideBySide: true, ratio: 0.5,
                                           first: .leaf(pane: "%1"),
                                           second: .split(sideBySide: false, ratio: 0.3,
                                                          first: .leaf(pane: "%2"),
                                                          second: .leaf(pane: "%3"))))
        let ops = RemoteTabMirror.plan(current: current, desired: desired)
        let createIndices = ops.indices.filter {
            if case .createPane = ops[$0] { return true } else { return false } }
        let reshapeIndices = ops.indices.filter {
            if case .reshape = ops[$0] { return true } else { return false } }
        XCTAssertEqual(createIndices.count, 2)
        XCTAssertEqual(reshapeIndices.count, 1)
        guard let lastCreate = createIndices.max(), let reshape = reshapeIndices.first
        else { return XCTFail("expected creates and a reshape") }
        XCTAssertLessThan(lastCreate, reshape)
    }

    /// Retitles must land after every structural change (creates, reshape,
    /// removes), not merely after the reshape.
    func testRetitleFollowsCreateReshapeAndRemoveWhenAllOccurTogether() {
        let current = state(["%1", "%2"],
                            layout: .split(sideBySide: true, ratio: 0.5,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%2")),
                            styles: ["%1": PaneStyle(title: "old", color: nil)])
        let desired = state(["%1", "%3"],
                            layout: .split(sideBySide: true, ratio: 0.5,
                                           first: .leaf(pane: "%1"),
                                           second: .leaf(pane: "%3")),
                            styles: ["%1": PaneStyle(title: "new", color: nil)])
        let ops = RemoteTabMirror.plan(current: current, desired: desired)
        guard let createIndex = ops.firstIndex(of: .createPane("%3")),
              let reshapeIndex = ops.firstIndex(where: {
                  if case .reshape = $0 { return true } else { return false } }),
              let removeIndex = ops.firstIndex(of: .removePane("%2")),
              let retitleIndex = ops.firstIndex(of: .retitlePane(id: "%1", title: "new", color: nil))
        else { return XCTFail("expected create, reshape, remove and retitle, got \(ops)") }
        XCTAssertLessThan(createIndex, reshapeIndex)
        XCTAssertLessThan(reshapeIndex, removeIndex)
        XCTAssertLessThan(removeIndex, retitleIndex)
    }

    /// `MirrorState.paneIDs` is a `Set`; if emission ever iterates it
    /// directly instead of sorting first, repeated runs over the same input
    /// can disagree on op order. Running the plan many times pins that the
    /// output is stable, so a future change to iterate the set unsorted
    /// would make this test flake rather than pass quietly.
    func testPlanIsDeterministicAcrossManyRunsWithMultiplePanes() {
        let current = state(["%1"], layout: .leaf(pane: "%1"))
        let desired = state(["%1", "%2", "%3", "%4", "%5"],
                            layout: .split(sideBySide: true, ratio: 0.5,
                                           first: .split(sideBySide: false, ratio: 0.4,
                                                         first: .leaf(pane: "%1"),
                                                         second: .leaf(pane: "%2")),
                                           second: .split(sideBySide: false, ratio: 0.6,
                                                          first: .split(sideBySide: true, ratio: 0.5,
                                                                        first: .leaf(pane: "%3"),
                                                                        second: .leaf(pane: "%4")),
                                                          second: .leaf(pane: "%5"))),
                            styles: [
                                "%2": PaneStyle(title: "b", color: nil),
                                "%3": PaneStyle(title: "c", color: "red"),
                                "%4": PaneStyle(title: "d", color: nil),
                                "%5": PaneStyle(title: "e", color: "blue"),
                            ])
        let first = RemoteTabMirror.plan(current: current, desired: desired)
        for _ in 0..<50 {
            XCTAssertEqual(RemoteTabMirror.plan(current: current, desired: desired), first)
        }
    }
}
