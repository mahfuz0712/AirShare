import Foundation

/// Same rules as `Protocol.validPath` in the Java core. See docs/TRANSFER_PROTOCOL.md.
enum PathRules {
    private static let forbidden = Set("\\:*?\"<>|".unicodeScalars)

    private static func isReserved(_ segment: String) -> Bool {
        let base = segment.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)[0].lowercased()
        if ["con", "prn", "aux", "nul"].contains(base) { return true }
        return base.count == 4 && (base.hasPrefix("com") || base.hasPrefix("lpt")) && "123456789".contains(base.last!)
    }

    static func isValid(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf16.count <= 1024 else { return false }
        // Split on scalars: a "/" followed by a combining mark must still count as a separator.
        let parts = path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= 16 else { return false }
        for part in parts {
            let s = String(String.UnicodeScalarView(part))
            if s.isEmpty || s == "." || s == ".." || part.last == "." || part.last == " " || s.utf8.count > 200 { return false }
            if part.contains(where: { $0.value < 0x20 || $0.value == 0x7f || forbidden.contains($0) }) { return false }
            if isReserved(s) { return false }
        }
        return true
    }

    /// Turns any single local file name into a valid path segment.
    static func safeName(_ name: String) -> String {
        var view = String.UnicodeScalarView()
        for c in name.unicodeScalars {
            view.append(c.value < 0x20 || c.value == 0x7f || c == "/" || forbidden.contains(c) ? "_" : c)
        }
        var s = String(view)
        while s.utf8.count > 180 {
            let ext = (s as NSString).pathExtension
            let stem = (s as NSString).deletingPathExtension
            s = (!ext.isEmpty && ext.count <= 10 && !stem.isEmpty) ? String(stem.dropLast()) + "." + ext : String(s.dropLast())
        }
        // trim after truncating, which can expose a trailing dot or space
        while s.hasSuffix(".") || s.hasSuffix(" ") { s.removeLast() }
        if s.isEmpty { return "file" }
        return isValid(s) ? s : "_" + s
    }
}
