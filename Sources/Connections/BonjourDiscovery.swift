import Combine
import Foundation

struct BonjourServiceHint: Hashable, Sendable {
    let type: String
    let port: Int
    var path = ""

    var displayName: String {
        switch type.trimmingCharacters(in: CharacterSet(charactersIn: ".")) {
        case "_webdav._tcp", "_webdavs._tcp": "WebDAV"
        case "_smb._tcp": "SMB"
        case "_ftp._tcp": "FTP"
        case "_https._tcp": "HTTPS"
        default: "HTTP"
        }
    }
    var scheme: String {
        switch type.trimmingCharacters(in: CharacterSet(charactersIn: ".")) {
        case "_webdavs._tcp", "_https._tcp": "https"
        case "_smb._tcp": "smb"
        case "_ftp._tcp": "ftp"
        default: "http"
        }
    }
}

struct BonjourDevice: Identifiable, Sendable {
    var id: String { host }
    let host: String
    let name: String
    let services: [BonjourServiceHint]

    var subtitle: String {
        let hostLabel = name.caseInsensitiveCompare(host) == .orderedSame ? [] : [host]
        return (hostLabel + Set(services.map(\.displayName)).sorted()).joined(separator: " · ")
    }
}

/// All DNS-SD callbacks and changes to the published list run on the main run loop.
final class BonjourDiscovery: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let types = ["_smb._tcp", "_webdav._tcp", "_webdavs._tcp", "_ftp._tcp", "_http._tcp", "_https._tcp"]
    @Published private(set) var devices: [BonjourDevice] = []
    @Published private(set) var isUnavailable = false
    private var browsers: [NetServiceBrowser] = []
    private var services: [NetService] = []

    func start() {
        guard browsers.isEmpty else { return }
        isUnavailable = false
        for type in Self.types {
            let browser = NetServiceBrowser()
            browsers.append(browser)
            browser.delegate = self
            browser.schedule(in: .main, forMode: .common)
            browser.searchForServices(ofType: type + ".", inDomain: "local.")
        }
    }

    func stop() {
        for browser in browsers {
            browser.delegate = nil
            browser.stop()
            browser.remove(from: .main, forMode: .common)
        }
        for service in services { stopResolving(service) }
        browsers.removeAll()
        services.removeAll()
        devices.removeAll()
    }

    private func stopResolving(_ service: NetService) {
        service.delegate = nil
        service.stop()
        service.remove(from: .main, forMode: .common)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard browsers.contains(browser), !services.contains(service) else { return }
        services.append(service)
        service.delegate = self
        service.schedule(in: .main, forMode: .common)
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        guard let index = services.firstIndex(of: service) else { return }
        stopResolving(services.remove(at: index))
        rebuild()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        guard browsers.contains(browser) else { return }
        isUnavailable = true
    }

    func netServiceDidResolveAddress(_ sender: NetService) { rebuild() }

    private func rebuild() {
        let resolved: [(host: String, name: String, hint: BonjourServiceHint)] = services.compactMap { service in
            guard let hostName = service.hostName, !hostName.isEmpty, (1...65535).contains(service.port) else { return nil }
            let type = service.type.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            let path = service.txtRecordData().flatMap { NetService.dictionary(fromTXTRecord: $0)["path"] }
                .flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let host = hostName.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return (host, service.name, BonjourServiceHint(type: type, port: service.port, path: path))
        }
        devices = Dictionary(grouping: resolved, by: \.host).compactMap { host, entries in
            guard let name = entries.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }).first?.name else { return nil }
            let hints = Set(entries.map(\.hint)).sorted {
                ($0.type, $0.port, $0.path) < ($1.type, $1.port, $1.path)
            }
            return BonjourDevice(host: host, name: name, services: hints)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
