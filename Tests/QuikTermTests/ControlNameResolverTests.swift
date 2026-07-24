import QuikTermControl
import XCTest

@testable import QuikTermCore

final class ControlNameResolverTests: XCTestCase {
    private func pane(_ id: String, _ name: String?) -> PaneInfo {
        PaneInfo(id: id, name: name, pwd: nil, busy: false,
                 focused: false, width: 80, height: 24)
    }

    private func tab(_ id: String, _ title: String, _ panes: [PaneInfo]) -> TabInfo {
        TabInfo(id: id, position: 1, title: title, active: false, panes: panes)
    }

    /// build: logs, api • deploy: logs • tab "logs" with an unnamed pane
    private var world: [TabInfo] {
        [
            tab("@1", "build", [pane("%1", "logs"), pane("%2", "api")]),
            tab("@2", "deploy", [pane("%3", "logs")]),
            tab("@3", "logs", [pane("%4", nil)]),
        ]
    }

    private func resolve(_ target: String, _ kind: TargetKind,
                         _ tabs: [TabInfo]) -> Result<ResolvedTarget, ResolveFailure> {
        ControlNameResolver.resolve(target: target, kind: kind, tabs: tabs)
    }

    func testSigilsPassThroughUntouched() {
        XCTAssertEqual(resolve("%9", .pane, []), .success(.pane("%9")))
        XCTAssertEqual(resolve("@9", .either, []), .success(.tab("@9")))
    }

    func testUniqueBareNameResolvesPane() {
        XCTAssertEqual(resolve("api", .pane, world), .success(.pane("%2")))
    }

    func testMatchingIsCaseInsensitiveExact() {
        XCTAssertEqual(resolve("API", .pane, world), .success(.pane("%2")))
        guard case .failure(.notFound) = resolve("ap", .pane, world) else {
            return XCTFail("prefix must not match")
        }
    }

    func testPathFormQualifiesByTab() {
        XCTAssertEqual(resolve("deploy/logs", .pane, world), .success(.pane("%3")))
        XCTAssertEqual(resolve("Build/Logs", .pane, world), .success(.pane("%1")))
    }

    func testFirstSlashSplitsSoPaneNamesMayContainSlash() {
        let tabs = [tab("@1", "t", [pane("%1", "a/b")])]
        XCTAssertEqual(resolve("t/a/b", .pane, tabs), .success(.pane("%1")))
    }

    func testAmbiguousBareNameListsAllCandidates() {
        guard case .failure(.ambiguous(let message, let candidates)) =
            resolve("logs", .pane, world) else {
            return XCTFail("expected ambiguous")
        }
        XCTAssertEqual(message, "\"logs\" is ambiguous — matches:")
        XCTAssertEqual(candidates, [
            CandidateInfo(id: "%1", kind: "pane", tab: "build", name: "logs"),
            CandidateInfo(id: "%3", kind: "pane", tab: "deploy", name: "logs"),
        ])
    }

    func testAmbiguousWithinOneTab() {
        let tabs = [tab("@1", "t", [pane("%1", "x"), pane("%2", "x")])]
        guard case .failure(.ambiguous(_, let candidates)) = resolve("t/x", .pane, tabs) else {
            return XCTFail("expected ambiguous")
        }
        XCTAssertEqual(candidates.map(\.id), ["%1", "%2"])
    }

    func testEitherKindPaneWinsOverTab() {
        // pane "logs" ambiguous among panes → no pane win; make it unique:
        let tabs = [
            tab("@1", "build", [pane("%1", "logs")]),
            tab("@2", "logs", [pane("%2", nil)]),
        ]
        XCTAssertEqual(resolve("logs", .either, tabs), .success(.pane("%1")))
    }

    func testEitherKindPaneWinsEvenOverTwoTabMatches() {
        let tabs = [
            tab("@1", "logs", [pane("%1", "logs")]),
            tab("@2", "logs", [pane("%2", nil)]),
        ]
        XCTAssertEqual(resolve("logs", .either, tabs), .success(.pane("%1")))
    }

    func testEitherKindTwoPanesStillAmbiguousDespiteTab() {
        guard case .failure(.ambiguous(_, let candidates)) =
            resolve("logs", .either, world) else {
            return XCTFail("expected ambiguous")
        }
        XCTAssertEqual(candidates, [
            CandidateInfo(id: "%1", kind: "pane", tab: "build", name: "logs"),
            CandidateInfo(id: "%3", kind: "pane", tab: "deploy", name: "logs"),
            CandidateInfo(id: "@3", kind: "tab", tab: nil, name: "logs"),
        ])
    }

    func testEitherKindFallsBackToUniqueTab() {
        XCTAssertEqual(resolve("build", .either, world), .success(.tab("@1")))
    }

    func testTabKindIgnoresPanesAndPaths() {
        guard case .failure(.notFound) = resolve("api", .tab, world) else {
            return XCTFail("pane names must not match tab kind")
        }
        // A tab titled with "/" is matched literally under .tab kind.
        let tabs = [tab("@1", "web/api", [])]
        XCTAssertEqual(resolve("web/api", .tab, tabs), .success(.tab("@1")))
    }

    func testUnnamedPanesNeverMatch() {
        guard case .failure(.notFound) = resolve("logs/anything", .pane, world) else {
            return XCTFail("unnamed pane must not match")
        }
    }

    func testNotFoundMessagesNameTheKind() {
        XCTAssertEqual(resolve("nope", .pane, world),
                       .failure(.notFound("no pane named \"nope\"")))
        XCTAssertEqual(resolve("nope", .tab, world),
                       .failure(.notFound("no tab titled \"nope\"")))
        XCTAssertEqual(resolve("nope", .either, world),
                       .failure(.notFound("no pane or tab named \"nope\"")))
    }

    func testBadRequests() {
        XCTAssertEqual(resolve("", .pane, world),
                       .failure(.badRequest("empty target")))
        XCTAssertEqual(resolve("build/", .pane, world),
                       .failure(.badRequest("path form needs tab/pane, got \"build/\"")))
        XCTAssertEqual(resolve("/logs", .pane, world),
                       .failure(.badRequest("path form needs tab/pane, got \"/logs\"")))
    }

    func testPathIntoMissingTabIsNotFound() {
        XCTAssertEqual(resolve("nosuch/logs", .pane, world),
                       .failure(.notFound("no tab titled \"nosuch\"")))
        XCTAssertEqual(resolve("build/nope", .pane, world),
                       .failure(.notFound("no pane named \"nope\" in tab \"build\"")))
    }
}
