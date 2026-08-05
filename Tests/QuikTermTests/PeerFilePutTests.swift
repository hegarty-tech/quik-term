import XCTest
import QuikTermControl
@testable import QuikTermCore

/// `fs-put` on the machine that receives the file — a screenshot pasted into a
/// pane that mirrors THIS Mac.
///
/// **The subject of this class is the difference from `fs-write`**: this verb
/// can only ever create, inside a directory it made for one transfer, and it can
/// touch nothing that was already there. That is why it is a separate verb, and
/// these are the tests that make the claim true rather than hopeful.
final class PeerFilePutDiskTests: XCTestCase {
    private var messages: [RemoteServerMessage] = []
    private var transfers: [UInt32] = []

    override func setUp() {
        super.setUp()
        messages = []
        transfers = []
    }

    override func tearDown() {
        // Every directory this test made, wherever `dropDirectory` put it.
        for transfer in transfers {
            try? FileManager.default.removeItem(at: PeerDiskFile.dropDirectory(transfer: transfer))
        }
        super.tearDown()
    }

    /// A transfer id nothing else is using, remembered so its directory is swept
    /// up even when a test fails part-way.
    private func newTransfer() -> UInt32 {
        let transfer = RemoteFileTransfer.newTransferID()
        transfers.append(transfer)
        return transfer
    }

    @discardableResult
    private func put(name: String, bytes: Data, transfer: UInt32) throws -> String {
        let destination = try PeerDiskFile.openForPut(name: name, size: bytes.count,
                                                      transfer: transfer).get()
        let receiving = PeerFileReceive(
            transfer: transfer, path: destination.path, size: bytes.count,
            sink: destination.sink, answersWithPath: true,
            sendMessage: { [weak self] in self?.messages.append($0) },
            onFinished: { _ in })
        receiving.start()
        if !bytes.isEmpty { receiving.deliver(bytes) }
        return destination.path
    }

    // MARK: - The happy path

    func testAPutLandsAndTheAnswerSaysExactlyWhere() throws {
        let transfer = newTransfer()
        let shot = Data((0..<4096).map { UInt8($0 % 251) })

        let path = try put(name: "shot.png", bytes: shot, transfer: transfer)

        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), shot)
        guard case .fsEnd(let id, let identity, let answered) = messages.last else {
            return XCTFail("expected fs-end, got \(messages)")
        }
        XCTAssertEqual(id, transfer)
        XCTAssertEqual(identity?.size, shot.count)
        XCTAssertEqual(answered, path,
                       "the answer carries the path, because the other Mac types it")
    }

    /// The basename survives, so the CLI at the other end sees `report.pdf`
    /// rather than a uuid — the reason `RemoteTransfer.remotePaths` keeps it too.
    func testTheBasenameSurvivesAndTheDirectoryIsThisTransfersOwn() throws {
        let transfer = newTransfer()

        let path = try put(name: "Screen Shot.png", bytes: Data("x".utf8), transfer: transfer)

        XCTAssertEqual((path as NSString).lastPathComponent, "Screen Shot.png")
        XCTAssertEqual((path as NSString).deletingLastPathComponent,
                       PeerDiskFile.dropDirectory(transfer: transfer).path)
    }

    /// A zero-byte file is a real file, and it has no chunks coming.
    func testAnEmptyFileIsCompleteTheMomentItStarts() throws {
        let transfer = newTransfer()

        let path = try put(name: "empty.txt", bytes: Data(), transfer: transfer)

        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data())
    }

    /// Readable by a program in the user's shell — which is the entire point of
    /// the file — while the directory above it is not readable by anyone else.
    func testTheFileIsReadableAndItsDirectoryIsPrivate() throws {
        let transfer = newTransfer()

        let path = try put(name: "shot.png", bytes: Data("x".utf8), transfer: transfer)

        let manager = FileManager.default
        let fileMode = (try manager.attributesOfItem(atPath: path)[.posixPermissions]
            as? NSNumber)?.uint16Value
        let dirMode = (try manager.attributesOfItem(
            atPath: PeerDiskFile.dropDirectory(transfer: transfer).path)[.posixPermissions]
            as? NSNumber)?.uint16Value
        XCTAssertEqual(fileMode, 0o644)
        XCTAssertEqual(dirMode, 0o700)
    }

    // MARK: - What it refuses

    /// A sender-supplied name is a name, never a path: `..` must not be able to
    /// place a file outside the transfer's own directory.
    func testAHostileNameCannotEscapeTheTransfersDirectory() throws {
        for hostile in ["../../etc/passwd", "/etc/passwd", "..", ".", ""] {
            let transfer = newTransfer()
            let path = try put(name: hostile, bytes: Data("x".utf8), transfer: transfer)
            XCTAssertEqual((path as NSString).deletingLastPathComponent,
                           PeerDiskFile.dropDirectory(transfer: transfer).path,
                           "\(hostile) escaped its directory")
        }
    }

    /// The cap the socket and the disk are both protected by.
    func testAnOverSizedPutIsRefused() {
        let transfer = newTransfer()

        guard case .failure(let failure) = PeerDiskFile.openForPut(
            name: "huge.bin", size: RemoteFileTransfer.maxFileBytes + 1, transfer: transfer) else {
            return XCTFail("an over-cap put must be refused")
        }
        XCTAssertTrue(failure.message.contains("the limit is"), failure.message)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: PeerDiskFile.dropDirectory(transfer: transfer).path),
            "and nothing is made for it")
    }

    /// **The one thing this verb promises never to do.** A destination that is
    /// somehow already there is refused, not overwritten.
    func testAnExistingDestinationIsRefusedRatherThanOverwritten() throws {
        let transfer = newTransfer()
        let directory = PeerDiskFile.dropDirectory(transfer: transfer)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let squatter = Data("someone else's bytes\n".utf8)
        try squatter.write(to: directory.appendingPathComponent("shot.png"))

        guard case .failure(let failure) = PeerDiskFile.openForPut(
            name: "shot.png", size: 4, transfer: transfer) else {
            return XCTFail("an existing destination must be refused")
        }
        XCTAssertTrue(failure.message.contains("already exists"), failure.message)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("shot.png")),
                       squatter, "and what was there is untouched")
    }

    // MARK: - An interrupted put leaves nothing behind

    /// Cancelled half-way: no partial file for the user's shell to find, and no
    /// directory left over either.
    func testACancelledPutLeavesNothingAtAll() throws {
        let transfer = newTransfer()
        let destination = try PeerDiskFile.openForPut(name: "big.bin", size: 4096,
                                                      transfer: transfer).get()
        let receiving = PeerFileReceive(
            transfer: transfer, path: destination.path, size: 4096,
            sink: destination.sink, answersWithPath: true,
            sendMessage: { [weak self] in self?.messages.append($0) },
            onFinished: { _ in })
        receiving.start()
        receiving.deliver(Data(repeating: 3, count: 2000))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: PeerDiskFile.dropDirectory(transfer: transfer).path))

        receiving.cancel()

        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: PeerDiskFile.dropDirectory(transfer: transfer).path),
            "a cancelled paste leaves nothing for anyone to find later")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    /// More bytes than were announced: the two ends disagree, and nothing is
    /// installed.
    func testAnOverLongPutFailsAndInstallsNothing() throws {
        let transfer = newTransfer()
        let destination = try PeerDiskFile.openForPut(name: "big.bin", size: 10,
                                                      transfer: transfer).get()
        let receiving = PeerFileReceive(
            transfer: transfer, path: destination.path, size: 10,
            sink: destination.sink, answersWithPath: true,
            sendMessage: { [weak self] in self?.messages.append($0) },
            onFinished: { _ in })
        receiving.start()

        receiving.deliver(Data(repeating: 1, count: 11))

        guard case .fsError = messages.last else {
            return XCTFail("expected fs-error, got \(messages)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}

/// `fs-put` through the real broker: the verb, its refusals, and the fact that
/// its answer is what a mirror types.
final class PeerFilePutBrokerTests: XCTestCase {
    private var tokenURL: URL!
    private var auth: RemoteAuth!
    private var broker: RemoteBroker!
    private var conn: RemoteBroker.Connection!
    private var texts: [String] = []
    private var opened: [(name: String, size: Int, transfer: UInt32)] = []
    /// What the scripted destination was handed, by the path it claimed.
    private var landed: [String: Data] = [:]
    private var refusal: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        texts = []
        opened = []
        landed = [:]
        refusal = nil
        tokenURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-token-\(UUID().uuidString)")
        auth = RemoteAuth(tokenURL: tokenURL)
        broker = RemoteBroker(
            facade: FileTransferFakeFacade(), auth: auth, main: { $0() },
            openFileForPut: { [weak self] name, size, transfer in
                guard let self else { return .failure(ControlFailure(code: .badRequest,
                                                                     message: "gone")) }
                self.opened.append((name, size, transfer))
                if let refusal = self.refusal {
                    return .failure(ControlFailure(code: .badRequest, message: refusal))
                }
                let path = "/peer/tmp/quikterm-dropped/\(transfer)/\(name)"
                return .success(PeerFileDestination(
                    sink: ScriptedSink(expect: PeerFileIdentity(size: size, digest: ""),
                                       install: { [weak self] staged in
                                           self?.landed[path] = staged
                                       }),
                    path: path))
            })
        conn = broker.open(host: "t", sendText: { [weak self] in self?.texts.append($0) },
                           sendBinary: { _, _ in })
        conn.handleText(#"{"type":"auth","token":"\#(try auth.token())"}"#)
    }

    override func tearDown() {
        if let tokenURL { try? FileManager.default.removeItem(at: tokenURL) }
        super.tearDown()
    }

    private func answers() -> [RemoteServerMessage] {
        texts.compactMap(RemoteServerMessage.decode)
    }

    private func chunk(_ transfer: UInt32, _ bytes: Data) {
        conn.handleBinary(streamId: RemoteBinaryChannel.file,
                          RemoteFileTransfer.encodeChunk(transfer: transfer, bytes))
    }

    /// The whole exchange, over the real wire encoding.
    func testAPutArrivesOnTheFileChannelAndIsAnsweredWithItsPath() {
        let bytes = Data("a pasted screenshot\n".utf8)
        conn.handleText(RemoteClientMessage
            .fsPut(transfer: 11, name: "shot.png", size: bytes.count).encoded())

        chunk(11, bytes)

        XCTAssertEqual(opened.map(\.name), ["shot.png"])
        XCTAssertEqual(landed["/peer/tmp/quikterm-dropped/11/shot.png"], bytes)
        guard case .fsEnd(let id, _, let path) = answers().last else {
            return XCTFail("expected fs-end, got \(answers())")
        }
        XCTAssertEqual(id, 11)
        XCTAssertEqual(path, "/peer/tmp/quikterm-dropped/11/shot.png",
                       "without this the other Mac has nothing it can type")
    }

    /// Every chunk is acknowledged as it lands — that ack is the sender's
    /// window, and the whole of "a paste does not queue ahead of a keystroke".
    func testEveryChunkIsAcknowledgedAsItLands() {
        let bytes = Data(repeating: 9, count: 3000)
        conn.handleText(RemoteClientMessage
            .fsPut(transfer: 12, name: "a.bin", size: bytes.count * 2).encoded())

        chunk(12, bytes)
        chunk(12, bytes)

        let acks = answers().compactMap { message -> Int? in
            if case .fsAck(let id, let n) = message, id == 12 { return n }
            return nil
        }
        XCTAssertEqual(acks, [3000, 3000])
    }

    /// Refused with `fs-error`, and the socket stays perfectly usable — the
    /// recoverable-error discipline every fs verb here follows.
    func testARefusedPutIsRecoverableAndTheNextRequestStillWorks() {
        refusal = "no room on the disk"
        conn.handleText(RemoteClientMessage
            .fsPut(transfer: 13, name: "shot.png", size: 4).encoded())

        guard case .fsError(let id, let message) = answers().last else {
            return XCTFail("expected fs-error, got \(answers())")
        }
        XCTAssertEqual(id, 13)
        XCTAssertEqual(message, "no room on the disk")

        refusal = nil
        conn.handleText(RemoteClientMessage
            .fsPut(transfer: 14, name: "again.png", size: 0).encoded())
        guard case .fsEnd(let next, _, _) = answers().last else {
            return XCTFail("the connection must still work, got \(answers())")
        }
        XCTAssertEqual(next, 14)
    }

    /// An id already in flight is refused rather than merged — two files
    /// interleaved into one destination is the corruption this avoids.
    func testAnIdAlreadyInFlightIsRefused() {
        conn.handleText(RemoteClientMessage
            .fsPut(transfer: 15, name: "one.bin", size: 4096).encoded())

        conn.handleText(RemoteClientMessage
            .fsPut(transfer: 15, name: "two.bin", size: 4096).encoded())

        guard case .fsError(_, let message) = answers().last else {
            return XCTFail("expected fs-error, got \(answers())")
        }
        XCTAssertTrue(message.contains("already in flight"), message)
    }

    /// A connection that vanished mid-paste must not leave a staging file — nor
    /// a descriptor — behind.
    func testAClosedConnectionDiscardsAPutInFlight() {
        conn.handleText(RemoteClientMessage
            .fsPut(transfer: 16, name: "big.bin", size: 4096).encoded())
        chunk(16, Data(repeating: 2, count: 100))

        conn.closed()

        XCTAssertTrue(landed.isEmpty, "nothing partial is ever installed")
    }

    /// The verb is advertised, or no client may ever send it.
    func testFsPutIsAdvertisedInTheGreeting() {
        XCTAssertTrue(RemoteBroker.features.contains(RemoteFeature.fsPut))
        guard case .hello(_, _, let features) = answers().first else {
            return XCTFail("expected a greeting, got \(answers())")
        }
        XCTAssertTrue(features.contains("fs-put"), "\(features)")
    }
}
