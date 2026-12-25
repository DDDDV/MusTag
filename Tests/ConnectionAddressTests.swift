import XCTest
@testable import MusTag

final class ConnectionAddressTests: XCTestCase {
    func testQuickEntryMatchesSavedMountWithoutChangingProtocolOrPort() throws {
        let dav = RemoteConnection(kind: .webDAV, name: "DAV", address: "https://box.local:5006/dav", username: "owner")
        let smb = RemoteConnection(kind: .smb, name: "Files", address: "smb://box.local/music", username: "guest")
        let input = try ConnectionAddress.parseInput(#"\\Box.local\music"#)
        XCTAssertTrue(input.matches(smb))
        XCTAssertFalse(input.matches(dav))
        XCTAssertTrue(try ConnectionAddress.parseInput("box.local.").matches(dav))
        XCTAssertTrue(try ConnectionAddress.parseInput("https://box.local:5006/dav").matches(dav))
        XCTAssertFalse(try ConnectionAddress.parseInput("http://box.local:5006/dav").matches(dav))
        XCTAssertFalse(try ConnectionAddress.parseInput("https://box.local/dav").matches(dav))
        XCTAssertFalse(try ConnectionAddress.parseInput("smb://box.local").matches(smb))
    }

    func testWindowsShareInputIsOnlyConvertedAtTheEntryPoint() throws {
        let input = #"\\Studio.local\My Music\100%\专辑"#
        let address = try ConnectionAddress.parseInput(input)
        XCTAssertEqual(address, ConnectionAddress(host: "studio.local", scheme: "smb", path: "/My Music/100%/专辑"))
        XCTAssertEqual(try ConnectionAddress.parse(ServerParameters(address: address).endpoint()), address)
        XCTAssertThrowsError(try ConnectionAddress.parse(input))
        for invalid in [#"\\host\..\secret"#, #"\\user:pass@host\share"#, #"\\\share"#, #"\\server/folder\music"#] {
            XCTAssertThrowsError(try ConnectionAddress.parseInput(invalid))
        }
    }

    @MainActor
    func testGroupedConnectionsRememberEachFolderIndependentlyAndResetOnAccountChange() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shared = RemoteConnection(kind: .smb, name: "Shared", address: "smb://Box.local./music", username: "a")
        let albums = RemoteConnection(kind: .navidrome, name: "Albums", address: "https://box.local:4533", username: "b")
        let other = RemoteConnection(kind: .webDAV, name: "Studio", address: "https://other.local", username: "c")
        let url = directory.appendingPathComponent(ConnectionStore.filename)
        try JSONEncoder().encode([other, shared, albums]).write(to: url)
        let store = ConnectionStore(directory: directory)
        store.recordVisit(shared, folder: RemoteFile(id: "/Jazz", name: "Jazz", isDirectory: true))
        store.recordVisit(albums, folder: RemoteFile(id: "/subsonic/album/42", name: "Latest", isDirectory: true))
        let group = try XCTUnwrap(ConnectionGroup.grouped(store.connections).first)
        XCTAssertEqual(group.id, "box.local")
        XCTAssertEqual(group.connections.map(\.id), [shared.id, albums.id])
        XCTAssertEqual(group.preferred.id, albums.id)
        store.setPinned(true, for: group)
        store.recordVisit(other, folder: nil)
        let reopened = ConnectionStore(directory: directory)
        let groups = ConnectionGroup.grouped(reopened.connections)
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups[0].pinned)
        XCTAssertEqual(groups[0].connections.map { $0.lastVisit?.folder?.name }, ["Jazz", "Latest"])
        var changed = shared
        changed.username = "new"
        defer { try? ConnectionPasswordStore.remove(shared.id) }
        try reopened.save(changed, password: "test-only")
        reopened.recordVisit(shared, folder: RemoteFile(id: "/late", name: "Late response", isDirectory: true))
        XCTAssertNil(reopened.connections[1].lastVisit)
        XCTAssertEqual(reopened.connections[2].lastVisit?.folderID, "/subsonic/album/42")
    }

    func testDistinguishesHostPortAndExactURLWithoutLosingPath() throws {
        XCTAssertEqual(try ConnectionAddress.parse(" 192.168.1.10 "), ConnectionAddress(host: "192.168.1.10"))
        XCTAssertEqual(try ConnectionAddress.parse("NAS.Local.:5005"), ConnectionAddress(host: "nas.local.", port: 5005))
        XCTAssertEqual(try ConnectionAddress.parse("localhost/Music"), ConnectionAddress(host: "localhost", path: "/Music"))
        let url = try ConnectionAddress.parse("HTTPS://Music.Example:5006/a%20b/DAV/")
        XCTAssertEqual(url, ConnectionAddress(host: "music.example", port: 5006, scheme: "https", path: "/a b/DAV/"))
        XCTAssertEqual(try ConnectionAddress.parse("smb://192.168.1.10/Music").path, "/Music")
        XCTAssertEqual(try ConnectionAddress.parse("https://bücher.example/musik").host, "xn--bcher-kva.example")
    }

    func testIPv6BracketsAndScopeAreAppliedOnlyToTheURL() throws {
        XCTAssertEqual(try ConnectionAddress.parse("2001:db8::445"), ConnectionAddress(host: "2001:db8::445"))
        XCTAssertEqual(try ConnectionAddress.parse("[::1]:5006"), ConnectionAddress(host: "::1", port: 5006))
        let scoped = try ConnectionAddress.parse("http://[fe80::1234%25en0]:8080/dav")
        XCTAssertEqual(scoped.host, "fe80::1234%en0")
        XCTAssertEqual(try scoped.url(scheme: "http", port: scoped.port, path: scoped.path).absoluteString,
                       "http://[fe80::1234%25en0]:8080/dav")
        XCTAssertEqual(try ServerParameters(kind: .webDAV, address: ConnectionAddress.parse("::1")).endpoint(),
                       "https://[::1]")
    }

    func testLocalNetworkBoundaries() {
        for local in ["10.255.1.1", "172.16.0.0", "172.31.255.255", "192.168.0.1", "169.254.3.4",
                      "127.255.255.255", "::1", "fc00::", "fdff::1", "fe80::a%en0", "[febf::1]",
                      "::ffff:192.168.1.20", "LOCALHOST.", "studio.local."] {
            XCTAssertTrue(ConnectionAddress.isLocalHost(local), local)
        }
        for external in ["11.0.0.0", "172.15.255.255", "172.32.0.0", "192.169.0.1", "169.253.3.4",
                         "100.64.0.1", "fc.example", "fec0::", "fe7f::", "::", "2001:db8::42",
                         "::ffff:8.8.8.8", "localhost.example", "local.example", "not-local"] {
            XCTAssertFalse(ConnectionAddress.isLocalHost(external), external)
        }
    }

    func testRejectsSensitiveURLFieldsWithoutEchoingTheirContents() {
        for input in ["https://alice:secret@nas.local/dav", "alice:secret@nas.local",
                      "https://nas.local?token=secret", "nas.local/#secret", "http://nas.local/?"] {
            XCTAssertThrowsError(try ConnectionAddress.parse(input)) {
                XCTAssertFalse($0.localizedDescription.contains("secret"))
                XCTAssertFalse($0.localizedDescription.contains("alice"))
            }
        }
    }

    func testRejectsMalformedPortsHostsAndTraversal() {
        for input in ["", ":445", "nas:", "nas:-1", "nas:+445", "nas:65536", "nas:0", "nas:4x",
                      "http://[::bad", "[::1]garbage", "foo..bar", "http://", "http://nas%40local",
                      "192.168.1.999", "0177.0.0.1", "0x7f000001", "nas.local/dav/%2e%2e",
                      "nas.local/dev%2Fetc", "nas.local/%5Cetc", "nas.local/%0A", "ssh://nas.local"] {
            XCTAssertThrowsError(try ConnectionAddress.parse(input), input)
        }
    }

    func testEditingRestoresMountAndSeparateStartingFolder() throws {
        let original = RemoteConnection(kind: .smb, name: "Studio", address: "nas.local:1445/My%20Music",
                                        username: "", rootPath: "/Jazz", domain: "studio")
        let parameters = try ServerParameters(connection: original)
        XCTAssertEqual(parameters.kind, .smb)
        XCTAssertEqual(parameters.scheme, "smb")
        XCTAssertEqual(parameters.path, "/My Music")
        XCTAssertEqual(try parameters.endpoint(), "smb://nas.local:1445/My%20Music")
        XCTAssertEqual(original.rootPath, "/Jazz")
        let url = try ConnectionAddress.parse("https://nas.example:5006/dav/100%25/%231/")
        XCTAssertEqual(try ServerParameters(address: url).endpoint(), "https://nas.example:5006/dav/100%25/%231/")

        let legacy = RemoteConnection(kind: .webDAV, name: "DAV", address: "NAS.local/My 100%", username: "")
        let edited = try ServerParameters(connection: legacy)
        XCTAssertEqual(edited.path, "/My 100%")
        XCTAssertEqual(try edited.endpoint(), "https://nas.local/My%20100%25")
        var record = legacy
        record.address = try edited.endpoint()
        record.preserveEquivalentLocation(from: legacy)
        XCTAssertEqual(record.address, legacy.address)
    }

    func testManualDefaultsAndExactURLUseCorrectEffectivePorts() throws {
        var fields = ServerParameters(kind: .navidrome, address: try ConnectionAddress.parse("music.local"))
        fields.scheme = "http"
        XCTAssertEqual(fields.defaultPort, 4533)
        XCTAssertEqual(try fields.endpoint(), "http://music.local:4533")
        fields.apply(try ConnectionAddress.parse("http://example.com/navidrome"))
        XCTAssertEqual(fields.kind, .navidrome)
        XCTAssertEqual(fields.port, "80")
        XCTAssertEqual(try fields.endpoint(), "http://example.com:80/navidrome")

        fields.apply(try ConnectionAddress.parse("ftp://nas.local:2121/Albums"))
        XCTAssertEqual(fields.kind, .ftp)
        XCTAssertEqual(fields.defaultPort, 21)
        XCTAssertEqual(try fields.endpoint(), "ftp://nas.local:2121/Albums")
        fields.kind = .smb
        XCTAssertEqual(fields.scheme, "smb")
        XCTAssertEqual(fields.defaultPort, 445)
        fields.kind = .subsonic
        XCTAssertEqual(fields.scheme, "https")
        fields.port = "65537"
        XCTAssertThrowsError(try fields.endpoint())
    }
}
