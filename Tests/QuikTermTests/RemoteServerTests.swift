import XCTest
import QuikTermControl
@testable import QuikTermCore

/// AppFacade stub for RemoteServer tests. Deliberately NOT shared with
/// RemoteBrokerTests's `RemoteFakeFacade` (per task-14 adaptation #4: that
/// file is being edited concurrently by another agent) — same shape, a
/// distinct name and a distinct file so the two test targets don't collide.
private final class ServerFakeFacade: AppFacade {
    let session: PtySession
    init(session: PtySession) { self.session = session }

    func appVersion() -> String { "test" }
    func listTabs() -> [TabInfo] {
        [TabInfo(id: "@1", position: 1, title: "t", active: true,
                 panes: [PaneInfo(id: "%1", name: nil, pwd: nil, busy: false,
                                  focused: true, width: 100, height: 100)])]
    }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) {
        ("@2", "%2")
    }
    func split(pane: String?, sideBySide: Bool, name: String?) -> Result<String, ControlFailure> {
        .failure(.init(code: .badRequest, message: "unused"))
    }
    func focus(target: String) -> ControlFailure? { nil }
    func close(target: String) -> ControlFailure? { nil }
    func namePane(_ pane: String?, name: String) -> ControlFailure? { nil }
    func titleTab(_ tab: String, title: String) -> ControlFailure? { nil }
    func paneBusy(_ pane: String?) -> Result<Bool, ControlFailure> { .success(false) }
    func run(pane: String?, command: String) -> ControlFailure? { nil }
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> {
        .success("")
    }
    func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
        (target == nil || target == "%1")
            ? .success(session)
            : .failure(.init(code: .notFound, message: "no pane"))
    }
}

final class RemoteServerTests: XCTestCase {
    private var server: RemoteServer!
    private var session: PtySession!
    private var tokenURL: URL!
    private var token = ""
    private var staticDir: URL!

    override func setUpWithError() throws {
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        staticDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-static-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staticDir, withIntermediateDirectories: true)
        try Data("<html>quikterm</html>".utf8)
            .write(to: staticDir.appendingPathComponent("index.html"))
        let auth = RemoteAuth(tokenURL: tokenURL)
        token = try auth.token()
        session = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        server = RemoteServer(bind: "127.0.0.1", port: 0, staticDir: staticDir,
                              facade: ServerFakeFacade(session: session), auth: auth)
        try server.start()
        // NWListener readiness is async; boundPort appears when ready.
        let deadline = Date().addingTimeInterval(5)
        while server.boundPort == nil, Date() < deadline { usleep(50_000) }
        XCTAssertNotNil(server.boundPort)
    }

    override func tearDown() {
        server.stop()
        session.terminate()
        try? FileManager.default.removeItem(at: tokenURL)
        try? FileManager.default.removeItem(at: staticDir)
    }

    func testServesStaticIndex() throws {
        let url = URL(string: "http://127.0.0.1:\(server.boundPort!)/")!
        let got = expectation(description: "http")
        var body: String?
        URLSession.shared.dataTask(with: url) { data, response, _ in
            body = data.map { String(decoding: $0, as: UTF8.self) }
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            got.fulfill()
        }.resume()
        wait(for: [got], timeout: 5)
        XCTAssertEqual(body, "<html>quikterm</html>")
    }

    func testUnknownPathIs404() throws {
        let url = URL(string: "http://127.0.0.1:\(server.boundPort!)/nope")!
        let got = expectation(description: "404")
        URLSession.shared.dataTask(with: url) { _, response, _ in
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404)
            got.fulfill()
        }.resume()
        wait(for: [got], timeout: 5)
    }

    func testWebSocketAuthAttachEcho() throws {
        let url = URL(string: "ws://127.0.0.1:\(server.boundPort!)/ws")!
        let task = URLSession.shared.webSocketTask(with: url)
        task.resume()
        var received: [URLSessionWebSocketTask.Message] = []
        let sawEcho = expectation(description: "echo")

        func listen() {
            task.receive { result in
                guard case .success(let message) = result else { return }
                received.append(message)
                if case .data(let data) = message,
                   String(decoding: data, as: UTF8.self).contains("polo") {
                    sawEcho.fulfill()
                } else {
                    listen()
                }
            }
        }
        listen()
        task.send(.string(#"{"type":"auth","token":"\#(token)"}"#)) { _ in
            task.send(.string(#"{"type":"attach","target":"%1","cols":80,"rows":24}"#)) { _ in
                task.send(.data(Data("polo\n".utf8))) { _ in }
            }
        }
        wait(for: [sawEcho], timeout: 10)
        let texts: [String] = received.compactMap {
            if case .string(let s) = $0 { return s } else { return nil }
        }
        XCTAssertTrue(texts.contains { $0.contains(#""type":"hello""#) })
        XCTAssertTrue(texts.contains { $0.contains(#""type":"authed""#) })
        XCTAssertTrue(texts.contains { $0.contains(#""type":"attached""#) })
        task.cancel(with: .goingAway, reason: nil)
    }
}
