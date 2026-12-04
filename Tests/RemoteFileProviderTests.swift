import Foundation
import Network
import Security
import XCTest
@testable import MusTag

final class RemoteFileProviderTests: XCTestCase {
    func testExistingConnectionsDecodeAndRetainKeychainIdentity() throws {
        for kind in ConnectionKind.allCases {
            let id = UUID()
            let old = """
            {"id":"\(id.uuidString)","kind":"\(kind.rawValue)","name":"NAS","address":"nas.local",
             "username":"listener","rootPath":"/音楽","domain":"HOME","allowsInsecureConnection":true}
            """
            var connection = try JSONDecoder().decode(RemoteConnection.self, from: Data(old.utf8))
            XCTAssertEqual(connection.id, id)
            XCTAssertNil(connection.certificatePin)
            XCTAssertEqual(connection.rootPath, "/音楽")
            XCTAssertEqual(connection.domain, "HOME")
            connection.name = "My NAS"
            let updated = try JSONEncoder().encode(connection)
            XCTAssertEqual(try JSONDecoder().decode(RemoteConnection.self, from: updated), connection)
            XCTAssertNil(try XCTUnwrap(JSONSerialization.jsonObject(with: updated) as? [String: Any])["password"])
        }
    }

    @MainActor
    func testEditingLegacyConnectionKeepsItsExistingKeychainPassword() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        let file = directory.appendingPathComponent("connections.json")
        let legacy = """
        [{"id":"\(id.uuidString)","kind":"webDAV","name":"Home","address":"https://nas.local/dav",
          "username":"listener","rootPath":"/Music","domain":"","allowsInsecureConnection":false}]
        """
        try Data(legacy.utf8).write(to: file)
        try ConnectionPasswordStore.set("test-only-keychain-password", for: id)
        defer { try? ConnectionPasswordStore.remove(id) }
        let store = ConnectionStore(directory: directory)
        var edited = try XCTUnwrap(store.connections.first)
        let password = try ConnectionPasswordStore.password(for: edited.id)
        XCTAssertEqual(password, "test-only-keychain-password")
        edited.name = "Updated"
        try store.save(edited, password: password)
        XCTAssertEqual(ConnectionStore(directory: directory).connections, [edited])
        XCTAssertEqual(try ConnectionPasswordStore.password(for: id), password)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(password))
    }

    func testUntrustedHTTPSRequiresApprovalAndPinsAllFourHTTPServices() async throws {
        let server = try await RemoteProtocolTestServer.start(mode: .http, parameters: tlsParameters())
        defer { server.stop() }
        let origin = URL(string: "https://127.0.0.1:\(server.port)")!
        var scannedCertificate: ServerCertificateInfo?
        for await service in ServerDiscoveryScanner().scan(host: "127.0.0.1", port: Int(server.port), scheme: "https") {
            if service.kind == .webDAV {
                scannedCertificate = service.certificate
                break
            }
        }
        XCTAssertNotNil(scannedCertificate)
        for kind in [ConnectionKind.webDAV, .subsonic, .navidrome, .feiniu] {
            var connection = RemoteConnection(kind: kind, name: "TLS test", address: origin.absoluteString, username: "tester")
            let certificate: ServerCertificateInfo
            do {
                try await ConnectionProviderFactory.verify(connection, password: "test")
                XCTFail("Unapproved certificate accepted by \(kind)")
                return
            } catch ServerCertificateError.untrusted(let info) {
                certificate = info
            }
            XCTAssertEqual(scannedCertificate?.sha256, certificate.sha256)
            XCTAssertTrue(certificate.subject.contains("MusTag Loopback Test"))
            XCTAssertTrue(certificate.issuer.contains("MusTag Loopback Test"))
            XCTAssertNotNil(certificate.validFrom)
            XCTAssertNotNil(certificate.validUntil)
            XCTAssertEqual(certificate.sha256.split(separator: ":").count, 32)
            let pin = certificate.pin(for: origin)
            XCTAssertFalse(pin.matchesOrigin(URL(string: "https://localhost:\(server.port)")!))
            XCTAssertFalse(pin.matchesOrigin(URL(string: "https://127.0.0.1:1")!))
            XCTAssertFalse(pin.matchesOrigin(URL(string: "http://127.0.0.1:\(server.port)")!))
            connection.certificatePin = pin
            let persisted = try JSONDecoder().decode(RemoteConnection.self, from: JSONEncoder().encode(connection))
            try await ConnectionProviderFactory.verify(persisted, password: "test")

            connection.certificatePin = ServerCertificatePin(host: pin.host, port: pin.port, sha256: "changed")
            do {
                try await ConnectionProviderFactory.verify(connection, password: "test")
                XCTFail("Changed certificate accepted by \(kind)")
            } catch ServerCertificateError.changed(let replacement) {
                XCTAssertEqual(replacement.sha256, certificate.sha256)
            }
            let policy = try ServerTrustPolicy(origin: origin, pin: connection.certificatePin)
            XCTAssertThrowsError(try policy.check(certificate, systemTrusted: true))
            XCTAssertThrowsError(try ServerTrustPolicy(origin: URL(string: "https://another.example")!, pin: pin))
        }
    }

    func testWebDAVDownloadAppliesPinBeforeWritingAnyBytes() async throws {
        let server = try await RemoteProtocolTestServer.start(mode: .http, parameters: tlsParameters())
        defer { server.stop() }
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let address = URL(string: "https://127.0.0.1:\(server.port)/dav")!
        var connection = RemoteConnection(kind: .webDAV, name: "TLS", address: address.absoluteString, username: "")
        let file = RemoteFile(id: "/track.mp3", name: "track.mp3", isDirectory: false)
        let destination = dir.appendingPathComponent(file.name)
        let initial = try WebDAVFileProvider(connection: connection, password: "")
        do {
            try await initial.download(file, to: destination) { _, _ in }
            XCTFail("Unexpected unpinned download")
            return
        } catch ServerCertificateError.untrusted(let info) {
            connection.certificatePin = info.pin(for: address)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let pinned = try WebDAVFileProvider(connection: connection, password: "")
        try await pinned.download(file, to: destination) { _, _ in }
        XCTAssertEqual(try Data(contentsOf: destination), RemoteProtocolTestServer.audio)
        await initial.disconnect()
        await pinned.disconnect()
    }

    private func tlsParameters() throws -> NWParameters {
        // Generated exclusively for the loopback XCTest peer, never included in the app target.
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "loopback-test-identity.p12", withExtension: "base64", subdirectory: "Fixtures"))
        let options = [kSecImportExportPassphrase as String: "loopback-only"] as CFDictionary
        var items: CFArray?
        let identityData = try XCTUnwrap(Data(base64Encoded: Data(contentsOf: url), options: .ignoreUnknownCharacters))
        let status = SecPKCS12Import(identityData as CFData, options, &items)
        XCTAssertEqual(status, errSecSuccess)
        let entries = try XCTUnwrap(items as? [[String: Any]])
        let identity = try XCTUnwrap(entries.first?[kSecImportItemIdentity as String]) as! SecIdentity
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, try XCTUnwrap(sec_identity_create(identity)))
        let parameters = NWParameters(tls: tls)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        return parameters
    }

    func testRemoteAudioRegistryAcceptsAliasesAndRejectsVideoAndModules() {
        for ext in AudioFormats.fileExtensions {
            XCTAssertTrue(RemoteFile(id: ext, name: "Track." + ext.uppercased(), isDirectory: false).isSupportedAudio, ext)
        }
        for ext in ["mp4", "m4v", "mkv", "webm", "wma", "mod", "xm", "it", "s3m", "shn"] {
            XCTAssertFalse(RemoteFile(id: ext, name: "Track." + ext, isDirectory: false).isSupportedAudio, ext)
        }
    }

    func testDAVRequestURLsHaveSingleSeparatorsAndEncodeNamesOnce() throws {
        let address = URL(string: "https://nas.example/dav/")!
        let root = try WebDAVFileProvider.rootURL(address: address, rootPath: "/Music Files/")
        XCTAssertEqual(root.absoluteString, "https://nas.example/dav/Music%20Files/")
        let file = try WebDAVFileProvider.requestURL(root: root, path: "/Album/100% #1.mp3", directory: false)
        XCTAssertEqual(file.absoluteString, "https://nas.example/dav/Music%20Files/Album/100%25%20%231.mp3")
        let folder = try WebDAVFileProvider.requestURL(root: root, path: "/Album", directory: true)
        XCTAssertEqual(folder.absoluteString, "https://nas.example/dav/Music%20Files/Album/")
        XCTAssertThrowsError(try WebDAVFileProvider.requestURL(root: root, path: "/../outside", directory: false))
    }

    func testDAVListingKeepsOnlyImmediateChildrenInsideConfiguredRoot() throws {
        let root = URL(string: "https://nas.example/dav/Music/")!
        let data = Data("""
        <d:multistatus xmlns:d="DAV:">
          <d:response><d:href>/dav/Music/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>/dav/Music/Album/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>/dav/Music/A%20B.mp3</d:href><d:propstat><d:prop><d:getcontentlength>42</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>https://other.example/dav/Music/leak.mp3</d:href><d:propstat><d:prop/><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>/dav/Music/Album/nested.mp3</d:href><d:propstat><d:prop/><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>/dav/Music/a%2Fb.mp3</d:href><d:propstat><d:prop/><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>/dav/Music/no-access.mp3</d:href><d:propstat><d:prop/><d:status>HTTP/1.1 403 Forbidden</d:status></d:propstat></d:response>
        </d:multistatus>
        """.utf8)
        let files = try WebDAVFileProvider.parseListing(data, requestURL: root, rootURL: root)
        XCTAssertEqual(files.map(\.id), ["/Album", "/A B.mp3"])
        XCTAssertTrue(files[0].isDirectory)
        XCTAssertEqual(files[1].size, 42)
    }

    func testDAVRejectsEntityDefinitionsAndMalformedResponses() {
        let root = URL(string: "https://example.com/")!
        XCTAssertThrowsError(try WebDAVFileProvider.parseListing(Data("<!DOCTYPE x><x/>".utf8), requestURL: root, rootURL: root))
        XCTAssertThrowsError(try WebDAVFileProvider.parseListing(Data("<html/>".utf8), requestURL: root, rootURL: root))
        let nested = Data(#"<html><d:multistatus xmlns:d="DAV:"/></html>"#.utf8)
        XCTAssertThrowsError(try WebDAVFileProvider.parseListing(nested, requestURL: root, rootURL: root))
        let documentType = #"<!DOCTYPE multistatus><multistatus xmlns="DAV:"/>"#
        let utf16 = documentType.data(using: .utf16)!
        XCTAssertThrowsError(try WebDAVFileProvider.parseListing(utf16, requestURL: root, rootURL: root))
    }

    func testFTPListingPreservesNamesAndSkipsTraversalAndSymlinks() {
        let data = Data("type=file;size=42;modify=20260102123456; A  B.mp3\r\ntype=dir; Album\r\ntype=pdir; ..\r\ntype=file; bad/name.mp3\r\ntype=OS.unix=slink; link.mp3\r\n".utf8)
        let files = FTPListingParser.parseMLSD(data)
        XCTAssertEqual(files.map(\.name), ["A  B.mp3", "Album"])
        XCTAssertEqual(files.first?.size, 42)
        XCTAssertNotNil(files.first?.modifiedAt)
        let unix = Data("-rw-r--r-- 1 user staff 42 Jan 2 2026 A  B.mp3\r\ndrwxr-xr-x 1 user staff 0 Jan 2 12:34 Album\r\nlrwxrwxrwx 1 user staff 1 Jan 2 2026 link -> /outside\r\n".utf8)
        XCTAssertEqual(FTPListingParser.parseLIST(unix).map(\.name), ["A  B.mp3", "Album"])
    }

    func testPassivePortsRejectMalformedOrOutOfRangeEndpoints() {
        XCTAssertEqual(FTPPassiveReply.epsvPort("229 Entering Extended Passive Mode (|||2121|)"), 2121)
        XCTAssertEqual(FTPPassiveReply.pasvPort("227 Passive (192,0,2,1,8,73)"), 2121)
        XCTAssertNil(FTPPassiveReply.epsvPort("229 (|||65536|)"))
        XCTAssertNil(FTPPassiveReply.epsvPort("229 (|2121|)"))
        XCTAssertNil(FTPPassiveReply.pasvPort("227 (192,0,2,1,300,1)"))
    }

    func testConfiguredCleartextWorksAndEmbeddedCredentialsAndControlCharactersAreRejected() throws {
        var config = RemoteConnection(kind: .ftp, name: "FTP", address: "ftp://localhost", username: "user")
        XCTAssertNoThrow(try FTPFileProvider(connection: config, password: "p"))
        config.username = "user\r\nDELE track.mp3"
        XCTAssertThrowsError(try FTPFileProvider(connection: config, password: "p"))
        config = RemoteConnection(kind: .webDAV, name: "DAV", address: "http://localhost", username: "user")
        XCTAssertNoThrow(try WebDAVFileProvider(connection: config, password: "p"))
        config.address = "https://user:secret@localhost/"
        XCTAssertThrowsError(try WebDAVFileProvider(connection: config, password: "p"))
    }

    func testSMBMapsConfiguredShareAndRootWithoutEscaping() throws {
        let config = RemoteConnection(kind: .smb, name: "NAS", address: "smb://localhost:1445/Music", username: "user", rootPath: "/Library")
        let provider = try SMBFileProvider(connection: config, password: "p")
        let target = try provider.location(for: "/Album/A B.mp3")
        XCTAssertEqual(target.share, "Music")
        XCTAssertEqual(target.path, "Library\\Album\\A B.mp3")
        XCTAssertThrowsError(try provider.location(for: "/../other.mp3"))
        XCTAssertThrowsError(try provider.location(for: "/Album\\other.mp3"))
        let browse = try SMBFileProvider(connection: RemoteConnection(kind: .smb, name: "NAS", address: "localhost", username: ""), password: "")
        XCTAssertNil(try browse.location(for: "/").share)
        XCTAssertEqual(try browse.location(for: "/Music/track.mp3").share, "Music")
    }

    func testFTPReallyListsAndDownloadsThroughControlAndPassiveSockets() async throws {
        let server = try await RemoteProtocolTestServer.start(mode: .ftp)
        defer { server.stop() }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = RemoteConnection(kind: .ftp, name: "FTP", address: "ftp://127.0.0.1:\(server.port)/Music", username: "user")
        config.allowsInsecureConnection = true
        let provider = try FTPFileProvider(connection: config, password: "password")
        let files = try await provider.listDirectory(path: "/")
        XCTAssertEqual(files.map(\.id), ["/track.mp3"])
        let target = directory.appendingPathComponent("track.mp3")
        try await provider.download(XCTUnwrap(files.first), to: target) { _, _ in }
        XCTAssertEqual(try Data(contentsOf: target), RemoteProtocolTestServer.audio)
        await provider.disconnect()
    }

    func testFTPFailedCompletionRemovesPartialDownload() async throws {
        let server = try await RemoteProtocolTestServer.start(mode: .ftpFailure)
        defer { server.stop() }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = RemoteConnection(kind: .ftp, name: "FTP", address: "ftp://127.0.0.1:\(server.port)", username: "user")
        config.allowsInsecureConnection = true
        let provider = try FTPFileProvider(connection: config, password: "password")
        do {
            try await provider.download(RemoteFile(id: "/track.mp3", name: "track.mp3", isDirectory: false),
                                        to: directory.appendingPathComponent("track.mp3")) { _, _ in }
            XCTFail("An unsuccessful completion reply must reject the download")
        } catch { }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        await provider.disconnect()
    }

    func testFTPCancellationClosesWaitingDataSocketAndRemovesStage() async throws {
        let server = try await RemoteProtocolTestServer.start(mode: .ftpStall)
        defer { server.stop() }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = RemoteConnection(kind: .ftp, name: "FTP", address: "ftp://127.0.0.1:\(server.port)", username: "user")
        config.allowsInsecureConnection = true
        let provider = try FTPFileProvider(connection: config, password: "password")
        let operation = Task {
            try await provider.download(RemoteFile(id: "/track.mp3", name: "track.mp3", isDirectory: false),
                                        to: directory.appendingPathComponent("track.mp3")) { _, _ in }
        }
        await fulfillment(of: [server.downloadStarted], timeout: 5)
        operation.cancel()
        do { try await operation.value; XCTFail("A cancelled transfer cannot complete") } catch { }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        await provider.disconnect()
    }

    func testDAVReallyDownloadsAndRejectsRedirects() async throws {
        let server = try await RemoteProtocolTestServer.start(mode: .http)
        defer { server.stop() }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = RemoteConnection(kind: .webDAV, name: "DAV", address: "http://127.0.0.1:\(server.port)/dav", username: "user")
        config.allowsInsecureConnection = true
        let provider = try WebDAVFileProvider(connection: config, password: "password")
        let target = directory.appendingPathComponent("track.mp3")
        let networkProgress = expectation(description: "Progress arrives during HTTP transfer before local commit")
        try await provider.download(RemoteFile(id: "/track.mp3", name: "track.mp3", isDirectory: false), to: target) { bytes, total in
            if bytes == Int64(RemoteProtocolTestServer.audio.count), total == bytes,
               !FileManager.default.fileExists(atPath: target.path) { networkProgress.fulfill() }
        }
        await fulfillment(of: [networkProgress], timeout: 3)
        XCTAssertEqual(try Data(contentsOf: target), RemoteProtocolTestServer.audio)
        do {
            try await provider.download(RemoteFile(id: "/redirect.mp3", name: "redirect.mp3", isDirectory: false),
                                        to: directory.appendingPathComponent("redirect.mp3")) { _, _ in }
            XCTFail("Redirects must not be followed")
        } catch { }
        await fulfillment(of: [server.redirectRequested], timeout: 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["track.mp3"])
        await provider.disconnect()
    }

    func testDAVCommitPreservesDestinationCreatedDuringTransfer() async throws {
        let server = try await RemoteProtocolTestServer.start(mode: .http, heldDownloadCount: 1)
        defer { server.stop() }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = try makeProvider(kind: .webDAV, server: server)
        let target = directory.appendingPathComponent("track.mp3")
        let file = remoteFile("track.mp3")
        let operation = Task {
            try await provider.download(file, to: target) { _, _ in }
        }
        await fulfillment(of: [server.downloadStarted], timeout: 5)
        let edited = Data("Existing local edits".utf8)
        try edited.write(to: target)
        server.releaseDownloads()
        do { try await operation.value; XCTFail("A competing local file must win") }
        catch { XCTAssertEqual((error as NSError).code, CocoaError.fileWriteFileExists.rawValue) }
        XCTAssertEqual(try Data(contentsOf: target), edited)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["track.mp3"])
        await provider.disconnect()
    }

    func testDAVRejectsListingSizeMismatchEvenWithValidContentLength() async throws {
        let server = try await RemoteProtocolTestServer.start(mode: .http)
        defer { server.stop() }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = try makeProvider(kind: .webDAV, server: server)
        let wrongSize = RemoteFile(id: "/track.mp3", name: "track.mp3", isDirectory: false, size: 1)
        do {
            try await provider.download(wrongSize, to: directory.appendingPathComponent("wrong.mp3")) { _, _ in }
            XCTFail("A successful HTTP response must also match the listed size")
        } catch { XCTAssertEqual(error as? RemoteTransportError, .invalidResponse) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        await provider.disconnect()
    }

    func testHTTPCommitMovesSameVolumeFileWithoutCopying() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let temporary = directory.appendingPathComponent("temporary")
        let target = directory.appendingPathComponent("download")
        try RemoteProtocolTestServer.audio.write(to: temporary)
        func inode(_ url: URL) throws -> NSNumber {
            try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)
        }
        let original = try inode(temporary)
        try RemoteDownloadStage.commitDownloadedFile(temporary, to: target, byteCount: Int64(RemoteProtocolTestServer.audio.count))
        XCTAssertEqual(try inode(target), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    }

    func testDAVTaskCancellationAndDisconnectCloseStalledDownloads() async throws {
        for cancelTask in [true, false] {
            let server = try await RemoteProtocolTestServer.start(mode: .httpStall)
            defer { server.stop() }
            let directory = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            var config = RemoteConnection(kind: .webDAV, name: "DAV", address: "http://127.0.0.1:\(server.port)/dav", username: "user")
            config.allowsInsecureConnection = true
            let provider = try WebDAVFileProvider(connection: config, password: "password")
            let operation = Task {
                try await provider.download(RemoteFile(id: "/stall.mp3", name: "stall.mp3", isDirectory: false),
                                            to: directory.appendingPathComponent("stall.mp3")) { _, _ in }
            }
            await fulfillment(of: [server.downloadStarted], timeout: 5)
            if cancelTask { operation.cancel() } else { await provider.disconnect() }
            do { try await operation.value; XCTFail("An interrupted download cannot complete") } catch { }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
            await provider.disconnect()
        }
    }

    func testFTPDownloadsThreeFilesConcurrentlyWithIndependentDataSockets() async throws {
        try await assertConcurrentDownloads(kind: .ftp)
    }

    func testDAVDownloadsThreeFilesConcurrentlyWithIndependentOperations() async throws {
        try await assertConcurrentDownloads(kind: .webDAV)
    }

    func testFTPTaskCancellationDoesNotCancelAnotherDownload() async throws {
        try await assertCancellationIsolation(kind: .ftp)
    }

    func testDAVTaskCancellationDoesNotCancelAnotherDownload() async throws {
        try await assertCancellationIsolation(kind: .webDAV)
    }

    func testFTPDisconnectCancelsAllConcurrentDownloads() async throws {
        try await assertConcurrentDisconnect(kind: .ftp)
    }

    func testDAVDisconnectCancelsAllConcurrentDownloads() async throws {
        try await assertConcurrentDisconnect(kind: .webDAV)
    }

    private func assertConcurrentDownloads(kind: ConnectionKind) async throws {
        let server = try await RemoteProtocolTestServer.start(mode: kind == .ftp ? .ftp : .http,
                                                             heldDownloadCount: 3)
        defer { server.stop() }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = try makeProvider(kind: kind, server: server)
        let names = ["first.mp3", "second.mp3", "third.mp3"]
        let operations = names.map { name in
            let file = remoteFile(name)
            return Task {
                try await provider.download(file, to: directory.appendingPathComponent(name)) { _, _ in }
            }
        }
        defer { operations.forEach { $0.cancel() } }
        // The server sends no download body until all three requests arrive. A
        // provider that serializes complete transfers cannot reach this barrier.
        await fulfillment(of: [server.downloadStarted], timeout: 5)
        for name in names { XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)) }
        server.releaseDownloads()
        for operation in operations { try await operation.value }
        for name in names {
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(name)), RemoteProtocolTestServer.audio(named: name))
        }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)), Set(names))
        await provider.disconnect()
    }

    private func assertCancellationIsolation(kind: ConnectionKind) async throws {
        let server = try await RemoteProtocolTestServer.start(mode: kind == .ftp ? .ftp : .http,
                                                             heldDownloadCount: 2)
        defer { server.stop() }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = try makeProvider(kind: kind, server: server)
        let cancelledFile = remoteFile("cancelled.mp3")
        let survivorFile = remoteFile("survivor.mp3")
        let cancelled = Task {
            try await provider.download(cancelledFile, to: directory.appendingPathComponent("cancelled.mp3")) { _, _ in }
        }
        let survivor = Task {
            try await provider.download(survivorFile, to: directory.appendingPathComponent("survivor.mp3")) { _, _ in }
        }
        defer { cancelled.cancel(); survivor.cancel() }
        await fulfillment(of: [server.downloadStarted], timeout: 5)
        cancelled.cancel()
        do { try await cancelled.value; XCTFail("The cancelled transfer must fail") } catch { }
        server.releaseDownloads()
        try await survivor.value
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("survivor.mp3")),
                       RemoteProtocolTestServer.audio(named: "survivor.mp3"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["survivor.mp3"])
        await provider.disconnect()
    }

    private func assertConcurrentDisconnect(kind: ConnectionKind) async throws {
        let server = try await RemoteProtocolTestServer.start(mode: kind == .ftp ? .ftp : .http,
                                                             heldDownloadCount: 3)
        defer { server.stop() }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = try makeProvider(kind: kind, server: server)
        let operations = ["first.mp3", "second.mp3", "third.mp3"].map { name in
            let file = remoteFile(name)
            return Task {
                try await provider.download(file, to: directory.appendingPathComponent(name)) { _, _ in }
            }
        }
        defer { operations.forEach { $0.cancel() } }
        await fulfillment(of: [server.downloadStarted], timeout: 5)
        await provider.disconnect()
        for operation in operations {
            do { try await operation.value; XCTFail("Disconnect must interrupt every transfer") } catch { }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    private func makeProvider(kind: ConnectionKind, server: RemoteProtocolTestServer) throws -> any RemoteFileProvider {
        let scheme = kind == .ftp ? "ftp" : "http"
        var connection = RemoteConnection(kind: kind, name: "Concurrent test", address: "\(scheme)://127.0.0.1:\(server.port)/dav", username: "user")
        connection.allowsInsecureConnection = true
        return try ConnectionProviderFactory.make(connection, password: "password")
    }

    private func remoteFile(_ name: String) -> RemoteFile {
        RemoteFile(id: "/" + name, name: name, isDirectory: false,
                   size: Int64(RemoteProtocolTestServer.audio(named: name).count))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RemoteProviderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Loopback protocol peer: exercises the real socket/URLSession implementations without external accounts.
private final class RemoteProtocolTestServer: @unchecked Sendable {
    enum Mode {
        case ftp, ftpFailure, ftpStall, http, httpStall
        var isHTTP: Bool { self == .http || self == .httpStall }
    }
    static let audio = Data("ID3-test-audio".utf8)
    static func audio(named name: String) -> Data {
        if name == "track.mp3" { return audio }
        // Different sizes and bytes reveal data connections paired with the
        // wrong control session, even when every transfer reports success.
        return Data(("ID3-" + String(repeating: name, count: 2_000)).utf8)
    }
    let downloadStarted = XCTestExpectation(description: "Download request received")
    let redirectRequested = XCTestExpectation(description: "HTTP redirect response sent")
    let mode: Mode
    let listener: NWListener
    private let queue = DispatchQueue(label: "MusTag.RemoteProtocolTests")
    private var connections: [NWConnection] = []
    private var ftpPeers: [ObjectIdentifier: FTPPeer] = [:]
    private let holdsDownloads: Bool
    private var heldTransfers: [() -> Void] = []
    private final class FTPPeer {
        let control: NWConnection
        var listener: NWListener?
        var passive: NWConnection?
        var pending: Data?
        init(control: NWConnection) { self.control = control }
    }
    var port: UInt16 { listener.port!.rawValue }
    private init(mode: Mode, heldDownloadCount: Int, parameters: NWParameters) throws {
        self.mode = mode
        holdsDownloads = heldDownloadCount > 0
        listener = try NWListener(using: parameters, on: .any)
        downloadStarted.expectedFulfillmentCount = max(1, heldDownloadCount)
    }
    static func start(mode: Mode, heldDownloadCount: Int = 0, parameters: NWParameters = .tcp) async throws -> RemoteProtocolTestServer {
        let server = try RemoteProtocolTestServer(mode: mode, heldDownloadCount: heldDownloadCount, parameters: parameters)
        server.listener.newConnectionHandler = { [weak server] connection in
            guard let server else { connection.cancel(); return }
            server.connections.append(connection)
            if !server.mode.isHTTP { server.ftpPeers[ObjectIdentifier(connection)] = FTPPeer(control: connection) }
            connection.stateUpdateHandler = { [weak server] state in
                guard case .ready = state, let server else { return }
                connection.stateUpdateHandler = nil
                if !server.mode.isHTTP { server.send("220 Test FTP\r\n", to: connection) }
                server.receive(connection, buffered: Data())
            }
            connection.start(queue: server.queue)
        }
        try await server.start(server.listener)
        return server
    }
    private func start(_ listener: NWListener) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: listener.stateUpdateHandler = nil; continuation.resume()
                case .failed(let error): listener.stateUpdateHandler = nil; continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }
    func stop() {
        queue.async { [self] in
            listener.cancel()
            ftpPeers.values.forEach { $0.listener?.cancel() }
            connections.forEach { $0.stateUpdateHandler = nil; $0.cancel() }
            heldTransfers.removeAll()
            ftpPeers.removeAll()
            connections.removeAll()
        }
    }
    func releaseDownloads() {
        queue.async { [self] in
            let transfers = heldTransfers
            heldTransfers.removeAll()
            transfers.forEach { $0() }
        }
    }
    private func deliverDownload(_ transfer: @escaping () -> Void) {
        if holdsDownloads { heldTransfers.append(transfer) }
        else { transfer() }
    }
    private func send(_ value: String, to connection: NWConnection) {
        connection.send(content: Data(value.utf8), completion: .contentProcessed { _ in })
    }
    private func receive(_ connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] bytes, _, done, error in
            guard let self, error == nil else { return }
            var buffer = buffered; buffer.append(bytes ?? Data())
            if self.mode.isHTTP {
                if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let header = String(decoding: buffer[..<range.upperBound], as: UTF8.self)
                    let requestLine = header.components(separatedBy: "\r\n")[0]
                    let fields = requestLine.split(separator: " ")
                    let target = fields.count == 3 ? String(fields[1]) : ""
                    let base = URL(string: "http://127.0.0.1:\(self.port)/")!
                    let path = URL(string: target, relativeTo: base)?.path
                    if fields.first == "OPTIONS", path == "/" {
                        let reply = "HTTP/1.1 200 OK\r\nDAV: 1, 2\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        connection.send(content: Data(reply.utf8), contentContext: .finalMessage, isComplete: true,
                                        completion: .contentProcessed { _ in })
                        return
                    }
                    let verificationBody: String?
                    switch (fields.first, path) {
                    case ("PROPFIND", "/"): verificationBody = #"<d:multistatus xmlns:d="DAV:"/>"#
                    case ("GET", "/rest/ping.view"): verificationBody = #"{"subsonic-response":{"status":"ok"}}"#
                    case ("POST", "/music/api/v1/user/password-login"):
                        verificationBody = #"{"code":0,"data":{"userToken":"loopback"}}"#
                    default: verificationBody = nil
                    }
                    if let body = verificationBody {
                        let response = "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
                        connection.send(content: Data(response.utf8), contentContext: .finalMessage, isComplete: true,
                                        completion: .contentProcessed { _ in })
                        return
                    }
                    if self.mode == .httpStall, path == "/dav/stall.mp3" {
                        self.send("HTTP/1.1 200 OK\r\nContent-Length: 1024\r\nConnection: close\r\n\r\n", to: connection)
                        self.downloadStarted.fulfill()
                        return
                    }
                    let redirect = fields.first == "GET" && path == "/dav/redirect.mp3"
                    if redirect { self.redirectRequested.fulfill() }
                    let isAudio = fields.first == "GET" && path?.hasPrefix("/dav/") == true
                        && path?.hasSuffix(".mp3") == true && !redirect
                    let body = isAudio ? Self.audio(named: (path! as NSString).lastPathComponent) : Data()
                    var response = redirect ? "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(self.port)/dav/track.mp3\r\n"
                        : (isAudio ? "HTTP/1.1 200 OK\r\n" : "HTTP/1.1 404 Not Found\r\n")
                    response += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    if isAudio {
                        self.send(response, to: connection)
                        self.downloadStarted.fulfill()
                        self.deliverDownload {
                            connection.send(content: body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                        }
                    } else {
                        connection.send(content: Data(response.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                    }
                    return
                }
            } else {
                while let end = buffer.range(of: Data("\r\n".utf8)) {
                    let command = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                    buffer.removeSubrange(..<end.upperBound)
                    self.command(command, control: connection)
                }
            }
            if !done { self.receive(connection, buffered: buffer) }
        }
    }
    private func command(_ text: String, control: NWConnection) {
        guard let peer = ftpPeers[ObjectIdentifier(control)] else { return }
        switch text.split(separator: " ").first {
        case "USER": send("331 Password required\r\n", to: control)
        case "PASS": send("230 Logged in\r\n", to: control)
        case "TYPE", "OPTS": send("200 OK\r\n", to: control)
        case "EPSV": openPassiveListener(for: peer)
        case "MLSD":
            send("150 Opening data\r\n", to: control)
            peer.pending = Data("type=file;size=\(Self.audio.count); track.mp3\r\n".utf8)
            flushData(peer)
        case "RETR":
            send("150 Opening data\r\n", to: control)
            downloadStarted.fulfill()
            if mode == .ftpStall { return }
            let path = String(text.dropFirst(5))
            let body = Self.audio(named: (path as NSString).lastPathComponent)
            deliverDownload { [weak self, weak peer] in
                guard let self, let peer else { return }
                peer.pending = body
                self.flushData(peer)
            }
        default: send("502 Unsupported\r\n", to: control)
        }
    }
    private func openPassiveListener(for peer: FTPPeer) {
        do {
            peer.listener?.cancel()
            let listener = try NWListener(using: .tcp, on: .any)
            peer.listener = listener
            listener.newConnectionHandler = { [weak self, weak peer] connection in
                guard let self, let peer else { connection.cancel(); return }
                self.connections.append(connection)
                connection.stateUpdateHandler = { [weak self, weak peer] state in
                    guard case .ready = state, let self, let peer else { return }
                    connection.stateUpdateHandler = nil
                    peer.passive = connection
                    self.flushData(peer)
                }
                connection.start(queue: self.queue)
            }
            listener.stateUpdateHandler = { [weak self, weak peer] state in
                guard let self, let peer else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    self.send("229 Passive (|||\(listener.port!.rawValue)|)\r\n", to: peer.control)
                case .failed:
                    listener.stateUpdateHandler = nil
                    self.send("425 Cannot open data connection\r\n", to: peer.control)
                default: break
                }
            }
            listener.start(queue: queue)
        } catch { send("425 Cannot open data connection\r\n", to: peer.control) }
    }
    private func flushData(_ peer: FTPPeer) {
        guard let data = peer.passive, let bytes = peer.pending else { return }
        peer.passive = nil; peer.pending = nil
        let control = peer.control
        data.send(content: bytes, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.send(self.mode == .ftpFailure ? "426 Transfer failed\r\n" : "226 Transfer complete\r\n", to: control)
        })
    }
}
