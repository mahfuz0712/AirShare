import CryptoKit
import Foundation
import Network

/// One ASTP/1 connection. The side that opens the TCP connection is the sender.
final class TransferSession: @unchecked Sendable {
    private let channel: FrameConnection
    private let identity: DeviceIdentity
    private let name: String
    private let platform: String
    private let lock = NSLock()
    private var cancelled = false

    init(connection: NWConnection, identity: DeviceIdentity, name: String, platform: String = "ios") {
        channel = FrameConnection(connection)
        self.identity = identity
        self.name = String(name.prefix(40))
        self.platform = platform
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock { cancelled = true }
        Task {
            if channel.isSecure {
                try? await channel.deadline(2) { try await self.send(Wire.Message(t: "cancel")) }
            }
            channel.close()
        }
    }

    private func send(_ message: Wire.Message) async throws {
        try await channel.send(Wire.encode(message))
    }

    private func expect(_ type: String, within seconds: Double) async throws -> Wire.Message {
        let message = try await channel.deadline(seconds) { try Wire.decode(await channel.receive()) }
        if message.t == "cancel" { throw ASTPError.cancelled(byPeer: true) }
        if type == "accept" && message.t == "reject" { throw ASTPError.rejected }
        guard message.t == type else { throw ASTPError.protocolViolation("unexpected message") }
        return message
    }

    // MARK: Handshake

    private static func hello(_ type: UInt8, _ key: Data, _ nonce: Data) -> Data {
        Data([type]) + key + nonce
    }

    static func commitment(_ hello: Data) -> Data {
        Data("ASTP".utf8) + Data([1, 1]) + ASTPCrypto.sha256(hello)
    }

    private static func authData(role: UInt8, transcript: Data) -> Data {
        Data("ASTP1 auth".utf8) + Data([role]) + transcript
    }

    private func sendAuth(role: UInt8, transcript: Data) async throws {
        let signature = try identity.key.signature(for: Self.authData(role: role, transcript: transcript))
        try await send(Wire.Message(
            t: "auth", name: name, platform: platform,
            key: ASTPCrypto.hex(identity.publicKey), sig: ASTPCrypto.hex(signature.derRepresentation)))
    }

    private func handshake(initiator: Bool) async throws -> PeerInfo {
        try await channel.start()
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let mine = Self.hello(initiator ? 3 : 2, ephemeral.publicKey.x963Representation, nonce)
        var m1 = Data(), m2 = Data(), m3 = Data()
        try await channel.deadline(15) {
            if initiator {
                m3 = mine
                m1 = Self.commitment(m3)
                try await channel.send(m1)
                m2 = try await channel.receive(max: Wire.maxHandshake)
                try await channel.send(m3)
            } else {
                m2 = mine
                m1 = try await channel.receive(max: Wire.maxHandshake)
                guard m1.count == 38 else { throw ASTPError.protocolViolation("not an Air Share peer") }
                try await channel.send(m2)
                m3 = try await channel.receive(max: Wire.maxHandshake)
                guard m1 == Self.commitment(m3) else { throw ASTPError.protocolViolation("handshake commitment mismatch") }
            }
        }
        let theirs = initiator ? m2 : m3
        guard theirs.count == 98, theirs.first == (initiator ? 2 : 3) else { throw ASTPError.protocolViolation("bad hello") }
        let keys = try ASTPCrypto.deriveKeys(
            mine: ephemeral, theirs: Data(theirs.dropFirst().prefix(65)), transcript: ASTPCrypto.sha256(m1, m2, m3))
        channel.useKeys(
            send: initiator ? keys.initiatorToResponder : keys.responderToInitiator,
            receive: initiator ? keys.responderToInitiator : keys.initiatorToResponder)

        if initiator { try await sendAuth(role: 1, transcript: keys.transcript) }
        let auth = try await expect("auth", within: 15)
        guard let keyHex = auth.key, let publicKey = ASTPCrypto.unhex(keyHex),
              let sigHex = auth.sig, let signature = ASTPCrypto.unhex(sigHex),
              try P256.Signing.PublicKey(x963Representation: publicKey).isValidSignature(
                P256.Signing.ECDSASignature(derRepresentation: signature),
                for: Self.authData(role: initiator ? 2 : 1, transcript: keys.transcript))
        else { throw ASTPError.protocolViolation("peer authentication failed") }
        if !initiator { try await sendAuth(role: 2, transcript: keys.transcript) }
        return PeerInfo(
            id: DeviceIdentity.id(of: publicKey), name: String((auth.name ?? "Unknown").prefix(40)),
            platform: auth.platform ?? "unknown", code: keys.code)
    }

    // MARK: Sender

    /// - Parameter confirm: called once the channel is secure; for a new device, ask the user to compare the code.
    func send(
        files: [OutgoingFile], text: String,
        confirm: (PeerInfo) async -> Bool,
        accepted: () -> Void = {},
        progress: (Int64, Int64) -> Void
    ) async throws {
        defer { channel.close() }
        do {
            let offer = try Wire.validate(Wire.Message(t: "offer", files: files.map(\.meta), text: text))
            let peer = try await handshake(initiator: true)
            guard await confirm(peer) else { throw ASTPError.cancelled(byPeer: false) }
            if isCancelled { throw ASTPError.cancelled(byPeer: false) }
            try await send(Wire.Message(t: "offer", files: offer.files, text: offer.text))
            guard let offsets = try await expect("accept", within: 120).offsets, offsets.count == files.count else {
                throw ASTPError.protocolViolation("bad accept")
            }
            accepted()

            // Read concurrently so a cancel from the receiver is seen while data is still being written.
            let reader = Task<Void, Error> { [channel] in
                do {
                    while true {
                        let message = try Wire.decode(await channel.receive())
                        if message.t == "done" { return }
                        if message.t == "cancel" { throw ASTPError.cancelled(byPeer: true) }
                        if message.t == "fileResult", message.ok != true { throw ASTPError.integrity("rejected by receiver") }
                    }
                } catch {
                    channel.close()
                    throw error
                }
            }

            do {
                var sent: Int64 = 0
                for (index, file) in files.enumerated() {
                    var offset = offsets[index]
                    guard offset >= 0, offset <= file.meta.size else { throw ASTPError.protocolViolation("bad offset") }
                    let handle = try FileHandle(forReadingFrom: file.url)
                    defer { try? handle.close() }
                    try handle.seek(toOffset: UInt64(offset))
                    sent += offset
                    while offset < file.meta.size {
                        let want = Int(min(Int64(Wire.chunkSize), file.meta.size - offset))
                        guard let bytes = try handle.read(upToCount: want), !bytes.isEmpty else {
                            throw ASTPError.protocolViolation("file changed while sending")
                        }
                        let frame = Wire.dataFrame(index: index, offset: offset, bytes: bytes)
                        try await channel.deadline(180) { try await channel.send(frame) }
                        offset += Int64(bytes.count)
                        sent += Int64(bytes.count)
                        progress(sent, offer.totalSize)
                    }
                    try await send(Wire.Message(t: "fileEnd", i: index))
                }
                try await send(Wire.Message(t: "done"))
                try await channel.deadline(120) { try await reader.value }
            } catch {
                // The reader may hold the real reason (cancel from the peer).
                let timer = DispatchWorkItem { [channel] in channel.close() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 1, execute: timer)
                if case .failure(let cause as ASTPError) = await reader.result, cause == .cancelled(byPeer: true) {
                    throw cause
                }
                throw error
            }
        } catch {
            throw isCancelled ? ASTPError.cancelled(byPeer: false) : error
        }
    }

    // MARK: Receiver

    /// - Parameters:
    ///   - partialDirectory: app-private folder that keeps unfinished files so a retry resumes.
    ///   - approve: suspends until the user answers.
    ///   - aborted: the sender went away while the user was still deciding.
    ///   - deliver: takes ownership of a verified file.
    func receive(
        partialDirectory: URL,
        approve: (PeerInfo, Offer) async -> Bool,
        aborted: @escaping @Sendable () -> Void = {},
        deliver: (URL, FileMeta) throws -> Void,
        progress: (Int64, Int64) -> Void
    ) async throws {
        defer { channel.close() }
        do {
            let peer = try await handshake(initiator: false)
            let offer = try Wire.validate(try await expect("offer", within: 180))

            // Nothing but "cancel" can arrive before we accept, so this read also detects a vanished sender.
            let flag = Flag()
            var first: Task<Data, Error>? = Task { [channel] in
                do {
                    let frame = try await channel.receive()
                    if !flag.isSet { aborted() }
                    return frame
                } catch {
                    if !flag.isSet { aborted() }
                    throw error
                }
            }
            guard await approve(peer, offer) else {
                flag.set()
                try await send(Wire.Message(t: "reject"))
                return
            }
            flag.set()

            let fm = FileManager.default
            try fm.createDirectory(at: partialDirectory, withIntermediateDirectories: true)
            let parts = offer.files.map { partialDirectory.appendingPathComponent("\(peer.id)-\($0.sha256)") }
            let offsets = Wire.resumeOffsets(files: offer.files) { meta in
                let url = partialDirectory.appendingPathComponent("\(peer.id)-\(meta.sha256)")
                return ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
            }
            let missing = offer.totalSize - offsets.reduce(0, +)
            if let free = (try? fm.attributesOfFileSystem(forPath: partialDirectory.path))?[.systemFreeSize] as? NSNumber,
               free.int64Value < missing {
                throw ASTPError.noSpace
            }
            try await send(Wire.Message(t: "accept", offsets: offsets))

            var received: Int64 = 0
            for (index, meta) in offer.files.enumerated() {
                var offset = offsets[index]
                let url = parts[index]
                if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
                let handle = try FileHandle(forUpdating: url)
                defer { try? handle.close() }
                try handle.truncate(atOffset: UInt64(offset))
                try handle.seek(toOffset: 0)
                var hash = SHA256()
                var left = offset
                while left > 0 {
                    guard let d = try handle.read(upToCount: Int(min(left, 1 << 20))), !d.isEmpty else {
                        throw ASTPError.protocolViolation("partial file unreadable")
                    }
                    hash.update(data: d)
                    left -= Int64(d.count)
                }
                received += offset
                while true {
                    let pending = first
                    first = nil
                    let frame = try await channel.deadline(60) { () async throws -> Data in
                        if let pending { return try await pending.value }
                        return try await channel.receive()
                    }
                    if let chunk = Wire.parseData(frame) {
                        guard chunk.index == index, chunk.offset == offset, chunk.bytes.count <= Wire.maxChunk,
                              offset + Int64(chunk.bytes.count) <= meta.size
                        else { throw ASTPError.protocolViolation("bad data chunk") }
                        try handle.write(contentsOf: chunk.bytes)
                        hash.update(data: chunk.bytes)
                        offset += Int64(chunk.bytes.count)
                        received += Int64(chunk.bytes.count)
                        progress(received, offer.totalSize)
                    } else {
                        let message = try Wire.decode(frame)
                        if message.t == "cancel" { throw ASTPError.cancelled(byPeer: true) }
                        guard message.t == "fileEnd", message.i == index, offset == meta.size else {
                            throw ASTPError.protocolViolation("unexpected message")
                        }
                        break
                    }
                }
                try handle.close()
                let ok = ASTPCrypto.hex(Data(hash.finalize())) == meta.sha256
                if ok { try deliver(url, meta) }
                try? fm.removeItem(at: url)
                try await send(Wire.Message(t: "fileResult", i: index, ok: ok))
                if !ok { throw ASTPError.integrity(meta.path) }
            }
            // A text-only offer has no file loop to consume the pending read.
            if let pending = first {
                let message = try Wire.decode(try await channel.deadline(60) { try await pending.value })
                guard message.t == "done" else { throw ASTPError.protocolViolation("unexpected message") }
            } else {
                _ = try await expect("done", within: 60)
            }
            try await send(Wire.Message(t: "done"))
        } catch {
            throw isCancelled ? ASTPError.cancelled(byPeer: false) : error
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}
