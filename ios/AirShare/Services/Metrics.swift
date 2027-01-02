import Foundation

/// Smoothed speed and remaining time.
struct TransferMetrics {
    private(set) var bytesPerSecond: Double = 0
    private var lastTime: TimeInterval?
    private var lastBytes: Int64 = 0

    mutating func sample(bytes: Int64, at time: TimeInterval) {
        guard let last = lastTime else {
            lastTime = time
            lastBytes = bytes
            return
        }
        let dt = time - last
        guard dt >= 0.5 else { return }
        let now = Double(max(0, bytes - lastBytes)) / dt
        bytesPerSecond = bytesPerSecond == 0 ? now : bytesPerSecond * 0.6 + now * 0.4
        lastTime = time
        lastBytes = bytes
    }

    func secondsRemaining(done: Int64, total: Int64) -> TimeInterval? {
        guard bytesPerSecond > 0, total >= done else { return nil }
        return Double(total - done) / bytesPerSecond
    }

    static func format(bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func format(seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m \(s % 60)s" : "\(s / 3600)h \((s % 3600) / 60)m"
    }
}
