import Foundation

final class BonjourDiscoveryService: NSObject, ObservableObject {
    struct DiscoveredServer: Identifiable, Equatable {
        let id: String
        let name: String
        let host: String
        let port: Int
        let useTLS: Bool
        let version: String?

        var endpointDescription: String {
            "\(host):\(port)"
        }
    }

    enum State: Equatable {
        case idle
        case searching
        case found(Int)
        case failed(String)
    }

    @Published private(set) var servers: [DiscoveredServer] = []
    @Published private(set) var state: State = .idle

    private let browser = NetServiceBrowser()
    private var resolvingServices: [String: NetService] = [:]

    override init() {
        super.init()
        browser.delegate = self
    }

    deinit {
        browser.stop()
        resolvingServices.values.forEach { $0.stop() }
    }

    func start() {
        stop()
        servers = []
        state = .searching
        browser.searchForServices(
            ofType: "_photosink._tcp.",
            inDomain: "local."
        )
    }

    func stop() {
        browser.stop()
        resolvingServices.values.forEach { $0.stop() }
        resolvingServices.removeAll()

        if case .searching = state {
            state = servers.isEmpty ? .idle : .found(servers.count)
        }
    }

    private func resolved(_ service: NetService) {
        guard let rawHost = service.hostName, service.port > 0 else {
            resolvingServices.removeValue(forKey: serviceKey(service))
            return
        }

        let resolvedHost = rawHost.trimmingCharacters(
            in: CharacterSet(charactersIn: ".")
        )
        let txt = service.txtRecordData().map(NetService.dictionary(fromTXTRecord:)) ?? [:]
        let advertisedHost = txtString("hostname", from: txt)?
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let host = advertisedHost?.isEmpty == false ? advertisedHost! : resolvedHost
        let tlsValue = txtString("tls", from: txt)?.lowercased()
        let useTLS = tlsValue == "1" || tlsValue == "true" || tlsValue == "https"
        let version = txtString("version", from: txt)

        let server = DiscoveredServer(
            id: "\(host):\(service.port)",
            name: service.name,
            host: host,
            port: service.port,
            useTLS: useTLS,
            version: version
        )

        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
            servers.sort {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }

        resolvingServices.removeValue(forKey: serviceKey(service))
        state = .found(servers.count)
    }

    private func remove(_ service: NetService) {
        resolvingServices.removeValue(forKey: serviceKey(service))

        if let rawHost = service.hostName {
            let host = rawHost.trimmingCharacters(
                in: CharacterSet(charactersIn: ".")
            )
            servers.removeAll { $0.host == host && $0.port == service.port }
        }

        state = servers.isEmpty ? .idle : .found(servers.count)
    }

    private func serviceKey(_ service: NetService) -> String {
        "\(service.name)|\(service.type)|\(service.domain)"
    }

    private func txtString(
        _ key: String,
        from dictionary: [String: Data]
    ) -> String? {
        guard let data = dictionary[key] else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension BonjourDiscoveryService: NetServiceBrowserDelegate {
    func netServiceBrowserWillSearch(_ browser: NetServiceBrowser) {
        state = .searching
    }

    func netServiceBrowserDidStopSearch(_ browser: NetServiceBrowser) {
        state = servers.isEmpty ? .idle : .found(servers.count)
    }

    func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didNotSearch errorDict: [String: NSNumber]
    ) {
        let code = errorDict[NetService.errorCode]?.intValue ?? -1
        state = .failed("Bonjour search failed (\(code)).")
    }

    func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool
    ) {
        let key = serviceKey(service)
        resolvingServices[key] = service
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didRemove service: NetService,
        moreComing: Bool
    ) {
        remove(service)
    }
}

extension BonjourDiscoveryService: NetServiceDelegate {
    func netServiceDidResolveAddress(_ sender: NetService) {
        resolved(sender)
    }

    func netService(
        _ sender: NetService,
        didNotResolve errorDict: [String: NSNumber]
    ) {
        resolvingServices.removeValue(forKey: serviceKey(sender))

        if servers.isEmpty, resolvingServices.isEmpty {
            let code = errorDict[NetService.errorCode]?.intValue ?? -1
            state = .failed("A nearby server could not be resolved (\(code)).")
        }
    }
}
