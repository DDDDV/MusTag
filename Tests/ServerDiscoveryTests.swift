import Foundation
import Network
import XCTest
@testable import MusTag

final class ServerDiscoveryTests: XCTestCase {
    func testFileServiceFingerprintsRejectUnrelatedResponses() {
        XCTAssertTrue(ServiceFingerprint.ftp(Data("220-Welcome to disk\r\n".utf8)))
        XCTAssertFalse(ServiceFingerprint.ftp(Data("220 localhost ESMTP ready\r\n".utf8)))
        XCTAssertFalse(ServiceFingerprint.ftp(Data("HTTP/1.1 220 OK\r\n".utf8)))
        var smb = Data(repeating: 0, count: 132)
        smb[3] = 128
        smb.replaceSubrange(4..<10, with: [0xfe, 0x53, 0x4d, 0x42, 64, 0])
        smb[20] = 1
        smb[68] = 65
        smb[72] = 0x10
        smb[73] = 0x02
        XCTAssertTrue(ServiceFingerprint.smb(smb))
        XCTAssertFalse(ServiceFingerprint.smb(smb.prefix(63)))
        smb[16] = 1
        XCTAssertFalse(ServiceFingerprint.smb(smb))
    }

    func testWebDAVNeedsSpecificEvidenceEvenWhenAuthenticationIsRequired() {
        func matches(_ status: Int, headers: [String: String] = [:], body: String = "") -> Bool {
            let response = HTTPURLResponse(url: URL(string: "https://nas.local/dav")!, statusCode: status,
                                           httpVersion: "HTTP/1.1", headerFields: headers)!
            return ServiceFingerprint.webDAV(response, body: Data(body.utf8))
        }
        XCTAssertTrue(matches(401, headers: ["DAV": "1, 2"]))
        XCTAssertTrue(matches(401, headers: ["WWW-Authenticate": "Basic realm=\"WebDAV server\""]))
        XCTAssertTrue(matches(405, headers: ["Allow": "OPTIONS, GET, PROPFIND"]))
        XCTAssertTrue(matches(207, body: #"<d:multistatus xmlns:d="DAV:"/>"#))
        XCTAssertFalse(matches(401, headers: ["WWW-Authenticate": "Basic realm=\"NAS\""]))
        XCTAssertFalse(matches(207, body: "<html>DAV: multistatus</html>"))
        XCTAssertFalse(matches(200, headers: ["Allow": "GET,POST"]))
    }

    func testMusicFingerprintsDistinguishProductsFromGenericPages() {
        func kind(_ json: String) -> ConnectionKind? { ServiceFingerprint.subsonic(Data(json.utf8)) }
        XCTAssertEqual(kind(#"{"subsonic-response":{"status":"failed","type":"navidrome"}}"#), .navidrome)
        XCTAssertEqual(kind(#"{"subsonic-response":{"status":"failed","error":{"code":10}}}"#), .subsonic)
        XCTAssertNil(kind(#"{"type":"navidrome","status":"ok"}"#))
        XCTAssertTrue(ServiceFingerprint.feiniu(Data("<html><title>飞牛音乐</title></html>".utf8)))
        XCTAssertTrue(ServiceFingerprint.feiniu(Data("<title>FN Music</title>".utf8)))
        XCTAssertFalse(ServiceFingerprint.feiniu(Data("<title>My NAS</title>下载飞牛音乐".utf8)))
    }

    func testDiscoveryRedirectsStayOnHostNeverDowngradeOrImportSecrets() {
        let root = URL(string: "http://nas.local/dav")!
        let secure = URL(string: "https://nas.local:5006/dav/")!
        XCTAssertTrue(DiscoveryHTTP.allowsRedirect(from: root, to: secure))
        XCTAssertFalse(DiscoveryHTTP.allowsRedirect(from: secure, to: root))
        for bad in ["https://other.local/dav", "http://u:p@nas.local/dav", "http://nas.local/dav?t=secret", "ftp://nas.local/dav"] {
            XCTAssertFalse(DiscoveryHTTP.allowsRedirect(from: root, to: URL(string: bad)!))
        }
    }

    func testAnonymousWebProbeEmitsCanonicalDAVAndMusicWithoutAuthentication() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DiscoveryFixtureProtocol.self]
        configuration.httpAdditionalHeaders = ["Authorization": "Bearer unused-fixture", "Cookie": "test=unused"]
        let http = DiscoveryHTTP(host: "nas.local", configuration: configuration)
        defer { http.cancel() }
        let endpoint = DiscoveryEndpoint(host: "nas.local", port: 5005, scheme: "http", path: "/shared", explicitPort: true, hints: [])
        let captured = CapturedDiscoveries()
        let identified = await http.identify(scheme: "http", endpoint: endpoint) { captured.append($0) }
        XCTAssertTrue(identified)
        let services = captured.values
        XCTAssertEqual(services.map(\.kind), [.webDAV, .navidrome, .feiniu])
        XCTAssertEqual(services.first?.url.absoluteString, "http://nas.local:5005/shared/")
        XCTAssertTrue(services.allSatisfy { $0.url.query == nil && !$0.requiresTrust })
    }

    func testGeneric401RequiresCorroboratingDAVAdvertisementAtTheSameMount() async {
        for (hints, expected) in [
            ([BonjourServiceHint(type: "_webdav._tcp", port: 5005, path: "/private")], true),
            ([BonjourServiceHint(type: "_http._tcp", port: 5005, path: "/private")], false),
            ([BonjourServiceHint(type: "_webdav._tcp", port: 5005, path: "/other")], false),
            ([], false)
        ] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [DiscoveryFixtureProtocol.self]
            let http = DiscoveryHTTP(host: "nas.local", configuration: configuration)
            let endpoint = DiscoveryEndpoint(host: "nas.local", port: 5005, scheme: "http", path: "/private",
                                             explicitPort: true, hints: hints)
            let captured = CapturedDiscoveries()
            _ = await http.identify(scheme: "http", endpoint: endpoint) { captured.append($0) }
            http.cancel()
            XCTAssertEqual(captured.values.map(\.kind), expected ? [.webDAV] : [])
        }
    }

    func testMusicPingSurvivesDroppedOrRejectedOptions() async {
        for path in ["/no-options", "/bad-options"] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [DiscoveryFixtureProtocol.self]
            let http = DiscoveryHTTP(host: "nas.local", configuration: configuration)
            let endpoint = DiscoveryEndpoint(host: "nas.local", port: 4533, scheme: "http", path: path,
                                             explicitPort: true, hints: [])
            let captured = CapturedDiscoveries()
            _ = await http.identify(scheme: "http", endpoint: endpoint) { captured.append($0) }
            http.cancel()
            XCTAssertEqual(captured.values.map(\.kind), [.navidrome])
        }
    }

    func testEquivalentDAVDirectoriesAndStandardPortsShareIdentity() {
        let forms = ["https://nas.local:443/dav/", "https://nas.local/dav"]
        let services = forms.map { DiscoveredService(kind: .webDAV, url: URL(string: $0)!) }
        XCTAssertEqual(services[0].id, services[1].id)
        let http = DiscoveredService(kind: .webDAV, url: URL(string: "http://nas.local/dav/")!)
        XCTAssertNotEqual(services[0].id, http.id)
        XCTAssertTrue(DiscoveredService.precedes(services[0], http))
    }

    func testLiveSocketsNegotiateSMBReadFTPGreetingAndCaptureDAVChallenge() async throws {
        for kind in [ConnectionKind.smb, .ftp, .webDAV] {
            let listener = try NWListener(using: .tcp)
            defer { listener.cancel() }
            let ready = expectation(description: "Loopback listener ready")
            listener.stateUpdateHandler = { state in if case .ready = state { ready.fulfill() } }
            let queue = DispatchQueue(label: "MusTagTests.discovery.socket")
            listener.newConnectionHandler = { socket in
                socket.start(queue: queue)
                func send(_ data: Data) {
                    socket.send(content: data, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in socket.cancel() })
                }
                switch kind {
                case .ftp: send(Data("220 Test FTP server ready\r\n".utf8))
                case .smb:
                    socket.receive(minimumIncompleteLength: 104, maximumLength: 512) { data, _, _, _ in
                        guard let data, data.count >= 104 else { socket.cancel(); return }
                        XCTAssertEqual(Array(data[4..<8]), [0xfe, 0x53, 0x4d, 0x42])
                        XCTAssertEqual(Array(data[16..<18]), [0, 0]) // NEGOTIATE only
                        var reply = Data(repeating: 0, count: 132)
                        reply[3] = 128
                        reply.replaceSubrange(4..<10, with: [0xfe, 0x53, 0x4d, 0x42, 64, 0])
                        reply[20] = 1
                        reply[68] = 65
                        reply[72] = 0x10
                        reply[73] = 0x02
                        send(reply)
                    }
                default:
                    socket.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                        guard let data, !data.isEmpty else { socket.cancel(); return }
                        let message = String(decoding: data, as: UTF8.self).lowercased()
                        XCTAssertFalse(message.contains("authorization:"))
                        let auth = "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"NAS\"\r\n"
                        send(Data((auth + "Content-Length: 0\r\nConnection: close\r\n\r\n").utf8))
                    }
                }
            }
            listener.start(queue: queue)
            await fulfillment(of: [ready], timeout: 3)
            let port = Int(try XCTUnwrap(listener.port).rawValue)
            let scheme = kind == .webDAV ? "http" : kind.rawValue
            let hints = kind == .webDAV ? [BonjourServiceHint(type: "_webdav._tcp", port: port)] : []
            var found = [ConnectionKind]()
            for await service in ServerDiscoveryScanner().scan(host: "127.0.0.1", port: port, scheme: scheme, advertised: hints) {
                found.append(service.kind)
            }
            XCTAssertEqual(found, [kind])
        }
    }

    func testTwoStagesLimitConcurrencyOnlyIdentifyOpenPortsAndDeduplicate() async {
        let reachable = [445, 8901, 80, 5055, 5666, 5244]
        let probe = RecordingDiscoveryProbe(reachable: Set(reachable))
        let scanner = ServerDiscoveryScanner(probe: probe)
        var results = [DiscoveredService]()
        for await result in scanner.scan(host: "nas.local", advertised: [.init(type: "_webdav._tcp", port: 8901)]) {
            results.append(result)
        }
        let snapshot = await probe.state
        XCTAssertEqual(Set(snapshot.checked), Set(ServerDiscoveryScanner.commonPorts + [8901]))
        XCTAssertEqual(Set(snapshot.identified), Set(reachable))
        XCTAssertLessThanOrEqual(snapshot.maxLive, 5)
        XCTAssertLessThanOrEqual(snapshot.maxActive, 3)
        XCTAssertEqual(results.count, reachable.count)
    }

    func testExactPortAndURLAreProbedWithoutSweepingOtherPorts() async {
        for (scheme, port, expected) in [(nil as String?, 6100 as Int?, 6100), ("https", nil, 443), ("smb", nil, 445)] {
            let probe = RecordingDiscoveryProbe(reachable: [expected])
            let scanner = ServerDiscoveryScanner(probe: probe)
            var results = [DiscoveredService]()
            for await result in scanner.scan(host: "nas.local", port: port, scheme: scheme, path: "/Music") {
                results.append(result)
            }
            let state = await probe.state
            XCTAssertEqual(state.checked, [expected])
            XCTAssertEqual(results.first?.url.path, "/Music")
        }
    }

    func testScanningOtherPortsSkipsTheAlreadyCheckedEndpointEvenIfAdvertised() async {
        let probe = RecordingDiscoveryProbe(reachable: [])
        let scanner = ServerDiscoveryScanner(probe: probe)
        let hint = BonjourServiceHint(type: "_webdav._tcp", port: 5005)
        for await _ in scanner.scan(host: "nas.local", advertised: [hint], excluding: [5005]) {}
        let state = await probe.state
        XCTAssertEqual(Set(state.checked), Set(ServerDiscoveryScanner.commonPorts).subtracting([5005]))
    }

    func testFirstResultArrivesWhileIdentificationIsActiveAndCancellationStopsIt() async {
        let first = expectation(description: "First streamed result")
        let cancelled = expectation(description: "Cancelled in-progress fingerprint")
        let probe = RecordingDiscoveryProbe(reachable: [80], cancellation: cancelled)
        let scanner = ServerDiscoveryScanner(probe: probe)
        let task = Task {
            for await _ in scanner.scan(host: "nas.local", port: 80) { first.fulfill() }
        }
        await fulfillment(of: [first], timeout: 2)
        task.cancel()
        await fulfillment(of: [cancelled], timeout: 2)
        await task.value
    }
}

private final class CapturedDiscoveries: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = [DiscoveredService]()
    var values: [DiscoveredService] { lock.withLock { stored } }
    func append(_ value: DiscoveredService) { lock.withLock { stored.append(value) } }
}

private final class DiscoveryFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertFalse(url.path.contains("login"))
        var status = 200
        var headers = ["Content-Type": "text/plain"]
        var body = ""
        switch (request.httpMethod, url.path(percentEncoded: false)) {
        case ("OPTIONS", "/no-options"):
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        case ("OPTIONS", "/bad-options"): status = 400
        case ("OPTIONS", "/private"), ("PROPFIND", "/private"):
            status = 401
            headers["WWW-Authenticate"] = "Basic realm=\"NAS\""
        case ("GET", "/private/rest/ping.view"), ("GET", "/private"), ("GET", "/no-options"), ("GET", "/bad-options"):
            status = 404
        case ("OPTIONS", "/shared"):
            status = 301
            headers["Location"] = "/shared/"
        case ("OPTIONS", "/shared/"): status = 405
        case ("PROPFIND", "/shared/"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "Depth"), "0")
            status = 207
            body = #"<multistatus xmlns="DAV:"/>"#
        case ("GET", "/shared/rest/ping.view"), ("GET", "/no-options/rest/ping.view"), ("GET", "/bad-options/rest/ping.view"):
            XCTAssertEqual(Set(URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map(\.name)), ["f", "c", "v"])
            body = #"{"subsonic-response":{"status":"failed","type":"navidrome","error":{"code":10}}}"#
        case ("GET", "/shared/"): body = "<title>飞牛音乐</title>"
        default: XCTFail("Unexpected discovery request"); status = 404
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private actor RecordingDiscoveryProbe: DiscoveryProbing {
    struct State {
        var checked = [Int]()
        var identified = [Int]()
        var maxLive = 0
        var maxActive = 0
    }
    private(set) var state = State()
    private let reachable: Set<Int>
    private let cancellation: XCTestExpectation?
    private var live = 0
    private var active = 0
    init(reachable: Set<Int>, cancellation: XCTestExpectation? = nil) {
        self.reachable = reachable
        self.cancellation = cancellation
    }
    func isOpen(host: String, port: Int) async -> Bool {
        live += 1
        defer { live -= 1 }
        state.checked.append(port)
        state.maxLive = max(state.maxLive, live)
        try? await Task.sleep(for: .milliseconds(2))
        return reachable.contains(port) && !Task.isCancelled
    }
    func identify(_ endpoint: DiscoveryEndpoint, report: @escaping @Sendable (DiscoveredService) -> Void) async {
        active += 1
        defer { active -= 1 }
        state.identified.append(endpoint.port)
        state.maxActive = max(state.maxActive, active)
        let result = DiscoveredService(kind: .webDAV, url: endpoint.url("http", path: endpoint.path)!)
        report(result)
        report(result)
        do { try await Task.sleep(for: cancellation == nil ? .milliseconds(5) : .seconds(30)) }
        catch { cancellation?.fulfill() }
    }
}

extension ServerDiscoveryTests {
    func testMultipleAdvertisedDAVMounts() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MultipleMountDAVProtocol.self]
        let http = DiscoveryHTTP(host: "nas.local", configuration: config)
        defer { http.cancel() }
        let paths = ["/music", "/archive"]
        let hints = paths.map { BonjourServiceHint(type: "_webdav._tcp", port: 8080, path: $0) }
        let endpoint = DiscoveryEndpoint(host: "nas.local", port: 8080, scheme: "http", path: "", explicitPort: true, hints: hints)
        let results = CapturedDiscoveries()
        _ = await http.identify(scheme: "http", endpoint: endpoint) { results.append($0) }
        XCTAssertEqual(results.values.filter { $0.kind == .webDAV }.map { $0.url.path }, paths)
    }
}
private final class MultipleMountDAVProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let dav = ["/music", "/archive"].contains(url.path) && request.httpMethod == "OPTIONS"
        let response = HTTPURLResponse(url: url, statusCode: dav ? 200 : 404, httpVersion: "HTTP/1.1", headerFields: dav ? ["DAV":"1, 2"] : [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
