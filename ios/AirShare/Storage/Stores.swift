import Foundation

/// Devices the user has paired with. The id is a hash of the public key, so a changed key is a new device.
struct TrustStore {
    var defaults: UserDefaults = .standard
    private let key = "trustedDevices"

    var all: [String: String] { defaults.dictionary(forKey: key) as? [String: String] ?? [:] }
    func isTrusted(_ id: String) -> Bool { all[id] != nil }

    func trust(_ peer: PeerInfo) {
        var d = all
        d[peer.id] = peer.name
        defaults.set(d, forKey: key)
    }

    func forget(_ id: String) {
        var d = all
        d[id] = nil
        defaults.set(d, forKey: key)
    }
}

struct HistoryStore {
    var url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("history.json")

    func load() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([HistoryEntry].self, from: data)) ?? []
    }

    func save(_ entries: [HistoryEntry]) {
        guard let data = try? JSONEncoder().encode(Array(entries.prefix(200))) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
