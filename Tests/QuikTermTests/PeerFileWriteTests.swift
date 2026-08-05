import XCTest
import QuikTermControl
@testable import QuikTermCore

/// `fs-write` on the machine that owns the file.
///
/// **The subject of this whole class is one property**: whatever happens, the
/// user's real file is either exactly what it was or exactly what they saved,
/// and never anything in between. Every test here is a different way to
/// interrupt a write and the same assertion afterwards.
final class PeerFileWriteDiskTests: XCTestCase {
    private var directory: URL!
    private var target: URL!
    private let original = Data("the original contents, every byte of them\n".utf8)
    private var messages: [RemoteServerMessage] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-write-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        target = directory.appendingPathComponent("notes.md")
        try original.write(to: target)
        messages = []
    }

    override func tearDown() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    private var identity: PeerFileIdentity {
        RemoteFileTransfer.identity(ofFileAt: target.path)
            ?? PeerFileIdentity(size: -1, digest: "")
    }

    /// Anything this feature staged and did not clean up. The dotfile beside
    /// the user's document is as much a bug as a truncated document.
    private var stagingFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.contains("quikterm-") }
    }

    private func makeReceive(size: Int, expect: PeerFileIdentity? = nil)
    throws -> PeerFileReceive {
        let sink = try PeerDiskFile.openForWrite(path: target.path, size: size,
                                                 expect: expect ?? identity).get()
        let receiving = PeerFileReceive(
            transfer: 5, path: target.path, size: size, sink: sink,
            sendMessage: { [weak self] in self?.messages.append($0) },
            onFinished: { _ in })
        receiving.start()
        return receiving
    }

    /// `sweptUp` is false while a transfer is legitimately still running — a
    /// staging file is meant to exist then, and only then.
    private func assertOriginalIsIntact(_ note: String, sweptUp: Bool = true,
                                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(try? Data(contentsOf: target), original,
                       "\(note): the user's file changed", file: file, line: line)
        if sweptUp {
            XCTAssertTrue(stagingFiles.isEmpty,
                          "\(note): staging files left behind — \(stagingFiles)",
                          file: file, line: line)
        }
    }

    /// Whether the transfer was ever answered with an ending, either way.
    private var endings: [RemoteServerMessage] {
        messages.filter {
            if case .fsEnd = $0 { return true }
            if case .fsError = $0 { return true }
            return false
        }
    }

    // MARK: - The happy path

    func testAWriteReplacesTheFileAndAnswersWithWhatIsNowThere() throws {
        let edited = Data("the edited contents\n".utf8)
        let receiving = try makeReceive(size: edited.count)

        receiving.deliver(edited)

        XCTAssertEqual(try Data(contentsOf: target), edited)
        XCTAssertTrue(stagingFiles.isEmpty)
        XCTAssertEqual(messages.last, .fsEnd(
            transfer: 5,
            identity: PeerFileIdentity(size: edited.count,
                                       digest: RemoteFileTransfer.digest(of: edited)),
            // No path: the writer named it. Only an `fs-put`, where this end
            // chooses the destination, answers with one.
            path: nil),
                       "the answer carries what the writer must expect NEXT time")
    }

    /// A shell script that comes back without its execute bit is a real
    /// papercut, and the file being replaced is the only honest source for what
    /// that bit should be.
    func testTheDestinationsModeSurvivesTheWrite() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: target.path)
        let edited = Data("#!/bin/sh\necho edited\n".utf8)

        try makeReceive(size: edited.count).deliver(edited)

        let mode = try XCTUnwrap(FileManager.default
            .attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.uint16Value & 0o777, 0o755,
                       "the executable bit came back with the bytes")
        XCTAssertEqual(try Data(contentsOf: target), edited)
    }

    func testAZeroByteWriteIsAWriteAndCompletesWithNoChunks() throws {
        _ = try makeReceive(size: 0)

        XCTAssertEqual(try Data(contentsOf: target), Data())
        XCTAssertTrue(stagingFiles.isEmpty)
        guard case .fsEnd(_, let answered, _) = messages.last else {
            return XCTFail("an empty write must complete: \(messages)")
        }
        XCTAssertEqual(answered?.size, 0)
    }

    func testTheStagingFileSitsBesideTheDestinationSoTheRenameCanBeAtomic() throws {
        let receiving = try makeReceive(size: 40)
        receiving.deliver(Data(repeating: 0x41, count: 10))

        XCTAssertEqual(stagingFiles.count, 1,
                       "staged in the destination's OWN directory — `rename(2)` is only "
                       + "atomic within one filesystem")
        XCTAssertTrue(stagingFiles[0].hasPrefix("."), "and out of the user's way")
        receiving.cancel()
    }

    // MARK: - Interruption. THE requirement.

    /// **The atomicity proof.** A transfer cut off half-way — the socket died,
    /// the tab closed, the user cancelled — must leave the user's real file
    /// byte-for-byte as it was. A partial write that truncated it would be
    /// worse than the feature not existing.
    func testAWriteInterruptedHalfWayLeavesTheOriginalUntouched() throws {
        let before = try FileManager.default.attributesOfItem(atPath: target.path)
        let receiving = try makeReceive(size: 4096)

        receiving.deliver(Data(repeating: 0x41, count: 2000))
        assertOriginalIsIntact("mid-transfer, before anything ended", sweptUp: false)
        XCTAssertEqual(stagingFiles.count, 1, "the bytes so far are in the staging file…")
        XCTAssertEqual(try Data(contentsOf: target), original,
                       "…and never under the name the user would open")

        receiving.cancel()

        assertOriginalIsIntact("after the transfer was cut off")
        let after = try FileManager.default.attributesOfItem(atPath: target.path)
        XCTAssertEqual(after[.modificationDate] as? Date, before[.modificationDate] as? Date,
                       "the file was not even opened for writing")
        XCTAssertTrue(endings.isEmpty,
                      "the side that cancelled already knows; no fs-end and no fs-error")
    }

    /// The same, arrived at by the peer refusing rather than the writer giving
    /// up: more bytes than were announced.
    func testAnOverLongWriteFailsAndLeavesTheOriginalUntouched() throws {
        let receiving = try makeReceive(size: 10)

        receiving.deliver(Data(repeating: 0x41, count: 4000))

        assertOriginalIsIntact("after an over-long write")
        guard case .fsError(_, let reason) = messages.last else {
            return XCTFail("expected fs-error, got \(messages)")
        }
        XCTAssertTrue(reason.contains("more than"), reason)
    }

    /// And by the disk failing under the staging file.
    func testAStagingFailureLeavesTheOriginalUntouchedAndReportsIt() {
        let sink = ScriptedSink(expect: identity, install: { _ in })
        sink.throwAfter = 10
        let receiving = PeerFileReceive(
            transfer: 5, path: target.path, size: 4000, sink: sink,
            sendMessage: { [weak self] in self?.messages.append($0) }, onFinished: { _ in })
        receiving.start()

        receiving.deliver(Data(repeating: 0x41, count: 20))
        receiving.deliver(Data(repeating: 0x41, count: 20))

        XCTAssertEqual(try? Data(contentsOf: target), original)
        XCTAssertTrue(sink.discarded, "and the staging file is thrown away")
        XCTAssertFalse(sink.committed)
        guard case .fsError(_, let reason) = messages.last else {
            return XCTFail("expected fs-error, got \(messages)")
        }
        XCTAssertTrue(reason.contains("could not stage"), reason)
    }

    // MARK: - The conflict rule

    func testAFileThatChangedSinceItWasFetchedIsRefusedAndNotOverwritten() throws {
        let stale = identity
        let theirEdit = Data("somebody else got here first\n".utf8)
        try theirEdit.write(to: target)

        switch PeerDiskFile.openForWrite(path: target.path, size: 5, expect: stale) {
        case .success:
            XCTFail("a changed file must never be overwritten")
        case .failure(let failure):
            XCTAssertTrue(failure.message.contains("has changed"), failure.message)
            XCTAssertTrue(failure.message.contains("NOT overwritten"), failure.message)
            XCTAssertTrue(failure.message.contains("still on the Mac you made it on"),
                          "the refusal has to say where the user's bytes are: \(failure.message)")
        }
        XCTAssertEqual(try Data(contentsOf: target), theirEdit, "their edit survives too")
        XCTAssertTrue(stagingFiles.isEmpty)
    }

    /// The window the first check leaves open: the transfer takes as long as it
    /// takes, and the file may be edited at this desk while it runs.
    func testAFileThatChangesDURINGTheWriteIsRefusedAtCommit() throws {
        let receiving = try makeReceive(size: 20)
        receiving.deliver(Data(repeating: 0x41, count: 10))

        let theirEdit = Data("changed under the transfer\n".utf8)
        try theirEdit.write(to: target)
        receiving.deliver(Data(repeating: 0x41, count: 10))

        XCTAssertEqual(try Data(contentsOf: target), theirEdit,
                       "the edit made at this desk is what is still there")
        XCTAssertTrue(stagingFiles.isEmpty)
        guard case .fsError(_, let reason) = messages.last else {
            return XCTFail("expected fs-error, got \(messages)")
        }
        XCTAssertTrue(reason.contains("changed while your edit was being sent"), reason)
        XCTAssertTrue(reason.contains("NOT"), reason)
    }

    func testAFileThatVanishedIsRefusedRatherThanRecreated() throws {
        let stale = identity
        try FileManager.default.removeItem(at: target)

        switch PeerDiskFile.openForWrite(path: target.path, size: 5, expect: stale) {
        case .success: XCTFail("a file that is gone is not one we were handed")
        case .failure(let failure):
            XCTAssertTrue(failure.message.contains("no longer there"), failure.message)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path),
                       "and it is not conjured back into existence")
    }

    // MARK: - The other refusals

    func testADirectoryIsRefused() {
        switch PeerDiskFile.openForWrite(path: directory.path, size: 5,
                                         expect: PeerFileIdentity(size: 0, digest: "")) {
        case .success: XCTFail("a directory is not a file to overwrite")
        case .failure(let failure):
            XCTAssertTrue(failure.message.contains("is a directory"), failure.message)
        }
    }

    func testAWriteOverTheSizeCapIsRefusedBeforeAnythingIsStaged() {
        switch PeerDiskFile.openForWrite(path: target.path,
                                         size: RemoteFileTransfer.maxFileBytes + 1,
                                         expect: identity) {
        case .success: XCTFail("over the cap must be refused")
        case .failure(let failure):
            XCTAssertTrue(failure.message.contains("the limit is"), failure.message)
        }
        assertOriginalIsIntact("after an over-cap refusal")
    }

    func testAnUnwritableDirectoryIsRefusedWithAReason() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o500],
                                              ofItemAtPath: directory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                   ofItemAtPath: directory.path)
        }

        switch PeerDiskFile.openForWrite(path: target.path, size: 5, expect: identity) {
        case .success: XCTFail("a directory we cannot stage in must be refused")
        case .failure(let failure):
            XCTAssertTrue(failure.message.contains("permission denied"), failure.message)
        }
    }
}

// MARK: - Through the broker

/// `fs-write` as the wire delivers it: the verb, the chunks on the file
/// channel, the acks that reopen the sender's window, and every ending.
final class PeerFileWriteBrokerTests: XCTestCase {
    private var tokenURL: URL!
    private var auth: RemoteAuth!
    private var broker: RemoteBroker!
    private var conn: RemoteBroker.Connection!
    private var directory: URL!
    private var target: URL!
    private let original = Data("the original, untouched\n".utf8)
    private var texts: [String] = []
    private var closeRequests = 0

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-writebroker-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        target = directory.appendingPathComponent("notes.md")
        try original.write(to: target)
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)
        // The REAL `openForWrite`: the properties under test are about what the
        // filesystem ends up holding.
        broker = RemoteBroker(facade: FileTransferFakeFacade(), auth: auth, main: { $0() })
        texts = []
        closeRequests = 0
        conn = broker.open(host: "test",
                           sendText: { [weak self] in self?.texts.append($0) },
                           sendBinary: { _, _ in },
                           close: { [weak self] in self?.closeRequests += 1 })
        conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
        texts = []
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: tokenURL)
        super.tearDown()
    }

    private var identity: PeerFileIdentity {
        RemoteFileTransfer.identity(ofFileAt: target.path)
            ?? PeerFileIdentity(size: -1, digest: "")
    }
    private var stagingFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.contains("quikterm-") }
    }
    private var answers: [RemoteServerMessage] { texts.compactMap(RemoteServerMessage.decode) }
    private var acks: [Int] {
        answers.compactMap { if case .fsAck(_, let bytes) = $0 { return bytes } else { return nil } }
    }

    private func write(_ transfer: UInt32, size: Int, expect: PeerFileIdentity?) {
        conn.handleText(RemoteClientMessage
            .fsWrite(transfer: transfer, path: target.path, size: size, expect: expect).encoded())
    }
    private func chunk(_ transfer: UInt32, _ bytes: Data) {
        conn.handleBinary(streamId: RemoteBinaryChannel.file,
                          RemoteFileTransfer.encodeChunk(transfer: transfer, bytes))
    }

    func testTheGreetingAdvertisesFsWrite() {
        XCTAssertTrue(RemoteBroker.features.contains(RemoteFeature.fsWrite),
                      "a client only ever sends what the greeting advertised")
    }

    func testAWriteArrivesOnTheFileChannelAndLands() throws {
        let edited = Data("edited by the other Mac\n".utf8)
        write(1, size: edited.count, expect: identity)

        chunk(1, edited)

        XCTAssertEqual(try Data(contentsOf: target), edited)
        XCTAssertEqual(acks, [edited.count], "every chunk is acknowledged")
        guard case .fsEnd(let id, let answered, _) = answers.last else {
            return XCTFail("expected fs-end, got \(answers)")
        }
        XCTAssertEqual(id, 1)
        XCTAssertEqual(answered, PeerFileIdentity(size: edited.count,
                                                  digest: RemoteFileTransfer.digest(of: edited)))
        XCTAssertEqual(closeRequests, 0)
    }

    /// Several chunks, so the ack-per-chunk behaviour that reopens the sender's
    /// window is asserted rather than assumed from a one-chunk file.
    func testEveryChunkIsAcknowledgedAsItLands() throws {
        let edited = Data(repeating: 0x42, count: 30)
        write(2, size: edited.count, expect: identity)

        chunk(2, Data(edited.prefix(10)))
        chunk(2, Data(edited.dropFirst(10)))

        XCTAssertEqual(acks, [10, 20])
        XCTAssertEqual(try Data(contentsOf: target), edited)
    }

    /// **A blind write is refused, always.** This is the request shape that can
    /// silently destroy work, and no caller needs it.
    func testAWriteWithNoExpectationIsRefusedAndTheSocketStaysUsable() throws {
        write(3, size: 5, expect: nil)

        guard case .fsError(_, let reason) = answers.last else {
            return XCTFail("expected fs-error, got \(answers)")
        }
        XCTAssertTrue(reason.contains("must say what it expects"), reason)
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertTrue(stagingFiles.isEmpty)
        XCTAssertEqual(closeRequests, 0, "a refusable request is never a protocol close")

        texts = []
        conn.handleText(#"{"type":"list"}"#)
        XCTAssertTrue(texts.last?.contains(#""type":"sessions""#) == true)
    }

    func testAChangedFileIsRefusedThroughTheWireToo() throws {
        let stale = identity
        try Data("somebody else edited it\n".utf8).write(to: target)
        let theirs = try Data(contentsOf: target)

        write(4, size: 5, expect: stale)
        chunk(4, Data("hello".utf8))

        guard case .fsError(_, let reason) = answers.first else {
            return XCTFail("expected fs-error, got \(answers)")
        }
        XCTAssertTrue(reason.contains("has changed"), reason)
        XCTAssertEqual(try Data(contentsOf: target), theirs)
        XCTAssertTrue(stagingFiles.isEmpty, "and the late chunk staged nothing")
    }

    func testCancellingAWriteDiscardsTheStagingFileAndLeavesTheOriginal() throws {
        write(5, size: 4000, expect: identity)
        chunk(5, Data(repeating: 0x41, count: 100))
        XCTAssertEqual(stagingFiles.count, 1)

        conn.handleText(RemoteClientMessage.fsCancel(transfer: 5).encoded())

        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertTrue(stagingFiles.isEmpty)
        // And a chunk still in flight lands on nothing.
        chunk(5, Data(repeating: 0x41, count: 100))
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertTrue(stagingFiles.isEmpty)
    }

    /// A client that vanishes mid-write must not leave a dotfile beside the
    /// user's document — nor a descriptor open for the life of the app.
    func testAClosedConnectionDiscardsEveryStagingFile() throws {
        write(6, size: 4000, expect: identity)
        chunk(6, Data(repeating: 0x41, count: 100))
        XCTAssertEqual(stagingFiles.count, 1)

        conn.closed()

        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertTrue(stagingFiles.isEmpty)
    }

    /// The two directions share one id space, because one client picks the ids
    /// for both on one socket.
    func testATransferIdAlreadyInFlightIsRefusedAcrossBothDirections() throws {
        write(7, size: 4000, expect: identity)
        texts = []

        write(7, size: 10, expect: identity)

        guard case .fsError(_, let reason) = answers.last else {
            return XCTFail("expected fs-error, got \(answers)")
        }
        XCTAssertTrue(reason.contains("already in flight"), reason)
        XCTAssertEqual(stagingFiles.count, 1, "and the second one staged nothing of its own")
        conn.handleText(RemoteClientMessage.fsCancel(transfer: 7).encoded())
    }

    func testAChunkForATransferThisConnectionDoesNotHaveIsDroppedNotFatal() {
        chunk(999, Data("nope".utf8))

        XCTAssertTrue(texts.isEmpty)
        XCTAssertEqual(closeRequests, 0)
        XCTAssertTrue(stagingFiles.isEmpty)
    }
}
