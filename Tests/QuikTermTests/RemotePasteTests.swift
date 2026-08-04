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

    // MARK: - A mirrored pane (INTERIM — piece 3 transfers instead)

    /// The bug this refusal exists for. A mirrored pane's `foregroundPid` is
    /// nil **by design**, so the ssh path can never fire — which meant a
    /// dropped file typed THIS Mac's path into a shell on ANOTHER machine,
    /// silently. Refusing out loud is the interim answer.
    func testDroppingAFileIntoAMirroredPaneRefusesRatherThanTypingALocalPath() {
        var notified: (String, String)?
        var out: String?
        RemotePaste.finalText(
            items: [fileItem], localText: "'/a/report.pdf'", foregroundPid: nil,
            isMirroredPane: true,
            detect: { _ in XCTFail("detect must not run"); return nil },
            transfer: { _, _, _ in XCTFail("transfer must not run") },
            notify: { notified = ($0, $1) },
            completion: { out = $0 })

        XCTAssertEqual(out, "", "nothing at all is typed into the peer's shell")
        // Unwrapped rather than forced: when this assertion is the one that
        // breaks, a report is worth more than a crashed suite.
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
            detect: { _ in nil }, transfer: { _, _, _ in }, notify: { _, _ in },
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
