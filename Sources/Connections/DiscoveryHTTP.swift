import Foundation
import Security

/// Scoped to one host/scan. This session can only issue discovery requests and never receives login credentials.
final class DiscoveryHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let host: String
    private let lock = NSLock()
    private var observed = [Int: ServerCertificateInfo]()
    private var blocked = false
    private var session: URLSession!

    init(host: String, configuration: URLSessionConfiguration = .ephemeral) {
        self.host = host
        super.init()
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = nil
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        configuration.httpMaximumConnectionsPerHost = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func cancel() { session.invalidateAndCancel() }

    private struct Reply {
        let response: HTTPURLResponse
        let url: URL
        let body: Data
    }

    /// Returns true when the port speaks the requested HTTP transport (including an ordinary web page).
    func identify(scheme: String, endpoint: DiscoveryEndpoint, report: @escaping @Sendable (DiscoveredService) -> Void) async -> Bool {
        let exactPath = endpoint.path.isEmpty ? "/" : endpoint.path
        guard let entry = endpoint.url(scheme, path: exactPath) else { return false }
        let initial = await request("OPTIONS", entry)
        guard !blocked else { return true }
        let base = initial?.url ?? entry
        var foundDAV = false
        if let initial, !Self.ambiguousTransport(initial) {
            foundDAV = await checkDAV(initial, advertised: endpoint.hints, report: report)
        }
        let path = base.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var musicRoot = base
        if path.components(separatedBy: "/").last == "rest" { musicRoot.deleteLastPathComponent() }
        else if path.hasSuffix("rest/ping.view") { musicRoot.deleteLastPathComponent(); musicRoot.deleteLastPathComponent() }
        var ping = URLComponents(url: musicRoot.appendingPathComponent("rest/ping.view"), resolvingAgainstBaseURL: false)
        ping?.queryItems = [URLQueryItem(name: "f", value: "json"), URLQueryItem(name: "v", value: "1.16.1"),
                            URLQueryItem(name: "c", value: "MusTag")]
        // Some music servers drop OPTIONS entirely, or return 400 for unknown methods.
        // An anonymous GET can still identify the service and establish the correct transport.
        var pingReply: Reply?
        if let url = ping?.url { pingReply = await request("GET", url) }
        if let reply = pingReply, reply.url.lastPathComponent == "ping.view",
           let kind = ServiceFingerprint.subsonic(reply.body) {
            var result = reply.url
            result.deleteLastPathComponent()
            if result.lastPathComponent == "rest" { result.deleteLastPathComponent() }
            emit(kind, url: result, report: report)
        }
        guard !blocked else { return true }
        let hasHTTP = [initial, pingReply].compactMap { $0 }.contains { !Self.ambiguousTransport($0) }
        guard hasHTTP else { return false }

        var pageURLs = [base]
        if path.isEmpty { pageURLs.append(base.appendingPathComponent("music", isDirectory: true)) }
        for url in pageURLs {
            if let page = await request("GET", url), (200...299).contains(page.response.statusCode),
               ServiceFingerprint.feiniu(page.body) {
                emit(.feiniu, url: page.url, report: report)
                break
            }
        }
        if exactPath == "/" {
            var extra = endpoint.hints.map(\.path).filter { $0.hasPrefix("/") && !$0.contains("?") && !$0.contains("#") }
            let advertisedPaths = Set(extra)
            extra += ["/dav", "/webdav"]
            var visited: Set<String> = ["/"]
            for path in extra where visited.insert(path).inserted {
                guard !Task.isCancelled, !blocked else { break }
                if foundDAV && !advertisedPaths.contains(path) { continue }
                guard (try? RemoteFilePaths.components(path)) != nil,
                      var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { continue }
                parts.path = path
                if let url = parts.url, let reply = await request("OPTIONS", url) {
                    if await checkDAV(reply, advertised: endpoint.hints, report: report) { foundDAV = true }
                }
            }
        }
        return true
    }

    private static func ambiguousTransport(_ reply: Reply) -> Bool {
        [400, 426].contains(reply.response.statusCode)
    }

    private func checkDAV(_ options: Reply, advertised: [BonjourServiceHint], report: @escaping @Sendable (DiscoveredService) -> Void) async -> Bool {
        if ServiceFingerprint.webDAV(options.response, body: options.body) {
            emit(.webDAV, url: options.url, report: report)
            return true
        }
        let advertisedDAV = advertised.contains { hint in
            let type = hint.type.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let path = hint.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return ["_webdav._tcp", "_webdavs._tcp"].contains(type)
                && hint.port == (options.url.port ?? ConnectionAddress.standardPort(for: options.url.scheme))
                && hint.scheme == options.url.scheme
                && path == options.url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        guard options.response.statusCode != 404 || advertisedDAV,
              let props = await request("PROPFIND", options.url) else { return false }
        // An independently advertised DAV endpoint plus a PROPFIND challenge is useful evidence
        // for NAS gateways that suppress the DAV response header until authentication succeeds.
        guard ServiceFingerprint.webDAV(props.response, body: props.body)
                || (props.response.statusCode == 401 && advertisedDAV) else { return false }
        emit(.webDAV, url: props.url, report: report)
        return true
    }

    private func emit(_ kind: ConnectionKind, url: URL, report: @Sendable (DiscoveredService) -> Void) {
        guard !Task.isCancelled, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        parts.query = nil
        guard let address = parts.url else { return }
        let cert = parts.scheme == "https" ? lock.withLock { observed[parts.port ?? 443] } : nil
        report(DiscoveredService(kind: kind, url: address, certificate: cert))
    }

    private func request(_ method: String, _ start: URL) async -> Reply? {
        guard !Task.isCancelled, !blocked else { return nil }
        var url = start
        for _ in 0..<4 {
            guard !Task.isCancelled else { return nil }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpMethod = method
            if method == "PROPFIND" {
                request.setValue("0", forHTTPHeaderField: "Depth")
                request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
                request.httpBody = Data(#"<propfind xmlns="DAV:"><prop><resourcetype/></prop></propfind>"#.utf8)
            }
            do {
                let (bytes, raw) = try await session.bytes(for: request)
                defer { bytes.task.cancel() }
                guard let response = raw as? HTTPURLResponse else { return nil }
                if [429, 503].contains(response.statusCode) { blocked = true }
                if (300...399).contains(response.statusCode) {
                    guard let location = response.value(forHTTPHeaderField: "Location"),
                          let target = URL(string: location, relativeTo: url)?.absoluteURL,
                          Self.allowsRedirect(from: url, to: target) else { return nil }
                    url = target
                    continue
                }
                var body = Data()
                for try await byte in bytes {
                    body.append(byte)
                    if body.count == 64 * 1024 || Task.isCancelled { break }
                }
                return Reply(response: response, url: url, body: body)
            } catch { return nil }
        }
        return nil
    }

    static func allowsRedirect(from: URL, to: URL) -> Bool {
        guard let oldHost = from.host(percentEncoded: false), let newHost = to.host(percentEncoded: false),
              oldHost.caseInsensitiveCompare(newHost) == .orderedSame,
              ["http", "https"].contains(to.scheme?.lowercased() ?? ""),
              !(from.scheme == "https" && to.scheme != "https"),
              to.user == nil, to.password == nil, to.fragment == nil,
              to.query == nil || to.query == from.query,
              (try? RemoteFilePaths.components(to.path(percentEncoded: false))) != nil else { return false }
        return true
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }

    private func handle(_ challenge: URLAuthenticationChallenge,
                        _ completionHandler: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.rejectProtectionSpace, nil)
            return
        }
        let challengeHost = space.host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !space.isProxy(), challengeHost.caseInsensitiveCompare(host) == .orderedSame, let trust = space.serverTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let trusted = SecTrustEvaluateWithError(trust, nil)
        guard let leaf = ServerCertificateInfo(trust: trust) else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        let matches = lock.withLock {
            if let previous = observed[space.port] { return previous.sha256 == leaf.sha256 }
            if !trusted { observed[space.port] = leaf }
            return true
        }
        guard matches else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        if trusted { completionHandler(.performDefaultHandling, nil) }
        else { completionHandler(.useCredential, URLCredential(trust: trust)) }
    }
}
