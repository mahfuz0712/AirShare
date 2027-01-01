import Foundation

enum TransferState: String, Sendable {
    case connecting, confirming, waiting, prompt, transferring, completed, rejected, failed, cancelled

    var isFinished: Bool { [.completed, .rejected, .failed, .cancelled].contains(self) }

    func canMove(to next: TransferState) -> Bool {
        if isFinished { return false }
        if next == .failed || next == .cancelled { return true }
        switch self {
        case .connecting: return [.confirming, .waiting, .prompt].contains(next)
        case .confirming: return next == .waiting || next == .rejected
        case .waiting: return next == .transferring || next == .rejected || next == .completed
        case .prompt: return next == .transferring || next == .rejected
        case .transferring: return next == .completed
        default: return false
        }
    }
}
