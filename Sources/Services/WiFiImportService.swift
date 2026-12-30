import Darwin
import Foundation
import Network

enum WiFiTransferHost: Equatable {
    case address(String)
    case bonjour

    static func current() -> Self? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-testing"), arguments.contains("--ui-testing-wifi-ipv6") {
            return select(from: [("en0", "2001:db8:abcd:1234:5678:90ab:cdef:1234")])
        }
        #endif
        return select(from: interfaceAddresses())
    }

    private static func interfaceAddresses() -> [(name: String, host: String)] {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return [] }
        defer { freeifaddrs(interfaces) }
        var candidates: [(name: String, host: String)] = []
        var current = interfaces
        while let item = current {
            defer { current = item.pointee.ifa_next }
            let flags = Int32(bitPattern: item.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  let address = item.pointee.ifa_addr,
                  address.pointee.sa_family == AF_INET || address.pointee.sa_family == AF_INET6 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            candidates.append((String(cString: item.pointee.ifa_name), String(cString: buffer)))
        }
        return candidates
    }

    static func select(from candidates: [(name: String, host: String)]) -> Self? {
        // Prefer Wi-Fi over a secondary adapter, then the shorter IPv4 URL on dual-stack networks.
        var best: (priority: (Int, Int), host: String)?
        var fallback: Self?
        for (name, host) in candidates {
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            let addressPriority: Int
            if let ip = IPv4Address(host) {
                // Exclude 192.0.0.0/24, including translation addresses on IPv6-only networks.
                guard ip != .any, ip != .broadcast, !ip.isLoopback, !ip.isMulticast,
                      !ip.rawValue.starts(with: [192, 0, 0]) else { continue }
                if ip.isLinkLocal {
                    fallback = .address(host)
                    continue
                }
                addressPriority = 0
            } else if let ip = IPv6Address(String(host.prefix { $0 != "%" })) {
                guard !ip.isAny, !ip.isLoopback, !ip.isMulticast, ip.asIPv4 == nil else { continue }
                if ip.isLinkLocal {
                    // A browser on another computer cannot use the phone's interface scope.
                    if fallback == nil { fallback = .bonjour }
                    continue
                }
                guard !host.contains("%") else { continue }
                addressPriority = ip.isUniqueLocal ? 1 : 2
            } else { continue }
            let interfacePriority = name == "en0" ? 0 : (name.hasPrefix("en") ? 1 : 2)
            let priority = (interfacePriority, addressPriority)
            if let best, best.priority <= priority { continue }
            best = (priority, host)
        }
        return best.map { .address($0.host) } ?? fallback
    }
}

@MainActor
final class WiFiImportService: NSObject, ObservableObject, @MainActor NetServiceDelegate {
    struct Session {
        let address: URL
        let code: String
        let directLink: URL

        init?(host: String, port: UInt16, code: String, token: String) {
            guard let url = try? ConnectionAddress(host: host).url(scheme: "http", port: Int(port), path: "") else { return nil }
            self.address = url
            self.code = code
            self.directLink = url.appending(queryItems: [URLQueryItem(name: "key", value: token)])
        }
    }
    @Published private(set) var session: Session?
    @Published private(set) var hasPaired = false
    @Published private(set) var isStarting = false
    @Published private(set) var imported: [String] = []
    @Published var error: String?
    private var server: WiFiImportServer?
    private var generation = UUID()
    private var registration: NetService?
    private var pendingBonjour: (port: UInt16, token: String)?
    private let localHost: () -> WiFiTransferHost?
    var isRunning: Bool { server != nil }

    init(localHost: @escaping () -> WiFiTransferHost? = WiFiTransferHost.current) {
        self.localHost = localHost
    }

    func start(port: UInt16) {
        guard server == nil else { return }
        isStarting = true; error = nil; imported = []
        let generation = UUID()
        self.generation = generation
        do {
            let server = try WiFiImportServer(port: port, repository: LocalDownloadRepository()) { [weak self] event in
                Task { @MainActor in
                    if case .imported(let url) = event {
                        if self?.generation == generation { self?.imported.append(url.lastPathComponent) }
                        NotificationCenter.default.post(name: .musTagLocalFilesAdded, object: nil,
                            userInfo: ["urls": [AudioFileStore.defaultLibraryDirectory.appendingPathComponent(LocalLibraryNames.wifiFolder, isDirectory: true)]])
                        return
                    }
                    guard let self else { return }
                    guard self.generation == generation else { return }
                    switch event {
                    case .ready(let port, let token):
                        self.listenerReady(port: port, token: token)
                    case .registered(let name, let type, let domain):
                        self.registration?.stop()
                        self.registration = NetService(domain: domain, type: type, name: name)
                        self.resolveIfNeeded()
                    case .paired: self.hasPaired = true
                    case .imported: break
                    case .failed(let message): self.error = message; self.stop()
                    }
                }
            }
            self.server = server
            server.start()
        } catch { self.error = error.localizedDescription; isStarting = false }
    }

    func stop() {
        generation = UUID()
        registration?.stop()
        registration = nil
        pendingBonjour = nil
        server?.stop(); server = nil
        isStarting = false; session = nil; hasPaired = false
    }

    private func listenerReady(port: UInt16, token: String) {
        guard let server else { return }
        switch localHost() {
        case .address(let host):
            session = Session(host: host, port: port, code: server.pairingCode, token: token)
        case .bonjour:
            pendingBonjour = (port, token)
            resolveIfNeeded()
            // Registration itself may never arrive if local network access was denied.
            Task { [weak self, generation] in
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.generation == generation, self.pendingBonjour != nil else { return }
                self.isStarting = false
            }
            return
        case nil: break
        }
        isStarting = false
    }

    // Listener readiness and Bonjour registration can arrive in either order.
    private func resolveIfNeeded() {
        guard pendingBonjour != nil, let registration else { return }
        registration.delegate = self
        registration.resolve(withTimeout: 5)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender === registration, let pending = pendingBonjour, let server,
              sender.port == Int(pending.port), let name = sender.hostName else { return }
        let host = name.hasSuffix(".") ? String(name.dropLast()) : name
        guard host.lowercased().hasSuffix(".local") else { return }
        session = Session(host: host, port: pending.port, code: server.pairingCode, token: pending.token)
        pendingBonjour = nil
        isStarting = false
        sender.stop()
    }
}

/// A small HTTP receiver, modeled on NetMusic's WiFi transfer. Files stream to disk.
final class WiFiImportServer: @unchecked Sendable {
    enum Event: Sendable {
        case ready(UInt16, String)
        case registered(String, String, String)
        case paired
        case imported(URL)
        case failed(String)
    }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "MusTag.WiFiImport")
    private let repository: LocalDownloadRepository
    private let spaceBudget: WiFiUploadSpaceBudget
    private let token = UUID().uuidString
    let pairingCode = String(format: "%06d", Int.random(in: 0...999999))
    private var attempts = WiFiPairingAttempts()
    private let event: @Sendable (Event) -> Void
    private var clients: [UUID: WiFiUploadConnection] = [:]
    private var stopped = false

    init(port: UInt16, repository: LocalDownloadRepository, event: @escaping @Sendable (Event) -> Void) throws {
        listener = try NWListener(using: .tcp, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        self.repository = repository; self.event = event
        spaceBudget = WiFiUploadSpaceBudget(repository: repository)
        listener.service = NWListener.Service(name: "MusTag", type: "_http._tcp")
    }
    func start() {
        listener.serviceRegistrationUpdateHandler = { [weak self] change in
            guard let self, !self.stopped, case .add(.service(let name, let type, let domain, _)) = change else { return }
            self.event(.registered(name, type, domain))
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready: if let port = self.listener.port { self.event(.ready(port.rawValue, self.token)) }
            case .failed(let error): self.event(.failed(error.localizedDescription)); self.stop()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, !self.stopped, self.clients.count < 8 else { connection.cancel(); return }
            let id = UUID()
            let client = WiFiUploadConnection(connection: connection, queue: self.queue, token: self.token,
                repository: self.repository, spaceBudget: self.spaceBudget,
                pair: { [weak self] code in
                    guard let self else { return .limited }
                    return self.attempts.check(matches: code == self.pairingCode)
                },
                paired: { [event = self.event] in event(.paired) },
                imported: { [event = self.event] url in event(.imported(url)) },
                finished: { [weak self] in self?.clients.removeValue(forKey: id) })
            self.clients[id] = client
            client.start()
        }
        listener.start(queue: queue)
    }
    func stop() {
        queue.async { [self] in
            guard !stopped else { return }
            stopped = true
            listener.cancel()
            let active = Array(clients.values)
            clients.removeAll()
            active.forEach { $0.cancel() }
        }
    }
}

/// All connections share this budget on the listener's serial queue.
struct WiFiPairingAttempts {
    enum Result { case accepted, rejected, limited }
    private var failures = 0
    private var retryAfter: ContinuousClock.Instant?

    mutating func check(matches: Bool, now: ContinuousClock.Instant = .now) -> Result {
        if let retryAfter, now < retryAfter { return .limited }
        if matches {
            failures = 0
            return .accepted
        }
        failures += 1
        guard failures == 5 else { return .rejected }
        failures = 0
        retryAfter = now + .seconds(60)
        return .limited
    }
}

/// Admit uploads against all outstanding bodies, including requests still waiting
/// for their disk-space check. Reservations end after cancellation and final writes.
private actor WiFiUploadSpaceBudget {
    private let repository: LocalDownloadRepository
    private var reservations: [UUID: Int64] = [:]

    init(repository: LocalDownloadRepository) { self.repository = repository }

    func reserve(_ id: UUID, size: Int64) async throws {
        reservations[id] = size
        let total = reservations.values.reduce(Int64(0)) { result, value in
            let (sum, overflow) = result.addingReportingOverflow(value)
            return overflow ? Int64.max : sum
        }
        do {
            try await repository.checkBatchSpace(totalSize: total, largestFile: reservations.values.max() ?? 0)
            try Task.checkCancellation()
        } catch {
            reservations.removeValue(forKey: id)
            throw error
        }
    }

    func release(_ id: UUID) { reservations.removeValue(forKey: id) }
}

struct WiFiUploadRequest {
    enum Route {
        case pairingPage, pair(String), uploadPage, upload
    }
    let method: String
    let route: Route
    let relativePath: String?
    let length: Int64

    static func parse(_ data: Data, token: String) throws -> WiFiUploadRequest {
        guard data.count <= 32 * 1024, let text = String(data: data, encoding: .utf8) else { throw invalid() }
        let lines = text.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        guard first.count == 3, first[2] == "HTTP/1.1" || first[2] == "HTTP/1.0",
              first[1].hasPrefix("/"), !first[1].hasPrefix("//"),
              let parts = URLComponents(string: String(first[1])) else { throw invalid() }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let index = line.firstIndex(of: ":") else { throw invalid() }
            let key = line[..<index].lowercased()
            guard headers[key] == nil else { throw invalid() }
            headers[key] = line[line.index(after: index)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil,
              let length = Int64(headers["content-length"] ?? "0"), length >= 0 else { throw invalid() }
        let method = String(first[0])
        if method == "GET", first[1] == "/", length == 0 {
            return WiFiUploadRequest(method: method, route: .pairingPage, relativePath: nil, length: 0)
        }
        if method == "POST", first[1] == "/pair", length == 0,
           let code = headers["x-mustag-code"], code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) {
            return WiFiUploadRequest(method: method, route: .pair(code), relativePath: nil, length: 0)
        }
        let keys = (parts.queryItems ?? []).filter { $0.name == "key" }
        guard keys.count == 1, keys[0].value == token else {
            throw MusTagError.message(L10n.text("Open the current address in MusTag and pair again.", "请打开 MusTag 当前显示的地址，重新配对。"))
        }
        let paths = (parts.queryItems ?? []).filter { $0.name == "path" }
        guard paths.count <= 1 else { throw invalid() }
        if method == "POST", parts.path == "/upload" {
            guard length > 0, let path = paths.first?.value,
                  let name = try ConnectionPaths.validateRelativePath(path).last,
                  AudioFormats.supports((name as NSString).pathExtension) else { throw invalid() }
            return WiFiUploadRequest(method: method, route: .upload, relativePath: path, length: length)
        }
        guard method == "GET", parts.path == "/", length == 0 else { throw invalid() }
        return WiFiUploadRequest(method: method, route: .uploadPage, relativePath: nil, length: 0)
    }

    private static func invalid() -> MusTagError {
        .message(L10n.text("Invalid upload. Choose \(AudioFormats.english) files.", "上传请求无效，请选择 \(AudioFormats.chinese) 文件。"))
    }
}

private final class WiFiUploadConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let token: String
    private let repository: LocalDownloadRepository
    private let spaceBudget: WiFiUploadSpaceBudget
    private let reservationID = UUID()
    private let pair: (String) -> WiFiPairingAttempts.Result
    private let paired: () -> Void
    private let imported: @Sendable (URL) -> Void
    private let finished: () -> Void
    private var buffer = Data()
    private var request: WiFiUploadRequest?
    private var handle: FileHandle?
    private var temporary: URL?
    private var count: Int64 = 0
    private var done = false
    private var processing = false
    private var work: Task<Void, Never>?
    private var activityLease: LocalLibraryAccess.Lease?
    private var timeout: DispatchWorkItem?

    init(connection: NWConnection, queue: DispatchQueue, token: String, repository: LocalDownloadRepository,
         spaceBudget: WiFiUploadSpaceBudget,
         pair: @escaping (String) -> WiFiPairingAttempts.Result, paired: @escaping () -> Void,
         imported: @escaping @Sendable (URL) -> Void, finished: @escaping () -> Void) {
        self.connection = connection; self.queue = queue; self.token = token; self.repository = repository
        self.spaceBudget = spaceBudget
        self.pair = pair; self.paired = paired
        self.imported = imported; self.finished = finished
    }
    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.cancel() }
            if case .cancelled = state { self?.cancel() }
        }
        connection.start(queue: queue)
        receive()
    }
    func cancel() {
        guard !done else { return }
        done = true; timeout?.cancel()
        let pending = work
        pending?.cancel()
        let lease = activityLease
        activityLease = nil
        try? handle?.close(); handle = nil
        let staging = temporary
        temporary = nil
        connection.cancel(); finished()
        Task { [spaceBudget, reservationID, lease] in
            // Include descriptor close and staging removal in the transfer's
            // lifetime; startup maintenance must observe the whole cleanup.
            defer { withExtendedLifetime(lease) {} }
            await pending?.value
            if let staging { try? FileManager.default.removeItem(at: staging) }
            await spaceBudget.release(reservationID)
        }
    }
    private func receive() {
        guard !done, !processing else { return }
        timeout?.cancel()
        let expiry = DispatchWorkItem { [weak self] in self?.cancel() }
        timeout = expiry
        queue.asyncAfter(deadline: .now() + 60, execute: expiry)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, ended, error in
            guard let self, !self.done else { return }
            if error != nil { self.cancel(); return }
            do {
                if let data { try self.consume(data) }
                if ended && !self.processing { self.cancel() }
                else { self.receive() }
            } catch { self.respond(status: 400, text: error.localizedDescription) }
        }
    }
    private func consume(_ data: Data) throws {
        if request == nil {
            buffer.append(data)
            guard let range = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > 32 * 1024 { throw MusTagError.message("Request headers too large") }
                return
            }
            let request = try WiFiUploadRequest.parse(Data(buffer[..<range.lowerBound]), token: token)
            self.request = request
            let body = Data(buffer[range.upperBound...]); buffer = Data()
            switch request.route {
            case .pairingPage:
                respond(status: 200, text: Self.page, html: true)
                return
            case .pair(let code):
                switch pair(code) {
                case .accepted:
                    paired()
                    respond(status: 200, text: token)
                case .rejected:
                    respond(status: 403, text: L10n.text("Incorrect code. Check MusTag and try again.", "配对码有误，请核对后重试。"))
                case .limited:
                    respond(status: 429, text: L10n.text("Too many attempts. Try again in a minute.", "尝试次数过多，请等一分钟再试。"))
                }
                return
            case .uploadPage:
                paired()
                respond(status: 200, text: Self.page, html: true)
                return
            case .upload: break
            }
            guard let relative = request.relativePath else { throw MusTagError.message("Missing file path") }
            activityLease = try LocalLibraryAccess.shared.acquire(repository.libraryDirectory)
            processing = true
            work = Task { [weak self] in
                guard let self else { return }
                do {
                    try await spaceBudget.reserve(reservationID, size: request.length)
                    try Task.checkCancellation()
                    queue.async { [weak self] in
                        guard let self, !self.done else { return }
                        do {
                            let url = FileManager.default.temporaryDirectory.appendingPathComponent("MusTag-wifi-" + UUID().uuidString)
                                .appendingPathExtension((relative as NSString).pathExtension)
                            self.handle = try FileHandle.createTransferFile(at: url)
                            self.temporary = url
                            self.processing = false
                            try self.write(body)
                            self.receive()
                        } catch { self.respond(status: 400, text: error.localizedDescription) }
                    }
                } catch { queue.async { [weak self] in self?.respond(status: 400, text: error.localizedDescription) } }
            }
        } else { try write(data) }
    }
    private func write(_ data: Data) throws {
        guard let request, !processing else { return }
        let accepted = min(Int64(data.count), request.length - count)
        try handle?.write(contentsOf: data.prefix(Int(accepted)))
        count += accepted
        guard count == request.length, let temporary, let path = request.relativePath else { return }
        try handle?.synchronize(); try handle?.close(); handle = nil
        processing = true; timeout?.cancel()
        let lease = activityLease
        work = Task { [weak self, lease] in
            defer { withExtendedLifetime(lease) {} }
            guard let self else { return }
            do {
                try Task.checkCancellation()
                let local = try await repository.acceptWiFi(temporary, relativePath: path, expectedSize: request.length)
                imported(local)
                queue.async { [weak self] in self?.respond(status: 200, text: local.lastPathComponent) }
            } catch { queue.async { [weak self] in self?.respond(status: 400, text: error.localizedDescription) } }
        }
    }
    private func respond(status: Int, text: String, html: Bool = false) {
        guard !done else { return }
        processing = true; timeout?.cancel()
        // Validation has returned (or receiving the body failed). Free a rejected
        // body before sending the error, even if the peer never reads the reply.
        if status >= 400, let temporary {
            try? handle?.close()
            handle = nil
            do {
                try FileManager.default.removeItem(at: temporary)
                self.temporary = nil
            } catch { /* cancel() retries after the pending work has finished. */ }
        }
        // A peer may stop reading without closing its socket. Bound the final
        // send just like the request body so a rejected upload cannot linger.
        let expiry = DispatchWorkItem { [weak self] in self?.cancel() }
        timeout = expiry
        queue.asyncAfter(deadline: .now() + 60, execute: expiry)
        let body = Data(text.utf8)
        let reason = [200: "OK", 403: "Forbidden", 429: "Too Many Requests"][status] ?? "Bad Request"
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(html ? "text/html" : "text/plain"); charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Frame-Options: DENY\r\nX-Content-Type-Options: nosniff\r\n\r\n"
        connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { [weak self] _ in self?.cancel() })
    }

    private static let page = """
    <!doctype html><html lang="\(L10n.isChinese ? "zh-Hans" : "en")"><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <title>MusTag · \(L10n.text("Wi-Fi Transfer", "Wi-Fi 传歌"))</title>
    <style>
    :root{color-scheme:light dark;--bg:#f2f4f8;--card:white;--ink:#172036;--hint:#58657a;--blue:#006bd6;--tint:#eaf3ff}
    @media(prefers-color-scheme:dark){
      :root{--bg:#111216;--card:#202126;--ink:#f3f5fa;--hint:#b6bfcd;--blue:#75baff;--tint:#223750}
    }
    *{box-sizing:border-box}
    body{font:16px/1.55 system-ui;margin:0;background:var(--bg);color:var(--ink);padding:clamp(24px,12vh,130px) 16px}
    main{max-width:530px;margin:auto;background:var(--card);border-radius:24px;padding:clamp(20px,5vw,40px);text-align:center}
    h1{margin:16px 0 6px;font-size:26px;line-height:1.3}
    header{color:var(--blue);font-weight:650}
    p,small{color:var(--hint);margin:0 0 22px}
    form{max-width:340px;margin:auto}
    #code{width:100%;border:1px solid var(--blue);border-radius:14px;color:inherit;background:var(--bg);padding:12px 0 12px .32em;
      font:600 clamp(22px,6vw,32px) ui-monospace,monospace;letter-spacing:.32em;text-align:center}
    button,section label{display:block;position:relative;width:100%;border:0;font:inherit;font-weight:600;padding:12px;border-radius:14px;
      color:white;background:#006bd6;margin:14px 0;cursor:pointer}
    label+label{color:var(--blue);background:var(--tint)}
    button:disabled,label:has(:disabled){opacity:.6}
    label:focus-within{outline:2px solid var(--blue);outline-offset:3px}
    input[type=file]{position:absolute;inset:0;width:100%;height:100%;opacity:0;cursor:pointer}
    #error{color:light-dark(#b21d28,#ff8989);font-size:15px}
    small{display:block;font-size:14px;margin:16px 0 0}
    progress{width:100%;accent-color:var(--blue)}
    pre{white-space:pre-wrap;overflow-wrap:anywhere;text-align:left;font:14px/1.6 system-ui}
    #summary{white-space:pre-line;font-size:15px}
    pre:empty,#summary:empty{display:none}
    </style>
    <main>
    <header>MusTag · \(L10n.text("Wi-Fi Transfer", "Wi-Fi 传歌"))</header>
    <form id="pair">
      <h1><label for="code">\(L10n.text("Enter pairing code", "输入配对码"))</label></h1>
      <p>\(L10n.text("Use the six digits shown in MusTag.", "请填写 MusTag 显示的 6 位数字。"))</p>
      <input id="code" type="text" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9]{6}" required autofocus>
      <button>\(L10n.text("Connect", "连接"))</button>
      <div id="error" role="alert"></div>
    </form>
    <section id="transfer" hidden>
      <h1>\(L10n.text("Send music", "发送音乐"))</h1>
      <p>\(L10n.text("Keep the Wi-Fi Transfer screen open in MusTag.", "请保持 MusTag 的「Wi-Fi 传歌」页面打开。"))</p>
      <label>\(L10n.text("Choose files", "选择文件"))<input id="files" type="file" multiple accept="\(AudioFormats.accept)"></label>
      <label>\(L10n.text("Choose folder", "选择文件夹"))<input id="folder" type="file" webkitdirectory multiple></label>
      <progress id="progress" value="0" max="1" hidden></progress><p id="summary" aria-live="polite"></p><pre id="status"></pre>
      <small>\(AudioFormats.names.joined(separator: " · "))<br>
      \(L10n.text("Saved in MusTag/WiFi Transfer in Files. Existing files are kept.", "保存到「文件」中的 MusTag/WiFi Transfer，不会覆盖同名文件。"))</small>
    </section>
    </main>
    <script>
    let key=new URLSearchParams(location.search).get('key');
    const form=document.getElementById('pair');
    const code=document.getElementById('code');
    const errorBox=document.getElementById('error');
    function showTransfer(){
      form.hidden=true;
      code.value='';
      document.getElementById('transfer').hidden=false;
    }
    if(key){
      history.replaceState(null,'','/');
      showTransfer();
    }
    code.oninput=()=>{
      code.value=code.value.replace(/\\s/g,'');
      errorBox.textContent='';
    };
    form.onsubmit=async event=>{
      event.preventDefault();
      if(code.disabled)return;
      code.disabled=form.querySelector('button').disabled=true;
      try{
        const response=await fetch('/pair',{method:'POST',headers:{'X-MusTag-Code':code.value}});
        const result=await response.text();
        if(!response.ok){errorBox.textContent=result;return}
        key=result;
        showTransfer();
      }catch{
        errorBox.textContent='\(L10n.text("Connection lost. Check that Wi-Fi Transfer is still on.", "连接中断，请检查 Wi-Fi 传歌是否仍在开启。"))';
      }finally{
        code.disabled=form.querySelector('button').disabled=false;
        if(!key){code.focus();code.select()}
      }
    };
    const status=document.getElementById('status');
    const progress=document.getElementById('progress');
    const summary=document.getElementById('summary');
    const inputs=Array.from(document.querySelectorAll('input[type=file]'));
    let uploading=false;
    async function upload(list){
      if(!key||uploading)return;
      const files=list.filter(file=>/\\.(\(AudioFormats.extensionPattern))$/i.test(file.name));
      if(!files.length){status.textContent='\(L10n.text("Choose \(AudioFormats.english) files.", "请选择 \(AudioFormats.chinese) 文件。"))';return}
      uploading=true;
      progress.hidden=false;
      inputs.forEach(input=>input.disabled=true);
      status.textContent='';
      const loaded=files.map(()=>0);
      const totalBytes=files.reduce((sum,file)=>sum+file.size,0);
      const unit=totalBytes<1048576?1024:1048576;
      let next=0,completed=0,succeeded=0,failed=0;
      function render(){
        const transferred=loaded.reduce((sum,bytes)=>sum+bytes,0);
        progress.max=Math.max(1,totalBytes);progress.value=transferred;
        summary.textContent='\(L10n.text("Completed", "已完成")) '+completed+'/'+files.length+' · \(L10n.text("Saved", "成功")) '+succeeded+' · \(L10n.text("Failed", "失败")) '+failed+'\\n'
          +(transferred/unit).toFixed(1)+' / '+(totalBytes/unit).toFixed(1)+(unit===1024?' KiB':' MiB');
      }
      async function worker(){
        while(next<files.length){
          const index=next++,file=files[index],path=file.webkitRelativePath||file.name;
          status.textContent+='↑ '+path+'\\n';
          try{
            await new Promise((resolve,reject)=>{
              const request=new XMLHttpRequest();let settled=false;
              function finish(error){if(settled)return;settled=true;error?reject(error):resolve()}
              request.open('POST','/upload?key='+encodeURIComponent(key)+'&path='+encodeURIComponent(path));
              request.setRequestHeader('Content-Type','application/octet-stream');
              request.upload.onprogress=event=>{
                if(settled)return;
                loaded[index]=Math.max(loaded[index],Math.min(file.size,event.loaded));render();
              };
              request.onload=()=>finish(request.status===200?null:new Error(request.responseText||'\(L10n.text("Upload failed", "上传失败"))'));
              request.onerror=request.onabort=request.ontimeout=()=>finish(new Error('\(L10n.text("Connection interrupted", "连接中断"))'));
              request.send(file);
            });
            loaded[index]=file.size;succeeded++;status.textContent+='✓ '+path+'\\n';
          }catch(error){failed++;status.textContent+='✕ '+path+': '+error.message+'\\n'}
          finally{completed++;render()}
        }
      }
      render();
      try{await Promise.all(Array.from({length:Math.min(3,files.length)},()=>worker()))}
      finally{uploading=false;inputs.forEach(input=>{input.disabled=false;input.value=''})}
    }
    inputs.forEach(input=>input.onchange=()=>upload(Array.from(input.files)));
    </script></html>
    """
}
