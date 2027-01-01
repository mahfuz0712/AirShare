import Foundation

struct PeerInfo: Equatable, Sendable {
    let id: String
    let name: String
    let platform: String
    /// Six digit code derived from the session keys; both screens must show the same one.
    let code: String
}

struct FileMeta: Codable, Equatable, Sendable {
    let path: String
    let size: Int64
    let mime: String
    let sha256: String
}

struct Offer: Equatable, Sendable {
    let files: [FileMeta]
    let text: String
    var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }
}

struct OutgoingFile: Sendable {
    let meta: FileMeta
    let url: URL
}

struct HistoryEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    let peer: String
    let outgoing: Bool
    let names: [String]
    let bytes: Int64
    let result: String
    let text: String
}
