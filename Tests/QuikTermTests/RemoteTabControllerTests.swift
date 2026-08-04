import XCTest
import QuikTermControl
@testable import QuikTermCore
@testable import QuikTermMuxShared

final class RemoteTabControllerTests: XCTestCase {
    private func tab(_ paneIDs: [String], layout: LayoutNode? = nil,
                     title: String = "t", color: String? = nil,
                     styles: [String: PaneStyle] = [:],
                     grid: (Int, Int) = (80, 24)) -> TabInfo {
        TabInfo(id: "@1", position: 1, title: title, active: true,
                panes: paneIDs.map {
                    PaneInfo(id: $0, name: nil, pwd: nil, busy: false,
                             focused: false, width: grid.0, height: grid.1,
                             title: styles[$0]?.title, color: styles[$0]?.color)
                },
                color: color,
                layout: layout)
    }

    private func sideBySide(_ first: String, _ second: String) -> LayoutNode {
        .split(sideBySide: true, ratio: 0.5,
               first: .leaf(pane: first), second: .leaf(pane: second))
    }

    /// A right-leaning split tree naming every pane, for the tests that need
    /// a layout covering more panes than a single split holds.
    private func chain(_ ids: [String]) -> LayoutNode {
        guard let first = ids.first else { return .leaf(pane: "") }
        guard ids.count > 1 else { return .leaf(pane: first) }
        return .split(sideBySide: true, ratio: 0.5,
                      first: .leaf(pane: first), second: chain(Array(ids.dropFirst())))
    }

    /// Spins the main run loop until `condition` holds or the deadline
    /// passes. Pumping (rather than sleeping) is load-bearing: the
    /// controller's session-queue callbacks hop to main, and a test that
    /// blocked main would deadline out on work it was itself preventing.
    private func waitPumpingMain(_ timeout: TimeInterval = 3,
                                 until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    /// Connects to a pane's mux socket the way `quikterm-relay` would.
    private func connectRelay(_ path: String) -> Int32 {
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

    // MARK: - Building the mirror

    func testFirstApplyCreatesAPaneAndAttachesAStream() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        XCTAssertEqual(harness.factory.created, ["%1"])
        XCTAssertEqual(harness.sentAttachTargets(), ["%1"])
    }

    /// Every attach from a native mirror claims grid priority -- that is the
    /// whole point of the field.
    func testAttachClaimsGridPriority() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        guard case .attach(_, _, _, _, let priority)? = harness.sentAttaches().first else {
            return XCTFail("no attach sent")
        }
        XCTAssertTrue(priority)
    }

    /// The flag is only worth setting if it survives encoding: the broker
    /// reads the string `"client"`, not a boolean.
    func testAttachEncodesGridPriorityAsClientAndCarriesThePeersGrid() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"], grid: (120, 40))])
        guard case .attach(_, _, let cols, let rows, _)? = harness.sentAttaches().first,
              let encoded = harness.sentAttaches().first?.encoded() else {
            return XCTFail("no attach sent")
        }
        XCTAssertEqual(cols, 120)
        XCTAssertEqual(rows, 40)
        XCTAssertTrue(encoded.contains("\"gridPriority\":\"client\""),
                      "encoded attach was \(encoded)")
    }

    func testASecondPaneOnThePeerGetsItsOwnStream() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.apply([tab(["%1", "%2"], layout: sideBySide("%1", "%2"))])
        XCTAssertEqual(harness.factory.created, ["%1", "%2"])
        XCTAssertEqual(Set(harness.sentAttachTargets()), ["%1", "%2"])
        XCTAssertNotEqual(harness.controller.streamID(forPeerPane: "%1"),
                          harness.controller.streamID(forPeerPane: "%2"))
    }

    /// Ids are per-connection and the peer rejects anything outside 0...15,
    /// so a freed id has to come back into use rather than the counter
    /// walking off the end.
    func testStreamIDsAreTheLowestFreeAndAreRecycled() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1", "%2", "%3"])])
        XCTAssertEqual(harness.controller.streamID(forPeerPane: "%1"), 0)
        XCTAssertEqual(harness.controller.streamID(forPeerPane: "%2"), 1)
        XCTAssertEqual(harness.controller.streamID(forPeerPane: "%3"), 2)
        harness.controller.apply([tab(["%1", "%3"])])
        harness.controller.apply([tab(["%1", "%3", "%4"])])
        XCTAssertEqual(harness.controller.streamID(forPeerPane: "%4"), 1)
    }

    /// A push that says nothing new must do nothing -- an attach per push
    /// would re-claim the pane's grid on the peer several times a second.
    func testAnUnchangedPushChangesNothing() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.apply([tab(["%1"])])
        XCTAssertEqual(harness.factory.created, ["%1"])
        XCTAssertEqual(harness.sentAttachTargets(), ["%1"])
        XCTAssertEqual(harness.sentDetachCount(), 0)
    }

    // MARK: - Detach, never close

    /// A pane that vanishes on the peer is detached, not closed -- close-tab
    /// would kill a shell the peer's owner may still want.
    func testAVanishedPaneIsDetachedNotClosed() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1", "%2"], layout: sideBySide("%1", "%2"))])
        harness.controller.apply([tab(["%1"])])
        XCTAssertEqual(harness.sentDetachCount(), 1)
        XCTAssertEqual(harness.sentCloseTabCount(), 0)
    }

    func testTheVanishedPanesOwnStreamIsDetachedAndFreed() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1", "%2"], layout: sideBySide("%1", "%2"))])
        let stream = try XCTUnwrap(harness.controller.streamID(forPeerPane: "%2"))
        harness.controller.apply([tab(["%1"])])
        XCTAssertEqual(harness.sentDetachStreams(), [stream])
        XCTAssertNil(harness.controller.streamID(forPeerPane: "%2"))
        XCTAssertEqual(harness.factory.removed, ["%2"])
    }

    /// Closing the mirror detaches every stream and never sends close-tab.
    func testCloseDetachesEveryStream() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1", "%2"], layout: sideBySide("%1", "%2"))])
        harness.controller.close()
        XCTAssertEqual(harness.sentDetachCount(), 2)
        XCTAssertEqual(harness.sentCloseTabCount(), 0)
    }

    /// `close()` runs from `deinit` as well as from the user closing the tab,
    /// so a second call must be silent rather than sending a second detach
    /// for a stream the peer has already forgotten.
    func testASecondCloseSendsNothingMore() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.close()
        harness.controller.close()
        XCTAssertEqual(harness.sentDetachCount(), 1)
    }

    func testApplyAfterCloseBuildsNothing() throws {
        let harness = try Harness()
        harness.controller.close()
        harness.controller.apply([tab(["%1"])])
        XCTAssertTrue(harness.factory.created.isEmpty)
        XCTAssertTrue(harness.sentAttachTargets().isEmpty)
    }

    /// The local pane going away (its relay helper exited) detaches this
    /// mirror's stream and nothing else. Exercises the real callback path:
    /// `onRelayClosed` fires on the session's own queue, so the controller
    /// has to reach main itself before touching its maps.
    func testALocalRelayGoingAwayDetachesRatherThanClosing() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        let path = try XCTUnwrap(harness.factory.socketPaths["%1"])
        let sock = connectRelay(path)
        Darwin.close(sock) // EOF: the relay went away
        waitPumpingMain { harness.sentDetachCount() == 1 }
        XCTAssertEqual(harness.sentDetachCount(), 1)
        XCTAssertEqual(harness.sentCloseTabCount(), 0)
        XCTAssertNil(harness.controller.streamID(forPeerPane: "%1"))
    }

    /// Spins *without* touching main, so a main-queue block enqueued by a
    /// session callback stays pending while the test drives `apply`.
    private func waitOffMain(_ timeout: TimeInterval = 3,
                             until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { usleep(5_000) }
    }

    /// Runs pending main-queue work up to and including a sentinel enqueued
    /// now — so anything enqueued *earlier* has definitely run by the time
    /// this returns. Deadline-bounded.
    private func drainMain(_ timeout: TimeInterval = 3) {
        let done = Locked(false)
        DispatchQueue.main.async { done.set(true) }
        let deadline = Date().addingTimeInterval(timeout)
        while !done.value, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(done.value, "main queue never drained")
    }

    /// A relay-closed callback that was already in flight when its stream id
    /// was recycled must not detach the pane that now owns the id. The
    /// callback fires on the session's queue and reaches main one hop later,
    /// so the push that removes A and builds B onto A's freed id can easily
    /// overtake it -- and an id-only lookup would then kill a healthy,
    /// freshly built pane with no error anywhere.
    func testAStaleRelayClosedCallbackDoesNotDetachTheRecycledStream() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        XCTAssertEqual(harness.controller.streamID(forPeerPane: "%1"), 0)
        let sessionA = try XCTUnwrap(harness.controller.sessionForTesting(streamId: 0))
        let path = try XCTUnwrap(harness.factory.socketPaths["%1"])

        let sock = connectRelay(path)
        waitOffMain { sessionA.isRelayConnectedForTesting }
        Darwin.close(sock)
        // `isRelayConnectedForTesting` syncs on the session's queue, so a
        // false reading means the whole event block -- including its hop to
        // main -- has already run. The hop is now queued behind this test,
        // which is itself running on main.
        waitOffMain { !sessionA.isRelayConnectedForTesting }

        // Pane A goes (freeing id 0), then a later push builds pane C onto
        // that id. Two pushes, because `RemoteTabMirror` creates before it
        // removes, so nothing can inherit an id within the push that frees
        // it. Neither push pumps main, so A's callback is still pending.
        harness.controller.apply([tab(["%2"])])
        harness.controller.apply([tab(["%2", "%3"], layout: sideBySide("%2", "%3"))])
        XCTAssertEqual(harness.controller.streamID(forPeerPane: "%3"), 0,
                       "test needs the id to actually be recycled")
        let detachesBeforeStaleCallback = harness.sentDetachStreams()

        drainMain() // the stale callback runs here

        XCTAssertEqual(harness.sentDetachStreams(), detachesBeforeStaleCallback,
                       "a stale callback detached the pane that inherited the id")
        XCTAssertEqual(harness.controller.streamID(forPeerPane: "%3"), 0)
        XCTAssertEqual(harness.sentCloseTabCount(), 0)
    }

    /// A pane that goes from unbuilt to built must be placed in the tree,
    /// even when the peer's layout has not changed a bit -- the mirror's
    /// tree lacked that leaf, so `current.layout` comparing equal to the
    /// peer's is not evidence that the factory has it.
    func testAPaneBuiltLateIsReshapedIntoTheTreeThoughTheLayoutIsUnchanged() throws {
        let harness = try Harness()
        let many = (1...17).map { "%\($0)" }
        let layout = chain(many)
        harness.controller.apply([tab(many, layout: layout)])
        let skipped = try XCTUnwrap(harness.controller.streamExhaustedPanes.first)
        XCTAssertEqual(harness.factory.layouts.count, 1)

        // Free a stream without changing anything the peer reports: the
        // local relay of another pane goes away.
        let victim = try XCTUnwrap(many.first { $0 != skipped })
        let stream = try XCTUnwrap(harness.controller.streamID(forPeerPane: victim))
        let session = try XCTUnwrap(harness.controller.sessionForTesting(streamId: stream))
        let sock = connectRelay(try XCTUnwrap(harness.factory.socketPaths[victim]))
        waitOffMain { session.isRelayConnectedForTesting }
        Darwin.close(sock)
        waitPumpingMain { harness.controller.streamID(forPeerPane: victim) == nil }
        XCTAssertNil(harness.controller.streamID(forPeerPane: victim))

        // The very same tab, byte for byte.
        harness.controller.apply([tab(many, layout: layout)])
        XCTAssertNotNil(harness.controller.streamID(forPeerPane: skipped))
        XCTAssertEqual(harness.factory.layouts.count, 2,
                       "the late pane was built but never placed in the tree")
        XCTAssertEqual(harness.factory.layouts.last, layout)
    }

    // MARK: - The peer's tab going away

    /// The mirrored tab disappearing from the push is the peer closing it.
    func testTheMirroredTabVanishingReportsGone() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        var gone = false
        harness.controller.onPeerTabGone = { gone = true }
        harness.controller.apply([])
        XCTAssertTrue(gone)
    }

    /// Pushes keep arriving after the tab is gone (the peer still has other
    /// tabs), and each one must not re-report it.
    func testTheMirroredTabVanishingIsReportedOnce() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        var goneCount = 0
        harness.controller.onPeerTabGone = { goneCount += 1 }
        harness.controller.apply([])
        harness.controller.apply([])
        XCTAssertEqual(goneCount, 1)
    }

    /// A tab gone is not a tab closed: the local panes keep their scrollback
    /// for the "no longer on <peer>" state, and nothing is torn down until
    /// the owner says so.
    func testTheMirroredTabVanishingDoesNotCloseTheTabOnThePeer() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.apply([])
        XCTAssertEqual(harness.sentCloseTabCount(), 0)
    }

    /// A push carrying other tabs must not be mistaken for this one.
    func testAnotherPeerTabIsIgnored() throws {
        let harness = try Harness(peerTabID: "@2")
        harness.controller.apply([tab(["%1"])])
        XCTAssertTrue(harness.factory.created.isEmpty)
    }

    // MARK: - The stream cap

    /// Streams are 0...15 per connection; the 17th pane must fail loudly.
    func testExceedingTheStreamCapIsReported() throws {
        let harness = try Harness()
        let many = (1...17).map { "%\($0)" }
        harness.controller.apply([tab(many)])
        XCTAssertEqual(harness.controller.streamExhaustedPanes.count, 1)
        XCTAssertEqual(harness.factory.created.count, 16)
    }

    /// A pane the cap turned away is not lost: it is built as soon as a
    /// stream frees, without waiting for a further push. `RemoteTabMirror`
    /// orders creates before removes, so the freeing remove in the very same
    /// push lands after the failed create.
    func testAPaneTurnedAwayByTheCapIsBuiltWhenAStreamFrees() throws {
        let harness = try Harness()
        let many = (1...17).map { "%\($0)" }
        harness.controller.apply([tab(many)])
        let skipped = try XCTUnwrap(harness.controller.streamExhaustedPanes.first)
        harness.controller.apply([tab(many.filter { $0 != "%1" && $0 != skipped } + [skipped])])
        XCTAssertTrue(harness.controller.streamExhaustedPanes.isEmpty)
        XCTAssertTrue(harness.factory.created.contains(skipped))
        XCTAssertNotNil(harness.controller.streamID(forPeerPane: skipped))
    }

    /// **Which** pane the cap turns away is decided by the order creates are
    /// emitted in, and that order used to be lexicographic: `%1, %10, %11 …
    /// %17, %2, %3 …`, which leaves out `%9`. The peer's ninth pane going
    /// missing because sixteen streams were available is not something a user
    /// could ever predict or explain. Ordered by the numeric suffix, the pane
    /// left out is the peer's seventeenth — the only answer that matches
    /// "the connection ran out of streams".
    func testTheStreamCapTurnsAwayTheHighestNumberedPaneNotTheLastLexicographically() throws {
        let harness = try Harness()
        let many = (1...17).map { "%\($0)" }
        harness.controller.apply([tab(many)])
        XCTAssertEqual(harness.factory.created, (1...16).map { "%\($0)" })
        XCTAssertEqual(harness.controller.streamExhaustedPanes, ["%17"])
    }

    /// The same ordering on the *retry* path, which is a separate `.sorted()`
    /// — and the one that decides which pane comes back when a single stream
    /// frees. Ids chosen so lexicographic and numeric order genuinely
    /// disagree: `%100` sorts before `%20` as text, after it as a number.
    func testTheRetryOfUnbuiltPanesTakesTheLowestNumberedPaneFirst() throws {
        let harness = try Harness()
        let many = (1...16).map { "%\($0)" } + ["%20", "%100"]
        harness.controller.apply([tab(many)])
        XCTAssertEqual(harness.controller.streamExhaustedPanes, ["%20", "%100"])

        // Drop %1. `RemoteTabMirror` creates before it removes, so both
        // retries in the plan itself still fail; the freed stream is picked
        // up by the second pass, which is what this pins.
        harness.controller.apply([tab(Array(many.dropFirst()))])
        XCTAssertEqual(harness.factory.created.last, "%20",
                       "the freed stream must go to the peer's lower-numbered pane")
        XCTAssertEqual(harness.controller.streamExhaustedPanes, ["%100"])
    }

    /// A pane the cap turned away and the peer then dropped stops being
    /// reported -- the list is what is missing now, not what once failed.
    func testAPaneTurnedAwayAndThenRemovedStopsBeingReported() throws {
        let harness = try Harness()
        let many = (1...17).map { "%\($0)" }
        harness.controller.apply([tab(many)])
        let skipped = try XCTUnwrap(harness.controller.streamExhaustedPanes.first)
        harness.controller.apply([tab(many.filter { $0 != skipped })])
        XCTAssertTrue(harness.controller.streamExhaustedPanes.isEmpty)
    }

    // MARK: - Shape and style

    func testTheLayoutIsForwardedToTheFactory() throws {
        let harness = try Harness()
        let layout = sideBySide("%1", "%2")
        harness.controller.apply([tab(["%1", "%2"], layout: layout)])
        XCTAssertEqual(harness.factory.layouts.last, layout)
    }

    /// A pane is built with its style already on it, so the mirror never
    /// emits a retitle for a pane it just created.
    func testANewPaneCarriesItsStyleAndIsNotRetitled() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"],
                                      styles: ["%1": PaneStyle(title: "build", color: "teal")])])
        XCTAssertEqual(harness.factory.createdStyles["%1"],
                       PaneStyle(title: "build", color: "teal"))
        XCTAssertTrue(harness.factory.retitledPanes.isEmpty)
    }

    func testARenameOnThePeerReachesTheFactory() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.apply([tab(["%1"],
                                      styles: ["%1": PaneStyle(title: "build", color: nil)])])
        XCTAssertEqual(harness.factory.retitledPanes.last?.peerPane, "%1")
        XCTAssertEqual(harness.factory.retitledPanes.last?.title, "build")
    }

    func testTheTabTitleAndColourReachTheFactory() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"], title: "deploy", color: "red")])
        XCTAssertEqual(harness.factory.retitledTabs.last?.title, "deploy")
        XCTAssertEqual(harness.factory.retitledTabs.last?.color, "red")
    }

    // MARK: - Bytes

    /// Peer output reaches the pane that owns the stream. `deliver` is
    /// called from the client's queue, never main.
    func testDeliveredBytesReachTheMirroredPane() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        let path = try XCTUnwrap(harness.factory.socketPaths["%1"])
        let stream = try XCTUnwrap(harness.controller.streamID(forPeerPane: "%1"))
        let sock = connectRelay(path)
        defer { Darwin.close(sock) }
        DispatchQueue.global().sync {
            harness.controller.deliver(streamId: stream, Data("hello-mirror".utf8))
        }

        let decoder = MuxFrameDecoder()
        var seen = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(5)
        while !String(decoding: seen, as: UTF8.self).contains("hello-mirror"),
              Date() < deadline {
            let n = read(sock, &buf, buf.count)
            guard n > 0 else { if n == 0 { break }; continue }
            for frame in decoder.feed(Data(buf[0..<n])) {
                if case .data(let payload) = frame { seen.append(payload) }
            }
        }
        XCTAssertTrue(String(decoding: seen, as: UTF8.self).contains("hello-mirror"))
    }

    /// Typing in a mirrored pane goes out on that pane's stream. The
    /// callback fires on the session queue, so this also pins that the send
    /// path does not require main.
    func testTypedBytesGoOutOnThePanesStream() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        let path = try XCTUnwrap(harness.factory.socketPaths["%1"])
        let stream = try XCTUnwrap(harness.controller.streamID(forPeerPane: "%1"))
        let sock = connectRelay(path)
        defer { Darwin.close(sock) }
        let framed = MuxFrameCodec.encode(.data(Data("ls\r".utf8)))
        _ = framed.withUnsafeBytes { Darwin.write(sock, $0.baseAddress, $0.count) }
        waitPumpingMain { !harness.client.binary.isEmpty }
        XCTAssertEqual(harness.client.binary.first?.streamId, stream)
        XCTAssertEqual(harness.client.binary.first.map { String(decoding: $0.data, as: UTF8.self) },
                       "ls\r")
    }

    /// Ghostty resizing a mirrored pane resizes the peer's pane, on that
    /// pane's stream.
    func testAGridChangeResizesThePeersPane() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        let path = try XCTUnwrap(harness.factory.socketPaths["%1"])
        let stream = try XCTUnwrap(harness.controller.streamID(forPeerPane: "%1"))
        let sock = connectRelay(path)
        defer { Darwin.close(sock) }
        let framed = MuxFrameCodec.encode(.winsize(cols: 100, rows: 30))
        _ = framed.withUnsafeBytes { Darwin.write(sock, $0.baseAddress, $0.count) }
        waitPumpingMain { !harness.sentResizes().isEmpty }
        let resize = try XCTUnwrap(harness.sentResizes().first)
        XCTAssertEqual(resize.streamId, stream)
        XCTAssertEqual(resize.cols, 100)
        XCTAssertEqual(resize.rows, 30)
    }

    // MARK: - Local edits driving the peer (Task 14)

    /// The rule the whole task rests on: a local edit sends a message and
    /// **stops**. The pane appears when the peer's `sessions` push says so.
    ///
    /// The second assertion is the one that matters — "a split was sent" is
    /// true of an optimistic implementation too, and an optimistic one has a
    /// second, divergent version of the tree to reconcile the peer's push
    /// into, which is where the flicker and the edge cases live.
    func testLocalSplitSendsSplitAndDoesNotBuildOptimistically() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        let stream = try XCTUnwrap(harness.controller.streamID(forPeerPane: "%1"))
        let workBefore = harness.factoryWork()

        harness.controller.requestSplit(peerPane: "%1", sideBySide: true)

        XCTAssertEqual(harness.sentSplits().map(\.streamId), [stream])
        XCTAssertEqual(harness.sentSplits().map(\.sideBySide), [true])
        XCTAssertEqual(harness.factoryWork(), workBefore,
                       "the pane appears when the peer says so, not before")
    }

    func testLocalSplitCarriesTheAxis() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.requestSplit(peerPane: "%1", sideBySide: false)
        XCTAssertEqual(harness.sentSplits().map(\.sideBySide), [false])
    }

    /// A pane with no stream — never built, or its relay already gone — has
    /// nothing for the peer to resolve a `split` against, and `split` names a
    /// stream. Sending one anyway would earn an `error{not_found}` at best
    /// and split some *other* pane if the id had been recycled.
    func testLocalSplitOnAPaneWithNoStreamSendsNothing() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.requestSplit(peerPane: "%nope", sideBySide: true)
        XCTAssertTrue(harness.sentSplits().isEmpty)
    }

    /// `close-tab` with a PANE id closes a pane: `AppControlFacade.close`
    /// branches on the `@` prefix. That is the protocol's shape, not a bug.
    func testLocalPaneCloseSendsCloseTabWithThePaneID() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        let workBefore = harness.factoryWork()

        harness.controller.requestClose(peerPane: "%1")

        XCTAssertEqual(harness.sentCloseTabTargets(), ["%1"])
        XCTAssertEqual(harness.factoryWork(), workBefore,
                       "the pane goes when the peer says so, not before")
    }

    func testLocalCloseOfAPaneThePeerNeverSentIsIgnored() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.requestClose(peerPane: "%nope")
        XCTAssertEqual(harness.sentCloseTabCount(), 0)
    }

    func testLocalRenameSendsRename() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        let workBefore = harness.factoryWork()

        harness.controller.requestRename(target: "%1", name: "build")

        XCTAssertEqual(harness.sentRenames().last?.target, "%1")
        XCTAssertEqual(harness.sentRenames().last?.name, "build")
        XCTAssertEqual(harness.factoryWork(), workBefore,
                       "the title changes when the peer says so, not before")
    }

    /// `@`-prefixed targets are tabs on this wire, and the tab this mirror
    /// shows is a legal target for a rename even though it is not a pane.
    func testLocalTabRenameSendsRenameForTheTab() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.requestRename(target: "@1", name: "deploy")
        XCTAssertEqual(harness.sentRenames().last?.target, "@1")
    }

    /// The mirror speaks for exactly one of the peer's tabs. Naming another
    /// would reach across into a tab the user is not even looking at.
    func testLocalRenameOfSomeOtherTabIsIgnored() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.requestRename(target: "@9", name: "nope")
        harness.controller.requestColor(target: "@9", color: "teal")
        XCTAssertTrue(harness.sentRenames().isEmpty)
        XCTAssertTrue(harness.sentColors().isEmpty)
    }

    func testLocalColourSendsSetColor() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        let workBefore = harness.factoryWork()

        harness.controller.requestColor(target: "%1", color: "teal")

        XCTAssertEqual(harness.sentColors().last?.target, "%1")
        XCTAssertEqual(harness.sentColors().last?.color, "teal")
        XCTAssertEqual(harness.factoryWork(), workBefore,
                       "the colour changes when the peer says so, not before")
    }

    /// "No Color" is a nil colour on the wire, not an omitted message —
    /// clearing has to reach the peer like any other change.
    func testClearingTheColourSendsSetColorWithNoColour() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.requestColor(target: "%1", color: nil)
        // The whole message, not `sentColors().last?.color`: optional
        // chaining flattens `String??`, so "no colour" and "no message"
        // would be the same value and the test would pass either way.
        XCTAssertEqual(harness.sentColors().count, 1)
        XCTAssertTrue(harness.client.sent.contains(.setColor(target: "%1", color: nil)))
    }

    func testLocalRatioDragSendsSetRatio() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        let workBefore = harness.factoryWork()

        harness.controller.requestRatio(peerPane: "%1", ratio: 0.3)

        XCTAssertEqual(harness.sentRatios().last?.target, "%1")
        XCTAssertEqual(harness.sentRatios().last?.ratio ?? 0, 0.3, accuracy: 0.0001)
        XCTAssertEqual(harness.factoryWork(), workBefore,
                       "the divider moves where the peer puts it")
    }

    func testLocalRatioForAPaneThePeerNeverSentIsIgnored() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.requestRatio(peerPane: "%nope", ratio: 0.3)
        XCTAssertTrue(harness.sentRatios().isEmpty)
    }

    /// A closed mirror has already detached every stream. A late edit —
    /// a queued rename, a divider drag that ended after the tab closed —
    /// must not reach the peer at all.
    func testEveryRequestIsSilentOnceTheMirrorIsClosed() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1"])])
        harness.controller.close()
        let sentAfterClose = harness.client.sent.count

        harness.controller.requestSplit(peerPane: "%1", sideBySide: true)
        harness.controller.requestClose(peerPane: "%1")
        harness.controller.requestRename(target: "%1", name: "x")
        harness.controller.requestColor(target: "%1", color: "teal")
        harness.controller.requestRatio(peerPane: "%1", ratio: 0.3)

        XCTAssertEqual(harness.client.sent.count, sentAfterClose,
                       "a closed mirror says nothing")
    }

    /// The detach-vs-close distinction, pinned from the other side.
    /// `requestClose` is the ONE place a `close-tab` is correct — the user
    /// explicitly asked for that pane on the peer to go. Every other edit,
    /// and every teardown, must leave the peer's shells running.
    func testOnlyAnExplicitCloseEverSendsCloseTab() throws {
        let harness = try Harness()
        harness.controller.apply([tab(["%1", "%2"], layout: sideBySide("%1", "%2"))])
        harness.controller.requestSplit(peerPane: "%1", sideBySide: true)
        harness.controller.requestRename(target: "%1", name: "x")
        harness.controller.requestRename(target: "@1", name: "y")
        harness.controller.requestColor(target: "%1", color: "teal")
        harness.controller.requestRatio(peerPane: "%1", ratio: 0.3)
        harness.controller.apply([tab(["%1"], layout: .leaf(pane: "%1"))])
        harness.controller.close()

        XCTAssertEqual(harness.sentCloseTabCount(), 0,
                       "nothing but an explicit close may end a peer's shell")
        XCTAssertFalse(harness.sentDetachStreams().isEmpty,
                       "teardown still detaches")
    }
}
