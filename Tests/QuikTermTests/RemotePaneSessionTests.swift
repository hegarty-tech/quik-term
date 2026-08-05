import XCTest
@testable import QuikTermCore
@testable import QuikTermMuxShared

final class RemotePaneSessionTests: XCTestCase {
    /// Same helper as `PtySessionRelayTests`: a bounded receive timeout so a
    /// regression fails this test instead of hanging the suite in read(2).
    private func connect(_ path: String) -> Int32 {
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard var addr = UnixSocketAddress.make(path: path) else {
            XCTFail("socket path too long: \(path)")
            return sock
        }
        let rc = UnixSocketAddress.withSockaddr(&addr) {
            Darwin.connect(sock, $0, UnixSocketAddress.size)
        }
        XCTAssertEqual(rc, 0, "connect to \(path)")
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        return sock
    }

    /// Spins (on the calling thread) until `condition` holds or `timeout`
    /// elapses. Every callback under test fires on the session's own serial
    /// queue — never on main — so blocking the test thread here cannot
    /// starve the thing it is waiting for.
    private func wait(_ timeout: TimeInterval = 5,
                      until condition: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { usleep(20_000) }
    }

    /// Reads `.data` frames from `sock` until `seen` contains `needle` or 5s
    /// elapse. `connect` gave `sock` a 1s receive timeout, so a stalled read
    /// returns EAGAIN and the deadline is re-checked instead of parking the
    /// suite inside read(2) forever.
    private func readUntilContains(_ sock: Int32, _ decoder: MuxFrameDecoder,
                                   _ seen: inout Data, needle: String) {
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(5)
        while !String(decoding: seen, as: UTF8.self).contains(needle),
              Date() < deadline {
            let n = read(sock, &buf, buf.count)
            guard n > 0 else {
                if n == 0 { return } // EOF: no more data is ever coming
                continue
            }
            for f in decoder.feed(Data(buf[0..<n])) {
                if case .data(let d) = f { seen.append(d) }
            }
        }
    }

    // MARK: - Relay -> peer

    func testRelayBytesBecomeOutboundBytes() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let outbound = Locked(Data())
        session.onOutbound = { data in outbound.with { $0.append(data) } }

        let sock = connect(session.socketPath)
        defer { close(sock) }
        let frame = MuxFrameCodec.encode(.data(Data("typed\n".utf8)))
        frame.withUnsafeBytes { _ = write(sock, $0.baseAddress, $0.count) }

        wait { String(decoding: outbound.value, as: UTF8.self).contains("typed") }
        XCTAssertTrue(String(decoding: outbound.value, as: UTF8.self).contains("typed"))
    }

    func testWinsizeFramesBecomeResizeCallbacks() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let grid = Locked<(UInt16, UInt16)?>(nil)
        let outbound = Locked(Data())
        session.onResize = { cols, rows in grid.set((cols, rows)) }
        session.onOutbound = { data in outbound.with { $0.append(data) } }

        let sock = connect(session.socketPath)
        defer { close(sock) }
        let frame = MuxFrameCodec.encode(.winsize(cols: 150, rows: 42))
        frame.withUnsafeBytes { _ = write(sock, $0.baseAddress, $0.count) }

        wait { grid.value != nil }
        XCTAssertEqual(grid.value?.0, 150)
        XCTAssertEqual(grid.value?.1, 42)
        // A winsize frame is control, not keystrokes: forwarding it as
        // outbound bytes would inject "\0\u{96}\0*" into the peer's shell.
        XCTAssertTrue(outbound.value.isEmpty,
                      "winsize must not be reported as terminal input")
    }

    // MARK: - Peer -> relay

    func testDeliveredBytesReachTheRelayAsDataFrames() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let sock = connect(session.socketPath)
        defer { close(sock) }
        wait { session.isRelayConnectedForTesting }

        session.deliver(Data("from peer\n".utf8))

        let decoder = MuxFrameDecoder()
        var seen = Data()
        readUntilContains(sock, decoder, &seen, needle: "from peer")
        XCTAssertTrue(String(decoding: seen, as: UTF8.self).contains("from peer"))
    }

    /// The peer's attach snapshot routinely arrives before ghostty has even
    /// spawned its relay helper (a WebSocket round trip beats process spawn
    /// + surface init). Dropping those bytes leaves a permanently blank
    /// mirrored pane until the peer's shell happens to emit something else,
    /// so they are held and replayed on connect — exactly what
    /// `PtySession`'s ring replay does for a local shell's first prompt.
    func testBytesDeliveredBeforeTheRelayConnectsAreReplayed() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        XCTAssertFalse(session.isRelayConnectedForTesting)

        session.deliver(Data("snapshot\n".utf8))

        let sock = connect(session.socketPath)
        defer { close(sock) }
        let decoder = MuxFrameDecoder()
        var seen = Data()
        readUntilContains(sock, decoder, &seen, needle: "snapshot")
        XCTAssertTrue(String(decoding: seen, as: UTF8.self).contains("snapshot"),
                      "pre-connect bytes must be replayed once the relay attaches")
    }

    /// `backlogCapacity` is a real bound, not decoration. The ring holds what
    /// arrived before the relay did, and a pane whose ghostty helper never
    /// appears (or appears minutes later) would otherwise accumulate the
    /// peer's entire output for the life of the tab. Past the cap the OLDEST
    /// bytes go — the newest screen is what the user needs to see.
    func testTheBacklogReplayIsTruncatedToItsCapacity() throws {
        let session = try RemotePaneSession(streamId: 0, backlogCapacity: 8)
        defer { session.close() }
        session.deliver(Data("0123456789ABCDEF".utf8)) // 16 bytes, twice the cap
        // A barrier, not a sleep: `isRelayConnectedForTesting` runs on the
        // session's own serial queue, so it cannot return until the `deliver`
        // queued above has already run. Connecting before that lands would
        // make this test race the replay it is asserting on.
        XCTAssertFalse(session.isRelayConnectedForTesting)

        let sock = connect(session.socketPath)
        defer { close(sock) }
        let decoder = MuxFrameDecoder()
        var seen = Data()
        readUntilContains(sock, decoder, &seen, needle: "89ABCDEF")
        XCTAssertEqual(String(decoding: seen, as: UTF8.self), "89ABCDEF",
                       "the replay must be the last backlogCapacity bytes, no more")
    }

    // MARK: - Backpressure

    /// A relay that has stopped reading with its socket still open — ghostty
    /// wedged, or gone without closing — must not be buffered indefinitely.
    /// Past `pendingCap` the relay is dropped and the controller told, so the
    /// mirror detaches instead of the app growing by the peer's whole output.
    ///
    /// Deadline-bounded throughout: the writes are non-blocking by
    /// construction and the wait has an explicit timeout, so a regression
    /// fails this test rather than parking the suite.
    func testARelayThatNeverReadsIsDroppedOnceThePendingCapIsPassed() throws {
        // A tiny backlog so the ring's front-trim does not dominate the test;
        // the cap under test is `pendingWrite`'s, not the ring's.
        let session = try RemotePaneSession(streamId: 0, backlogCapacity: 1024)
        defer { session.close() }
        let closed = Locked(false)
        session.onRelayClosed = { closed.set(true) }

        let sock = connect(session.socketPath)
        defer { close(sock) }
        wait { session.isRelayConnectedForTesting }

        // 8 MB, past the 4 MB cap even after the socket buffer has taken all
        // it will. Nothing ever reads `sock`.
        let chunk = Data(repeating: 0x41, count: 64 * 1024)
        for _ in 0..<128 { session.deliver(chunk) }

        wait { closed.value }
        XCTAssertTrue(closed.value,
                      "past the cap the relay must be dropped, not buffered forever")
        XCTAssertFalse(session.isRelayConnectedForTesting)
    }

    /// The relay fd is non-blocking, so a payload larger than the socket
    /// buffer is written in pieces across several `EAGAIN`s and a
    /// `DispatchSourceWrite`. Every piece must land, once, in order: a
    /// remainder dropped or re-sent from the wrong offset desynchronises the
    /// length-prefixed mux stream, and the damage shows up as garbage in the
    /// pane rather than as an error anywhere.
    ///
    /// The reader here is deliberately slow (small reads with a pause), which
    /// is what keeps the socket buffer full and forces that path.
    func testALargeFrameReachesASlowReaderIntact() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let sock = connect(session.socketPath)
        defer { close(sock) }
        wait { session.isRelayConnectedForTesting }

        // Position-dependent content: a payload of one repeated byte would
        // still look intact if a chunk were duplicated or dropped.
        var payload = Data(count: 512 * 1024)
        for i in payload.indices { payload[i] = UInt8((i &* 31 &+ 7) & 0xFF) }
        session.deliver(payload)

        let decoder = MuxFrameDecoder()
        var received = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(20)
        while received.count < payload.count, Date() < deadline {
            // `connect` gave `sock` a 1s receive timeout, so a stall returns
            // EAGAIN and the deadline is re-checked rather than parking the
            // suite inside read(2).
            let n = read(sock, &buf, buf.count)
            if n == 0 { break } // EOF: nothing more is coming
            guard n > 0 else { continue }
            for frame in decoder.feed(Data(buf[0..<n])) {
                if case .data(let d) = frame { received.append(d) }
            }
            usleep(500)
        }
        XCTAssertEqual(received.count, payload.count)
        XCTAssertEqual(received, payload,
                       "a short write must not lose, duplicate or reorder bytes")
    }

    // MARK: - Lifecycle

    /// The relay socket closing must be observable, so the controller can
    /// send `detach` — and must NOT be reported as terminal output.
    func testRelayDisconnectFiresOnRelayClosed() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let closed = Locked(false)
        session.onRelayClosed = { closed.set(true) }
        let sock = connect(session.socketPath)
        wait { session.isRelayConnectedForTesting }
        close(sock)
        wait { closed.value }
        XCTAssertTrue(closed.value)
        XCTAssertFalse(session.isRelayConnectedForTesting)
    }

    /// `close()` means *detach*, not terminate, and it is the caller's own
    /// action: firing `onRelayClosed` from it would make the controller send
    /// a second `detach` for a mirror it already tore down.
    func testCloseDoesNotFireOnRelayClosed() throws {
        let session = try RemotePaneSession(streamId: 0)
        let closed = Locked(false)
        session.onRelayClosed = { closed.set(true) }
        let sock = connect(session.socketPath)
        defer { close(sock) }
        wait { session.isRelayConnectedForTesting }

        session.close()
        session.close() // idempotent: a second close must not throw or crash
        usleep(200_000) // let any (incorrect) queued callback land
        XCTAssertFalse(closed.value, "a local close is not a peer-visible event")
    }

    /// `close()` is reachable from inside `onRelayClosed`, which runs on the
    /// session's own serial queue. A naive `queue.sync` there deadlocks the
    /// session queue forever (and the 5s wait below would then fail).
    func testCloseFromInsideACallbackDoesNotDeadlock() throws {
        let session = try RemotePaneSession(streamId: 0)
        let done = Locked(false)
        session.onRelayClosed = { [weak session] in
            session?.close()
            done.set(true)
        }
        let sock = connect(session.socketPath)
        wait { session.isRelayConnectedForTesting }
        close(sock)

        wait { done.value }
        XCTAssertTrue(done.value, "close() from a callback must run inline, not deadlock")
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.socketPath))
    }

    /// A ghostty re-spawn reconnects to the same socket. The stale relay is
    /// replaced (its fd closed) and, because a live relay took its place,
    /// that replacement is not a detach.
    func testSecondRelayReplacesTheFirstWithoutReportingADetach() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let closed = Locked(false)
        session.onRelayClosed = { closed.set(true) }

        let first = connect(session.socketPath)
        defer { close(first) }
        wait { session.isRelayConnectedForTesting }

        let second = connect(session.socketPath)
        defer { close(second) }

        // The replaced relay's connection must end in EOF. Drain rather than
        // asserting the *first* read is 0: bytes written before the swap are
        // legitimately still queued on that socket, and a closed unix socket
        // hands them over before reporting EOF. `first`'s 1s receive timeout
        // bounds each read, so a leaked fd fails here instead of hanging.
        var atEOF = false
        var probe = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(5)
        while !atEOF, Date() < deadline {
            if read(first, &probe, probe.count) == 0 { atEOF = true }
        }
        XCTAssertTrue(atEOF, "the replaced relay's connection must be closed")
        XCTAssertFalse(closed.value, "a replacement is not a detach")

        // With the swap now definitely complete, the new relay is the one
        // that receives delivered bytes.
        session.deliver(Data("after respawn\n".utf8))
        let decoder = MuxFrameDecoder()
        var seen = Data()
        readUntilContains(second, decoder, &seen, needle: "after respawn")
        XCTAssertTrue(String(decoding: seen, as: UTF8.self).contains("after respawn"),
                      "the new relay must receive delivered bytes")
    }

    /// close() must unlink the socket: a stale entry would leak one file per
    /// mirrored pane for the life of the process.
    func testCloseUnlinksTheSocket() throws {
        let session = try RemotePaneSession(streamId: 0)
        let path = session.socketPath
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        session.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testDeliverAfterCloseIsIgnored() throws {
        let session = try RemotePaneSession(streamId: 0)
        let sock = connect(session.socketPath)
        defer { close(sock) }
        wait { session.isRelayConnectedForTesting }
        session.close()
        session.deliver(Data("too late\n".utf8)) // must not write to a closed fd
        usleep(200_000)
        XCTAssertFalse(session.isRelayConnectedForTesting)
    }

    // MARK: - The relay fd's lifetime

    /// **The bug.** Two dispatch sources are registered on the accepted relay
    /// fd — the read source always, the write source whenever a short write
    /// parks a remainder — and teardown cancelled both while only the *read*
    /// source's cancel handler closed the fd. `cancel()` is asynchronous and
    /// the two unregistrations are not ordered against each other, so the read
    /// handler could close a descriptor the write source was still registered
    /// on. libdispatch's own header warns about exactly that.
    ///
    /// Reachable on the ordinary path: a backlogged relay short-writes,
    /// `EAGAIN` arms the write source, the relay dies, EOF tears it all down.
    ///
    /// **What is asserted.** The write source takes a hold on the fd (the fix
    /// itself — without it the count stays at the session's own hold plus the
    /// read source's), and the close happens strictly *after* both sources have
    /// reported their own cancellation. The second assertion is the guarantee;
    /// the first is what makes it hold whatever order libdispatch picks.
    func testTheRelayFDIsNotClosedWhileAWriteSourceIsStillRegisteredOnIt() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let steps = Locked([String]())
        session.onRelayTeardownStep = { step in steps.with { $0.append(step) } }

        let sock = connect(session.socketPath)
        defer { close(sock) }
        wait { session.isRelayConnectedForTesting }

        // Nothing ever reads `sock`, so the socket buffer fills, the write
        // short-writes, and `armWriteSource` runs. Well under the 4 MB cap, so
        // the relay is not dropped and the source stays armed.
        let chunk = Data(repeating: 0x41, count: 64 * 1024)
        for _ in 0..<16 { session.deliver(chunk) }
        wait { session.relayFDHoldersForTesting >= 3 }
        XCTAssertEqual(session.relayFDHoldersForTesting, 3,
                       "the session, the read source and the write source each hold the fd")

        session.close()

        wait { steps.value.contains("closed") }
        let log = steps.value
        XCTAssertEqual(log.last, "closed",
                       "the fd must be closed only after every source let go: \(log)")
        XCTAssertTrue(log.contains("read-source"), "\(log)")
        XCTAssertTrue(log.contains("write-source"), "\(log)")
        XCTAssertEqual(log.filter { $0 == "closed" }.count, 1, "and closed exactly once")
        XCTAssertEqual(session.relayFDHoldersForTesting, 0)
    }

    /// The ordinary "fully flushed" cancel is NOT a teardown: the write source
    /// goes away and the relay lives on. The hold count is what keeps that
    /// from being a special case — and a fix that closed the fd from the write
    /// source's cancel handler would kill a perfectly healthy relay here.
    func testAFullyFlushedWriteSourceGoesAwayWithoutClosingTheRelay() throws {
        let session = try RemotePaneSession(streamId: 0)
        defer { session.close() }
        let steps = Locked([String]())
        session.onRelayTeardownStep = { step in steps.with { $0.append(step) } }

        let sock = connect(session.socketPath)
        defer { close(sock) }
        wait { session.isRelayConnectedForTesting }

        var payload = Data(count: 512 * 1024)
        for i in payload.indices { payload[i] = UInt8((i &* 31 &+ 7) & 0xFF) }
        session.deliver(payload)

        // Drain it all, which lets `flushPending` finish and cancel the write
        // source of its own accord.
        var received = 0
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(20)
        while received < payload.count, Date() < deadline {
            let n = read(sock, &buf, buf.count)
            if n == 0 { break }
            guard n > 0 else { continue }
            received += n
        }
        wait { steps.value.contains("write-source") }

        XCTAssertFalse(steps.value.contains("closed"),
                       "a flushed write source must not take the live relay with it")
        XCTAssertTrue(session.isRelayConnectedForTesting)
        XCTAssertEqual(session.relayFDHoldersForTesting, 2,
                       "the session and the read source still hold it")
    }

    // MARK: - Socket names

    /// **The bug.** The socket path was one 32-bit random draw, and it is
    /// `unlink`ed unconditionally before `bind` (it has to be — a crash leaves a
    /// stale socket file, and `bind` refuses one). Two *live* sessions drawing
    /// the same number therefore meant the second unlinked the first's live
    /// socket, and whichever closed first deleted the other's path: a mirrored
    /// pane whose relay can never reconnect, with nothing logged anywhere.
    ///
    /// **Why the count is what it is.** A birthday collision among 32-bit draws
    /// is only ~1 run in 2^16 at 300 panes, which no test could assert on. It is
    /// a certainty at this many: 400,000 draws from 2^32 collide with
    /// probability 1 − e^(−400000²/2^33) ≈ 1 − 10^−8. So this fails against the
    /// old scheme every time it is run, and passes for a name that is unique by
    /// construction rather than by luck.
    func testTwoSocketNamesInOneRunCanNeverCollide() {
        let count = 400_000
        var seen = Set<String>(minimumCapacity: count)
        for _ in 0..<count { seen.insert(UnixSocketAddress.uniqueName(prefix: "qtpeer")) }
        XCTAssertEqual(seen.count, count, "socket names must be unique by construction")
    }

    /// And the session is actually *wired* to that name — the assertion above
    /// is worthless if `RemotePaneSession` still rolls its own. The process id
    /// is what separates two QuikTerms sharing one temp directory (the app and
    /// this test process, or a second instance under `QUIKTERM_HOME`).
    func testAPaneSocketIsNamedForThisProcessAndThisSession() throws {
        let first = try RemotePaneSession(streamId: 0)
        defer { first.close() }
        let second = try RemotePaneSession(streamId: 1)
        defer { second.close() }
        XCTAssertNotEqual(first.socketPath, second.socketPath)
        for path in [first.socketPath, second.socketPath] {
            XCTAssertTrue((path as NSString).lastPathComponent
                .hasPrefix("qtpeer-\(getpid())-"),
                          "\(path) is not scoped to this process")
        }
    }

    /// Dropping the last reference must release the socket file too — the
    /// deinit path runs the same teardown, from an arbitrary thread.
    func testDeinitUnlinksTheSocket() throws {
        var session: RemotePaneSession? = try RemotePaneSession(streamId: 3)
        let path = session!.socketPath
        XCTAssertEqual(session?.streamId, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        session = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }
}

/// The rule both session types close their relay fd by. Tested here, on a real
/// descriptor, because the race it prevents (a source still registered on a fd
/// number something else has been handed) cannot be provoked deterministically
/// — the guarantee is structural, so the structure is what is asserted.
final class RelayFileDescriptorTests: XCTestCase {
    /// A pipe's read end: a real fd whose closed-ness is observable.
    private func makeFD() -> Int32 {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&fds), 0)
        close(fds[1])
        return fds[0]
    }

    private func isOpen(_ fd: Int32) -> Bool { fcntl(fd, F_GETFD) != -1 }

    /// The whole point: with two holders out, the *first* release must not
    /// close. That is precisely what the old code did — the read source's
    /// cancel handler closed while the write source could still be registered.
    func testTheFDSurvivesUntilTheLastHolderLetsGo() {
        let fd = makeFD()
        let owner = RelayFileDescriptor(fd)   // the session's own hold
        XCTAssertTrue(owner.retain())          // the read source's
        XCTAssertTrue(owner.retain())          // the write source's
        XCTAssertEqual(owner.holders, 3)

        XCTAssertFalse(owner.release())
        XCTAssertTrue(isOpen(fd), "one release must not close a fd two others hold")
        XCTAssertFalse(owner.release())
        XCTAssertTrue(isOpen(fd))

        XCTAssertTrue(owner.release(), "the last release is the one that closes")
        XCTAssertFalse(isOpen(fd))
        XCTAssertEqual(owner.holders, 0)
    }

    /// Releases past zero must be inert. A double close is not merely untidy:
    /// the number is very likely to have been handed to something else by then.
    func testExtraReleasesDoNotCloseTwice() {
        let fd = makeFD()
        let owner = RelayFileDescriptor(fd)
        XCTAssertTrue(owner.release())
        XCTAssertFalse(owner.release())
        XCTAssertFalse(owner.release())
        XCTAssertEqual(owner.holders, 0)
    }

    /// And nothing may take a hold on a fd that is already closed — that is
    /// what stops a source being wired onto a dead number.
    func testAClosedFDCannotBeRetained() {
        let fd = makeFD()
        let owner = RelayFileDescriptor(fd)
        XCTAssertTrue(owner.release())
        XCTAssertFalse(owner.retain())
        XCTAssertEqual(owner.holders, 0)
    }
}

/// Minimal lock box so callbacks arriving on the session queue can be read
/// from the test thread without a data race.
final class Locked<T> {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ value: T) { lock.lock(); stored = value; lock.unlock() }
    /// Read-modify-write under the lock. The brief's `mutate` sketch had an
    /// empty body, which would have made the append tests assert nothing.
    func with(_ body: (inout T) -> Void) {
        lock.lock(); body(&stored); lock.unlock()
    }
}
