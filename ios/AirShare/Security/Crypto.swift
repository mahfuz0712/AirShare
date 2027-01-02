import CryptoKit
import Foundation

/// Standard primitives from CryptoKit only: ECDH / ECDSA on P-256, SHA-256, HKDF, AES-256-GCM.
enum ASTPCrypto {
    static func sha256(_ parts: Data...) -> Data {
        var h = SHA256()
        parts.forEach { h.update(data: $0) }
        return Data(h.finalize())
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func unhex(_ s: String) -> Data? {
        guard s.count % 2 == 0, s.count <= 2048 else { return nil }
        var out = Data(capacity: s.count / 2)
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            out.append(b)
            i = j
        }
        return out
    }

    static func sha256(file url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var h = SHA256()
        while true {
            let more = try autoreleasepool { () -> Bool in
                guard let d = try handle.read(upToCount: 1 << 20), !d.isEmpty else { return false }
                h.update(data: d)
                return true
            }
            if !more { break }
        }
        return hex(Data(h.finalize()))
    }

    struct SessionKeys {
        let initiatorToResponder: SymmetricKey
        let responderToInitiator: SymmetricKey
        let code: String
        let transcript: Data
    }

    static func deriveKeys(mine: P256.KeyAgreement.PrivateKey, theirs: Data, transcript: Data) throws -> SessionKeys {
        let secret = try mine.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: theirs))
        func derive(_ info: String, _ count: Int) -> Data {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data(info.utf8), outputByteCount: count)
                .withUnsafeBytes { Data($0) }
        }
        let keys = derive("ASTP1 keys", 64)
        let n = derive("ASTP1 sas", 4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return SessionKeys(
            initiatorToResponder: SymmetricKey(data: keys.prefix(32)),
            responderToInitiator: SymmetricKey(data: keys.suffix(32)),
            code: String(format: "%06u", n % 1_000_000),
            transcript: transcript)
    }

    private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try AES.GCM.Nonce(data: bytes)
    }

    static func seal(_ plain: Data, key: SymmetricKey, counter: UInt64) throws -> Data {
        let box = try AES.GCM.seal(plain, using: key, nonce: nonce(counter))
        return box.ciphertext + box.tag
    }

    static func open(_ sealed: Data, key: SymmetricKey, counter: UInt64) throws -> Data {
        guard sealed.count >= 16 else { throw ASTPError.protocolViolation("short frame") }
        let box = try AES.GCM.SealedBox(nonce: nonce(counter), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        return try AES.GCM.open(box, using: key)
    }
}
