import Foundation

enum ConnectionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case webDAV, smb, ftp, subsonic, navidrome, feiniu
    var id: String { rawValue }
    var title: String {
        switch self {
        case .webDAV: "WebDAV"
        case .smb: "SMB"
        case .ftp: "FTP"
        case .subsonic: "Subsonic"
        case .navidrome: "Navidrome"
        case .feiniu: L10n.text("FeiNiu Music", "飞牛音乐")
        }
    }
    var isMusicServer: Bool { [.subsonic, .navidrome, .feiniu].contains(self) }
}

/// Contains connection settings only. Passwords are held separately in Keychain.
struct RemoteConnection: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var kind: ConnectionKind
    var name: String
    var address: String
    var username: String
    var rootPath: String = "/"
    var domain: String = ""
    // Kept for existing archives. Choosing Connect now confirms the displayed transport.
    var allowsInsecureConnection = false
    var certificatePin: ServerCertificatePin? = nil
    var pinned: Bool? = nil
    var lastVisit: ConnectionVisit? = nil

    var deviceID: String {
        (try? ConnectionAddress.parse(address).groupingHost) ?? id.uuidString
    }

    func hasSameLocation(as other: RemoteConnection) -> Bool {
        id == other.id && kind == other.kind && address == other.address && rootPath == other.rootPath
            && username == other.username && domain == other.domain
    }
}

struct ConnectionVisit: Codable, Equatable, Sendable {
    let date: Date
    let folderID: String?
    let folderName: String?

    var folder: RemoteFile? {
        guard let folderID, let folderName else { return nil }
        return RemoteFile(id: folderID, name: folderName, isDirectory: true)
    }
}

/// Group only for presentation. Each account retains its own credentials and download identity.
struct ConnectionGroup: Identifiable {
    let id: String
    let preferred: RemoteConnection
    let connections: [RemoteConnection]
    var pinned: Bool { connections.contains { $0.pinned == true } }

    static func grouped(_ connections: [RemoteConnection]) -> [Self] {
        let byDevice = Dictionary(grouping: connections, by: \.deviceID)
        var seen = Set<String>()
        return connections.compactMap { connection -> Self? in
            let host = connection.deviceID
            guard seen.insert(host).inserted, let members = byDevice[host] else { return nil }
            let latest = members.max { ($0.lastVisit?.date ?? .distantPast) < ($1.lastVisit?.date ?? .distantPast) }
            return Self(id: host, preferred: latest ?? connection, connections: members)
        }.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return ($0.preferred.lastVisit?.date ?? .distantPast) > ($1.preferred.lastVisit?.date ?? .distantPast)
        }
    }
}

struct RemoteFile: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var isDirectory: Bool
    var size: Int64? = nil
    var modifiedAt: Date? = nil
    var unavailableReason: String? = nil
    var isSupportedAudio: Bool {
        unavailableReason == nil && !isDirectory && AudioFormats.supports((name as NSString).pathExtension)
    }
}

/// Deliberately read-only: there is no remote upload, rename, delete, or metadata API.
protocol RemoteFileProvider: Sendable {
    func verifyConnection() async throws
    func listDirectory(path: String) async throws -> [RemoteFile]
    func download(_ file: RemoteFile, to destination: URL,
                  progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws
    func disconnect() async
}

extension RemoteFileProvider {
    func verifyConnection() async throws { _ = try await listDirectory(path: "/") }
    func disconnect() async { }
}

enum ConnectionPaths {
    static func component(_ value: String) -> String {
        let cleaned = value.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "Untitled" : cleaned
    }

    static func validateRelativePath(_ path: String) throws -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty, !path.hasPrefix("/"), !path.contains("\\"),
              !parts.contains(where: { $0 == "." || $0 == ".." || $0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }) else {
            throw MusTagError.message(L10n.text("Invalid file path.", "文件路径无效。"))
        }
        return parts
    }
}
