import XCTest
@testable import QuikTermCore

final class RemotePasteTests: XCTestCase {
    private let fileItem = ClipboardPaste.Item(
        fileURLPath: "/a/report.pdf", imagePath: nil, string: nil)
    private let devbox = SSHDestination(destination: "devbox", port: nil, login: nil)

    private func run(
        items: [ClipboardPaste.Item],
        detect: SSHDestination?,
        transferResult: Result<[String], RemoteTransfer.Failure>?,
        notify: @escaping (String, String) -> Void = { _, _ in }
    ) -> String? {
        var out: String?
        RemotePaste.finalText(
            items: items,
            localText: ClipboardPaste.joined(items) ?? "",
            foregroundPid: 42,
            detect: { _ in detect },
            transfer: { _, _, done in
                guard let transferResult else { return XCTFail("unexpected transfer") }
                done(transferResult)
            },
            notify: notify,
            completion: { out = $0 })
        return out
    }

    func testNoSSHPassesLocalTextThrough() {
        XCTAssertEqual(run(items: [fileItem], detect: nil, transferResult: nil),
                       "'/a/report.pdf'")
    }

    func testTextOnlyItemsSkipTransferEvenOverSSH() {
        let text = ClipboardPaste.Item(fileURLPath: nil, imagePath: nil, string: "hi")
        XCTAssertEqual(run(items: [text], detect: devbox, transferResult: nil), "hi")
    }

    func testSuccessSubstitutesRemotePaths() {
        XCTAssertEqual(
            run(items: [fileItem], detect: devbox,
                transferResult: .success(["/tmp/qt/report.pdf"])),
            "'/tmp/qt/report.pdf'")
    }

    func testFailureFallsBackAndNotifies() {
        var notified: (String, String)?
        let out = run(items: [fileItem], detect: devbox,
                      transferResult: .failure(.init(message: "scp exited 255")),
                      notify: { notified = ($0, $1) })
        XCTAssertEqual(out, "'/a/report.pdf'")
        XCTAssertNotNil(notified)
        XCTAssertTrue(notified!.1.contains("scp exited 255"))
    }

    // MARK: - A mirrored pane

    private let imageItem = ClipboardPaste.Item(
        fileURLPath: nil, imagePath: "/tmp/shot.png", string: nil)

    /// Runs the mirrored-pane route with a scripted peer transfer.
    private func runMirrored(
        items: [ClipboardPaste.Item],
        peerResult: PeerDropResult?,
        notify: @escaping (String, String) -> Void = { _, _ in },
        onSend: (([String]) -> Void)? = nil
    ) -> String? {
        var out: String?
        RemotePaste.finalText(
            items: items,
            localText: ClipboardPaste.joined(items) ?? "",
            // Nil **by design** for a mirror, which is exactly why the ssh
            // route could never fire for one.
            foregroundPid: nil,
            isMirroredPane: true,
            detect: { _ in XCTFail("the ssh route must not run for a mirror"); return nil },
            transfer: { _, _, _ in XCTFail("scp must not run for a mirror") },
            sendToPeer: peerResult.map { result in
                { paths, done in
                    onSend?(paths)
                    done(result)
                }
            },
            peerName: "studio",
            notify: notify,
            completion: { out = $0 })
        return out
    }

    /// The point of the whole piece: the bytes go across and the **peer's**
    /// path is what gets typed.
    func testDroppingAFileIntoAMirroredPaneTypesThePeersPath() {
        var sent: [String] = []
        let out = runMirrored(items: [fileItem],
                              peerResult: .paths(["/peer/tmp/quikterm-dropped/7/report.pdf"]),
                              onSend: { sent = $0 })

        XCTAssertEqual(sent, ["/a/report.pdf"], "the LOCAL path is what gets sent")
        XCTAssertEqual(out, "'/peer/tmp/quikterm-dropped/7/report.pdf'",
                       "and the PEER's path is what gets typed")
    }

    /// A paste of several files, and a mix of a file and a pasted image: each
    /// item takes the peer path that came back for it, in order.
    func testEveryItemOfAMixedPasteTakesItsOwnPeerPath() {
        let text = ClipboardPaste.Item(fileURLPath: nil, imagePath: nil, string: "look at")
        let out = runMirrored(items: [text, fileItem, imageItem],
                              peerResult: .paths(["/peer/t/1/report.pdf",
                                                  "/peer/t/2/shot.png"]))

        XCTAssertEqual(out, "look at '/peer/t/1/report.pdf' '/peer/t/2/shot.png'")
    }

    /// **The bug this piece exists to remove.** Every failure types nothing at
    /// all — never the local path, which on the peer either does not exist or
    /// names a different file.
    func testAFailedTransferTypesNothingAtAllAndSaysWhy() {
        var notified: (String, String)?
        let out = runMirrored(items: [fileItem],
                              peerResult: .failed("studio refused the file"),
                              notify: { notified = ($0, $1) })

        XCTAssertEqual(out, "", "not the local path, and not a partial paste")
        guard let notified else {
            return XCTFail("the user must be told why, rather than nothing happening")
        }
        XCTAssertTrue(notified.1.contains("studio refused the file"), notified.1)
        XCTAssertTrue(notified.1.contains("nothing was typed"), notified.1)
    }

    /// A batch that came back short would otherwise be substituted positionally
    /// — leaving the unmatched item as a LOCAL path in the typed line. Refused
    /// whole instead.
    func testAShortAnswerTypesNothingRatherThanSubstitutingWhatItCan() {
        var notified: (String, String)?
        let out = runMirrored(items: [fileItem, imageItem],
                              peerResult: .paths(["/peer/t/1/report.pdf"]),
                              notify: { notified = ($0, $1) })

        XCTAssertEqual(out, "")
        XCTAssertEqual(RemotePaste.peerText(items: [fileItem, imageItem],
                                            peerPaths: ["/peer/t/1/report.pdf"]), nil)
        XCTAssertTrue(notified?.1.contains("nothing was typed") == true, "\(notified as Any)")
    }

    /// No transport at all — the pane's tab is not a mirror any more, or the
    /// delegate has gone. The interim refusal is what is left, and it still
    /// types nothing.
    func testAMirrorWithNoTransportRefusesRatherThanTypingALocalPath() {
        var notified: (String, String)?
        let out = runMirrored(items: [fileItem], peerResult: nil,
                              notify: { notified = ($0, $1) })

        XCTAssertEqual(out, "", "nothing at all is typed into the peer's shell")
        guard let notified else {
            return XCTFail("the user must be told why, rather than nothing happening")
        }
        XCTAssertTrue(notified.1.contains("report.pdf"), notified.1)
        XCTAssertTrue(notified.1.contains("another one"), notified.1)
    }

    /// Text still pastes: it means the same thing on both machines, and
    /// pasting a command into a mirrored shell is the ordinary thing to do.
    func testTextPastesIntoAMirroredPaneExactlyAsBefore() {
        let text = ClipboardPaste.Item(fileURLPath: nil, imagePath: nil, string: "ls -la")
        var out: String?
        RemotePaste.finalText(
            items: [text], localText: "ls -la", foregroundPid: nil, isMirroredPane: true,
            detect: { _ in nil }, transfer: { _, _, _ in },
            sendToPeer: { _, _ in XCTFail("text needs no transfer") },
            notify: { _, _ in },
            completion: { out = $0 })

        XCTAssertEqual(out, "ls -la")
    }

    /// The rule itself, at its two edges.
    func testTheRefusalRuleCoversFilesAndImagesAndNothingElse() {
        let image = ClipboardPaste.Item(fileURLPath: nil, imagePath: "/tmp/shot.png", string: nil)
        let text = ClipboardPaste.Item(fileURLPath: nil, imagePath: nil, string: "hi")

        XCTAssertNotNil(RemotePaste.mirroredPaneRefusal(items: [image], isMirroredPane: true))
        XCTAssertNotNil(RemotePaste.mirroredPaneRefusal(items: [fileItem, text],
                                                        isMirroredPane: true))
        XCTAssertNil(RemotePaste.mirroredPaneRefusal(items: [text], isMirroredPane: true))
        XCTAssertNil(RemotePaste.mirroredPaneRefusal(items: [fileItem], isMirroredPane: false),
                     "an ordinary pane is untouched by this")
    }

    func testNilPidPassesLocalTextThrough() {
        var out: String?
        RemotePaste.finalText(
            items: [fileItem], localText: "'/a/report.pdf'", foregroundPid: nil,
            detect: { _ in XCTFail("detect must not run"); return nil },
            transfer: { _, _, _ in XCTFail("transfer must not run") },
            notify: { _, _ in },
            completion: { out = $0 })
        XCTAssertEqual(out, "'/a/report.pdf'")
    }
}
