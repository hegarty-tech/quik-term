import XCTest
import Darwin
import QuikTermControl
@testable import QuikTermCore

/// AppFacade stub for RemoteServer tests. Deliberately NOT shared with
/// RemoteBrokerTests's `RemoteFakeFacade` (per task-14 adaptation #4: that
/// file is being edited concurrently by another agent) — same shape, a
/// distinct name and a distinct file so the two test targets don't collide.
private final class ServerFakeFacade: AppFacade {
    let session: PtySession
    /// A genuinely *different* pty behind "%2". Stream multiplexing is only
    /// observable with two distinct sessions: two streams onto one session
    /// would echo the same bytes on both ids and prove nothing.
    let session2: PtySession
    init(session: PtySession, session2: PtySession) {
        self.session = session
        self.session2 = session2
    }

    func appVersion() -> String { "test" }
    func listTabs() -> [TabInfo] {
        [TabInfo(id: "@1", position: 1, title: "t", active: true,
                 panes: [PaneInfo(id: "%1", name: nil, pwd: nil, busy: false,
                                  focused: true, width: 100, height: 100),
                         PaneInfo(id: "%2", name: nil, pwd: nil, busy: false,
                                  focused: false, width: 100, height: 100)])]
    }
    func newTab(cwd: String?, title: String?) -> (tab: String, pane: String) {
        ("@2", "%2")
    }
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
    func readText(pane: String?, history: Int?) -> Result<String, ControlFailure> {
        .success("")
    }
    func muxSession(target: String?) -> Result<PtySession, ControlFailure> {
        switch target {
        case nil, "%1": return .success(session)
        case "%2": return .success(session2)
        default: return .failure(.init(code: .notFound, message: "no pane"))
        }
    }
    func paletteEntries() -> PalettePayload {
        PalettePayload(commands: [], savedTabs: [], actions: [])
    }
    func runPaletteCommand(id: String, pane: String?) -> ControlFailure? {
        .init(code: .notFound, message: "unused")
    }
    func openSavedTab(id: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
    func saveCurrentTab(name: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
    func runPaletteAction(id: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
    func listDirectory(path: String?) -> Result<FsListing, ControlFailure> {
        .failure(.init(code: .notFound, message: "unused"))
    }
    func changeDirectory(pane: String?, path: String) -> ControlFailure? {
        .init(code: .notFound, message: "unused")
    }
    func openPath(_ path: String) -> ControlFailure? { .init(code: .notFound, message: "unused") }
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

/// Minimal raw-socket TCP client for tests that need bytes on the wire
/// exactly as written — no URL normalization (traversal paths), and no
/// per-message send/receive round trips (the single-`write(2)` ordering
/// regression test). All requests target `127.0.0.1`.
private final class RawSocketClient {
    private let fd: Int32

    /// `receiveBufferBytes` shrinks SO_RCVBUF *before* connecting, which
    /// caps the TCP window this client advertises. The backpressure test
    /// needs the server's send path to actually stall at a predictable few
    /// hundred KB rather than at whatever the loopback auto-tuner grows to.
    init?(port: UInt16, receiveBufferBytes: Int32? = nil) {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return nil }
        if var size = receiveBufferBytes {
            setsockopt(sock, SOL_SOCKET, SO_RCVBUF, &size,
                       socklen_t(MemoryLayout<Int32>.size))
        }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { Darwin.close(sock); return nil }
        fd = sock
    }

    func writeAll(_ data: Data) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let n = Darwin.write(fd, base + offset, data.count - offset)
                if n <= 0 { break }
                offset += n
            }
        }
    }

    /// Waits up to `timeout` for the first byte, then keeps draining as
    /// long as more arrives within `settle` of the previous read.
    ///
    /// `settle` matters: this server can flush what is logically one
    /// response as several separate sends dispatched via `queue.async`
    /// (e.g. the WebSocket upgrade's 101 response and the broker's "hello"
    /// frame are two distinct `NWConnection.send` calls, microseconds
    /// apart but not necessarily in the same TCP segment). A 0ms "anything
    /// more RIGHT NOW" check can win that race and return before the
    /// still-in-flight piece arrives, silently splitting one logical
    /// response across two `readAvailable` calls — which is exactly what
    /// made this flaky before `settle` existed.
    func readAvailable(timeout: TimeInterval, settle: TimeInterval = 0.2) -> Data {
        var out = Data()
        var first = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&first, 1, Int32(timeout * 1000)) > 0 else { return out }
        while true {
            var buf = [UInt8](repeating: 0, count: 8192)
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
            var again = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&again, 1, Int32(settle * 1000)) > 0 else { break }
        }
        return out
    }

    /// Reads repeatedly until `matches` is satisfied by the accumulated
    /// bytes or `timeout` elapses. More robust than a single
    /// `readAvailable` call for a multi-part response — see its doc
    /// comment — since it keeps going even if one `readAvailable` call
    /// happens to return early.
    func readUntil(timeout: TimeInterval, matches: (Data) -> Bool) -> Data {
        var out = Data()
        let deadline = Date().addingTimeInterval(timeout)
        while !matches(out), Date() < deadline {
            out.append(readAvailable(timeout: max(0.05, deadline.timeIntervalSinceNow)))
        }
        return out
    }

    /// True if the peer closes (EOF or hangup) within `timeout`.
    func waitForClose(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remainingMs = Int32(max(0, deadline.timeIntervalSinceNow * 1000))
            guard poll(&pfd, 1, remainingMs) > 0 else { continue }
            if pfd.revents & Int16(POLLHUP) != 0 { return true }
            if pfd.revents & Int16(POLLIN) != 0 {
                var buf = [UInt8](repeating: 0, count: 16)
                if read(fd, &buf, buf.count) <= 0 { return true }
            }
        }
        return false
    }

    func close() { Darwin.close(fd) }
}

/// RFC 6455 client->server frames must be masked (unlike this server's own
/// unmasked server->client frames, encoded by `WebSocketCodec`).
private func maskedClientFrame(opcode: UInt8, payload: Data) -> Data {
    var out = Data([0x80 | opcode])
    let len = payload.count
    switch len {
    case ..<126:
        out.append(0x80 | UInt8(len))
    case ..<65536:
        out.append(0x80 | 126)
        var be = UInt16(len).bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
    default:
        out.append(0x80 | 127)
        var be = UInt64(len).bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
    }
    let mask: [UInt8] = [0x12, 0x34, 0x56, 0x78]
    out.append(contentsOf: mask)
    for (i, byte) in payload.enumerated() { out.append(byte ^ mask[i % 4]) }
    return out
}

/// A real WebSocket client that keeps every text frame it receives. Used by
/// the multi-client tests, where the point is to exercise the broker's
/// genuine asynchronous `DispatchQueue.main` hop — `RemoteBrokerTests`
/// injects `main: { $0() }` and so never does.
private final class WSTestClient {
    let task: URLSessionWebSocketTask
    private let lock = NSLock()
    private var texts: [String] = []

    init(port: UInt16) {
        task = URLSession.shared.webSocketTask(
            with: URL(string: "ws://127.0.0.1:\(port)/ws")!)
        task.resume()
        listen()
    }

    private func listen() {
        task.receive { [weak self] result in
            guard let self, case .success(let message) = result else { return }
            if case .string(let text) = message {
                self.lock.lock(); self.texts.append(text); self.lock.unlock()
            }
            self.listen()
        }
    }

    func send(_ text: String) { task.send(.string(text)) { _ in } }

    func sawText(containing needle: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return texts.contains { $0.contains(needle) }
    }

    /// Number of frames seen so far containing `needle` — lets a test wait
    /// for the *next* ack rather than one it already observed.
    func count(containing needle: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return texts.filter { $0.contains(needle) }.count
    }

    func close() { task.cancel(with: .goingAway, reason: nil) }
}

private func upgradeRequest(host: String = "127.0.0.1", key: String = "dGhlIHNhbXBsZSBub25jZQ==",
                            origin: String? = nil) -> Data {
    var lines = [
        "GET /ws HTTP/1.1",
        "Host: \(host)",
        "Upgrade: websocket",
        "Connection: Upgrade",
        "Sec-WebSocket-Key: \(key)",
        "Sec-WebSocket-Version: 13",
    ]
    if let origin { lines.append("Origin: \(origin)") }
    lines.append("")
    lines.append("")
    return Data(lines.joined(separator: "\r\n").utf8)
}

final class RemoteServerTests: XCTestCase {
    private var server: RemoteServer!
    private var session: PtySession!
    private var session2: PtySession!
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
        session2 = try PtySession(shell: "/bin/cat", cwd: nil, environment: [:])
        server = RemoteServer(bind: "127.0.0.1", port: 0, staticDir: staticDir,
                              facade: ServerFakeFacade(session: session,
                                                       session2: session2),
                              auth: auth)
        try server.start()
        // NWListener readiness is async; boundPort appears when ready.
        let deadline = Date().addingTimeInterval(5)
        while server.boundPort == nil, Date() < deadline { usleep(50_000) }
        XCTAssertNotNil(server.boundPort)
    }

    override func tearDown() {
        server.stop()
        session.terminate()
        session2.terminate()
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
            task.send(.string(#"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#)) { _ in
                // Binary frames are stream-id prefixed in both directions.
                task.send(.data(Data([0]) + Data("polo\n".utf8))) { _ in }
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

    /// Polls `condition` while keeping the main run loop (and with it
    /// `DispatchQueue.main`, which is where the broker does all its real
    /// work) running. A bare sleep/poll loop on the test thread would starve
    /// the very hop these tests are trying to observe.
    @discardableResult
    private func waitUntil(_ what: String, timeout: TimeInterval = 10,
                           file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        let met = condition()
        XCTAssertTrue(met, "timed out waiting for \(what)", file: file, line: line)
        return met
    }

    // MARK: - Stream multiplexing (protocol v2)

    /// Splits the server->client byte stream into WebSocket frames, skipping
    /// the HTTP upgrade response that precedes them. Reuses the production
    /// decoder rather than hand-rolling a second frame parser in the tests.
    private func serverFrames(_ raw: Data) -> [WebSocketFrameDecoder.Frame] {
        var body = raw
        if let headerEnd = raw.range(of: Data("\r\n\r\n".utf8)) {
            body = Data(raw.suffix(from: headerEnd.upperBound))
        }
        return WebSocketFrameDecoder().feed(body)
    }

    /// Protocol v2 multiplexes several panes over one socket by prefixing
    /// every binary frame — in both directions — with a one-byte stream id.
    /// Two panes attached on streams 0 and 1 must each get their own input
    /// and see only their own output; a prefix that was dropped, ignored, or
    /// applied to the wrong session would cross the two panes' bytes.
    ///
    /// Everything is written in ONE `write(2)`, so the two attaches and both
    /// input frames land in a single server-side receive batch — the same
    /// batching that exposed the original attach/binary ordering race.
    func testBinaryFramesAreMultiplexedByStreamId() throws {
        guard let client = RawSocketClient(port: server.boundPort!) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { client.close() }

        var blob = upgradeRequest()
        blob.append(maskedClientFrame(
            opcode: 1, payload: Data(#"{"type":"auth","token":"\#(token)"}"#.utf8)))
        blob.append(maskedClientFrame(
            opcode: 1,
            payload: Data(#"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#.utf8)))
        blob.append(maskedClientFrame(
            opcode: 1,
            payload: Data(#"{"type":"attach","target":"%2","streamId":1,"cols":80,"rows":24}"#.utf8)))
        var inputA = Data([0])
        inputA.append(Data("A-marco\n".utf8))
        var inputB = Data([1])
        inputB.append(Data("B-marco\n".utf8))
        blob.append(maskedClientFrame(opcode: 2, payload: inputA))
        blob.append(maskedClientFrame(opcode: 2, payload: inputB))

        var received = Data()
        runBlockingOnBackground(timeout: 25) {
            client.writeAll(blob)
            received = client.readUntil(timeout: 20) {
                let text = String(decoding: $0, as: UTF8.self)
                return text.contains("A-marco") && text.contains("B-marco")
            }
        }

        var byStream: [UInt8: Data] = [:]
        for frame in serverFrames(received) where frame.opcode == .binary {
            guard let streamId = frame.payload.first else {
                XCTFail("server sent a binary frame with no stream-id prefix")
                continue
            }
            byStream[streamId, default: Data()].append(Data(frame.payload.dropFirst()))
        }
        let stream0 = String(decoding: byStream[0] ?? Data(), as: UTF8.self)
        let stream1 = String(decoding: byStream[1] ?? Data(), as: UTF8.self)
        XCTAssertTrue(stream0.contains("A-marco"),
                      "pane %1's echo never came back on stream 0")
        XCTAssertTrue(stream1.contains("B-marco"),
                      "pane %2's echo never came back on stream 1")
        XCTAssertFalse(stream0.contains("B-marco"), "pane %2's output leaked onto stream 0")
        XCTAssertFalse(stream1.contains("A-marco"), "pane %1's output leaked onto stream 1")
    }

    /// The stream-id prefix is mandatory, so a binary frame with an empty
    /// payload carries no addressable stream at all. Treated like any other
    /// framing violation: `error{code:"protocol"}` and close, rather than
    /// silently dropped (which would let a buggy client write into a pane it
    /// never named).
    func testEmptyBinaryFrameIsAProtocolError() throws {
        guard let client = RawSocketClient(port: server.boundPort!) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { client.close() }

        var blob = upgradeRequest()
        blob.append(maskedClientFrame(
            opcode: 1, payload: Data(#"{"type":"auth","token":"\#(token)"}"#.utf8)))
        blob.append(maskedClientFrame(opcode: 2, payload: Data()))

        var received = Data()
        runBlockingOnBackground(timeout: 15) {
            client.writeAll(blob)
            received = client.readUntil(timeout: 10) {
                String(decoding: $0, as: UTF8.self).contains(#""code":"protocol""#)
            }
        }
        XCTAssertTrue(String(decoding: received, as: UTF8.self).contains(#""code":"protocol""#),
                      "an unaddressed binary frame was accepted")
        XCTAssertTrue(client.waitForClose(timeout: 5),
                      "the connection was not closed after the protocol violation")
    }

    // MARK: - Two real clients over the genuine async main hop

    /// Covers the writer-ownership rule end to end, through two real
    /// WebSocket clients and the broker's real `DispatchQueue.main` hop.
    ///
    /// A attaches, B attaches (B is the writer), then **A** resizes — which
    /// applies A's grid to the pty and, per the design's "most recent
    /// attach/resize sets the grid" rule, makes A the writer. When A then
    /// detaches, the pty must be handed back to B's grid. Before the fix
    /// `.resize` never touched the attach order, so A's detach re-applied
    /// nothing and B was left rendering into a pty sized for a client that
    /// had already left.
    func testResizeThenDetachHandsGridBackToRemainingClient() throws {
        let port = server.boundPort!
        let clientA = WSTestClient(port: port)
        let clientB = WSTestClient(port: port)
        defer { clientA.close(); clientB.close() }

        clientA.send(#"{"type":"auth","token":"\#(token)"}"#)
        waitUntil("client A authed") { clientA.sawText(containing: #""type":"authed""#) }
        clientA.send(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#)
        waitUntil("client A attached") { clientA.sawText(containing: #""type":"attached""#) }
        waitUntil("pty at A's grid") { self.session.gridForTesting().cols == 90 }

        clientB.send(#"{"type":"auth","token":"\#(token)"}"#)
        waitUntil("client B authed") { clientB.sawText(containing: #""type":"authed""#) }
        clientB.send(#"{"type":"attach","target":"%1","streamId":0,"cols":100,"rows":40}"#)
        waitUntil("client B attached") { clientB.sawText(containing: #""type":"attached""#) }
        waitUntil("pty at B's grid") { self.session.gridForTesting().cols == 100 }

        // A resizes: the pty follows A, so A is now the writer.
        clientA.send(#"{"type":"resize","streamId":0,"cols":70,"rows":20}"#)
        waitUntil("pty at A's resized grid") { self.session.gridForTesting().cols == 70 }

        clientA.close()
        waitUntil("grid handed back to the remaining client") {
            self.session.gridForTesting().cols == 100
        }
        XCTAssertEqual(session.gridForTesting().rows, 40)
    }

    // MARK: - Output backpressure

    /// A client that stops reading while output flows must be told
    /// `lagging` and closed, not allowed to grow Network.framework's send
    /// buffers without bound. Recovery is the web client's normal
    /// auto-reconnect + re-attach (which replays the ring), so dropping it
    /// is cheap.
    ///
    /// The client's SO_RCVBUF is deliberately tiny so the server's send path
    /// stalls after a predictable ~100 KB rather than after however much the
    /// loopback auto-tuner is willing to buffer, and the cap is overridden
    /// down from 8 MB for the same reason. Output is driven from the control
    /// plane rather than pty traffic to keep the test about the send path
    /// only.
    ///
    /// A run of `list` requests, **not** `tabsChanged()`: broadcasts are
    /// coalesced and dropped when byte-identical (see
    /// `RemoteBroker.broadcastSessions`), so a loop of them over an
    /// unchanging tab tree is one frame on the wire and no backlog at all.
    /// `list` is a request with an answer owed to it, so each one is a send —
    /// which is what this test needs and, for its purposes, what
    /// `tabsChanged()` used to be.
    func testSlowClientIsDroppedWithLaggingError() throws {
        server.maxOutstandingBytesOverride = 64 * 1024
        guard let client = RawSocketClient(port: server.boundPort!,
                                           receiveBufferBytes: 2048) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { client.close() }

        var blob = upgradeRequest()
        blob.append(maskedClientFrame(
            opcode: 1, payload: Data(#"{"type":"auth","token":"\#(token)"}"#.utf8)))
        blob.append(maskedClientFrame(
            opcode: 1,
            payload: Data(#"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#.utf8)))

        // ~2000 answers of a couple of hundred bytes each — an order of
        // magnitude past the 64 KB cap — while the requests themselves are
        // ~20 bytes apiece, so the client's own writes stay small enough to
        // sit in the socket buffers even after the server stops reading it.
        var storm = Data()
        for _ in 0..<2000 {
            storm.append(maskedClientFrame(
                opcode: 1, payload: Data(#"{"type":"list"}"#.utf8)))
        }

        var received = Data()
        let done = expectation(description: "backpressure")
        DispatchQueue.global().async {
            client.writeAll(blob)
            _ = client.readUntil(timeout: 5) {
                String(decoding: $0, as: UTF8.self).contains(#""type":"attached""#)
            }
            // From here the client reads nothing: the socket's receive
            // buffer fills, the server's sends stop completing, and
            // outstanding bytes climb past the cap. The sleep matters — the
            // requests are only *queued* onto main by the read path, so
            // reading again straight away would drain the socket as fast as
            // the server filled it and no backlog would ever build.
            client.writeAll(storm)
            Thread.sleep(forTimeInterval: 5)
            received = client.readUntil(timeout: 20) {
                String(decoding: $0, as: UTF8.self).contains(#""code":"lagging""#)
            }
            done.fulfill()
        }
        // `wait(for:)` keeps the main run loop pumping, which is what
        // actually answers the `list` requests.
        wait(for: [done], timeout: 60)

        XCTAssertTrue(String(decoding: received, as: UTF8.self).contains(#""code":"lagging""#),
                      "a client that stopped reading was never dropped for lagging")
        XCTAssertTrue(client.waitForClose(timeout: 5),
                      "a lagging client was told so but never disconnected")
    }

    // MARK: - Liveness

    /// A phone that locks or leaves Wi-Fi takes its TCP connection half-open
    /// — no FIN, no error. Without a liveness probe the server keeps it
    /// attached forever, and because an attached connection owns the pane's
    /// grid, the user at the Mac finds that pane wedged at the phone's size.
    /// Simulated here by a client that attaches and then goes completely
    /// silent (never answering the server's pings): the server must drop it
    /// and the local grid must come back.
    func testUnresponsiveClientIsDroppedAndLocalGridRestored() throws {
        server.pingIntervalOverride = 0.25 // dropped after 3 intervals of silence
        session.setLocalGrid(cols: 200, rows: 50)

        guard let client = RawSocketClient(port: server.boundPort!) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { client.close() }

        var blob = upgradeRequest()
        blob.append(maskedClientFrame(
            opcode: 1, payload: Data(#"{"type":"auth","token":"\#(token)"}"#.utf8)))
        blob.append(maskedClientFrame(
            opcode: 1,
            payload: Data(#"{"type":"attach","target":"%1","streamId":0,"cols":90,"rows":30}"#.utf8)))

        let attached = expectation(description: "attached")
        DispatchQueue.global().async {
            client.writeAll(blob)
            _ = client.readUntil(timeout: 5) {
                String(decoding: $0, as: UTF8.self).contains(#""type":"attached""#)
            }
            attached.fulfill()
        }
        wait(for: [attached], timeout: 15)
        waitUntil("pty at the remote grid") { self.session.gridForTesting().cols == 90 }

        // The client now sends nothing at all — pings go unanswered.
        waitUntil("local grid restored after the dead client is reaped", timeout: 15) {
            self.session.gridForTesting().cols == 200
        }
        XCTAssertEqual(session.gridForTesting().rows, 50)
    }

    // MARK: - (a) Retain-cycle / leak regression

    /// Guards the `onFinish` retain cycle found in review: `accept()`
    /// closed over `handler` itself (not just its id), so the dictionary
    /// entry was removed on disconnect but the `ConnectionHandler` — and
    /// its up-to-32MB of decoder/HTTP buffers — never deallocated. An
    /// unauthenticated peer could leak unbounded memory just by opening
    /// and dropping connections.
    func testConnectionHandlerDeallocatesAfterDisconnect() throws {
        weak var weakHandler: AnyObject?
        let created = expectation(description: "handler created")
        server.onHandlerCreated = { handler in
            weakHandler = handler
            created.fulfill()
        }

        let url = URL(string: "http://127.0.0.1:\(server.boundPort!)/")!
        let got = expectation(description: "http")
        let task = URLSession.shared.dataTask(with: url) { _, _, _ in got.fulfill() }
        task.resume()
        wait(for: [got, created], timeout: 5)

        let deadline = Date().addingTimeInterval(5)
        while weakHandler != nil, Date() < deadline {
            usleep(50_000)
            RunLoop.current.run(until: Date())
        }
        XCTAssertNil(weakHandler, "ConnectionHandler leaked — retain cycle via onFinish")
    }

    // MARK: - (b) Deterministic ordering regression (single write(2))

    /// Blocking raw-socket I/O (poll/read in a loop) must not run directly
    /// on the test's own thread when the assertion depends on server-side
    /// work deferred onto `DispatchQueue.main` — `testOrderingRegressionSingleWrite`
    /// below is exactly that case: the attach/binary handling it's checking
    /// for is the work `RemoteBroker` defers via `broker.main`. XCTest runs
    /// test methods on the main thread, and a busy poll/read loop there —
    /// unlike `wait(for:)`, which keeps pumping the main run loop — would
    /// starve `DispatchQueue.main` and self-deadlock: the very thing the
    /// test is waiting to observe would never get a chance to run. Running
    /// `work` on a background queue and synchronizing via an expectation
    /// avoids that entirely.
    private func runBlockingOnBackground(timeout: TimeInterval, _ work: @escaping () -> Void) {
        let done = expectation(description: "background socket work")
        DispatchQueue.global().async {
            work()
            done.fulfill()
        }
        wait(for: [done], timeout: timeout)
    }

    /// The upgrade request, `auth`, `attach`, and a `polo` binary frame are
    /// written in ONE `write(2)` call, so they are far more likely to land
    /// in a single server-side `NWConnection.receive` batch than anything
    /// URLSessionWebSocketTask can force in-process — and, because the
    /// upgrade response's `\r\n\r\n` and the WS frames are in the SAME
    /// buffer, this also exercises `route()`'s "leftover bytes after 101"
    /// branch, which `testWebSocketAuthAttachEcho` never hits (URLSession
    /// always writes the WS frames in a separate call after the HTTP
    /// upgrade completes). This is exactly the batching that exposed the
    /// attach/binary ordering race fixed by moving `RemoteBroker
    /// .handleBinary` onto the same `broker.main` hop as `handleText`.
    func testOrderingRegressionSingleWrite() throws {
        guard let client = RawSocketClient(port: server.boundPort!) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { client.close() }

        var blob = upgradeRequest()
        blob.append(maskedClientFrame(opcode: 1, payload: Data(#"{"type":"auth","token":"\#(token)"}"#.utf8)))
        blob.append(maskedClientFrame(opcode: 1, payload: Data(#"{"type":"attach","target":"%1","streamId":0,"cols":80,"rows":24}"#.utf8)))
        blob.append(maskedClientFrame(opcode: 2,
                                      payload: Data([0]) + Data("polo\n".utf8)))

        var received = Data()
        runBlockingOnBackground(timeout: 15) {
            client.writeAll(blob)
            received = client.readUntil(timeout: 10) {
                String(decoding: $0, as: UTF8.self).contains("polo")
            }
        }
        let text = String(decoding: received, as: UTF8.self)
        XCTAssertTrue(text.contains("101 Switching Protocols"))
        XCTAssertTrue(text.contains(#""type":"attached""#))
        XCTAssertTrue(text.contains("polo"), "echo never arrived — attach/binary ordering regressed")
    }

    // MARK: - (c) HTTP path traversal matrix

    private func rawHTTPResponse(requestLine: String) -> String {
        guard let client = RawSocketClient(port: server.boundPort!) else { return "" }
        defer { client.close() }
        let request = Data((requestLine + "\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n").utf8)
        client.writeAll(request)
        let response = client.readUntil(timeout: 3) {
            $0.range(of: Data("\r\n\r\n".utf8)) != nil
        }
        return String(decoding: response, as: UTF8.self)
    }

    func testPathTraversalMatrix() throws {
        let rejected = [
            "GET /../secret HTTP/1.1",
            "GET /%2e%2e%2fsecret HTTP/1.1",
            "GET /.. HTTP/1.1",
            "GET //etc/passwd HTTP/1.1",
            "POST /index.html HTTP/1.1",
        ]
        for requestLine in rejected {
            let response = rawHTTPResponse(requestLine: requestLine)
            XCTAssertTrue(response.contains("404"),
                          "\(requestLine) -> expected 404, got: \(response.prefix(60))")
            XCTAssertFalse(response.contains("<html>quikterm</html>"),
                           "\(requestLine) -> leaked static file contents")
        }

        // A query string must not defeat the static lookup — this exercises
        // HTTPRequest.parse's `?`-stripping, which the other tests never
        // touch.
        let url = URL(string: "http://127.0.0.1:\(server.boundPort!)/index.html?v=1")!
        let got = expectation(description: "query string")
        URLSession.shared.dataTask(with: url) { _, response, _ in
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            got.fulfill()
        }.resume()
        wait(for: [got], timeout: 5)
    }

    // MARK: - (d) Failed decoder closes the connection

    /// A declared frame length above `WebSocketFrameDecoder.maxFrameSize`
    /// (16 MB) must flip `failed`, and the server must respond with a
    /// close frame and then actually close the socket — not keep feeding
    /// the decoder or leave the connection dangling.
    func testFailedDecoderSendsCloseAndDisconnects() throws {
        guard let client = RawSocketClient(port: server.boundPort!) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { client.close() }
        client.writeAll(upgradeRequest())
        // Drain the 101 response + hello frame (content-based, not a byte
        // count: the exact framing size isn't this test's concern).
        _ = client.readUntil(timeout: 2) {
            String(decoding: $0, as: UTF8.self).contains(#""type":"hello""#)
        }

        // FIN=1, opcode=binary(2); MASK=1, len-marker=127 (8-byte extended
        // length follows); declare an oversized length. No mask key or
        // payload bytes are needed — WebSocketFrameDecoder rejects the
        // declared length before requiring the rest of the frame.
        var malformed = Data([0x82, 0xFF])
        var hugeLenBE = UInt64(100_000_000).bigEndian
        withUnsafeBytes(of: &hugeLenBE) { malformed.append(contentsOf: $0) }
        client.writeAll(malformed)

        let response = client.readUntil(timeout: 5) {
            $0.range(of: Data([0x88, 0x00])) != nil
        }
        XCTAssertNotNil(response.range(of: Data([0x88, 0x00])),
                        "expected an empty close frame (0x88 0x00)")
        XCTAssertTrue(client.waitForClose(timeout: 5),
                     "connection was not closed after the protocol violation")
    }

    // MARK: - (e) Pre-auth deadline

    /// A connection that upgrades but never authenticates must be
    /// cancelled after the deadline — otherwise an unauthenticated peer
    /// can hold a socket (and this handler's buffers) open indefinitely.
    func testUnauthenticatedConnectionCancelledAfterDeadline() throws {
        server.authDeadlineOverride = 0.5
        guard let client = RawSocketClient(port: server.boundPort!) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { client.close() }
        client.writeAll(upgradeRequest())
        // Drain 101 + hello; never send auth.
        _ = client.readUntil(timeout: 2) {
            String(decoding: $0, as: UTF8.self).contains(#""type":"hello""#)
        }

        XCTAssertTrue(client.waitForClose(timeout: 5),
                     "unauthenticated connection was not cancelled after the deadline")
    }

    /// Before the fix, `scheduleAuthDeadline()` was only called after a
    /// successful WebSocket upgrade — a peer that completes the TCP
    /// handshake and then sends nothing at all (`nc host port`, no input)
    /// never reaches that call, so it could hold its `handlers` slot
    /// forever. Combined with `maxConnections`, enough such idle
    /// connections permanently lock out the legitimate user (Important,
    /// found in review). The deadline is now scheduled from `start()`
    /// (connection acceptance), so it must cover this pre-upgrade,
    /// never-sent-a-byte case too.
    func testIdleConnectionCancelledBeforeUpgrade() throws {
        server.authDeadlineOverride = 0.5
        guard let client = RawSocketClient(port: server.boundPort!) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { client.close() }
        // Deliberately never write anything.
        XCTAssertTrue(client.waitForClose(timeout: 5),
                     "an idle pre-upgrade connection was not cancelled after the deadline")
    }

    // MARK: - (g) Origin checks on the upgrade

    func testMatchingOriginAllowsUpgrade() throws {
        let port = server.boundPort!
        guard let client = RawSocketClient(port: port) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { client.close() }
        client.writeAll(upgradeRequest(host: "127.0.0.1:\(port)", origin: "http://127.0.0.1:\(port)"))
        let response = client.readUntil(timeout: 3) { $0.range(of: Data("\r\n\r\n".utf8)) != nil }
        XCTAssertTrue(String(decoding: response, as: UTF8.self).contains("101 Switching Protocols"))
    }

    func testMismatchedOriginRejectsUpgrade() throws {
        let port = server.boundPort!
        guard let client = RawSocketClient(port: port) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { client.close() }
        client.writeAll(upgradeRequest(host: "127.0.0.1:\(port)", origin: "http://evil.com"))
        let response = client.readUntil(timeout: 3) { $0.range(of: Data("\r\n\r\n".utf8)) != nil }
        XCTAssertTrue(String(decoding: response, as: UTF8.self).contains("400 Bad Request"))
    }

    /// `Host`/`Origin` matching in `originAllowed` is a pure header-string
    /// comparison — the underlying TCP transport (IPv4 loopback here) is
    /// irrelevant to it — so this exercises the IPv6-bracket-matching fix
    /// without needing an actual IPv6 socket. Before the fix, `URL.host`
    /// stripping the brackets from an IPv6 literal meant this exact
    /// same-origin request would be rejected — concretely, a user browsing
    /// to their Tailscale IPv6 address (fd7a::/48) could never connect.
    func testIPv6LiteralOriginAllowsUpgrade() throws {
        let port = server.boundPort!
        guard let client = RawSocketClient(port: port) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { client.close() }
        client.writeAll(upgradeRequest(host: "[::1]:\(port)", origin: "http://[::1]:\(port)"))
        let response = client.readUntil(timeout: 3) { $0.range(of: Data("\r\n\r\n".utf8)) != nil }
        XCTAssertTrue(String(decoding: response, as: UTF8.self).contains("101 Switching Protocols"))
    }

    // MARK: - (h) Connection cap + eviction

    /// Pins the cap/eviction semantics the pre-upgrade deadline (item 1)
    /// relies on: fill every slot, confirm the next connection is
    /// rejected, then confirm freeing one slot admits a new connection —
    /// the cap is a rolling limit, not a one-time lockout.
    func testConnectionCapRejectsBeyondLimitThenAdmitsAfterEviction() throws {
        var clients: [RawSocketClient] = []
        for _ in 0..<RemoteServer.maxConnections {
            guard let c = RawSocketClient(port: server.boundPort!) else {
                XCTFail("could not open raw socket")
                return
            }
            clients.append(c)
        }
        defer { clients.forEach { $0.close() } }
        // Let `accept()` (its own queue) register all of them before
        // probing the cap with one more.
        usleep(300_000)

        guard let overflow = RawSocketClient(port: server.boundPort!) else {
            XCTFail("could not open raw socket")
            return
        }
        XCTAssertTrue(overflow.waitForClose(timeout: 3),
                     "the (maxConnections + 1)th connection should be rejected while the cap is full")
        overflow.close()

        // Free a slot, then confirm a new connection is admitted.
        clients[0].close()
        clients.removeFirst()
        usleep(300_000)

        guard let admitted = RawSocketClient(port: server.boundPort!) else {
            XCTFail("could not open raw socket")
            return
        }
        defer { admitted.close() }
        admitted.writeAll(upgradeRequest())
        let response = admitted.readUntil(timeout: 3) { $0.range(of: Data("\r\n\r\n".utf8)) != nil }
        XCTAssertTrue(String(decoding: response, as: UTF8.self).contains("101 Switching Protocols"),
                     "a new connection should be admitted once a slot frees up")
    }
}
