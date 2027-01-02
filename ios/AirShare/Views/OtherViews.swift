import QuickLook
import SwiftUI

struct ReceiveView: View {
    @EnvironmentObject private var model: AppModel
    @State private var preview: URL?

    var body: some View {
        HudScreen(title: "AIR SHARE · RECEIVE") {
            if let t = model.transfer { TransferCard(transfer: t) }
            HudPanel(title: "THIS DEVICE") {
                Toggle("Visible to others", isOn: $model.visible)
                Text(model.myName).font(.title2.bold())
                if model.visible && model.port != 0 {
                    ForEach(LocalNetworkService.localAddresses(), id: \.self) { ip in
                        Text("\(ip):\(String(model.port))").font(.footnote.monospaced()).textSelection(.enabled)
                    }
                }
                Text("Keep Air Share open on this screen or any other. iOS stops receiving once the app is in the background.")
                    .font(.caption).foregroundStyle(Hud.dim)
            }
            HudPanel(title: "RECEIVED FILES") {
                if model.received.isEmpty { Text("Nothing yet.").foregroundStyle(Hud.dim) }
                ForEach(model.received, id: \.self) { url in
                    HStack {
                        Button(url.lastPathComponent) { preview = url }.lineLimit(1)
                        Spacer()
                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        Button(role: .destructive) { model.delete(url) } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Delete \(url.lastPathComponent)")
                    }
                    .font(.footnote)
                }
            }
        }
        .quickLookPreview($preview)
    }
}

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HudScreen(title: "AIR SHARE · HISTORY") {
            if model.history.isEmpty { Text("No transfers yet.").foregroundStyle(Hud.dim) }
            ForEach(model.history) { h in
                HudPanel(title: "\(h.outgoing ? "▲ SENT TO" : "▼ FROM") \(h.peer)") {
                    Text(h.names.isEmpty ? "Text message" : h.names.prefix(3).joined(separator: ", ")).font(.footnote)
                    if !h.text.isEmpty { Text(h.text).font(.footnote).textSelection(.enabled) }
                    Text("\(h.result.uppercased()) · \(TransferMetrics.format(bytes: h.bytes)) · \(h.date.formatted())")
                        .font(.caption).foregroundStyle(h.result == "completed" ? Hud.good : Hud.danger)
                }
            }
            if !model.history.isEmpty { Button("Clear history", role: .destructive) { model.clearHistory() } }
        }
    }
}

struct SystemView: View {
    @EnvironmentObject private var model: AppModel
    @State private var paired: [String: String] = [:]

    var body: some View {
        HudScreen(title: "AIR SHARE · SYSTEM") {
            HudPanel(title: "DEVICE NAME") {
                TextField(model.myName, text: $model.deviceName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.refreshRadios() }
                Text("ID \(model.identity.id.prefix(12))").font(.caption.monospaced()).foregroundStyle(Hud.dim)
            }
            HudPanel(title: "PAIRED DEVICES") {
                if paired.isEmpty { Text("None yet.").foregroundStyle(Hud.dim) }
                ForEach(paired.sorted { $0.value < $1.value }, id: \.key) { entry in
                    HStack {
                        Text(entry.value)
                        Spacer()
                        Button("Forget", role: .destructive) {
                            model.trust.forget(entry.key)
                            paired = model.trust.all
                        }
                    }
                }
            }
            HudPanel(title: "HOW IT WORKS") {
                Text("""
                No internet or cloud is used. Two Apple devices connect directly. For Android or a computer, \
                both must be on one hotspot or local network, because iOS has no Wi-Fi Direct. \
                Transfers are encrypted, and every transfer needs the receiver's approval.
                """)
                .font(.footnote)
                Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")")
                    .font(.caption).foregroundStyle(Hud.dim)
            }
        }
        .onAppear { paired = model.trust.all }
    }
}
