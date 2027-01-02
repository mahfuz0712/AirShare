import Network
import SwiftUI
import UIKit

struct ActiveTransfer: Identifiable {
    let id = UUID()
    let outgoing: Bool
    var peerName: String
    var state: TransferState = .connecting
    var message = ""
    var code = ""
    var names: [String] = []
    var done: Int64 = 0
    var total: Int64 = 0
    var text = ""
    var metrics = TransferMetrics()
    var target: NearbyPeer?
}

/// A question that suspends the session until the user answers.
struct Question: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let accept: String
    let answer: (Bool) -> Void
}

@MainActor
final class AppModel: ObservableObject {
    @Published var peers: [NearbyPeer] = []
    @Published var selection: [OutgoingFile] = []
    @Published var text = ""
    @Published var transfer: ActiveTransfer?
    @Published var question: Question?
    @Published var history: [HistoryEntry] = []
    @Published var received: [URL] = []
    @Published var notice = ""
    @Published var bluetoothNote = ""
    @Published var port: UInt16 = 0
    @Published var staging = false
    @Published var deviceName: String {
        didSet { UserDefaults.standard.set(deviceName, forKey: "deviceName") }
    }
    @Published var visible: Bool {
        didSet {
            UserDefaults.standard.set(visible, forKey: "visible")
            refreshRadios()
        }
    }

    let identity = DeviceIdentity.loadOrCreate()
    let files = FileStore()
    let trust = TrustStore()
    private let historyStore = HistoryStore()
    private let network = LocalNetworkService()
    private let bluetooth = BluetoothDiscovery()
    private var session: TransferSession?
    private var wifiPeers: [NearbyPeer] = []
    private var blePeers: [NearbyPeer] = []
    private var active = false
    private var background: UIBackgroundTaskIdentifier = .invalid

    var myName: String {
        let n = deviceName.trimmingCharacters(in: .whitespaces)
        return String((n.isEmpty ? UIDevice.current.name : n).prefix(40))
    }

    var busy: Bool { transfer.map { !$0.state.isFinished } ?? false }

    init() {
        deviceName = UserDefaults.standard.string(forKey: "deviceName") ?? ""
        visible = UserDefaults.standard.object(forKey: "visible") as? Bool ?? true
        history = historyStore.load()
        files.clearOutbox()
        files.prunePartials()
        reloadReceived()
        network.onPeers = { [weak self] p in Task { @MainActor in self?.wifiPeers = p; self?.mergePeers() } }
        network.onReady = { [weak self] p in Task { @MainActor in self?.port = p; self?.updateBluetooth() } }
        network.onError = { [weak self] e in Task { @MainActor in self?.notice = e } }
        network.onConnection = { [weak self] c in Task { @MainActor in self?.incoming(c) } }
        bluetooth.onPeers = { [weak self] p in Task { @MainActor in self?.blePeers = p; self?.mergePeers() } }
        bluetooth.onStatus = { [weak self] s in Task { @MainActor in self?.bluetoothNote = s } }
    }

    // MARK: Radios

    func setActive(_ value: Bool) {
        guard value != active else { return }
        active = value
        refreshRadios()
    }

    func refreshRadios() {
        if active {
            network.startBrowsing(ownID: identity.id)
            bluetooth.scan(true)
        } else {
            network.stopBrowsing()
            bluetooth.scan(false)
        }
        if active && visible {
            network.startListening(id: identity.id, name: myName)
        } else if !busy {
            network.stopListening()
            port = 0
        }
        updateBluetooth()
    }

    private func updateBluetooth() {
        guard active, visible, port != 0 else { return bluetooth.advertise(nil) }
        bluetooth.advertise(.init(id: identity.id, name: myName, pf: "ios", port: port,
                                  ips: LocalNetworkService.localAddresses()))
    }

    private func mergePeers() {
        var byID: [String: NearbyPeer] = [:]
        for p in blePeers where p.id != identity.id { byID[p.id] = p }
        for var p in wifiPeers {
            p.endpoints += byID[p.id]?.endpoints ?? []
            byID[p.id] = p
        }
        peers = byID.values.sorted { $0.name < $1.name }
    }

    // MARK: Selection

    func add(_ urls: [URL], removeSource: Bool = false) {
        staging = true
        let store = files
        Task {
            let result = await Task.detached { () -> Result<[OutgoingFile], Error> in
                defer { if removeSource { urls.forEach { try? FileManager.default.removeItem(at: $0) } } }
                return Result { try urls.flatMap { try store.stage($0) } }
            }.value
            staging = false
            switch result {
            case .success(let new):
                // Two picks may share a name; paths in one offer must be unique.
                var taken = Set(selection.map { $0.meta.path.lowercased() })
                for f in new {
                    var path = f.meta.path
                    var n = 1
                    while !taken.insert(path.lowercased()).inserted {
                        let ns = f.meta.path as NSString
                        let ext = ns.pathExtension
                        path = "\(ns.deletingPathExtension) (\(n))" + (ext.isEmpty ? "" : ".\(ext)")
                        n += 1
                    }
                    let meta = FileMeta(path: path, size: f.meta.size, mime: f.meta.mime, sha256: f.meta.sha256)
                    selection.append(OutgoingFile(meta: meta, url: f.url))
                }
            case .failure(let error):
                notice = "Could not add: \(error.localizedDescription)"
            }
        }
    }

    func clearSelection() {
        guard !busy else { return }
        selection = []
        text = ""
        files.clearOutbox()
    }

    // MARK: Send

    func send(to peer: NearbyPeer) {
        guard !busy else { return notice = "Another transfer is running" }
        guard !selection.isEmpty || !text.isEmpty else { return notice = "Choose files or type a text first" }
        guard let endpoint = peer.endpoints.first else { return notice = "No network path to \(peer.name)" }
        let session = TransferSession(
            connection: NWConnection(to: endpoint, using: LocalNetworkService.parameters()),
            identity: identity, name: myName)
        begin(session, ActiveTransfer(outgoing: true, peerName: peer.name, message: "Connecting…",
                                      names: selection.map(\.meta.path), text: text, target: peer))
        let outgoing = selection
        let message = text
        Task.detached { [weak self] in
            var error: Error?
            do {
                let throttle = Throttle()
                try await session.send(
                    files: outgoing, text: message,
                    confirm: { found in await self?.confirm(found, expected: peer.id) ?? false },
                    accepted: { Task { @MainActor in self?.move(to: .transferring, "Sending…") } },
                    progress: { done, total in
                        if throttle.allows(done, total) { Task { @MainActor in self?.progress(done, total) } }
                    })
            } catch let e {
                error = e
            }
            await self?.finish(session, error)
        }
    }

    func sendManual(_ address: String) {
        guard let endpoint = LocalNetworkService.parseManual(address) else { return notice = "Enter an address like 192.168.43.20:47530" }
        send(to: NearbyPeer(id: address, name: address, platform: "unknown", endpoints: [endpoint], source: "Manual"))
    }

    /// Sends the same selection again; the receiver keeps partial files, so it continues where it stopped.
    func retry() {
        if let target = transfer?.target { send(to: target) }
    }

    /// `expected` is the id that discovery advertised for the row the user tapped.
    private func confirm(_ peer: PeerInfo, expected: String) async -> Bool {
        transfer?.peerName = peer.name
        transfer?.code = peer.code
        let mismatch = expected.count == 32 && expected != peer.id
        if mismatch || !trust.isTrusted(peer.id) {
            move(to: .confirming, "Compare the code with \(peer.name)")
            let ok = await ask(Question(
                title: mismatch ? "Different device answered: \(peer.name)" : "Pair with \(peer.name)?",
                detail: "Continue only if the other screen shows \(peer.code).",
                accept: "Codes match", answer: { _ in }))
            if !ok { return false }
            trust.trust(peer)
        }
        move(to: .waiting, "Waiting for \(peer.name) to accept…")
        return true
    }

    // MARK: Receive

    private func incoming(_ connection: NWConnection) {
        guard visible, !busy else { return connection.cancel() }
        let session = TransferSession(connection: connection, identity: identity, name: myName)
        begin(session, ActiveTransfer(outgoing: false, peerName: "Incoming", message: "Connecting…"))
        let store = files
        Task.detached { [weak self] in
            var error: Error?
            do {
                let throttle = Throttle()
                try await session.receive(
                    partialDirectory: store.partial,
                    approve: { peer, offer in await self?.approve(peer, offer) ?? false },
                    aborted: { Task { @MainActor in self?.senderLeft() } },
                    deliver: { url, meta in try store.deliver(url, path: meta.path) },
                    progress: { done, total in
                        if throttle.allows(done, total) { Task { @MainActor in self?.progress(done, total) } }
                    })
            } catch let e {
                error = e
            }
            await self?.finish(session, error)
        }
    }

    private func approve(_ peer: PeerInfo, _ offer: Offer) async -> Bool {
        transfer?.peerName = peer.name
        transfer?.code = peer.code
        transfer?.names = offer.files.map(\.path)
        transfer?.total = offer.totalSize
        transfer?.text = offer.text
        move(to: .prompt, "\(peer.name) wants to send you something")
        let list = offer.files.prefix(5).map(\.path).joined(separator: "\n")
        let more = offer.files.count > 5 ? "\n+\(offer.files.count - 5) more" : ""
        let known = trust.isTrusted(peer.id) ? "Paired device" : "NEW device. Check both screens show the same code."
        let ok = await ask(Question(
            title: "Accept from \(peer.name)?",
            detail: "Code \(peer.code)\n\(known)\n\(offer.files.count) files, \(TransferMetrics.format(bytes: offer.totalSize))\n\(list)\(more)"
                + (offer.text.isEmpty ? "" : "\n+ a text message"),
            accept: "Accept", answer: { _ in }))
        if ok {
            trust.trust(peer)
            move(to: .transferring, "Receiving…")
        } else if transfer?.state == .prompt {
            move(to: .rejected, "You rejected the request")
        }
        return ok
    }

    private func ask(_ q: Question) async -> Bool {
        // Unanswered questions count as "no", like the 110 s limit on Android and desktop.
        let expiry = Task { [weak self] in
            try await Task.sleep(for: .seconds(110))
            self?.dismissQuestion()
        }
        defer { expiry.cancel() }
        return await withCheckedContinuation { done in
            var answered = false
            question = Question(title: q.title, detail: q.detail, accept: q.accept) { [weak self] value in
                guard !answered else { return }
                answered = true
                self?.question = nil
                done.resume(returning: value)
            }
        }
    }

    private func senderLeft() {
        guard transfer?.state == .prompt else { return }
        move(to: .failed, "The sender cancelled or disconnected")
        dismissQuestion()
    }

    func dismissQuestion() {
        question?.answer(false)
    }

    // MARK: Progress and completion

    private func begin(_ session: TransferSession, _ transfer: ActiveTransfer) {
        self.session = session
        self.transfer = transfer
        UIApplication.shared.isIdleTimerDisabled = true
        // Short grace period only: iOS suspends the app soon after it leaves the foreground.
        background = UIApplication.shared.beginBackgroundTask { [weak self] in
            Task { @MainActor in self?.endBackground() }
        }
    }

    private func endBackground() {
        if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        background = .invalid
    }

    private func move(to state: TransferState, _ message: String) {
        guard let current = transfer?.state, current.canMove(to: state) else { return }
        transfer?.state = state
        transfer?.message = message
    }

    private func progress(_ done: Int64, _ total: Int64) {
        transfer?.done = done
        transfer?.total = total
        transfer?.metrics.sample(bytes: done, at: ProcessInfo.processInfo.systemUptime)
    }

    func cancel() {
        session?.cancel()
        dismissQuestion()
        move(to: .cancelled, "Cancelled")
    }

    private func finish(_ finished: TransferSession, _ error: Error?) {
        guard finished === session else { return }
        dismissQuestion()
        switch error as? ASTPError {
        case nil where error == nil:
            move(to: .completed, "Done")
        case .rejected?:
            move(to: .rejected, "The receiver rejected the request")
        case .cancelled(let byPeer)?:
            move(to: .cancelled, byPeer ? "Cancelled by the other device" : "Cancelled")
        default:
            move(to: .failed, error?.localizedDescription ?? "Failed")
        }
        if let t = transfer, !(t.names.isEmpty && t.text.isEmpty) {
            let entry = HistoryEntry(peer: t.peerName, outgoing: t.outgoing, names: t.names, bytes: t.total,
                                     result: t.state.rawValue,
                                     text: t.outgoing || t.state == .completed ? t.text : "")
            history.insert(entry, at: 0)
            historyStore.save(history)
        }
        session = nil
        UIApplication.shared.isIdleTimerDisabled = false
        endBackground()
        reloadReceived()
        if !active || !visible { network.stopListening() }
    }

    func reloadReceived() {
        received = files.receivedFiles()
    }

    func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        reloadReceived()
    }

    func clearHistory() {
        history = []
        historyStore.save([])
    }
}

/// Limits UI updates to a few per second.
final class Throttle: @unchecked Sendable {
    private let lock = NSLock()
    private var last: TimeInterval = 0

    func allows(_ done: Int64, _ total: Int64) -> Bool {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            guard done >= total || now - last > 0.2 else { return false }
            last = now
            return true
        }
    }
}
