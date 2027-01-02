import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct SendView: View {
    @EnvironmentObject private var model: AppModel
    @State private var photos: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var importTypes: [UTType] = [.item]
    @State private var contacts = false
    @State private var address = ""

    var body: some View {
        HudScreen(title: "AIR SHARE · RADAR") {
            if let t = model.transfer { TransferCard(transfer: t) }
            HudPanel(title: "1 · CHOOSE WHAT TO SEND") {
                HStack {
                    Button("Files") { importTypes = [.item]; importing = true }
                    Button("Folder") { importTypes = [.folder]; importing = true }
                    PhotosPicker("Photos", selection: $photos, matching: .any(of: [.images, .videos]))
                    Button("Contacts") { contacts = true }
                }
                .buttonStyle(.bordered)
                .font(.footnote)
                TextField("Text message (optional)", text: $model.text, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                if model.staging { ProgressView("Preparing files…") }
                ForEach(model.selection, id: \.url) { f in
                    HStack {
                        Text(f.meta.path).lineLimit(1)
                        Spacer()
                        Text(TransferMetrics.format(bytes: f.meta.size)).foregroundStyle(Hud.dim)
                        Button { model.selection.removeAll { $0.url == f.url } } label: { Image(systemName: "xmark") }
                            .disabled(model.busy)
                            .accessibilityLabel("Remove \(f.meta.path)")
                    }
                    .font(.footnote)
                }
                if !model.selection.isEmpty || !model.text.isEmpty {
                    Button("Clear", role: .destructive) { model.clearSelection() }.disabled(model.busy)
                }
            }
            HudPanel(title: "2 · TAP A RECEIVER") {
                if !model.bluetoothNote.isEmpty { Text(model.bluetoothNote).foregroundStyle(Hud.accent).font(.footnote) }
                if model.peers.isEmpty {
                    HStack {
                        ProgressView()
                        Text("Searching… The other device must have Air Share open and visible.")
                            .font(.footnote).foregroundStyle(Hud.dim)
                    }
                }
                ForEach(model.peers) { peer in
                    Button { model.send(to: peer) } label: {
                        HStack {
                            Image(systemName: "dot.radiowaves.left.and.right")
                            VStack(alignment: .leading) {
                                Text(peer.name).bold()
                                Text("\(peer.platform) · \(peer.source)").font(.caption).foregroundStyle(Hud.dim)
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.busy || model.staging)
                }
                Text("Not listed? Join the same hotspot and type the address shown on its Receive screen.")
                    .font(.caption).foregroundStyle(Hud.dim)
                HStack {
                    TextField("192.168.43.20:47530", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                    Button("Send") { model.sendManual(address) }.disabled(model.busy || model.staging)
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.add(urls) }
        }
        .sheet(isPresented: $contacts) {
            ContactPicker { url in model.add([url], removeSource: true) }
        }
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task {
                var urls: [URL] = []
                for item in items {
                    if let media = try? await item.loadTransferable(type: PickedMedia.self) { urls.append(media.url) }
                }
                if urls.count < items.count { model.notice = "Some items could not be loaded" }
                model.add(urls, removeSource: true)
            }
        }
    }
}
