import Foundation
import Network
import SMBClient

/// Each probe owns one socket. Expiry, success and task cancellation all close it.
private final class DiscoverySocket: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "MusTag.discovery.socket", qos: .userInitiated)
    private let connection: NWConnection
    private var completion: CheckedContinuation<Data?, Never>?
    private var timeout: DispatchWorkItem?
    private var buffer = Data()

    init?(host: String, port: Int) {
        guard let raw = UInt16(exactly: port), let port = NWEndpoint.Port(rawValue: raw) else { return nil }
        connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
    }

    enum Exchange { case connect, ftp, smb }
    func run(_ exchange: Exchange) async -> Data? {
        await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            return await withCheckedContinuation { continuation in
                Self.queue.async { [self] in
                    self.completion = continuation
                    let timeout = DispatchWorkItem { [weak self] in self?.finish(nil) }
                    self.timeout = timeout
                    Self.queue.asyncAfter(deadline: .now() + 1.3, execute: timeout)
                    self.connection.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready: onReady(exchange)
                        case .failed, .cancelled: finish(nil)
                        default: break
                        }
                    }
                    self.connection.start(queue: Self.queue)
                }
            }
        } onCancel: { self.connection.cancel() }
    }

    private func onReady(_ exchange: Exchange) {
        switch exchange {
        case .connect: finish(Data())
        case .ftp: receive(.ftp)
        case .smb:
            let message = Negotiate.Request(messageId: 0, securityMode: [.signingEnabled],
                                            dialects: [.smb202, .smb210]).encoded()
            var length = UInt32(message.count).bigEndian
            let frame = withUnsafeBytes(of: &length) { Data($0) } + message
            connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if error != nil { finish(nil) } else { receive(.smb) }
            })
        }
    }

    private func receive(_ exchange: Exchange) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 512) { [weak self] data, _, done, error in
            guard let self, completion != nil else { return }
            if let data { buffer.append(data) }
            if error != nil { finish(nil); return }
            let complete = exchange == .smb ? buffer.count >= 74 : buffer.contains(10)
            if done || complete || buffer.count >= 1024 { finish(buffer) } else { receive(exchange) }
        }
    }

    private func finish(_ response: Data?) {
        guard let continuation = completion else { return }
        completion = nil
        timeout?.cancel()
        timeout = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(returning: response)
    }
}

struct LiveDiscoveryProbe: DiscoveryProbing {
    func isOpen(host: String, port: Int) async -> Bool {
        await DiscoverySocket(host: host, port: port)?.run(.connect) != nil
    }

    func identify(_ endpoint: DiscoveryEndpoint, report: @escaping @Sendable (DiscoveredService) -> Void) async {
        guard !Task.isCancelled else { return }
        let preferred = endpoint.scheme ?? endpoint.hints.first?.scheme
        let fileScheme = preferred ?? [21: "ftp", 445: "smb"][endpoint.port]
        if let fileScheme, ["ftp", "smb"].contains(fileScheme) {
            if await checkFile(fileScheme, endpoint, report: report) || endpoint.scheme != nil { return }
        }
        guard !Task.isCancelled else { return }
        let knownHTTPS = [443, 5006, 8443, 5667].contains(endpoint.port)
        let first: String
        if let preferred, preferred == "https" || preferred == "http" {
            first = preferred
        } else {
            first = knownHTTPS ? "https" : "http"
        }
        let schemes = endpoint.scheme != nil ? [first] : [first, first == "https" ? "http" : "https"]
        let http = DiscoveryHTTP(host: endpoint.host)
        defer { http.cancel() }
        let recognizedHTTP = await withTaskCancellationHandler {
            for scheme in schemes {
                guard !Task.isCancelled else { break }
                if await http.identify(scheme: scheme, endpoint: endpoint, report: report) { return true }
            }
            return false
        } onCancel: { http.cancel() }
        // A user-entered nonstandard port can also host either file protocol.
        if !recognizedHTTP, endpoint.explicitPort, endpoint.scheme == nil {
            for scheme in ["ftp", "smb"] where scheme != fileScheme {
                guard !Task.isCancelled else { return }
                if await checkFile(scheme, endpoint, report: report) { return }
            }
        }
    }

    private func checkFile(_ scheme: String, _ endpoint: DiscoveryEndpoint,
                           report: @escaping @Sendable (DiscoveredService) -> Void) async -> Bool {
        guard let url = endpoint.url(scheme, path: endpoint.path), let socket = DiscoverySocket(host: endpoint.host, port: endpoint.port),
              let data = await socket.run(scheme == "smb" ? .smb : .ftp), !Task.isCancelled else { return false }
        let matches = scheme == "smb" ? ServiceFingerprint.smb(data) : ServiceFingerprint.ftp(data)
        if matches { report(DiscoveredService(kind: scheme == "smb" ? .smb : .ftp, url: url)) }
        return matches
    }
}
