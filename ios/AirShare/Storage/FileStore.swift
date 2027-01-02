import Foundation
import UniformTypeIdentifiers

/// Outbox (staged copies), Received (visible in the Files app) and partial files.
struct FileStore: Sendable {
    let received: URL
    let partial: URL
    let outbox: URL

    init(root: URL? = nil) {
        let fm = FileManager.default
        let documents = root ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let support = root ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        received = documents.appendingPathComponent("Received", isDirectory: true)
        partial = support.appendingPathComponent("Partial", isDirectory: true)
        outbox = root?.appendingPathComponent("Outbox", isDirectory: true)
            ?? fm.temporaryDirectory.appendingPathComponent("Outbox", isDirectory: true)
        for dir in [received, partial, outbox] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// Removes partial files that nobody resumed for a week.
    func prunePartials(now: Date = Date()) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        for url in (try? fm.contentsOfDirectory(at: partial, includingPropertiesForKeys: Array(keys))) ?? [] {
            if let date = try? url.resourceValues(forKeys: keys).contentModificationDate,
               now.timeIntervalSince(date) > 7 * 86_400 {
                try? fm.removeItem(at: url)
            }
        }
    }

    static func unique(_ url: URL) -> URL {
        var candidate = url
        var n = 1
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
            candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            n += 1
        }
        return candidate
    }

    /// Moves a verified file into Received. The path was already validated; check containment again.
    func deliver(_ source: URL, path: String) throws {
        guard PathRules.isValid(path) else { throw ASTPError.protocolViolation("unsafe file path") }
        let target = received.appendingPathComponent(path).standardizedFileURL
        guard target.path.hasPrefix(received.standardizedFileURL.path + "/") else {
            throw ASTPError.protocolViolation("unsafe file path")
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source, to: Self.unique(target))
    }

    static func mime(for url: URL) -> String {
        if url.pathExtension.lowercased() == "vcf" { return "text/vcard" }
        return UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// Copies a picked file or folder into the outbox and returns the files in it, hashed.
    func stage(_ source: URL) throws -> [OutgoingFile] {
        let fm = FileManager.default
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory) else { throw CocoaError(.fileNoSuchFile) }
        let holder = outbox.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: holder, withIntermediateDirectories: true)
        let copy = holder.appendingPathComponent(PathRules.safeName(source.lastPathComponent))
        try fm.copyItem(at: source, to: copy)
        if !isDirectory.boolValue { return [try describe(copy, path: copy.lastPathComponent)] }

        var files: [OutgoingFile] = []
        guard let walk = fm.enumerator(atPath: copy.path) else { return [] }
        while let relative = walk.nextObject() as? String {
            // symbolic links and directories are skipped
            guard walk.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
            let segments = ([copy.lastPathComponent] + relative.split(separator: "/").map(String.init)).map(PathRules.safeName)
            let path = segments.joined(separator: "/")
            guard PathRules.isValid(path) else { throw ASTPError.protocolViolation("folder is nested too deeply") }
            files.append(try describe(copy.appendingPathComponent(relative), path: path))
            if files.count > Wire.maxFiles { throw ASTPError.protocolViolation("more than \(Wire.maxFiles) files") }
        }
        return files
    }

    private func describe(_ url: URL, path: String) throws -> OutgoingFile {
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let meta = FileMeta(path: path, size: size, mime: Self.mime(for: url), sha256: try ASTPCrypto.sha256(file: url))
        return OutgoingFile(meta: meta, url: url)
    }

    func clearOutbox() {
        try? FileManager.default.removeItem(at: outbox)
        try? FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
    }

    func receivedFiles() -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let walk = FileManager.default.enumerator(at: received, includingPropertiesForKeys: keys) else { return [] }
        return walk.compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: Set(keys)).isRegularFile) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
