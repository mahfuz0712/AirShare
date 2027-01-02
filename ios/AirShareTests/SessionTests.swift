import Network
import XCTest
@testable import AirShare

/// Real TCP sessions over loopback. This does not exercise Bluetooth, AWDL or Wi-Fi.
final class SessionTests: XCTestCase {
    private var root: URL!
    private var store: FileStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = FileStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func pattern(_ size: Int) -> Data {
        Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    }

    private func outgoing(_ path: String, _ data: Data) throws -> OutgoingFile {
        let url = store.outbox.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        return OutgoingFile(meta: FileMeta(path: path, size: Int64(data.count), mime: "application/octet-stream",
                                           sha256: ASTPCrypto.hex(ASTPCrypto.sha256(data))), url: url)
    }

    private func listen(port: UInt16 = 0) async throws -> (NWListener, AsyncStream<NWConnection>, UInt16) {
        let listener = try NWListener(using: .tcp, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        var feed: AsyncStream<NWConnection>.Continuation!
        let stream = AsyncStream<NWConnection> { feed = $0 }
        let output = feed!
        listener.newConnectionHandler = { output.yield($0) }
        let bound: UInt16 = await withCheckedContinuation { done in
            var resumed = false
            listener.stateUpdateHandler = { state in
                if case .ready = state, !resumed {
                    resumed = true
                    done.resume(returning: listener.port!.rawValue)
                }
            }
            listener.start(queue: .global())
        }
        return (listener, stream, bound)
    }

    private func sender(_ port: UInt16, _ identity: DeviceIdentity) -> TransferSession {
        TransferSession(connection: NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp),
                        identity: identity, name: "Sender")
    }

    private func receiveOne(_ stream: AsyncStream<NWConnection>, accept: Bool) -> Task<(Offer?, String), Error> {
        let store = self.store!
        return Task {
            var iterator = stream.makeAsyncIterator()
            let connection = await iterator.next()!
            let session = TransferSession(connection: connection, identity: DeviceIdentity(), name: "Receiver")
            var seen: Offer?
            var code = ""
            try await session.receive(
                partialDirectory: store.partial,
                approve: { peer, offer in
                    seen = offer
                    code = peer.code
                    return accept
                },
                deliver: { url, meta in try store.deliver(url, path: meta.path) },
                progress: { _, _ in })
            return (seen, code)
        }
    }

    private func received(_ path: String) throws -> Data {
        try Data(contentsOf: store.received.appendingPathComponent(path))
    }

    func testTransferOfFolderEmptyFileAndText() async throws {
        let (listener, stream, port) = try await listen()
        defer { listener.cancel() }
        let server = receiveOne(stream, accept: true)
        let big = pattern(700_000)
        var senderCode = ""
        var last: Int64 = 0
        try await sender(port, DeviceIdentity()).send(
            files: [try outgoing("folder/big.bin", big), try outgoing("empty", Data())], text: "hello",
            confirm: { senderCode = $0.code; return true },
            progress: { done, _ in last = done })
        let (offer, receiverCode) = try await server.value
        XCTAssertEqual(senderCode, receiverCode)
        XCTAssertEqual(offer?.text, "hello")
        XCTAssertEqual(last, 700_000)
        XCTAssertEqual(try received("folder/big.bin"), big)
        XCTAssertEqual(try received("empty"), Data())
    }

    func testTextOnly() async throws {
        let (listener, stream, port) = try await listen()
        defer { listener.cancel() }
        let server = receiveOne(stream, accept: true)
        try await sender(port, DeviceIdentity()).send(files: [], text: "only text", confirm: { _ in true }, progress: { _, _ in })
        let (offer, _) = try await server.value
        XCTAssertEqual(offer?.text, "only text")
    }

    func testRejection() async throws {
        let (listener, stream, port) = try await listen()
        defer { listener.cancel() }
        let server = receiveOne(stream, accept: false)
        do {
            try await sender(port, DeviceIdentity()).send(
                files: [try outgoing("no.bin", pattern(10))], text: "", confirm: { _ in true }, progress: { _, _ in })
            XCTFail("expected rejection")
        } catch {
            XCTAssertEqual(error as? ASTPError, .rejected)
        }
        _ = try await server.value
        XCTAssertTrue(store.receivedFiles().isEmpty)
    }

    func testResumeUsesPartialFile() async throws {
        let identity = DeviceIdentity()
        let data = pattern(500_000)
        let file = try outgoing("resume.bin", data)
        try data.prefix(200_000).write(to: store.partial.appendingPathComponent("\(identity.id)-\(file.meta.sha256)"))
        let (listener, stream, port) = try await listen()
        defer { listener.cancel() }
        let server = receiveOne(stream, accept: true)
        var first: Int64?
        try await sender(port, identity).send(
            files: [file], text: "", confirm: { _ in true },
            progress: { done, _ in if first == nil { first = done } })
        _ = try await server.value
        XCTAssertEqual(first, 200_000 + Int64(Wire.chunkSize))
        XCTAssertEqual(try received("resume.bin"), data)
    }

    func testCorruptPartialFailsIntegrityAndIsDiscarded() async throws {
        let identity = DeviceIdentity()
        let file = try outgoing("bad.bin", pattern(1000))
        let partial = store.partial.appendingPathComponent("\(identity.id)-\(file.meta.sha256)")
        try Data(repeating: 0, count: 500).write(to: partial)
        let (listener, stream, port) = try await listen()
        defer { listener.cancel() }
        let server = receiveOne(stream, accept: true)
        do {
            try await sender(port, identity).send(files: [file], text: "", confirm: { _ in true }, progress: { _, _ in })
            XCTFail("expected failure")
        } catch {}
        do {
            _ = try await server.value
            XCTFail("expected failure")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertTrue(store.receivedFiles().isEmpty)
    }

    // MARK: Interoperability with the Java core (Android / desktop). Runs when CI starts the Java peer.

    private func interopPort(_ key: String) throws -> UInt16 {
        guard let value = ProcessInfo.processInfo.environment[key], let port = UInt16(value) else {
            throw XCTSkip("\(key) not set")
        }
        return port
    }

    func testInteropSendToJava() async throws {
        let port = try interopPort("ASTP_INTEROP_JAVA_RECEIVES")
        try await sender(port, DeviceIdentity()).send(
            files: [try outgoing("from-swift/data.bin", pattern(300_000))], text: "hello from swift",
            confirm: { _ in true }, progress: { _, _ in })
    }

    func testInteropReceiveFromJava() async throws {
        let port = try interopPort("ASTP_INTEROP_SWIFT_RECEIVES")
        let (listener, stream, _) = try await listen(port: port)
        defer { listener.cancel() }
        let (offer, _) = try await receiveOne(stream, accept: true).value
        XCTAssertEqual(offer?.text, "hello from java")
        XCTAssertEqual(try received("from-java/data.bin"), pattern(300_000))
    }
}
