import CryptoKit
import XCTest
@testable import AirShare

final class ProtocolTests: XCTestCase {
    private let sha = String(repeating: "a", count: 64)

    private func offer(_ path: String, size: Int64 = 1, hash: String? = nil) -> Wire.Message {
        Wire.Message(t: "offer", files: [FileMeta(path: path, size: size, mime: "text/plain", sha256: hash ?? sha)])
    }

    func testMessageRoundTrip() throws {
        let message = Wire.Message(t: "offer", files: [FileMeta(path: "a/☃.txt", size: 5, mime: "text/plain", sha256: sha)], text: "hi \"there\"")
        XCTAssertEqual(try Wire.decode(Wire.encode(message)), message)
        XCTAssertThrowsError(try Wire.decode(Data([2, 0, 0])))
        XCTAssertThrowsError(try Wire.decode(Data([1]) + Data("nonsense".utf8)))
    }

    func testDataFrameRoundTrip() throws {
        let frame = Wire.dataFrame(index: 3, offset: 70_000, bytes: Data([1, 2, 3]))
        let chunk = try XCTUnwrap(Wire.parseData(frame))
        XCTAssertEqual(chunk.index, 3)
        XCTAssertEqual(chunk.offset, 70_000)
        XCTAssertEqual(chunk.bytes, Data([1, 2, 3]))
        XCTAssertNil(Wire.parseData(Data([2, 0])))
    }

    func testTamperedChunkIsRejected() throws {
        let key = SymmetricKey(size: .bits256)
        var sealed = try ASTPCrypto.seal(Data("chunk".utf8), key: key, counter: 7)
        XCTAssertEqual(try ASTPCrypto.open(sealed, key: key, counter: 7), Data("chunk".utf8))
        XCTAssertThrowsError(try ASTPCrypto.open(sealed, key: key, counter: 8), "replayed or reordered frame")
        sealed[sealed.startIndex] ^= 1
        XCTAssertThrowsError(try ASTPCrypto.open(sealed, key: key, counter: 7))
    }

    func testMetadataValidation() throws {
        XCTAssertNoThrow(try Wire.validate(offer("folder/file.txt")))
        XCTAssertNoThrow(try Wire.validate(Wire.Message(t: "offer", files: [], text: "x")))
        XCTAssertThrowsError(try Wire.validate(offer("../escape")))
        XCTAssertThrowsError(try Wire.validate(offer("a", size: -1)))
        XCTAssertThrowsError(try Wire.validate(offer("a", hash: "short")))
        XCTAssertThrowsError(try Wire.validate(Wire.Message(t: "offer", files: [])))
        let twice = offer("A").files! + offer("a").files!
        XCTAssertThrowsError(try Wire.validate(Wire.Message(t: "offer", files: twice)))
    }

    func testPathRules() {
        for bad in ["", "/etc/passwd", "../x", "a/../b", "a//b", "a\\b", "C:x", "a/.", "con.txt", "x\u{1}", "end.", "a/\u{301}/../b"] {
            XCTAssertFalse(PathRules.isValid(bad), bad)
        }
        for name in ["../..", "a/b", "nul", "", "..", String(repeating: "x", count: 400) + ".jpg"] {
            XCTAssertTrue(PathRules.isValid(PathRules.safeName(name)), name)
        }
    }

    func testResumeOffsets() {
        func meta(_ hash: String, _ size: Int64) -> FileMeta { FileMeta(path: "p\(size)", size: size, mime: "a/b", sha256: hash) }
        let files = [meta("one", 100), meta("two", 100), meta("one", 100)]
        XCTAssertEqual(Wire.resumeOffsets(files: files) { _ in 40 }, [40, 40, 0])
        XCTAssertEqual(Wire.resumeOffsets(files: files) { _ in 101 }, [0, 0, 0])
    }

    func testMetrics() {
        var m = TransferMetrics()
        m.sample(bytes: 0, at: 10)
        m.sample(bytes: 1000, at: 11)
        XCTAssertEqual(m.bytesPerSecond, 1000, accuracy: 0.1)
        XCTAssertEqual(m.secondsRemaining(done: 1000, total: 3000) ?? 0, 2, accuracy: 0.01)
        XCTAssertEqual(TransferMetrics.format(seconds: 125), "2m 5s")
    }

    func testStateMachine() {
        XCTAssertTrue(TransferState.prompt.canMove(to: .transferring))
        XCTAssertTrue(TransferState.transferring.canMove(to: .completed))
        XCTAssertFalse(TransferState.prompt.canMove(to: .completed))
        XCTAssertFalse(TransferState.completed.canMove(to: .failed))
        XCTAssertFalse(TransferState.cancelled.canMove(to: .transferring))
    }

    func testPairingStore() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "tests-\(UUID())"))
        let store = TrustStore(defaults: defaults)
        let identity = DeviceIdentity()
        XCTAssertNotEqual(identity.id, DeviceIdentity().id)
        XCTAssertFalse(store.isTrusted(identity.id))
        store.trust(PeerInfo(id: identity.id, name: "Phone", platform: "ios", code: "000000"))
        XCTAssertTrue(store.isTrusted(identity.id))
        store.forget(identity.id)
        XCTAssertFalse(store.isTrusted(identity.id))
    }

    func testBothSidesDeriveTheSameKeys() throws {
        let a = P256.KeyAgreement.PrivateKey(), b = P256.KeyAgreement.PrivateKey()
        let t = ASTPCrypto.sha256(Data("transcript".utf8))
        let one = try ASTPCrypto.deriveKeys(mine: a, theirs: b.publicKey.x963Representation, transcript: t)
        let two = try ASTPCrypto.deriveKeys(mine: b, theirs: a.publicKey.x963Representation, transcript: t)
        XCTAssertEqual(one.code, two.code)
        XCTAssertEqual(one.code.count, 6)
        XCTAssertEqual(one.initiatorToResponder, two.initiatorToResponder)
        XCTAssertNotEqual(one.initiatorToResponder, one.responderToInitiator)
    }
}
