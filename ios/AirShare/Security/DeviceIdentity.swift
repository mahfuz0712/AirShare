import CryptoKit
import Foundation
import Security

/// Long-term device key. The device id is a hash of the public key, so it cannot be spoofed.
struct DeviceIdentity: Sendable {
    let key: P256.Signing.PrivateKey

    var publicKey: Data { key.publicKey.x963Representation }
    var id: String { Self.id(of: publicKey) }

    static func id(of publicKey: Data) -> String {
        String(ASTPCrypto.hex(ASTPCrypto.sha256(publicKey)).prefix(32))
    }

    init(key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) {
        self.key = key
    }

    static func loadOrCreate(account: String = "device-identity") -> DeviceIdentity {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.mux.ios.airshare",
            kSecAttrAccount as String: account,
        ]
        var find = query
        find[kSecReturnData as String] = true
        var item: CFTypeRef?
        if SecItemCopyMatching(find as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data, let key = try? P256.Signing.PrivateKey(rawRepresentation: data) {
            return DeviceIdentity(key: key)
        }
        let identity = DeviceIdentity()
        var add = query
        add[kSecValueData as String] = identity.key.rawRepresentation
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemDelete(query as CFDictionary)
        SecItemAdd(add as CFDictionary, nil)
        return identity
    }
}
