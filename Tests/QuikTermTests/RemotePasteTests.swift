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
