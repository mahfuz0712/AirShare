import Foundation
import Network

struct NearbyPeer: Identifiable, Equatable {
    let id: String
    var name: String
    var platform: String
    var endpoints: [NWEndpoint]
    var source: String
}

/// Bonjour advertising and browsing. `includePeerToPeer` lets two Apple devices connect over AWDL with no network.
final class LocalNetworkService {
    private var listener: NWListener?
    private var browser: NWBrowser?
    var onPeers: (([NearbyPeer]) -> Void)?
    var onConnection: ((NWConnection) -> Void)?
    var onReady: ((UInt16) -> Void)?
    var onError: ((String) -> Void)?

    static func parameters() -> NWParameters {
        let p = NWParameters.tcp
        p.includePeerToPeer = true
        return p
    }

    func startListening(id: String, name: String, preferPort: Bool = true) {
        stopListening()
        do {
            let port = preferPort ? NWEndpoint.Port(rawValue: Wire.preferredPort)! : .any
            let listener = try NWListener(using: Self.parameters(), on: port)
            let txt = NWTXTRecord(["id": id, "name": name, "pf": "ios", "v": "1"])
            listener.service = NWListener.Service(
                name: "AirShare-\(id.prefix(12))", type: Wire.serviceType, domain: nil, txtRecord: txt)
            listener.newConnectionHandler = { [weak self] in self?.onConnection?($0) }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                switch state {
                case .ready:
                    if let p = listener?.port?.rawValue { self?.onReady?(p) }
                case .failed(let error):
                    if preferPort {
                        self?.startListening(id: id, name: name, preferPort: false)
                    } else {
                        self?.onError?("Cannot receive: \(error.localizedDescription)")
                    }
                default:
                    break
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            if preferPort {
                startListening(id: id, name: name, preferPort: false)
            } else {
                onError?("Cannot receive: \(error.localizedDescription)")
            }
        }
    }

    func stopListening() {
        listener?.cancel()
        listener = nil
    }

    func startBrowsing(ownID: String) {
        stopBrowsing()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Wire.serviceType, domain: nil), using: Self.parameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let peers = results.compactMap { result -> NearbyPeer? in
                var txt: [String: String] = [:]
                if case .bonjour(let record) = result.metadata { txt = record.dictionary }
                var service = ""
                if case .service(let n, _, _, _) = result.endpoint { service = n }
                let id = txt["id"] ?? service
                guard id != ownID, !ownID.hasPrefix(id.replacingOccurrences(of: "AirShare-", with: "")) else { return nil }
                return NearbyPeer(id: id, name: txt["name"] ?? service, platform: txt["pf"] ?? "unknown",
                                  endpoints: [result.endpoint], source: "Wi-Fi")
            }
            self?.onPeers?(peers)
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.onError?("Search failed: \(error.localizedDescription)") }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }

    /// IPv4 addresses of this device, shown for manual connection over a hotspot.
    static func localAddresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var out: [String] = []
        var cursor = head
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                out.append(String(cString: host))
            }
        }
        return out
    }

    static func parseManual(_ text: String) -> NWEndpoint? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard let host = parts.first, parts.count <= 2, IPv4Address(String(host)) != nil else { return nil }
        let port = parts.count == 2 ? UInt16(parts[1]) : Wire.preferredPort
        guard let port, port > 0, let p = NWEndpoint.Port(rawValue: port) else { return nil }
        return .hostPort(host: NWEndpoint.Host(String(host)), port: p)
    }
}
