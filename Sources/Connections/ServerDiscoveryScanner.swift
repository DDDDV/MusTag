import Foundation

struct DiscoveredService: Identifiable, Equatable, Sendable {
    let kind: ConnectionKind
    let url: URL
    var certificate: ServerCertificateInfo? = nil
    var requiresTrust: Bool { certificate != nil }
    var id: String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        while components?.percentEncodedPath.hasSuffix("/") == true { components?.percentEncodedPath.removeLast() }
        if components?.port == ConnectionAddress.standardPort(for: components?.scheme) { components?.port = nil }
        return kind.rawValue + "|" + (components?.string ?? url.absoluteString)
    }

    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        (lhs.kind.title, lhs.url.scheme == "https" ? 0 : 1, lhs.url.absoluteString) <
            (rhs.kind.title, rhs.url.scheme == "https" ? 0 : 1, rhs.url.absoluteString)
    }
}

struct DiscoveryEndpoint: Sendable {
    let host: String
    let port: Int
    let scheme: String?
    let path: String
    let explicitPort: Bool
    let hints: [BonjourServiceHint]

    func url(_ scheme: String, path: String) -> URL? {
        try? ConnectionAddress(host: host).url(scheme: scheme, port: port, path: path)
    }
}

protocol DiscoveryProbing: Sendable {
    func isOpen(host: String, port: Int) async -> Bool
    func identify(_ endpoint: DiscoveryEndpoint, report: @escaping @Sendable (DiscoveredService) -> Void) async
}

struct ServerDiscoveryScanner: Sendable {
    static let commonPorts = [443, 445, 5006, 80, 21, 5005, 5666, 4533, 4040, 8443, 8080, 5055, 8081, 5244, 5667]
    let probe: any DiscoveryProbing
    init(probe: any DiscoveryProbing = LiveDiscoveryProbe()) { self.probe = probe }

    func scan(host: String, port: Int? = nil, scheme: String? = nil, path: String = "",
              advertised: [BonjourServiceHint] = [], excluding: Set<Int> = []) -> AsyncStream<DiscoveredService> {
        let exact = port ?? ConnectionAddress.standardPort(for: scheme)
        var seen = excluding
        let ports = (exact.map { [$0] } ?? (advertised.map(\.port) + Self.commonPorts))
            .filter { (1...65535).contains($0) && seen.insert($0).inserted }

        return AsyncStream { output in
            let task = Task {
                defer { output.finish() }
                let open = AsyncStream<Int>.makeStream()
                async let checking: Void = findOpenPorts(host: host, ports: ports, output: open.continuation)
                let reports = DiscoveryReports(output)
                await withTaskGroup(of: Void.self) { group in
                    var inFlight = 0
                    for await port in open.stream {
                        guard !Task.isCancelled else { break }
                        if inFlight == 3 { await group.next() } else { inFlight += 1 }
                        let endpoint = DiscoveryEndpoint(host: host, port: port, scheme: scheme, path: path,
                                                         explicitPort: exact != nil, hints: advertised.filter { $0.port == port })
                        _ = group.addTaskUnlessCancelled {
                            await probe.identify(endpoint) { reports.yield($0) }
                        }
                    }
                }
                await checking
            }
            output.onTermination = { _ in task.cancel() }
        }
    }

    private func findOpenPorts(host: String, ports: [Int], output: AsyncStream<Int>.Continuation) async {
        defer { output.finish() }
        await withTaskGroup(of: (Int, Bool).self) { group in
            var iterator = ports.makeIterator()
            func enqueue() {
                guard let port = iterator.next() else { return }
                _ = group.addTaskUnlessCancelled { (port, await probe.isOpen(host: host, port: port)) }
            }
            for _ in 0..<min(5, ports.count) { enqueue() }
            for await (port, isOpen) in group {
                guard !Task.isCancelled else { break }
                if isOpen { output.yield(port) }
                enqueue()
            }
        }
    }
}

private final class DiscoveryReports: @unchecked Sendable {
    let output: AsyncStream<DiscoveredService>.Continuation
    private let lock = NSLock()
    private var seen = Set<String>()
    init(_ output: AsyncStream<DiscoveredService>.Continuation) { self.output = output }
    func yield(_ result: DiscoveredService) {
        guard !Task.isCancelled else { return }
        lock.lock()
        let inserted = seen.insert(result.id).inserted
        lock.unlock()
        if inserted { output.yield(result) }
    }
}
