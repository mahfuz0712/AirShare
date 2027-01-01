import Foundation

enum ASTPError: LocalizedError, Equatable {
    case protocolViolation(String)
    case rejected
    case cancelled(byPeer: Bool)
    case connectionLost
    case integrity(String)
    case noSpace

    var errorDescription: String? {
        switch self {
        case .protocolViolation(let what): return "Protocol error: \(what)"
        case .rejected: return "The other device rejected the request"
        case .cancelled(let byPeer): return byPeer ? "Cancelled by the other device" : "Cancelled"
        case .connectionLost: return "Connection lost. Send again to resume."
        case .integrity(let path): return "Integrity check failed: \(path)"
        case .noSpace: return "Not enough free space"
        }
    }
}

enum Wire {
    static let serviceType = "_airshare-astp._tcp"
    static let preferredPort: UInt16 = 47530
    static let chunkSize = 64 * 1024
    static let maxChunk = 256 * 1024
    static let maxFrame = maxChunk + 64
    static let maxControl = maxFrame - 64
    static let maxHandshake = 128
    static let maxFiles = 1000
    static let maxText = 32 * 1024
    static let maxFileSize: Int64 = 1 << 40
    static let controlType: UInt8 = 1
    static let dataType: UInt8 = 2

    /// One JSON control message; unused fields are omitted.
    struct Message: Codable, Equatable {
        var t: String
        var name: String?
        var platform: String?
        var key: String?
        var sig: String?
        var files: [FileMeta]?
        var text: String?
        var offsets: [Int64]?
        var i: Int?
        var ok: Bool?
    }

    static func encode(_ message: Message) throws -> Data {
        let json = try JSONEncoder().encode(message)
        guard json.count <= maxControl else { throw ASTPError.protocolViolation("message too large: send fewer files at once") }
        return Data([controlType]) + json
    }

    static func decode(_ plain: Data) throws -> Message {
        guard plain.count >= 2, plain.first == controlType else { throw ASTPError.protocolViolation("unexpected frame") }
        do {
            return try JSONDecoder().decode(Message.self, from: plain.dropFirst())
        } catch {
            throw ASTPError.protocolViolation("malformed message")
        }
    }

    static func dataFrame(index: Int, offset: Int64, bytes: Data) -> Data {
        var out = Data(capacity: 13 + bytes.count)
        out.append(dataType)
        withUnsafeBytes(of: UInt32(index).bigEndian) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt64(offset).bigEndian) { out.append(contentsOf: $0) }
        out.append(bytes)
        return out
    }

    static func parseData(_ frame: Data) -> (index: Int, offset: Int64, bytes: Data)? {
        guard frame.count > 13, frame.first == dataType else { return nil }
        let head = [UInt8](frame.prefix(13))
        let index = head[1..<5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let offset = head[5..<13].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard offset <= UInt64(maxFileSize) else { return nil }
        return (Int(index), Int64(offset), Data(frame.dropFirst(13)))
    }

    static func validate(_ message: Message) throws -> Offer {
        guard message.t == "offer", let files = message.files, files.count <= maxFiles else {
            throw ASTPError.protocolViolation("bad offer")
        }
        var seen = Set<String>()
        for f in files {
            guard PathRules.isValid(f.path) else { throw ASTPError.protocolViolation("unsafe file path") }
            guard seen.insert(f.path.lowercased()).inserted else { throw ASTPError.protocolViolation("duplicate file path") }
            guard f.size >= 0, f.size <= maxFileSize else { throw ASTPError.protocolViolation("bad file size") }
            guard f.sha256.utf8.count == 64, f.sha256.allSatisfy({ "0123456789abcdef".contains($0) }) else {
                throw ASTPError.protocolViolation("bad file hash")
            }
            guard f.mime.utf16.count <= 127 else { throw ASTPError.protocolViolation("bad mime type") }
        }
        let text = message.text ?? ""
        guard text.utf8.count <= maxText else { throw ASTPError.protocolViolation("text too long") }
        guard !files.isEmpty || !text.isEmpty else { throw ASTPError.protocolViolation("empty offer") }
        return Offer(files: files, text: text)
    }

    /// Where the receiver wants each file to start, given what it already holds.
    static func resumeOffsets(files: [FileMeta], partialSize: (FileMeta) -> Int64) -> [Int64] {
        var used = Set<String>()
        return files.map { f in
            guard used.insert(f.sha256).inserted else { return 0 }
            let have = partialSize(f)
            return have >= 0 && have <= f.size ? have : 0
        }
    }
}
