import SwiftUI
import UIKit

struct TransferCard: View {
    @EnvironmentObject private var model: AppModel
    let transfer: ActiveTransfer

    var body: some View {
        HudPanel(title: transfer.outgoing ? "SENDING TO \(transfer.peerName)" : "FROM \(transfer.peerName)") {
            Text(transfer.message).font(.footnote)
            if !transfer.code.isEmpty {
                Text("CODE \(transfer.code)").font(.title3.monospaced().bold()).foregroundStyle(Hud.accent)
            }
            if transfer.total > 0 {
                ProgressView(value: Double(transfer.done), total: Double(transfer.total))
                HStack {
                    Text("\(TransferMetrics.format(bytes: transfer.done)) / \(TransferMetrics.format(bytes: transfer.total))")
                    Spacer()
                    if transfer.state == .transferring, transfer.metrics.bytesPerSecond > 0 {
                        Text("\(TransferMetrics.format(bytes: Int64(transfer.metrics.bytesPerSecond)))/s")
                        if let left = transfer.metrics.secondsRemaining(done: transfer.done, total: transfer.total) {
                            Text("· \(TransferMetrics.format(seconds: left)) left")
                        }
                    }
                }
                .font(.caption.monospaced())
                .foregroundStyle(Hud.dim)
            }
            if !transfer.outgoing, transfer.state == .completed, !transfer.text.isEmpty {
                Text(transfer.text).textSelection(.enabled)
                Button("Copy text") { UIPasteboard.general.string = transfer.text }
            }
            if !transfer.state.isFinished {
                Button("Cancel", role: .destructive) { model.cancel() }
            } else {
                HStack {
                    if transfer.outgoing, transfer.state == .failed || transfer.state == .cancelled {
                        Button("Resume") { model.retry() }
                    }
                    Spacer()
                    Button("Dismiss") { model.transfer = nil }
                }
            }
        }
    }
}
