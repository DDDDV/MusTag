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
    static let migrateKey = CodingUserInfoKey(rawValue: "storeInlineArtwork")!

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if !fields.contains(.digest),
           let migrate = decoder.userInfo[Self.migrateKey] as? ((AudioArtwork) throws -> ArtworkReference) {
            self = try autoreleasepool { try migrate(AudioArtwork(from: decoder)) }
        } else {
            digest = try fields.decode(String.self, forKey: .digest)
            mimeType = try fields.decode(String.self, forKey: .mimeType)
            byteCount = try fields.decode(Int.self, forKey: .byteCount)
            guard SHA256.isDigest(digest), byteCount >= 0 else {
                throw DecodingError.dataCorruptedError(forKey: .digest, in: fields,
                                                       debugDescription: "Invalid artwork reference")
            }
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
    private static let prefix = Data("{\"directory\":".utf8)

    static func encode(_ library: AudioLibrary) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var data = prefix
        data.append(try encoder.encode(LibraryDirectory(library)))
        data.append(contentsOf: ",\n".utf8)
        data.append(try encoder.encode(library).dropFirst()) // omit the opening brace
        return data
    }

    static func hasDirectory(_ data: Data) -> Bool { data.starts(with: prefix) }

    static func directory(in data: Data) throws -> LibraryDirectory {
        if hasDirectory(data), let newline = data.firstIndex(of: 10),
           newline > prefix.count, data[newline - 1] == 44 {
            return try JSONDecoder().decode(LibraryDirectory.self, from: data[prefix.count..<newline - 1])
        }
        return try JSONDecoder().decode(LegacyDirectory.self, from: data).directory
    }

    static func isArray(_ data: Data) -> Bool {
        data.first { ![9, 10, 13, 32].contains($0) } == 91
    }

    // Old indexes have no directory. Project just the membership and change state
    // before migrating. Compare encoded covers one row at a time without creating
    // a library-sized array of decoded image bytes.
    private struct LegacyDirectory: Decodable {
        var directory: LibraryDirectory
        enum Keys: CodingKey { case folders, documents }
        init(from decoder: Decoder) throws {
            var rows: UnkeyedDecodingContainer
            if let container = try? decoder.container(keyedBy: Keys.self) {
                directory = LibraryDirectory(AudioLibrary(documents: [], folders: try container.decode([AudioFolder].self, forKey: .folders)))
                rows = try container.nestedUnkeyedContainer(forKey: .documents)
            } else {
                directory = LibraryDirectory(AudioLibrary(documents: [], folders: []))
                rows = try decoder.unkeyedContainer()
            }
            while !rows.isAtEnd {
                let row = try autoreleasepool { try rows.decode(LegacyRow.self) }
                directory.include(row.ids, changed: row.changed)
            }
        }
    }

    private struct LegacyRow: Decodable {
        let ids: Set<String>?
        let changed: Bool
        enum Keys: CodingKey { case importFolderIDs, original, draft, originalArtwork, draftArtwork }
        struct Cover: Decodable, Equatable { let mimeType: String; let data: String?; let digest: String? }
        init(from decoder: Decoder) throws {
            let row = try decoder.container(keyedBy: Keys.self)
            ids = try row.decodeIfPresent(Set<String>.self, forKey: .importFolderIDs)
            changed = try row.decode(AudioTags.self, forKey: .original) != row.decode(AudioTags.self, forKey: .draft)
                || row.decodeIfPresent(Cover.self, forKey: .originalArtwork) != row.decodeIfPresent(Cover.self, forKey: .draftArtwork)
        }
    }
}
