import Foundation
import Network
import Security
import XCTest

/// Serves a WebDAV collection to the app from the UI test process.
final class WebDAVUITestServer {
    let serviceName = "001 MusTag DAV " + UUID().uuidString.prefix(8)
    private let listener: NWListener
    private let queue = DispatchQueue(label: "MusTagUITests.WebDAV")
    var port: UInt16 { listener.port!.rawValue }

    init(advertise: Bool = false, useTLS: Bool = false, includeFolder: Bool = false) throws {
        let parameters = useTLS ? try Self.tlsParameters() : NWParameters.tcp
        if !advertise { parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any) }
        listener = try NWListener(using: parameters)
        if advertise { listener.service = NWListener.Service(name: serviceName, type: useTLS ? "_webdavs._tcp" : "_webdav._tcp") }
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            Self.receive(on: connection, buffered: Data(), includeFolder: includeFolder)
        }
    }

    private static func tlsParameters() throws -> NWParameters {
        let url = try XCTUnwrap(Bundle(for: self).url(forResource: "loopback-test-identity.p12", withExtension: "base64"))
        let identityData = try XCTUnwrap(Data(base64Encoded: Data(contentsOf: url), options: .ignoreUnknownCharacters))
        let options = [kSecImportExportPassphrase as String: "loopback-only"] as CFDictionary
        var items: CFArray?
        let result = SecPKCS12Import(identityData as CFData, options, &items)
        guard result == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
        let entries = try XCTUnwrap(items as? [[String: Any]])
        let identity = try XCTUnwrap(entries.first?[kSecImportItemIdentity as String]) as! SecIdentity
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, try XCTUnwrap(sec_identity_create(identity)))
        return NWParameters(tls: tls)
    }

    func start() throws {
        let ready = XCTestExpectation(description: "WebDAV listener ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.start(queue: queue)
        guard XCTWaiter.wait(for: [ready], timeout: 5) == .completed else {
            throw NSError(domain: "WebDAVUITestServer", code: 1)
        }
    }

    func advertisedHost() throws -> String {
        let service = NetService(domain: "local.", type: "_webdav._tcp.", name: serviceName)
        service.schedule(in: .main, forMode: .common)
        service.resolve(withTimeout: 8)
        defer { service.stop(); service.remove(from: .main, forMode: .common) }
        let resolved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in service.hostName != nil }, object: nil)
        guard XCTWaiter.wait(for: [resolved], timeout: 9) == .completed, let host = service.hostName else {
            throw NSError(domain: "WebDAVUITestServer", code: 2)
        }
        return host.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
    }

    func stop() { listener.cancel() }

    private static func receive(on connection: NWConnection, buffered: Data, includeFolder: Bool) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { bytes, _, done, error in
            guard let bytes, error == nil else { connection.cancel(); return }
            let data = buffered + bytes
            guard data.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if done || data.count > 8192 { connection.cancel() }
                else { receive(on: connection, buffered: data, includeFolder: includeFolder) }
                return
            }
            let line = String(decoding: data.prefix(128), as: UTF8.self)
            let status: String
            let body: String
            if line.hasPrefix("OPTIONS ") {
                status = "200 OK"
                body = ""
            } else if line.hasPrefix("PROPFIND ") {
                status = "207 Multi-Status"
                if includeFolder, line.hasPrefix("PROPFIND /dav/ ") {
                    body = """
                    <d:multistatus xmlns:d="DAV:"><d:response><d:href>/dav/Jazz/</d:href>
                    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
                    <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>
                    """
                } else { body = "<d:multistatus xmlns:d=\"DAV:\"/>" }
            } else {
                status = "404 Not Found"
                body = ""
            }
            let response = "HTTP/1.1 \(status)\r\nDAV: 1\r\nAllow: OPTIONS, PROPFIND\r\nContent-Type: application/xml\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
