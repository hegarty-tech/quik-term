import XCTest
import AppKit
import QuikTermControl
@testable import QuikTermCore

// MARK: - AppControlFacade.listDirectory / changeDirectory / openPath

final class RemoteFilesFacadeTests: XCTestCase {
    private func makeFacade(
        openExternally: @escaping (URL) -> Void = { _ in }
    ) -> AppControlFacade {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-tests-\(UUID().uuidString)")
        return AppControlFacade(
            tabManager: TabManager(viewFactory: { _ in NSView() }),
            appVersion: "test",
            focusPane: { _ in }, persist: {},
            commandStore: CommandStore(url: base.appendingPathComponent("commands.json")),
            savedTabStore: SavedTabStore(url: base.appendingPathComponent("saved-tabs.json")),
            openSavedTab: { _ in }, saveActiveTab: { _ in },
            reloadConfig: {}, openExternally: openExternally,
            isOwnRemoteURL: { _ in false })
    }

    /// A small tree with directories in mixed case, files in mixed case,
    /// a dotfile, and a symlink — enough to exercise dirs-first,
    /// case-insensitive ordering, and that hidden entries are not
    /// filtered out.
    private func makeTree() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("quikterm-fs-tests-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("zoo"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Apple"), withIntermediateDirectories: true)
        try "hi".write(to: root.appendingPathComponent("banana.txt"), atomically: true, encoding: .utf8)
        try "hi".write(to: root.appendingPathComponent("Cherry.txt"), atomically: true, encoding: .utf8)
        try "hi".write(to: root.appendingPathComponent(".hidden"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            at: root.appendingPathComponent("link-to-banana"),
            withDestinationURL: root.appendingPathComponent("banana.txt"))
        return root
    }

    func testEntriesAreSortedDirectoriesFirstThenCaseInsensitive() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let facade = makeFacade()

        guard case .success(let listing) = facade.listDirectory(path: root.path) else {
            return XCTFail("expected a listing")
        }

        // Directories first (Apple, zoo — case-insensitively ordered
        // among themselves), then files case-insensitively (.hidden
        // sorts before banana.txt: '.' < alnum).
        let names = listing.entries.map(\.name)
        let dirNames = listing.entries.filter(\.dir).map(\.name)
        let fileNames = listing.entries.filter { !$0.dir }.map(\.name)
        XCTAssertEqual(dirNames, ["Apple", "zoo"])
        XCTAssertEqual(names.prefix(dirNames.count), ArraySlice(dirNames))
        XCTAssertTrue(fileNames.contains(".hidden"), "hidden files must be included")
        // Case-insensitive order among files.
        let sortedFileNames = fileNames.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        XCTAssertEqual(fileNames, sortedFileNames)
        XCTAssertTrue(names.contains("link-to-banana"), "symlinks are listed too")
    }

    func testParentIsNilAtFilesystemRootAndSetForANestedDirectory() throws {
        let facade = makeFacade()

        guard case .success(let rootListing) = facade.listDirectory(path: "/") else {
            return XCTFail("expected a listing of /")
        }
        XCTAssertNil(rootListing.parent)

        let nested = try makeTree()
        defer { try? FileManager.default.removeItem(at: nested) }
        guard case .success(let nestedListing) = facade.listDirectory(path: nested.path) else {
            return XCTFail("expected a listing of \(nested.path)")
        }
        XCTAssertEqual(nestedListing.parent, nested.deletingLastPathComponent().path)
    }

    func testMissingPathIsANotFoundFailure() {
        let facade = makeFacade()

        let result = facade.listDirectory(
            path: "/no-such-quikterm-directory-\(UUID().uuidString)")

        guard case .failure(let failure) = result else {
            return XCTFail("expected a failure")
        }
        XCTAssertEqual(failure.code, .notFound)
    }

    /// Path validation must reject a missing directory before ever
    /// touching pane resolution (which needs a live ghostty surface no
    /// unit test builds) — proven by getting `.notFound` for a made-up
    /// path rather than a "pane has no surface" failure.
    func testChangeDirectoryRejectsMissingPathBeforeResolvingAPane() {
        let facade = makeFacade()

        let failure = facade.changeDirectory(
            pane: nil, path: "/no-such-quikterm-directory-\(UUID().uuidString)")

        XCTAssertEqual(failure?.code, .notFound)
        XCTAssertTrue(failure?.message.contains("no such directory") ?? false)
    }

    /// The command `changeDirectory` types — shell-quoted via the same
    /// `ForegroundCommand.quoted` the desktop uses for foreground-command
    /// capture, so a path with a space and an embedded quote survives the
    /// round trip through the shell.
    func testCdCommandIsCorrectlyQuotedForSpaceAndQuote() {
        let path = "/tmp/my dir/it's here"

        let command = AppControlFacade.cdCommand(forPath: path)

        XCTAssertEqual(command, "cd '/tmp/my dir/it'\\''s here'")
    }

    func testOpenPathRejectsMissingFile() {
        let facade = makeFacade()

        let failure = facade.openPath("/no-such-quikterm-file-\(UUID().uuidString)")

        XCTAssertEqual(failure?.code, .notFound)
    }

    func testOpenPathCallsTheOpenerForAnExistingFile() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        var opened: URL?
        let facade = makeFacade(openExternally: { opened = $0 })

        let failure = facade.openPath(root.appendingPathComponent("banana.txt").path)

        XCTAssertNil(failure)
        XCTAssertEqual(opened?.path, root.appendingPathComponent("banana.txt").path)
    }
}

// MARK: - RemoteBroker dispatch: fs errors never close the connection

/// AppFacade stub that lets each test script `listDirectory`/
/// `changeDirectory`/`openPath` and records the arguments they receive.
private final class FilesFakeFacade: AppFacade {
    let session: PtySession
    init(session: PtySession) { self.session = session }

    func appVersion() -> String { "test" }
    func listTabs() -> [TabInfo] { [] }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) { ("@1", "%1") }
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .badRequest, message: "unused"))
    }
    func setSplitRatio(pane: String, ratio: Double) -> ControlFailure? { nil }
    func focus(target: String) -> ControlFailure? { nil }
    func close(target: String) -> ControlFailure? { nil }
    func namePane(_ pane: String?, name: String) -> ControlFailure? { nil }
    func titleTab(_ tab: String, title: String) -> ControlFailure? { nil }
    func colorPane(_ pane: String?, color: String?) -> ControlFailure? { nil }
    func colorTab(_ tab: String, color: String?) -> ControlFailure? { nil }
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> { .success(false) }
    func run(pane: String?, command: String) -> ControlFailure? { nil }
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> { .success("") }
    func muxSession(target: String?) -> Result<PtySession, ControlFailure> { .success(session) }
    func paletteEntries() -> PalettePayload { PalettePayload(commands: [], savedTabs: [], actions: []) }
    func runPaletteCommand(id: String, pane: String?) -> ControlFailure? { nil }
    func openSavedTab(id: String) -> ControlFailure? { nil }
    func saveCurrentTab(name: String) -> ControlFailure? { nil }
    func runPaletteAction(id: String) -> ControlFailure? { nil }

    var listDirectoryReturn: Result<FsListing, ControlFailure> =
        .failure(.init(code: .notFound, message: "unused"))
    func listDirectory(path: String?) -> Result<FsListing, ControlFailure> { listDirectoryReturn }

    var changeDirectoryCalls: [(pane: String?, path: String)] = []
    var changeDirectoryReturn: ControlFailure?
    func changeDirectory(pane: String?, path: String) -> ControlFailure? {
        changeDirectoryCalls.append((pane, path))
        return changeDirectoryReturn
    }

    var openPathCalls: [String] = []
    var openPathReturn: ControlFailure?
    func openPath(_ path: String) -> ControlFailure? {
        openPathCalls.append(path)
        return openPathReturn
    }
    // Browser verbs are the local CLI's concern; the router's own tests
    // cover them.
    func openBrowser(url: String) -> ControlFailure? {
        .init(code: .badRequest, message: "unused")
    }
    func browserURL(target: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }

    // Panel visibility is not this suite's concern; the router's own
    // tests cover the `panel` command.
    var panelVisibleValue = false
    func panelVisible() -> Bool { panelVisibleValue }
    func setPanelVisible(_ visible: Bool) { panelVisibleValue = visible }
}

final class RemoteFilesBrokerTests: XCTestCase {
    private var tokenURL: URL!
    private var auth: RemoteAuth!
    private var session: PtySession!
    private var broker: RemoteBroker!
    private var facade: FilesFakeFacade!
    private var conn: RemoteBroker.Connection!
    private var closeRequests = 0

    private let logLock = NSLock()
    private var textLog: [String] = []

    private var texts: [String] {
        logLock.lock()
        defer { logLock.unlock() }
        return textLog
    }

    override func setUpWithError() throws {
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)
        session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        facade = FilesFakeFacade(session: session)
        broker = RemoteBroker(facade: facade, auth: auth, main: { $0() })
        textLog = []; closeRequests = 0
        conn = broker.open(
            host: "test",
            sendText: { [logLock] text in
                logLock.lock(); self.textLog.append(text); logLock.unlock()
            },
            sendBinary: { _, _ in },
            close: { self.closeRequests += 1 })
        conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
    }

    override func tearDown() {
        session.terminate()
        try? FileManager.default.removeItem(at: tokenURL)
    }

    func testFsListSuccessSendsFsListing() {
        let listing = FsListing(path: "/tmp", parent: "/", entries: [FsEntry(name: "a", dir: true)])
        facade.listDirectoryReturn = .success(listing)

        conn.handleText(#"{"type":"fs-list"}"#)

        XCTAssertEqual(texts.last, RemoteServerMessage.fsListing(listing).encoded())
    }

    /// The crux of Task 6: a missing/unreadable path is `error{code:"fs"}`,
    /// not a protocol error — the connection must stay open and answer
    /// the very next request, unlike a protocol violation which closes.
    func testFsListErrorDoesNotCloseTheConnectionAndSocketStaysUsable() {
        facade.listDirectoryReturn = .failure(.init(code: .notFound, message: "no such directory /nope"))

        conn.handleText(#"{"type":"fs-list","path":"/nope"}"#)

        XCTAssertTrue(texts.last!.contains(#""code":"fs""#))
        XCTAssertEqual(closeRequests, 0)

        // The connection is still usable: a subsequent `list` still
        // answers normally.
        conn.handleText(#"{"type":"list"}"#)
        XCTAssertTrue(texts.last!.contains(#""type":"sessions""#))
        XCTAssertEqual(closeRequests, 0)
    }

    func testFsCdTargetsTheStreamsPaneAndSurfacesErrorsAsFsNotProtocol() {
        conn.handleText(#"{"type":"attach","target":"%9","streamId":0,"cols":80,"rows":24}"#)
        facade.changeDirectoryReturn = .init(code: .notFound, message: "no such directory /nope")

        conn.handleText(#"{"type":"fs-cd","streamId":0,"path":"/nope"}"#)

        XCTAssertEqual(facade.changeDirectoryCalls.count, 1)
        XCTAssertEqual(facade.changeDirectoryCalls.first?.pane, "%9")
        XCTAssertEqual(facade.changeDirectoryCalls.first?.path, "/nope")
        XCTAssertTrue(texts.last!.contains(#""code":"fs""#))
        XCTAssertEqual(closeRequests, 0)
    }

    func testFsOpenSurfacesErrorsAsFsNotProtocol() {
        facade.openPathReturn = .init(code: .notFound, message: "no such file /nope")

        conn.handleText(#"{"type":"fs-open","path":"/nope"}"#)

        XCTAssertEqual(facade.openPathCalls, ["/nope"])
        XCTAssertTrue(texts.last!.contains(#""code":"fs""#))
        XCTAssertEqual(closeRequests, 0)
    }
}
