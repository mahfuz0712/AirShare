import CryptoKit
import Foundation
import Network

/// Length-prefixed frames over NWConnection, optionally sealed with per-direction AES-GCM keys.
final class FrameConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "airshare.connection")
    private let lock = NSLock()
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func start() async throws {
        try await deadline(15) {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                var resumed = false
                self.connection.stateUpdateHandler = { state in
                    guard !resumed else { return }
                    switch state {
                    case .ready:
                        resumed = true
                        done.resume()
                    case .failed, .cancelled:
                        resumed = true
                        done.resume(throwing: ASTPError.connectionLost)
                    default:
                        break
                    }
                }
                self.connection.start(queue: self.queue)
            }
        }
    }

    func close() {
        connection.cancel()
    }

    /// Cancels the connection if `work` takes longer than `seconds`, which makes pending I/O fail.
    func deadline<T>(_ seconds: Double, _ work: () async throws -> T) async throws -> T {
        let timer = DispatchWorkItem { [connection] in connection.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: timer)
        defer { timer.cancel() }
        return try await work()
    }

    func useKeys(send: SymmetricKey, receive: SymmetricKey) {
        lock.withLock {
            sendKey = send
            receiveKey = receive
        }
    }

    var isSecure: Bool { lock.withLock { sendKey != nil } }

    func send(_ body: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            // Sealing and queueing happen under one lock so wire order matches the nonce counter.
            lock.lock()
            defer { lock.unlock() }
            do {
                var payload = body
                if let key = sendKey {
                    payload = try ASTPCrypto.seal(body, key: key, counter: sendCounter)
                    sendCounter += 1
                }
                var frame = Data()
                withUnsafeBytes(of: UInt32(payload.count).bigEndian) { frame.append(contentsOf: $0) }
                frame.append(payload)
                connection.send(content: frame, completion: .contentProcessed { error in
                    if error != nil {
                        done.resume(throwing: ASTPError.connectionLost)
                    } else {
                        done.resume()
                    }
                })
            } catch {
                done.resume(throwing: error)
            }
        }
    }

    func receive(max: Int = Wire.maxFrame) async throws -> Data {
        let header = try await exactly(4)
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= max else { throw ASTPError.protocolViolation("bad frame length") }
        let body = try await exactly(length)
        return try lock.withLock {
            guard let key = receiveKey else { return body }
            let plain = try ASTPCrypto.open(body, key: key, counter: receiveCounter)
            receiveCounter += 1
            return plain
        }
    }

    private func exactly(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count {
                    done.resume(returning: data)
                } else {
                    done.resume(throwing: ASTPError.connectionLost)
                }
            }
        }
    }
}
