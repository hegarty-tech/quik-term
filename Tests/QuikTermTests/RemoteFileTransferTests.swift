import XCTest
@testable import QuikTermCore

/// The wire, for `fs-read`: the three new client verbs, the three new server
/// answers, the greeting that makes them safe to send, and the binary channel
/// the bytes ride on.
final class RemoteFileTransferWireTests: XCTestCase {
    // MARK: - The channel byte

    /// The whole safety argument for reusing the binary prefix: the file
    /// channel is outside every value a pane stream id can take.
    func testTheFileChannelCanNeverBeAPaneStream() {
        XCTAssertFalse(RemoteBinaryChannel.isPaneStream(RemoteBinaryChannel.file))
        for id in 0..<RemoteBroker.maxStreams {
            XCTAssertTrue(RemoteBinaryChannel.isPaneStream(UInt8(id)),
                          "stream \(id) must still read as a pane stream")
        }
        XCTAssertLessThanOrEqual(RemoteBroker.maxStreams, Int(RemoteBinaryChannel.file),
                                 "raising the stream cap into the reserved byte would make "
                                 + "a file chunk indistinguishable from pane output")
    }

    func testAChunkRoundTripsThroughItsFraming() throws {
        let bytes = Data((0..<300).map { UInt8($0 % 251) })
        let framed = RemoteFileTransfer.encodeChunk(transfer: 0xDEADBEEF, bytes)

        XCTAssertEqual(framed.count, 4 + bytes.count)
        let decoded = try XCTUnwrap(RemoteFileTransfer.decodeChunk(framed))
        XCTAssertEqual(decoded.transfer, 0xDEADBEEF)
        XCTAssertEqual(decoded.bytes, bytes)
    }

    /// A payload that cannot name a transfer is dropped, never fatal — the
    /// same discipline every other unaddressable binary frame gets.
    func testAChunkWithNoUsableIdIsDroppedRatherThanTrusted() {
        XCTAssertNil(RemoteFileTransfer.decodeChunk(Data([1, 2, 3])))
        XCTAssertNil(RemoteFileTransfer.decodeChunk(Data()))
        XCTAssertNil(RemoteFileTransfer.decodeChunk(Data([0, 0, 0, 0, 9])),
                     "id 0 is reserved for \"no transfer\"")
    }

    /// A decoded chunk is indexed from 0 by everything downstream.
    func testDecodedChunkBytesAreRebasedFromZero() throws {
        let framed = RemoteFileTransfer.encodeChunk(transfer: 7, Data([9, 8, 7]))
        let decoded = try XCTUnwrap(RemoteFileTransfer.decodeChunk(framed))
        XCTAssertEqual(decoded.bytes.startIndex, 0)
        XCTAssertEqual(decoded.bytes[0], 9)
    }

    // MARK: - The messages

    private static let sampleIdentity = PeerFileIdentity(
        size: 1234, digest: RemoteFileTransfer.digest(of: Data("hello".utf8)))

    func testClientTransferVerbsRoundTrip() {
        for message: RemoteClientMessage in [
            .fsRead(transfer: 1, path: "/peer/notes.md"),
            .fsWrite(transfer: 2, path: "/peer/notes.md", size: 1234,
                     expect: Self.sampleIdentity),
            .fsPut(transfer: 3, name: "Screen Shot 2026-08-04.png", size: 4096),
            .fsAck(transfer: 4_294_967_295, bytes: 32768),
            .fsCancel(transfer: 12),
        ] {
            XCTAssertEqual(RemoteClientMessage.decode(message.encoded()), message,
                           "\(message) must survive the wire")
        }
    }

    func testServerTransferAnswersRoundTrip() {
        for message: RemoteServerMessage in [
            .fsBegin(transfer: 9, path: "/peer/notes.md", size: 1234),
            .fsAck(transfer: 9, bytes: 4096),
            .fsEnd(transfer: 9, identity: Self.sampleIdentity, path: nil),
            .fsEnd(transfer: 9, identity: nil, path: nil),
            // The put's answer: where the receiver put it, which is the only
            // thing the other end may type into a shell.
            .fsEnd(transfer: 9, identity: Self.sampleIdentity,
                   path: "/var/folders/xx/T/quikterm-dropped/9/shot.png"),
            .fsError(transfer: 9, message: "no such file: /peer/nope"),
        ] {
            XCTAssertEqual(RemoteServerMessage.decode(message.encoded()), message,
                           "\(message) must survive the wire")
        }
    }

    /// A write with no expectation must decode as a *message with no
    /// expectation*, never as a malformed one — the receiver refuses it with a
    /// sentence, and a nil decode would close the socket instead.
    func testAWriteWithNoOrUnusableExpectationStillDecodes() {
        for text in [
            #"{"type":"fs-write","transfer":3,"path":"/a","size":4}"#,
            #"{"type":"fs-write","transfer":3,"path":"/a","size":4,"expectSize":9}"#,
            #"{"type":"fs-write","transfer":3,"path":"/a","size":4,"expectSize":9,"#
                + #""expectDigest":"nope"}"#,
        ] {
            guard case .fsWrite(_, _, _, let expect) = RemoteClientMessage.decode(text) else {
                return XCTFail("\(text) must decode, so it can be refused with a reason")
            }
            XCTAssertNil(expect, text)
        }
    }

    /// The digest is peer-supplied and only ever compared, but a length limit
    /// means a client cannot make us hold a megabyte of "digest" per transfer.
    func testOnlyARealLookingDigestIsKept() {
        XCTAssertTrue(PeerFileIdentity.isWellFormedDigest(
            RemoteFileTransfer.digest(of: Data("hello".utf8))))
        XCTAssertFalse(PeerFileIdentity.isWellFormedDigest(""))
        XCTAssertFalse(PeerFileIdentity.isWellFormedDigest(String(repeating: "a", count: 63)))
        XCTAssertFalse(PeerFileIdentity.isWellFormedDigest(String(repeating: "a", count: 65)))
        XCTAssertFalse(PeerFileIdentity.isWellFormedDigest(String(repeating: "z", count: 64)))
        XCTAssertFalse(PeerFileIdentity.isWellFormedDigest(String(repeating: "A", count: 64)),
                       "one spelling only, or two ends hash the same file to different strings")
    }

    /// A digest over the same bytes must not depend on how they were chunked —
    /// the sender hashes as it reads and the receiver as it writes, and the two
    /// never see the same split.
    func testTheRunningDigestDoesNotDependOnChunking() {
        let whole = Data((0..<5000).map { UInt8($0 % 251) })
        var running = RemoteFileTransfer.RunningDigest()
        var offset = 0
        for size in [1, 17, 400, 2000, 2582] {
            running.update(whole[offset..<offset + size])
            offset += size
        }
        XCTAssertEqual(offset, whole.count)
        XCTAssertEqual(running.finish(), RemoteFileTransfer.digest(of: whole))
    }

    func testTheIdentityOfARealFileIsItsSizeAndDigest() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qt-identity-\(UUID().uuidString)")
        let bytes = Data((0..<(3 << 20)).map { UInt8($0 % 251) })
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertEqual(RemoteFileTransfer.identity(ofFileAt: url.path),
                       PeerFileIdentity(size: bytes.count,
                                        digest: RemoteFileTransfer.digest(of: bytes)),
                       "and a file bigger than one read buffer still hashes whole")
        XCTAssertNil(RemoteFileTransfer.identity(
            ofFileAt: FileManager.default.temporaryDirectory.path),
                     "a directory is not a file you were handed")
        XCTAssertNil(RemoteFileTransfer.identity(ofFileAt: "/definitely/not/here"))
    }

    /// The same lesson `streamId` records: a nonsense id is "that is not a
    /// transfer id", never "this JSON is malformed" — which would take the
    /// whole message down and close the socket.
    func testTransferIdsAreValidatedAtDecodeRatherThanThrowing() {
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"fs-read","transfer":-1,"path":"/a"}"#))
        XCTAssertNil(RemoteClientMessage.decode(
            #"{"type":"fs-read","transfer":4294967296,"path":"/a"}"#))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"fs-read","transfer":0,"path":"/a"}"#))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"fs-read","transfer":3}"#))
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"fs-read","path":"/a"}"#))
        // An ack for a preposterous number of bytes is refused for the same
        // reason: it can only be a disagreement about the file.
        XCTAssertNil(RemoteClientMessage.decode(#"{"type":"fs-ack","transfer":3,"bytes":-5}"#))
        XCTAssertNil(RemoteClientMessage.decode(
            #"{"type":"fs-ack","transfer":3,"bytes":99999999999}"#))
    }

    /// `id` already means "a palette entry" on this wire. A transfer that
    /// borrowed the key would have made `palette-run` and `fs-read` share a
    /// field with two types.
    func testATransferIdIsNotThePaletteIdField() {
        XCTAssertEqual(RemoteClientMessage.fsRead(transfer: 5, path: "/a").encoded(),
                       #"{"path":"/a","transfer":5,"type":"fs-read"}"#)
    }

    // MARK: - The feature list

    /// The additive contract: a peer that says nothing about features is an
    /// older one, and that is an ordinary decode rather than a rejection.
    func testAGreetingWithNoFeatureListIsAnOlderPeerNotAMalformedMessage() {
        XCTAssertEqual(
            RemoteServerMessage.decode(#"{"leaderKey":"ctrl+b","type":"hello","version":2}"#),
            .hello(version: 2, leaderKey: "ctrl+b", features: []))
    }

    /// And a feature this build has never heard of is carried, not dropped —
    /// the list is the peer's to write.
    func testUnknownFeaturesSurviveDecoding() {
        XCTAssertEqual(
            RemoteServerMessage.decode(
                #"{"features":["fs-read","fs-teleport"],"type":"hello","version":2}"#),
            .hello(version: 2, leaderKey: "", features: ["fs-read", "fs-teleport"]))
    }

    /// The one thing this build must advertise, and the reason the client is
    /// allowed to send `fs-read` at all.
    func testThisBuildAdvertisesFsRead() {
        XCTAssertTrue(RemoteBroker.features.contains(RemoteFeature.fsRead))
    }

    func testHumanSizes() {
        XCTAssertEqual(RemoteFileTransfer.describe(bytes: 512), "512 bytes")
        XCTAssertEqual(RemoteFileTransfer.describe(bytes: 4096), "4 KB")
        XCTAssertEqual(RemoteFileTransfer.describe(bytes: 3 << 20), "3.0 MB")
    }
}
