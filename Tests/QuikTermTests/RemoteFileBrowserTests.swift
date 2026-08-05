import AppKit
import XCTest
import QuikTermControl
@testable import QuikTermCore

/// The file browser on a MIRRORED tab: the peer's filesystem, the peer's
/// paths, the peer's cwd.
///
/// **Why there are three suites and not one.** This feature has shipped a
/// guarded path whose twin was never built six times, and a harness that
/// could not model production three times. So the browser's own decisions are
/// driven against a source that behaves like a socket (it answers *later*, or
/// not at all); the mirror's half is driven against a recording client and
/// asserted at the bytes; and the join between them — the peer's answer
/// finding the mirror that asked — is driven through the real
/// `PeerConnections` with the real hop to main, because that routing did not
/// exist before this change and nothing else would have noticed.

// MARK: - The view

/// A peer that answers when the test says so, never on the calling stack.
///
/// That is the whole point of it: a `listPeerDirectory` that completed inline
/// would make every "what is on screen while we wait" assertion below
/// vacuous, and a socket cannot answer inline.
private final class ScriptedPeerFs: RemoteDirectorySource {
    let peerName = "studio"
    private(set) var asked: [String?] = []
    private var pending: [(PeerListingResult) -> Void] = []
    private(set) var cds: [String] = []
    /// Set to make `changePeerDirectory` refuse, as a mirror with no live
    /// connection (or no attached pane) does.
    var cdRefusal: String?

    func listPeerDirectory(path: String?,
                           completion: @escaping (PeerListingResult) -> Void) {
        asked.append(path)
        pending.append(completion)
    }

    func changePeerDirectory(to path: String) -> String? {
        cds.append(path)
        return cdRefusal
    }

    var outstanding: Int { pending.count }

    /// Answers the oldest unanswered request — wire order.
    func answer(_ result: PeerListingResult, file: StaticString = #filePath,
                line: UInt = #line) {
        guard !pending.isEmpty else {
            return XCTFail("nothing asked the peer anything", file: file, line: line)
        }
        pending.removeFirst()(result)
    }

    // MARK: - Fetching (fs-read)

    private(set) var fetched: [String] = []
    private(set) var cancels = 0
    private var fetchProgress: ((PeerFetchProgress) -> Void)?
    private var fetchDone: ((PeerFetchResult) -> Void)?

    /// A fetch that has been asked for and not yet ended — which is exactly
    /// what a socket's would be at this point.
    var fetchInFlight: Bool { fetchDone != nil }

    func fetchPeerFile(path: String,
                       progress: @escaping (PeerFetchProgress) -> Void,
                       completion: @escaping (PeerFetchResult) -> Void) {
        fetched.append(path)
        fetchProgress = progress
        fetchDone = completion
    }

    func cancelPeerFileFetch() {
        cancels += 1
        guard let done = fetchDone else { return }
        fetchProgress = nil
        fetchDone = nil
        // Synchronously, like the real host: `PeerFileFetch.cancel` calls its
        // completion on the calling stack.
        done(.cancelled)
    }

    func report(_ progress: PeerFetchProgress) { fetchProgress?(progress) }

    func finishFetch(_ result: PeerFetchResult, file: StaticString = #filePath,
                     line: UInt = #line) {
        guard let done = fetchDone else {
            return XCTFail("nothing asked the peer for a file", file: file, line: line)
        }
        fetchProgress = nil
        fetchDone = nil
        done(result)
    }

    static func listing(_ path: String, parent: String?,
                        _ entries: [FsEntry]) -> PeerListingResult {
        .listing(FsListing(path: path, parent: parent, entries: entries))
    }
}

final class RemoteFileBrowserViewTests: XCTestCase {
    private var browser: FileBrowserView!
    private var peer: ScriptedPeerFs!
    private var openedLocally: [URL] = []
    private var openedFetched: [URL] = []
    private var cdLocally: [URL] = []

    override func setUp() {
        super.setUp()
        browser = FileBrowserView()
        browser.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        browser.onOpenFile = { [weak self] in self?.openedLocally.append($0) }
        browser.onOpenFetchedFile = { [weak self] in self?.openedFetched.append($0) }
        browser.onChangeDirectory = { [weak self] in self?.cdLocally.append($0) }
        peer = ScriptedPeerFs()
        openedLocally = []
        openedFetched = []
        cdLocally = []
    }

    override func tearDown() {
        browser = nil
        peer = nil
        super.tearDown()
    }

    private func names() -> [String] {
        (0..<browser.outline.numberOfRows).compactMap {
            (browser.outline.item(atRow: $0) as? FileBrowserView.FileNode)?
                .url.lastPathComponent
        }
    }

    private func srcListing() -> PeerListingResult {
        ScriptedPeerFs.listing("/peer/src", parent: "/peer", [
            FsEntry(name: "zeta.txt", dir: false),
            FsEntry(name: "b_dir", dir: true),
            FsEntry(name: "Alpha.md", dir: false),
            FsEntry(name: "a_dir", dir: true),
        ])
    }

    /// The whole point of the feature: the rows are the peer's, and nothing
    /// about this Mac's filesystem was consulted to get them.
    func testTheRowsComeFromThePeerAndTheWaitIsVisible() {
        browser.present(remote: peer, path: "/peer/src")

        XCTAssertEqual(peer.asked, ["/peer/src"],
                       "the peer is asked for the path the mirrored pane is in")
        XCTAssertTrue(browser.isActive)
        XCTAssertEqual(browser.outline.numberOfRows, 0, "nothing is known yet")
        XCTAssertFalse(browser.statusLabel.isHidden,
                       "and the browser says it is waiting rather than looking empty")
        XCTAssertNil(browser.rootURL,
                     "a peer's path is never a local root — see FileBrowserView.remotePath")

        peer.answer(srcListing())

        XCTAssertEqual(names(), ["a_dir", "b_dir", "Alpha.md", "zeta.txt"],
                       "directories first, then case-insensitive by name")
        XCTAssertEqual(browser.remotePath, "/peer/src")
        XCTAssertNil(browser.rootURL)
        XCTAssertTrue(browser.statusLabel.isHidden, "and stops saying it is waiting")
    }

    /// The row deliberately names a directory that **exists on this Mac**, so
    /// "no children" is a real answer rather than an accident of the path
    /// being absent: a view that fell back to `FileManager` here would find
    /// the file below and say 1.
    func testARemoteDirectoryIsNeverExpandedFromThisMacsDisk() throws {
        let real = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-fb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try Data().write(to: real.appendingPathComponent("local-only.txt"))
        defer { try? FileManager.default.removeItem(at: real) }

        browser.present(remote: peer, path: real.deletingLastPathComponent().path)
        peer.answer(ScriptedPeerFs.listing(
            real.deletingLastPathComponent().path, parent: "/",
            [FsEntry(name: real.lastPathComponent, dir: true)]))
        let dir = try XCTUnwrap(browser.outline.item(atRow: 0))

        XCTAssertFalse(browser.outlineView(browser.outline, isItemExpandable: dir),
                       "one round trip per directory, not one per row")
        XCTAssertEqual(browser.outlineView(browser.outline, numberOfChildrenOfItem: dir), 0,
                       "a peer's path must never be listed off this Mac's disk")
    }

    /// ↩ on a directory is the same act as locally — performed by the peer.
    func testEnterOnADirectoryCdsThePeerAndNeverThisMac() {
        browser.present(remote: peer, path: "/peer/src")
        peer.answer(srcListing())

        browser.activateSelection()

        XCTAssertEqual(peer.cds, ["/peer/src/a_dir"])
        XCTAssertTrue(cdLocally.isEmpty, "no local shell may be cd'd to a peer's path")
        XCTAssertFalse(browser.isActive, "and the browser closes, as it does locally")
    }

    /// ↩ on a peer's file fetches it. The ruling that survives from before:
    /// the peer's *path* still never reaches this Mac's opener — only the
    /// local copy that comes back does.
    func testEnterOnAFileFetchesItAndOpensOnlyTheLocalCopy() throws {
        browser.present(remote: peer, path: "/peer/src")
        peer.answer(srcListing())
        browser.outline.selectRowIndexes([2], byExtendingSelection: false) // Alpha.md

        browser.activateSelection()

        XCTAssertEqual(peer.fetched, ["/peer/src/Alpha.md"])
        XCTAssertTrue(openedLocally.isEmpty,
                      "this Mac's opener must never be handed a peer's path")
        XCTAssertTrue(browser.isActive, "the overlay stays up while it transfers")
        XCTAssertFalse(browser.statusLabel.isHidden)
        XCTAssertTrue(browser.statusLabel.stringValue.contains("Alpha.md"))
        XCTAssertTrue(browser.statusLabel.stringValue.contains("studio"),
                      "and names the machine the bytes are coming from")

        peer.report(PeerFetchProgress(received: 512 << 10, total: 1 << 20))
        XCTAssertTrue(browser.statusLabel.stringValue.contains("50%"),
                      "the user can see it moving")

        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("Alpha.md")
        peer.finishFetch(.file(copy))

        XCTAssertEqual(openedFetched, [copy],
                       "the LOCAL copy is what the opener is given")
        XCTAssertTrue(openedLocally.isEmpty,
                      "and never through the callback that carries browsed paths")
        XCTAssertFalse(browser.isActive, "the browser closes, as it does locally")
    }

    /// A fetch that fails leaves the browser open with the peer's reason on
    /// it, and opens nothing at all.
    func testAFailedFetchIsShownAndNothingIsOpened() {
        browser.present(remote: peer, path: "/peer/src")
        peer.answer(srcListing())
        browser.outline.selectRowIndexes([2], byExtendingSelection: false)
        browser.activateSelection()

        peer.finishFetch(.failed("permission denied: /peer/src/Alpha.md"))

        XCTAssertTrue(openedFetched.isEmpty)
        XCTAssertTrue(openedLocally.isEmpty)
        XCTAssertTrue(browser.isActive, "a failure that closed would look like success")
        XCTAssertTrue(browser.statusLabel.stringValue.contains("permission denied"))
    }

    /// esc during a transfer stops the transfer and keeps the browser — the
    /// user's way out of a fetch they did not mean to start.
    func testEscapeDuringAFetchCancelsItAndKeepsTheBrowser() {
        browser.present(remote: peer, path: "/peer/src")
        peer.answer(srcListing())
        browser.outline.selectRowIndexes([2], byExtendingSelection: false)
        browser.activateSelection()

        browser.cancelOrDismiss()

        XCTAssertEqual(peer.cancels, 1, "the peer is told to stop reading")
        XCTAssertFalse(peer.fetchInFlight)
        XCTAssertTrue(browser.isActive, "esc cancels the fetch, it does not close")
        XCTAssertEqual(browser.statusLabel.stringValue, "Cancelled.")
        XCTAssertTrue(openedFetched.isEmpty)

        browser.cancelOrDismiss()
        XCTAssertFalse(browser.isActive, "with nothing running, esc closes as before")
    }

    /// Closing the overlay any other way must not leave a transfer running
    /// behind it, filling a temp file for a window that is gone.
    func testDismissingTheBrowserCancelsAFetchInFlight() {
        browser.present(remote: peer, path: "/peer/src")
        peer.answer(srcListing())
        browser.outline.selectRowIndexes([2], byExtendingSelection: false)
        browser.activateSelection()

        browser.dismiss()

        XCTAssertEqual(peer.cancels, 1)
        XCTAssertFalse(peer.fetchInFlight)
        XCTAssertFalse(browser.isActive)
    }

    /// A local browse started over the top of a fetch cancels it too: the
    /// source it would have been cancelled through is about to be released.
    func testALocalBrowseOverAFetchCancelsIt() {
        browser.present(remote: peer, path: "/peer/src")
        peer.answer(srcListing())
        browser.outline.selectRowIndexes([2], byExtendingSelection: false)
        browser.activateSelection()

        browser.present(root: FileManager.default.temporaryDirectory)

        XCTAssertEqual(peer.cancels, 1)
        XCTAssertFalse(peer.fetchInFlight)
    }

    func testARefusedCdIsShownAndTheBrowserStaysOpen() {
        browser.present(remote: peer, path: "/peer/src")
        peer.answer(srcListing())
        peer.cdRefusal = "reconnecting to studio… (retrying in 4s)"

        browser.activateSelection()

        XCTAssertTrue(browser.isActive)
        XCTAssertEqual(browser.statusLabel.stringValue,
                       "reconnecting to studio… (retrying in 4s)")
    }

    /// Slow, down, or refused all arrive here: one sentence, and a browser
    /// that is still usable.
    func testAFailedListingIsShownRatherThanAnEmptyDirectory() {
        browser.present(remote: peer, path: "/peer/src")

        peer.answer(.failed("studio did not answer in 5s"))

        XCTAssertEqual(browser.statusLabel.stringValue, "studio did not answer in 5s")
        XCTAssertFalse(browser.statusLabel.isHidden)
        XCTAssertEqual(browser.outline.numberOfRows, 0)
        XCTAssertTrue(browser.isActive)
    }

    /// → enters a directory instead of `cd`-ing to it, through the real key
    /// path — the browser's own outline view, by key code.
    func testRightArrowEntersADirectoryAndLeftGoesBackUp() {
        browser.present(remote: peer, path: "/peer/src")
        peer.answer(srcListing())

        browser.outline.keyDown(with: arrow(124))

        XCTAssertEqual(peer.asked, ["/peer/src", "/peer/src/a_dir"])
        XCTAssertTrue(peer.cds.isEmpty, "entering a directory does not cd the pane")
        peer.answer(ScriptedPeerFs.listing("/peer/src/a_dir", parent: "/peer/src", []))
        XCTAssertEqual(browser.remotePath, "/peer/src/a_dir")

        browser.outline.keyDown(with: arrow(123))

        XCTAssertEqual(peer.asked.last, "/peer/src", "← is the parent the PEER gave us")
    }

    func testCommandUpAsksThePeerForTheParent() {
        browser.present(remote: peer, path: "/peer/src")
        peer.answer(srcListing())

        browser.goUp()

        XCTAssertEqual(peer.asked, ["/peer/src", "/peer"])
    }

    /// At the peer's root there is no parent, and nothing is asked.
    func testCommandUpAtThePeersRootAsksNothing() {
        browser.present(remote: peer, path: "/")
        peer.answer(ScriptedPeerFs.listing("/", parent: nil, []))

        browser.goUp()

        XCTAssertEqual(peer.asked, ["/"])
    }

    /// Two answers in flight, the older one landing last. Held-down ⌘↑ makes
    /// this ordinary, and drawing the stale one would silently teleport the
    /// user to a directory they had already left.
    func testAnAnswerToASupersededRequestNeverDraws() {
        browser.present(remote: peer, path: "/peer/src")
        peer.answer(srcListing())
        browser.outline.keyDown(with: arrow(124))   // request 2: /peer/src/a_dir
        browser.goUp()                              // request 3: /peer

        peer.answer(ScriptedPeerFs.listing("/peer/src/a_dir", parent: "/peer/src",
                                           [FsEntry(name: "stale", dir: false)]))

        XCTAssertEqual(browser.remotePath, "/peer/src", "the stale answer is dropped")
        XCTAssertFalse(names().contains("stale"))

        peer.answer(ScriptedPeerFs.listing("/peer", parent: "/",
                                           [FsEntry(name: "fresh", dir: false)]))

        XCTAssertEqual(browser.remotePath, "/peer")
        XCTAssertEqual(names(), ["fresh"])
    }

    func testAnAnswerArrivingAfterTheBrowserClosedNeverDraws() {
        browser.present(remote: peer, path: "/peer/src")
        browser.dismiss()

        peer.answer(srcListing())

        XCTAssertFalse(browser.isActive)
        XCTAssertEqual(browser.outline.numberOfRows, 0)
        XCTAssertNil(browser.remotePath)
    }

    /// The mode has to be *left*, not merely entered: the next local browse
    /// must walk this Mac's tree, and ⌘↑ is where a leftover peer listing
    /// would show up.
    func testALocalBrowseAfterARemoteOneForgetsThePeerEntirely() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-fb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("local_dir"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        browser.present(remote: peer, path: "/peer/src")
        peer.answer(srcListing())
        browser.present(root: root.appendingPathComponent("local_dir"))

        XCTAssertFalse(browser.isRemote)
        XCTAssertNil(browser.remotePath)
        XCTAssertEqual(browser.rootURL?.lastPathComponent, "local_dir")

        browser.goUp()

        XCTAssertEqual(browser.rootURL?.path, root.path, "the LOCAL parent")
        XCTAssertEqual(peer.asked, ["/peer/src"], "and the peer was not asked again")
    }

    /// The local browse keeps both arrows: → still expands in place, which is
    /// the outline view's own behaviour and must not be swallowed.
    func testALocalBrowseLeavesTheArrowKeysToTheOutlineView() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-fb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        browser.present(root: root)

        XCTAssertEqual(browser.outline.onRight?(), false)
        XCTAssertEqual(browser.outline.onLeft?(), false)

        browser.present(remote: peer, path: "/peer/src")

        XCTAssertEqual(browser.outline.onRight?(), true)
        XCTAssertEqual(browser.outline.onLeft?(), true)
    }

    private func arrow(_ keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                         timestamp: 0, windowNumber: 0, context: nil,
                         characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}",
                         isARepeat: false, keyCode: keyCode)!
    }
}

// MARK: - The mirror's half, at the bytes

/// `RemoteTabHost` as the browser's source: what goes on the wire, what comes
/// back, and every way the peer can fail to answer.
final class MirroredFileBrowsingTests: XCTestCase {
    private var delegate: AppDelegate!
    private var client: RecordingPeerClient!
    private var host: RemoteTabHost!
    private var base: URL!

    override func setUp() {
        super.setUp()
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        delegate = AppDelegate()
        delegate.tabManager = TabManager(viewFactory: { _ in
            PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
        })
        delegate.contentView = PanelContentView(tabBar: TabBarView())
        delegate.panelController = PanelController(config: .default, thickness: (450, 650))
        delegate.sessionStore = SessionStore(url: base.appendingPathComponent("session.json"))
        delegate.savedTabStore = SavedTabStore(
            url: base.appendingPathComponent("saved-tabs.json"))
        BrowserTabWiringTests.redirectStores(delegate, base: base)
        _ = delegate.tabManager.newTab(cwd: "/tmp")     // tab 0: ordinary, local

        client = RecordingPeerClient()
        host = RemoteTabHost.open(
            in: delegate.tabManager, client: client, peerName: "studio",
            peerTabID: "@1", peerTabTitle: "build",
            makePane: { _ in
                PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
            })                                          // tab 1: mirrored
    }

    override func tearDown() {
        host?.close()
        host = nil
        client = nil
        delegate = nil
        if let base { try? FileManager.default.removeItem(at: base) }
        base = nil
        super.tearDown()
    }

    private var mirroredTab: Tab { delegate.tabManager.tabs[1] }

    private func peerTab(_ panes: [String], pushedPwd: String? = "/peer/src") -> TabInfo {
        TabInfo(id: "@1", position: 1, title: "build", active: true,
                panes: panes.map {
                    PaneInfo(id: $0, name: nil, pwd: pushedPwd, busy: false,
                             focused: $0 == panes.first, width: 80, height: 24)
                },
                color: nil, layout: .leaf(pane: panes[0]))
    }

    /// A mirror with one peer pane, focused, whose surface carries the peer
    /// shell's cwd — which is what OSC 7 puts there in production.
    ///
    /// `pushedPwd` is the *other* source of the same fact: the `pwd` the
    /// peer's own `sessions` push reports for that pane. The two are separate
    /// parameters because the bug this pins lives exactly where they differ —
    /// a freshly attached mirror has heard no OSC 7 yet (`cwd: nil`) while the
    /// push has been carrying the peer's cwd all along.
    private func showMirror(cwd: String? = "/peer/src",
                            pushedPwd: String? = "/peer/src") {
        host.apply([peerTab(["%p1"], pushedPwd: pushedPwd)])
        mirroredTab.activePane?.paneSurface?.currentPwd = cwd
        delegate.tabManager.select(index: 1)
    }

    private func sentFsLists() -> [String?] {
        var paths: [String?] = []
        for message in client.sent {
            if case .fsList(let path) = message { paths.append(path) }
        }
        return paths
    }

    private func sentFsCds() -> [(streamId: UInt8, path: String)] {
        client.sent.compactMap {
            if case .fsCd(let streamId, let path) = $0 { return (streamId, path) }
            return nil
        }
    }

    // MARK: The real chord, on a real mirrored tab

    /// cmd+shift+f, from the key event, ending at the bytes: the peer is
    /// asked, and it is asked about the directory the user can see.
    func testCmdShiftFOnAMirroredTabAsksThePeerForItsOwnCwd() {
        showMirror(cwd: "/peer/src")

        XCTAssertTrue(delegate.handleShortcut(cmdShiftF()))

        XCTAssertEqual(sentFsLists(), ["/peer/src"])
        XCTAssertEqual(delegate.fileBrowser?.isRemote, true)
        XCTAssertNil(delegate.fileBrowser?.rootURL,
                     "the desktop browser must not be rooted on this Mac")
    }

    /// **No OSC 7 yet, but the peer's push knows the cwd — so ask for it by
    /// name.**
    ///
    /// This is the whole bug with two mirrored tabs. `fs-list` carries a path
    /// and nothing else — no tab id, no pane id — so a nil path is not "this
    /// tab's directory, whatever it is", it is "peer, pick one", and the peer
    /// picks with `AppControlFacade.defaultListingPath`: *its own* focused
    /// tab. Every mirror of that peer therefore got the same directory, and
    /// the user saw one tab's files no matter which mirrored tab they opened
    /// the browser on.
    ///
    /// A mirrored pane's `currentPwd` is nil until the peer's shell emits an
    /// OSC 7, which for a freshly attached mirror has not happened yet — so
    /// this is the *ordinary* case, not an edge one. The peer's `sessions`
    /// push has been carrying `PaneInfo.pwd` for that pane the whole time.
    func testWithNoOsc7YetTheCwdFromThePeersPushIsAskedForByName() {
        showMirror(cwd: nil, pushedPwd: "/peer/build")

        XCTAssertTrue(delegate.handleShortcut(cmdShiftF()))

        XCTAssertEqual(sentFsLists(), ["/peer/build"],
                       "the asking tab's own cwd, not a nil that lets the peer "
                       + "answer about whichever tab it happens to be focusing")
    }

    /// OSC 7 wins when there is one: it is the live shell, while the push is
    /// as fresh as the last `sessions` frame.
    func testALiveOsc7CwdIsPreferredToThePushedOne() {
        showMirror(cwd: "/peer/src/deep", pushedPwd: "/peer/src")

        XCTAssertTrue(delegate.handleShortcut(cmdShiftF()))

        XCTAssertEqual(sentFsLists(), ["/peer/src/deep"])
    }

    /// **The defect, as reported.** Two tabs mirroring the same peer, neither
    /// having heard an OSC 7 yet: ⌘⇧F on each must ask about *that* tab's
    /// directory. Before the fix both sent nil, the peer answered both from
    /// its own focused tab, and the browser showed one tab's files whichever
    /// mirrored tab it was opened on — including after switching tabs, which
    /// is what made it look like a stuck browser rather than a wrong request.
    ///
    /// One socket, deliberately: mirrors of the same peer share a client
    /// (see `RemoteTabHost.close`), which is exactly the arrangement in which
    /// a request carrying no tab identity cannot be told apart from its
    /// sibling's.
    func testEachOfTwoMirrorsOfOnePeerAsksAboutItsOwnDirectory() {
        let second = RemoteTabHost.open(
            in: delegate.tabManager, client: client, peerName: "studio",
            peerTabID: "@2", peerTabTitle: "deploy",
            makePane: { _ in
                PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
            })                                          // tab 2: a second mirror
        defer { second.close() }

        let push = [
            peerTab(["%p1"], pushedPwd: "/peer/build"),
            TabInfo(id: "@2", position: 2, title: "deploy", active: false,
                    panes: [PaneInfo(id: "%p2", name: nil, pwd: "/peer/deploy",
                                     busy: false, focused: true,
                                     width: 80, height: 24)],
                    color: nil, layout: .leaf(pane: "%p2")),
        ]
        host.apply(push)
        second.apply(push)

        delegate.tabManager.select(index: 1)
        XCTAssertTrue(delegate.handleShortcut(cmdShiftF()))
        delegate.fileBrowser?.dismiss()

        delegate.tabManager.select(index: 2)
        XCTAssertTrue(delegate.handleShortcut(cmdShiftF()))

        XCTAssertEqual(sentFsLists(), ["/peer/build", "/peer/deploy"],
                       "each mirrored tab asks about its own cwd; a nil here is "
                       + "the peer answering about whichever tab IT focuses")
    }

    /// Neither source knows: only *then* is the peer left to choose, rather
    /// than this Mac quietly substituting its own home.
    func testWithNoKnownPeerCwdAtAllThePeerIsLeftToChoose() {
        showMirror(cwd: nil, pushedPwd: nil)

        XCTAssertTrue(delegate.handleShortcut(cmdShiftF()))

        XCTAssertEqual(sentFsLists(), [String?.none],
                       "nil, not this Mac's home and not a guess")
    }

    /// The other half of the same keystroke, unchanged: an ordinary tab is
    /// still browsed locally and tells no peer anything.
    func testCmdShiftFOnAnOrdinaryTabStillBrowsesThisMac() {
        showMirror()
        delegate.tabManager.select(index: 0)
        delegate.tabManager.tabs[0].lastCwd = NSHomeDirectory()

        XCTAssertTrue(delegate.handleShortcut(cmdShiftF()))

        XCTAssertEqual(delegate.fileBrowser?.isRemote, false)
        XCTAssertEqual(delegate.fileBrowser?.rootURL?.path, NSHomeDirectory())
        XCTAssertTrue(sentFsLists().isEmpty)
    }

    /// The answer, all the way to rows on the desktop's own browser.
    func testThePeersListingBecomesTheDesktopBrowsersRows() throws {
        showMirror()
        XCTAssertTrue(delegate.handleShortcut(cmdShiftF()))

        host.deliver(peerMessage: .fsListing(FsListing(
            path: "/peer/src", parent: "/peer",
            entries: [FsEntry(name: "main.swift", dir: false),
                      FsEntry(name: "lib", dir: true)])))

        let browser = try XCTUnwrap(delegate.fileBrowser)
        XCTAssertEqual(browser.remotePath, "/peer/src")
        XCTAssertEqual(browser.outline.numberOfRows, 2)
    }

    /// ↩ on a directory, end to end: `fs-cd` naming the focused pane's
    /// stream, and not one byte typed into anything local.
    func testEnterOnAPeerDirectorySendsFsCdForTheFocusedPanesStream() throws {
        showMirror()
        XCTAssertTrue(delegate.handleShortcut(cmdShiftF()))
        host.deliver(peerMessage: .fsListing(FsListing(
            path: "/peer/src", parent: "/peer",
            entries: [FsEntry(name: "lib", dir: true)])))
        let stream = try XCTUnwrap(host.controller.streamID(forPeerPane: "%p1"))

        try XCTUnwrap(delegate.fileBrowser).activateSelection()

        XCTAssertEqual(sentFsCds().map(\.path), ["/peer/src/lib"])
        XCTAssertEqual(sentFsCds().map(\.streamId), [stream])
    }

    // MARK: The source's own contract

    func testAnFsErrorAnswersTheRequestWithItsMessage() {
        var answers: [PeerListingResult] = []
        host.listPeerDirectory(path: "/nope") { answers.append($0) }

        host.deliver(peerMessage: .error(code: "fs", message: "no such directory /nope"))

        XCTAssertEqual(answers, [.failed("no such directory /nope")])
    }

    /// The wire has no request ids, so an error raised by something else
    /// entirely must not be taken as this request's answer.
    func testAnUnrelatedErrorIsNotMistakenForTheAnswer() {
        var answers: [PeerListingResult] = []
        host.listPeerDirectory(path: "/peer/src") { answers.append($0) }

        host.deliver(peerMessage: .error(code: "not_found", message: "no such tab or pane"))

        XCTAssertTrue(answers.isEmpty, "an unrelated failure is not this listing's failure")

        let listing = FsListing(path: "/peer/src", parent: "/peer", entries: [])
        host.deliver(peerMessage: .fsListing(listing))

        XCTAssertEqual(answers, [.listing(listing)])
    }

    /// A peer that takes the request and says nothing. Bounded, and the wait
    /// itself is bounded here too: no test may hang.
    func testAPeerThatNeverAnswersIsGivenUpOn() {
        host.peerListingTimeout = 0.05
        let answered = expectation(description: "the browser is told")
        var answers: [PeerListingResult] = []
        host.listPeerDirectory(path: "/peer/src") {
            answers.append($0)
            answered.fulfill()
        }

        wait(for: [answered], timeout: 2)

        guard case .failed(let reason) = answers.first else {
            return XCTFail("expected a failure, got \(answers)")
        }
        XCTAssertTrue(reason.contains("studio"), reason)
        XCTAssertTrue(reason.contains("did not answer"), reason)
    }

    /// And a peer that answers *after* the deadline does not resolve it a
    /// second time — the browser would draw a directory it had given up on.
    func testAnAnswerAfterTheDeadlineIsDropped() {
        host.peerListingTimeout = 0.05
        let answered = expectation(description: "the browser is told")
        // Over-fulfilment is exactly the failure under test, and an XCTest
        // API violation is a worse report of it than the count below.
        answered.assertForOverFulfill = false
        var answers: [PeerListingResult] = []
        host.listPeerDirectory(path: "/peer/src") {
            answers.append($0)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 2)

        host.deliver(peerMessage: .fsListing(
            FsListing(path: "/peer/src", parent: nil, entries: [])))

        XCTAssertEqual(answers.count, 1)
    }

    /// The disconnected case, and it is refused rather than waited out:
    /// `PeerClient.send` drops a frame written to a socket that is not up, so
    /// asking would buy nothing but a spinner.
    func testADownConnectionIsRefusedAtOnceAndNothingGoesOnTheWire() {
        host.showConnectionState(.retrying(after: 4))
        var answers: [PeerListingResult] = []

        host.listPeerDirectory(path: "/peer/src") { answers.append($0) }

        XCTAssertEqual(answers, [.failed("reconnecting to studio… (retrying in 4s)")])
        XCTAssertTrue(sentFsLists().isEmpty, "nothing may be written to a dead socket")
    }

    func testAClosedMirrorAnswersAListingItIsStillHolding() {
        var answers: [PeerListingResult] = []
        host.listPeerDirectory(path: "/peer/src") { answers.append($0) }

        host.close()

        XCTAssertEqual(answers, [.failed("this mirror is closed")])
    }

    // MARK: cd

    func testCdIsRefusedBeforeThePeerHasGivenTheTabAPane() {
        delegate.tabManager.select(index: 1)

        let reason = host.changePeerDirectory(to: "/peer/src")

        XCTAssertEqual(reason, "this tab has no pane on studio yet")
        XCTAssertTrue(sentFsCds().isEmpty)
    }

    func testCdIsRefusedWhileTheConnectionIsDown() {
        showMirror()
        host.showConnectionState(.retrying(after: 4))

        let reason = host.changePeerDirectory(to: "/peer/src")

        XCTAssertEqual(reason, "reconnecting to studio… (retrying in 4s)")
        XCTAssertTrue(sentFsCds().isEmpty)
    }

    private func cmdShiftF() -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero,
                         modifierFlags: [.command, .shift], timestamp: 0,
                         windowNumber: 0, context: nil, characters: "F",
                         charactersIgnoringModifiers: "F", isARepeat: false, keyCode: 3)!
    }
}

// MARK: - The join: a peer's answer finding the mirror that asked

/// `PeerConnections` routing, through the real registry and the real hop to
/// main.
///
/// Before this change the connection layer forwarded `sessions` and nothing
/// else, so a mirror could send `fs-list` all day and never hear the reply.
/// That is precisely the "one path defended, its twin never built" shape this
/// feature keeps producing, and nothing but a test at this seam would catch
/// it: the host's own tests deliver the message by hand.
final class PeerFsRoutingTests: XCTestCase {
    private final class FakeTokenStore: PeerTokenStoring {
        var tokens: [String: String] = [:]
        func token(for origin: String) -> String? { tokens[origin] }
        func setToken(_ token: String, for origin: String) { tokens[origin] = token }
        func removeToken(for origin: String) { tokens[origin] = nil }
    }

    private var base: URL!
    private var clients: [FakePeerConnection] = []
    private var connections: PeerConnections!
    private var tabManager: TabManager!
    private var host: RemoteTabHost!
    private let peer = Peer(name: "studio", origin: "ws://studio.example:7677")

    override func setUp() {
        super.setUp()
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        clients = []
        tabManager = TabManager(viewFactory: { _ in
            PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
        })
        connections = PeerConnections(
            peers: PeerStore(url: base.appendingPathComponent("peers.json")),
            tokens: FakeTokenStore(),
            makeClient: { [weak self] _, _ in
                let client = FakePeerConnection()
                // Non-nil, so the modelled socket comes up: a peer that is
                // not live answers nothing, which is a different test.
                client.peerTabs = []
                self?.clients.append(client)
                return client
            })
    }

    override func tearDown() {
        host?.close()
        host = nil
        connections = nil
        tabManager = nil
        clients = []
        if let base { try? FileManager.default.removeItem(at: base) }
        base = nil
        super.tearDown()
    }

    /// Deadline-bounded drain to quiescence — the registry hops to main, and
    /// the answer hops with it.
    private func drainMain() {
        for _ in 0..<4 {
            let done = expectation(description: "main queue drained")
            DispatchQueue.main.async { done.fulfill() }
            wait(for: [done], timeout: 2)
        }
    }

    private func openMirror() throws -> FakePeerConnection {
        let made = connections.openMirror(peer: peer) { client, streams in
            let opened = RemoteTabHost.openTab(
                in: tabManager, client: client, peerID: peer.id.uuidString,
                peerName: "studio", peerTabID: "@1", peerTabTitle: nil,
                streams: streams,
                makePane: { _ in
                    PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
                })
            return (opened.host, opened.tab)
        }
        host = made.host
        // No real kqueue in a unit suite: a fetch now starts a watch on the
        // copy, and a dispatch source firing on a shared temp directory during
        // an unrelated test is a flake waiting to happen.
        host.makeFileWatcher = FakeFileWatcher.factory()
        host.writeBackSettleDelay = 0.01
        return try XCTUnwrap(clients.first, "the registry never built a connection")
    }

    func testAnFsListingReachesTheMirrorThatAskedForIt() throws {
        let client = try openMirror()
        client.addDirectory("/peer/src", [FsEntry(name: "main.swift", dir: false)])
        var answers: [PeerListingResult] = []
        let answered = expectation(description: "the listing came back")

        host.listPeerDirectory(path: "/peer/src") {
            answers.append($0)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 2)

        guard case .listing(let listing) = answers.first else {
            return XCTFail("expected the peer's listing, got \(answers)")
        }
        XCTAssertEqual(listing.path, "/peer/src")
        XCTAssertEqual(listing.entries.map(\.name), ["main.swift"])
    }

    /// The reply's twin. A listing routed without its error would leave the
    /// browser spinning for the whole deadline every time a directory could
    /// not be read.
    func testAnFsErrorReachesItToo() throws {
        let client = try openMirror()
        client.fsRefusal = "cannot read /peer/root"
        var answers: [PeerListingResult] = []
        let answered = expectation(description: "the refusal came back")

        host.listPeerDirectory(path: "/peer/root") {
            answers.append($0)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 2)

        XCTAssertEqual(answers, [.failed("cannot read /peer/root")])
    }

    /// The routing addition must not have cost the pushes that were already
    /// there.
    func testSessionsPushesStillReachTheMirror() throws {
        let client = try openMirror()

        client.peerChanged(to: [TabInfo(id: "@1", position: 1, title: "renamed",
                                        active: true, panes: [], color: nil,
                                        layout: nil)])
        drainMain()

        XCTAssertEqual(tabManager.tabs.first(where: { $0.isMirrored })?.title,
                       "studio · renamed")
    }

    // MARK: - A file, all the way across

    /// End to end through the real registry, the real sender and the real
    /// receiver: a file bigger than one window, in chunks, on the file
    /// channel, acknowledged the whole way, landing as a read-only local copy.
    ///
    /// The chunks ride the **binary** path, which had never carried anything
    /// but pane output. Nothing but a test at this seam would notice a chunk
    /// being handed to `RemoteTabController` as if it were terminal bytes.
    func testAPeersFileArrivesThroughTheRealRoutingAsAReadOnlyCopy() throws {
        let client = try openMirror()
        drainMain()   // the socket finishes coming up, greeting included
        let bytes = Data((0..<(6 * RemoteFileTransfer.chunkBytes)).map { UInt8($0 % 251) })
        client.fsFiles["/peer/src/big.md"] = bytes
        var results: [PeerFetchResult] = []
        let done = expectation(description: "the file arrived")

        host.fetchPeerFile(path: "/peer/src/big.md", progress: { _ in }) {
            results.append($0)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        guard case .file(let url) = results.first else {
            return XCTFail("expected a local copy, got \(results)")
        }
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes, "every byte, in order")
        XCTAssertTrue(FileManager.default.isWritableFile(atPath: url.path),
                      "writable, because a save now goes back to the peer")
        XCTAssertGreaterThan(client.sent.filter {
            if case .fsAck = $0 { return true } else { return false }
        }.count, 1, "a file bigger than the window is acknowledged as it goes")
    }

    /// And back again, through the same registry: an edit to the copy reaches
    /// the peer's file.
    ///
    /// **This is the test that catches the missing route.** The peer's `fs-ack`
    /// is what reopens the sender's window, and it travels the same fan-out as
    /// `fs-listing` and `fs-end`. Left off `PeerConnections`' forwarding list —
    /// which is exactly the sibling this feature has dropped before — every
    /// write-back larger than one window stops dead with no error anywhere.
    func testAnEditGoesBackThroughTheRealRoutingIncludingItsAcks() throws {
        let client = try openMirror()
        drainMain()
        let bytes = Data((0..<(6 * RemoteFileTransfer.chunkBytes)).map { UInt8($0 % 251) })
        client.fsFiles["/peer/src/big.md"] = bytes
        var results: [PeerFetchResult] = []
        let arrived = expectation(description: "the file arrived")
        host.fetchPeerFile(path: "/peer/src/big.md", progress: { _ in }) {
            results.append($0)
            arrived.fulfill()
        }
        wait(for: [arrived], timeout: 5)
        guard case .file(let url) = results.first else {
            return XCTFail("expected a local copy, got \(results)")
        }
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        var reports: [PeerWriteBackReport] = []
        host.onWriteBackReport = { reports.append($0) }

        let edited = Data((0..<(5 * RemoteFileTransfer.chunkBytes)).map { UInt8($0 % 97) })
        try edited.write(to: url)
        FakeFileWatcher.made.last?.fire()
        // Every ack takes the registry's main hop, and a file this size needs
        // many of them. Polled to a deadline rather than drained a fixed number
        // of times — the test may not hang, and it may not guess either.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, reports.isEmpty {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }

        XCTAssertEqual(client.fsFiles["/peer/src/big.md"], edited,
                       "a file several windows long made it the whole way back")
        XCTAssertEqual(reports.count, 1)
        guard case .saved = reports.first else {
            return XCTFail("expected a save, got \(reports)")
        }
    }

    /// The peer's refusal reaches the mirror that asked, rather than being
    /// dropped for want of a route.
    func testAPeersFsErrorReachesTheMirrorThatAskedForTheFile() throws {
        let client = try openMirror()
        drainMain()   // the socket finishes coming up, greeting included
        client.fsFiles = [:]
        var results: [PeerFetchResult] = []
        let done = expectation(description: "the refusal came back")

        host.fetchPeerFile(path: "/peer/nope", progress: { _ in }) {
            results.append($0)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        XCTAssertEqual(results, [.failed("no such file: /peer/nope")])
    }

    /// Cancelling reaches the peer, and the peer actually stops.
    func testCancellingStopsThePeerSending() throws {
        let client = try openMirror()
        drainMain()   // the socket finishes coming up, greeting included
        client.fsFiles["/peer/huge"] =
            Data(repeating: 3, count: 40 * RemoteFileTransfer.chunkBytes)
        var results: [PeerFetchResult] = []
        var received = 0
        host.fetchPeerFile(path: "/peer/huge",
                           progress: { received = $0.received }) { results.append($0) }
        // Polled to the FIRST chunk rather than drained a fixed number of
        // times. Every chunk costs one main hop, so "drain four times" is a bet
        // on how many hops a loaded machine gets through — and on a slow run
        // the whole 40-chunk file went past and there was nothing left to
        // cancel. Stopping the moment one chunk has landed is the same
        // assertion (the peer is mid-file) without the bet, and nothing more
        // can arrive between the loop exiting and the cancel because no run
        // loop spins in between.
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, received == 0 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.002))
        }
        XCTAssertGreaterThan(received, 0, "the transfer is running")
        XCTAssertTrue(client.hasOpenTransfer, "the peer is mid-file")

        host.cancelPeerFileFetch()
        drainMain()

        XCTAssertEqual(results, [.cancelled])
        XCTAssertFalse(client.hasOpenTransfer, "and the peer stopped reading")
    }

    /// **The `hello` replay.** The greeting is sent once per connection, so a
    /// mirror that joins a socket someone else opened never hears it — and
    /// would refuse every fetch as "that peer is too old". This is the same
    /// trap the `sessions` replay exists for, one field along.
    func testAMirrorJoiningALiveSocketStillKnowsWhatThePeerCanDo() throws {
        let client = try openMirror()
        drainMain()
        XCTAssertTrue(client.deliveredPostAuthSessions,
                      "the one greeting and the one push are already spent")

        // A second mirrored tab of the same peer, on the same socket.
        let second = connections.openMirror(peer: peer) { client, streams in
            let opened = RemoteTabHost.openTab(
                in: tabManager, client: client, peerID: peer.id.uuidString,
                peerName: "studio", peerTabID: "@2", peerTabTitle: nil,
                streams: streams,
                makePane: { _ in
                    PaneContainer(surface: GhosttySurfaceView(surfacelessForTesting: ()))
                })
            return (opened.host, opened.tab)
        }
        addTeardownBlock { second.host.close() }

        XCTAssertEqual(clients.count, 1, "the same socket, as this feature intends")
        XCTAssertEqual(second.host.peerFeatures?.contains(RemoteFeature.fsRead), true,
                       "the second mirror knows the peer's verbs too")
    }

    /// And the refusal that replaces it when the peer really is older.
    func testAnOlderPeerIsRefusedRatherThanSentAVerbItWouldCloseOn() throws {
        let client = try openMirror()
        client.peerFeatures = []
        // Re-greet as an older build would have.
        client.fire(.hello(version: 2, leaderKey: "ctrl+b", features: []))
        drainMain()
        var results: [PeerFetchResult] = []

        host.fetchPeerFile(path: "/peer/a", progress: { _ in }) { results.append($0) }

        XCTAssertFalse(client.sent.contains {
            if case .fsRead = $0 { return true } else { return false }
        }, "an fs-read to a peer that cannot decode it closes the socket")
        guard case .failed(let reason) = results.first else {
            return XCTFail("expected a refusal, got \(results)")
        }
        XCTAssertTrue(reason.contains("older QuikTerm"), reason)
    }
}
