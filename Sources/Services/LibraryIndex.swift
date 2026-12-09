import CryptoKit
import Foundation

extension SHA256 {
    static func isDigest(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

struct ArtworkReference: Codable, Hashable, Sendable {
    let digest: String
    let mimeType: String
    let byteCount: Int

    init(_ artwork: AudioArtwork) {
        digest = SHA256.hash(data: artwork.data).map { String(format: "%02x", $0) }.joined()
        mimeType = artwork.mimeType
        byteCount = artwork.data.count
    }

    private enum CodingKeys: String, CodingKey { case digest, mimeType, byteCount }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        digest = try fields.decode(String.self, forKey: .digest)
        mimeType = try fields.decode(String.self, forKey: .mimeType)
        byteCount = try fields.decode(Int.self, forKey: .byteCount)
        guard SHA256.isDigest(digest), byteCount >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .digest, in: fields,
                                                   debugDescription: "Invalid artwork reference")
        }
    }
}

struct LibraryCounts: Codable, Equatable {
    var files = 0
    var changes = 0
    mutating func include(changed: Bool) {
        files += 1
        if changed { changes += 1 }
    }
}

struct LibraryDirectory: Codable {
    var folders: [AudioFolder]
    var counts: [String: LibraryCounts] = [:]
    var standalone = LibraryCounts()

    init(_ library: AudioLibrary) {
        folders = library.folders
        for document in library.documents {
            include(document.importFolderIDs, changed: document.hasChanges)
        }
    }

    mutating func include(_ ids: Set<String>?, changed: Bool) {
        guard let ids, !ids.isEmpty else {
            standalone.include(changed: changed)
            return
        }
        for id in ids { counts[id, default: LibraryCounts()].include(changed: changed) }
    }
}

/// The first line contains just the directory. The entire file remains one JSON
/// object and one atomic replacement, so a crash cannot publish a stale directory.
enum LibraryIndex {
    static let schemaVersion = 1
    private static let prefix = Data("{\"schemaVersion\":\(schemaVersion),\"directory\":".utf8)

    // The immediately preceding writer emitted this directory line and stored relative paths.
    private static let legacyPrefix = Data("{\"directory\":".utf8)

    static func isLegacyDirectoryIndex(_ data: Data) -> Bool {
        guard data.starts(with: legacyPrefix), let newline = data.firstIndex(of: 10),
              newline > legacyPrefix.count, data[newline - 1] == 44 else { return false }
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.schemaVersion == nil else { return false }
        return (try? JSONDecoder().decode(Summary.self, from: data)) != nil
            && (try? JSONDecoder().decode(AudioLibrary.self, from: data)) != nil
    }

    static func encode(_ library: AudioLibrary) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var data = prefix
        data.append(try encoder.encode(LibraryDirectory(library)))
        data.append(contentsOf: ",\n".utf8)
        data.append(try encoder.encode(library).dropFirst())
        return data
    }

    private struct Header: Decodable { let schemaVersion: Int? }
    private struct Summary: Decodable { let directory: LibraryDirectory }

    static func validateVersion(_ data: Data) throws {
        if data.starts(with: prefix) || isLegacyDirectoryIndex(data) { return }
        guard (try? JSONDecoder().decode(Header.self, from: data).schemaVersion) == schemaVersion else {
            throw MusTagError.message(L10n.text(
                "The library index is unreadable or uses another format. Open it with the matching app version. To start fresh, first copy your music out of MusTag using Files, then reinstall and import the copies.",
                "资料库索引无法读取或版本不匹配。请使用匹配的 App 版本打开。若要重新开始，请先用“文件”将音乐复制到 MusTag 之外，再重新安装并导入副本。"))
        }
    }

    static func directory(in data: Data) throws -> LibraryDirectory {
        try validateVersion(data)
        if data.starts(with: prefix), let newline = data.firstIndex(of: 10),
           newline > prefix.count, data[newline - 1] == 44 {
            return try JSONDecoder().decode(LibraryDirectory.self, from: data[prefix.count..<newline - 1])
        }
        return try JSONDecoder().decode(Summary.self, from: data).directory
    }
}
