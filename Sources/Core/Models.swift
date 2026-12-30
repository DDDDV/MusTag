import Foundation

struct AudioTags: Codable, Equatable, Sendable {
    var title = ""
    var artist = ""
    var album = ""
    var albumArtist = ""
    var year = ""
    var trackNumber = ""
    var discNumber = ""
    var genre = ""

    static let empty = AudioTags()
    var hasAnyValue: Bool {
        [title, artist, album, albumArtist, year, trackNumber, discNumber, genre]
            .contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

enum TagDiffKind: Equatable, Sendable {
    case added
    case modified
    case cleared
}

struct TagFieldDiff: Identifiable, Equatable, Sendable {
    let field: TagField
    let before: String
    let after: String
    let kind: TagDiffKind

    var id: TagField { field }

    var reducesDateToYear: Bool {
        field == .year && after.wholeMatch(of: #/[0-9]{4}/#) != nil &&
            before.prefixMatch(of: #/[0-9]{4}-[0-9]{2}/#) != nil
    }

    static func changes(from before: AudioTags, to after: AudioTags) -> [Self] {
        TagField.allCases.compactMap { field in
            let old = field.value(in: before)
            let new = field.value(in: after)
            return old == new ? nil : Self(field: field, before: old, after: new)
        }
    }

    init(field: TagField, before: String, after: String) {
        self.field = field
        self.before = before
        self.after = after
        let wasEmpty = before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isEmpty = after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if wasEmpty && !isEmpty {
            self.kind = .added
        } else if !wasEmpty && isEmpty {
            self.kind = .cleared
        } else {
            self.kind = .modified
        }
    }
}

struct AudioArtwork: Codable, Equatable, Sendable {
    var data: Data
    var mimeType: String
}

struct AudioSnapshot: Sendable {
    var tags: AudioTags
    var duration: Double
    var artwork: AudioArtwork? = nil
    var lyrics: AudioLyrics? = nil
    var hasID3v2SyncedLyricsFrame: Bool = false
    var id3LyricsLanguage: String? = nil
}

struct ShazamAttribution: Codable, Equatable, Sendable {
    var title: String
    var artist: String
    var appleMusicURL: URL?
    var metadata: ShazamRecognitionResult? = nil
    var appleMusicMetadata: AppleMusicSongMetadata? = nil
}

enum ScrapeStatus: String, Codable, Sendable {
    case pending, matched, failed
}

enum DraftArtworkSource: String, Codable, Sendable {
    case files, shazam, appleMusic

    var label: String {
        switch self {
        case .files: L10n.text("Cover from Files", "来自“文件”的封面")
        case .shazam: L10n.text("Cover from Shazam", "来自 Shazam 的封面")
        case .appleMusic: L10n.text("Cover from Apple Music", "来自 Apple Music 的封面")
        }
    }
}

struct AudioDocument: Identifiable, Codable, Sendable {
    var id = UUID()
    var url: URL
    var original: AudioTags
    var draft: AudioTags
    var duration: Double
    var error: String?
    var sourceHash: String = ""
    var localFileID: LocalFileObjectID? = nil
    var originalArtwork: ArtworkReference? = nil
    var draftArtwork: ArtworkReference? = nil
    var draftArtworkSource: DraftArtworkSource? = nil
    // Absent in indexes written before embedded lyrics were inventoried.
    var lyricsIndexed: Bool? = true
    var originalLyrics: LyricsReference? = nil
    var draftLyrics: LyricsReference? = nil
    // Missing on older entries and empty for individually imported files.
    var importFolderIDs: Set<String>? = nil
    var originalShazamAttribution: ShazamAttribution? = nil
    var draftShazamAttribution: ShazamAttribution? = nil
    // Optional so libraries written before scrape grouping still decode.
    var originalScrapeStatus: ScrapeStatus? = nil
    var draftScrapeStatus: ScrapeStatus? = nil
    /// Import provenance only. Saving always targets the owned local copy in `url`.
    var sourceURL: URL? = nil
    /// Relative to Documents, so an app container relocation keeps files usable.
    var libraryRelativePath: String? = nil
    var fileName: String { url.lastPathComponent }
    var displayPath: String { libraryRelativePath ?? fileName }
    var hasArtworkChanges: Bool { originalArtwork != draftArtwork }
    var hasLyricsChanges: Bool { originalLyrics != draftLyrics }
    var hasChanges: Bool { original != draft || hasArtworkChanges || hasLyricsChanges }
    var effectiveOriginalScrapeStatus: ScrapeStatus {
        originalScrapeStatus ?? (originalShazamAttribution != nil ? .matched : .pending)
    }
    var effectiveScrapeStatus: ScrapeStatus {
        draftScrapeStatus ?? (draftShazamAttribution != nil ? .matched : .pending)
    }
    var isScraped: Bool { effectiveScrapeStatus == .matched }
    var hasCompleteMetadata: Bool {
        missingTagFields.isEmpty && (draftArtwork?.byteCount ?? 0) > 0
    }
    // Complete imported metadata belongs in the same group without claiming
    // that a recognition service has processed the file.
    var isScrapedOrComplete: Bool { isScraped || hasCompleteMetadata }
    var missingTagFields: [TagField] {
        TagField.allCases.filter {
            $0.value(in: draft).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
    var isMissingArtwork: Bool {
        (draftArtwork?.byteCount ?? 0) == 0
    }
}

extension Array where Element == AudioDocument {
    func matchingTracks(_ query: String) async throws -> [AudioDocument] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return self }
        var matches: [AudioDocument] = []
        for (index, document) in enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            var fields = TagField.allCases.map { $0.value(in: document.draft) }
            fields.append(document.displayPath)
            let text = fields.joined(separator: "\n")
            if terms.allSatisfy({ text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }) {
                matches.append(document)
            }
        }
        return matches
    }
}

struct AudioFolder: Identifiable, Codable, Hashable, Sendable {
    var url: URL
    var sourceURL: URL? = nil
    var libraryRelativePath: String? = nil
    var persistentID: String? = nil
    var localFileID: LocalFileObjectID? = nil
    var id: String { persistentID ?? (sourceURL ?? url).standardizedFileURL.absoluteString }
    var name: String { url.lastPathComponent }
}

struct AudioLibrary: Codable, Sendable {
    var documents: [AudioDocument]
    var folders: [AudioFolder]
}

enum RecognitionProvider: String, CaseIterable, Identifiable, Sendable {
    case shazamKit
    case acoustID

    var id: String { rawValue }
    var title: String { self == .shazamKit ? "ShazamKit" : "AcoustID" }
}

enum MetadataSource: Sendable {
    case acoustID, shazamKit
}

enum ScrapeScope: String, CaseIterable, Codable, Identifiable, Sendable {
    case missingOnly
    case all

    var id: String { rawValue }

    static var settingLabel: String {
        L10n.text("Scraping scope", "刮削范围")
    }

    var label: String {
        switch self {
        case .missingOnly: return L10n.text("Missing tags or cover only", "仅刮削缺失")
        case .all: return L10n.text("Re-scrape all tracks", "全部重新刮削")
        }
    }

    var shortLabel: String {
        switch self {
        case .missingOnly: return L10n.text("Missing only", "仅刮削缺失")
        case .all: return L10n.text("All tracks", "全部重新刮削")
        }
    }

    func includes(_ document: AudioDocument) -> Bool {
        switch self {
        case .missingOnly: return !document.hasCompleteMetadata
        case .all: return true
        }
    }
}

struct MetadataApplicationPolicy: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case preferMatch, keepSelected

        var label: String {
            switch self {
            case .preferMatch: return L10n.text("Prefer all matched information", "全部以补全内容为主")
            case .keepSelected: return L10n.text("Keep selected originals on conflict", "冲突时保留指定原信息")
            }
        }
    }

    enum Group: String, Codable, CaseIterable, Sendable {
        case release, artwork, genre, titleAndArtist, lyrics

        var label: String {
            switch self {
            case .release: return L10n.text("Album and release information", "专辑与发行信息")
            case .artwork: return L10n.text("Cover", "封面")
            case .genre: return TagField.genre.label
            case .titleAndArtist: return L10n.text("Title and artist", "歌名与艺术家")
            case .lyrics: return L10n.text("Lyrics", "歌词")
            }
        }

        var fields: [TagField] {
            switch self {
            case .release: return [.album, .albumArtist, .year, .trackNumber, .discNumber]
            case .artwork: return []
            case .genre: return [.genre]
            case .titleAndArtist: return [.title, .artist]
            case .lyrics: return []
            }
        }
    }

    var mode: Mode = .preferMatch
    var protectedGroups: Set<Group> = []
    var upgradePlainLyricsWithSynced: Bool = true
    var lookUpAppleMusic = true
    var downloadMatchedCovers = true

    init(mode: Mode = .preferMatch, protectedGroups: Set<Group> = [],
         upgradePlainLyricsWithSynced: Bool = true) {
        self.mode = mode
        self.protectedGroups = protectedGroups
        self.upgradePlainLyricsWithSynced = upgradePlainLyricsWithSynced
    }

    private enum CodingKeys: String, CodingKey {
        case mode, protectedGroups, upgradePlainLyricsWithSynced
        case lookUpAppleMusic, downloadMatchedCovers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decodeIfPresent(Mode.self, forKey: .mode) ?? .preferMatch
        protectedGroups = try container.decodeIfPresent(Set<Group>.self, forKey: .protectedGroups) ?? []
        upgradePlainLyricsWithSynced = try container.decodeIfPresent(Bool.self, forKey: .upgradePlainLyricsWithSynced) ?? true
        lookUpAppleMusic = try container.decodeIfPresent(Bool.self, forKey: .lookUpAppleMusic) ?? true
        downloadMatchedCovers = try container.decodeIfPresent(Bool.self, forKey: .downloadMatchedCovers) ?? true
    }

    func protects(_ group: Group) -> Bool {
        mode == .keepSelected && protectedGroups.contains(group)
    }

    func shouldApply(lyrics incoming: AudioLyrics, over original: AudioLyrics?) -> Bool {
        guard let original else { return true }
        guard protects(.lyrics) else { return true }
        if original.kind == .plain && incoming.kind == .synced && upgradePlainLyricsWithSynced {
            return true
        }
        return original == incoming
    }

    func needsLyricsFetch(for existing: LyricsReference?, scope: ScrapeScope) -> Bool {
        if scope == .all { return true }
        guard let existing else { return true }
        switch existing.kind {
        case .synced: return false
        case .plain: return !protects(.lyrics) || upgradePlainLyricsWithSynced
        }
    }

    func apply(_ matched: AudioTags, to original: AudioTags) -> (tags: AudioTags, retainedFields: Set<TagField>) {
        func normalized(_ field: TagField, in tags: AudioTags) -> String {
            let value = field.value(in: tags).precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace)
                .joined(separator: " ").lowercased()
            if (field == .trackNumber || field == .discNumber), let number = UInt(value) {
                return String(number)
            }
            return value
        }
        var retained = Set<TagField>()
        for group in Group.allCases where protects(group) {
            let conflicts = group.fields.filter { field in
                let old = normalized(field, in: original)
                let new = normalized(field, in: matched)
                return !old.isEmpty && !new.isEmpty && old != new
            }
            // An edition's album, year and positions must stay together, including any gaps.
            if !conflicts.isEmpty { retained.formUnion(group == .release ? group.fields : conflicts) }
        }
        var tags = original
        for field in TagField.allCases where !retained.contains(field) {
            let value = field.value(in: matched)
            if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                field.set(value, in: &tags)
            }
        }
        return (tags, retained)
    }
}

struct AppliedMetadataCandidate: Equatable {
    let id: String
    let retainedFields: Set<TagField>
    let retainedArtwork: Bool
    var retainedLyrics: Bool = false

    var retainedLabels: [String] {
        var labels: [String] = []
        for group in MetadataApplicationPolicy.Group.allCases {
            if group == .artwork {
                if retainedArtwork { labels.append(group.label) }
            } else if group == .lyrics {
                if retainedLyrics { labels.append(group.label) }
            } else if group.fields.allSatisfy(retainedFields.contains) {
                labels.append(group.label)
            } else {
                labels += group.fields.filter(retainedFields.contains).map(\.label)
            }
        }
        return labels
    }
}

struct LyricsFetchSettings: Codable, Equatable, Sendable {
    var autoFetchDuringMatch: Bool = true
    var syncedOnly: Bool = false
}

struct MetadataCandidate: Identifiable, Sendable {
    var id: String
    var tags: AudioTags
    var duration: Double?
    var score: Double?
    var detail: String
    var hasIncompleteReleaseInfo = false
    var source: MetadataSource = .acoustID
    var artworkURL: URL? = nil
    var appleMusicURL: URL? = nil
    var isrc: String? = nil
    var shazamMetadata: ShazamRecognitionResult? = nil
    var appleMusicMetadata: AppleMusicSongMetadata? = nil
    var supplementationNotice: String? = nil
}

struct BackupRecord: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var documentID: UUID
    var originalURL: URL
    var backupURL: URL
    var createdAt = Date()
    var originalHash: String
    var writtenHash: String
    var restored = false
    var originalShazamAttribution: ShazamAttribution? = nil
    var originalScrapeStatus: ScrapeStatus? = nil
    var backupHash: String
    var originalFileSize: UInt64? = nil
    var writtenFileSize: UInt64? = nil
    var committedFileID: LocalFileObjectID? = nil
    var libraryRelativePath: String? = nil
    var writtenLibraryRelativePath: String? = nil
    // Only present while the journaled content write and directory rename are in flight.
    var renamePending: Bool? = nil
    var writtenPath: String? { writtenLibraryRelativePath ?? libraryRelativePath }
    var renamedFilename: String? {
        guard let path = writtenLibraryRelativePath, path != libraryRelativePath else { return nil }
        return (path as NSString).lastPathComponent
    }
    var originalTags: AudioTags? = nil
    var writtenTags: AudioTags? = nil
    var originalLyrics: LyricsReference? = nil
    var writtenLyrics: LyricsReference? = nil
}

struct ImportResult: Sendable {
    var documents: [AudioDocument]
    var failures: [String]
    var folders: [AudioFolder] = []
}

/// Builds one library update off the main actor, with each path normalized once.
struct LibraryImportMerge: Sendable {
    var library: AudioLibrary
    var refreshedIDs: Set<UUID> = []
    var refreshedDrafts = 0

    init(_ result: ImportResult, into library: AudioLibrary) {
        self.library = library
        var folderIndices: [String: Int] = [:]
        for (index, folder) in library.folders.enumerated() where folderIndices[folder.id] == nil {
            folderIndices[folder.id] = index
        }
        for folder in result.folders {
            if let index = folderIndices[folder.id] {
                self.library.folders[index] = folder
            } else {
                folderIndices[folder.id] = self.library.folders.count
                self.library.folders.append(folder)
            }
        }

        var indices: [Key: Set<Int>] = [:]
        var documentKeys: [[Key]] = []
        for (index, document) in library.documents.enumerated() {
            let keys = Self.keys(document)
            documentKeys.append(keys)
            for key in keys { indices[key, default: []].insert(index) }
        }
        for incoming in result.documents {
            let incomingKeys = Self.keys(incoming)
            // A source match is allowed only when the incoming file has provenance.
            let matchingKeys = incoming.sourceURL == nil ? Array(incomingKeys.prefix(2)) : incomingKeys
            let index = matchingKeys.compactMap { indices[$0]?.min() }.min()
            guard let index else {
                let index = self.library.documents.count
                self.library.documents.append(incoming)
                documentKeys.append(incomingKeys)
                for key in incomingKeys { indices[key, default: []].insert(index) }
                continue
            }

            let existing = self.library.documents[index]
            var refreshed = incoming
            refreshed.id = existing.id
            refreshed.importFolderIDs = (existing.importFolderIDs ?? []).union(incoming.importFolderIDs ?? [])
            if refreshed.sourceHash == existing.sourceHash {
                refreshed.originalShazamAttribution = existing.originalShazamAttribution
                refreshed.draftShazamAttribution = existing.draftShazamAttribution
                refreshed.originalScrapeStatus = existing.originalScrapeStatus
                refreshed.draftScrapeStatus = existing.draftScrapeStatus
            }
            if existing.hasChanges {
                // Rebase only edited fields; retain unrelated changes from the file.
                var draft = incoming.original
                for field in TagField.allCases where field.value(in: existing.original) != field.value(in: existing.draft) {
                    field.set(field.value(in: existing.draft), in: &draft)
                }
                refreshed.draft = draft
                if existing.hasArtworkChanges {
                    refreshed.draftArtwork = existing.draftArtwork
                    refreshed.draftArtworkSource = refreshed.hasArtworkChanges ? existing.draftArtworkSource : nil
                }
                if existing.hasLyricsChanges { refreshed.draftLyrics = existing.draftLyrics }
                refreshed.draftShazamAttribution = existing.draftShazamAttribution
                refreshed.draftScrapeStatus = existing.effectiveScrapeStatus
                refreshedDrafts += 1
            }
            self.library.documents[index] = refreshed
            refreshedIDs.insert(existing.id)

            // A reimport can change paths. Keep the remaining aliases for other entries.
            for key in documentKeys[index] {
                indices[key]?.remove(index)
                if indices[key]?.isEmpty == true { indices.removeValue(forKey: key) }
            }
            var refreshedKeys = incomingKeys
            refreshedKeys[0] = .id(existing.id)
            documentKeys[index] = refreshedKeys
            for key in refreshedKeys { indices[key, default: []].insert(index) }
        }
    }

    private enum Key: Hashable {
        case id(UUID)
        case local(URL)
        case source(URL)
    }

    private static func keys(_ document: AudioDocument) -> [Key] {
        let local = document.url.standardizedFileURL
        return [.id(document.id), .local(local), .source(document.sourceURL?.standardizedFileURL ?? local)]
    }
}

protocol AudioMetadataCodec: Sendable {
    func read(from url: URL) throws -> AudioSnapshot
    func write(_ tags: AudioTags, to url: URL) throws
    func writeArtwork(_ artwork: AudioArtwork, to url: URL) throws
    func writeLyrics(_ lyrics: AudioLyrics?, to url: URL) throws
}

extension AudioMetadataCodec {
    func writeArtwork(_ artwork: AudioArtwork, to url: URL) throws {
        throw MusTagError.message(L10n.text("This format cannot save cover art.", "此格式无法保存封面。"))
    }

    func writeLyrics(_ lyrics: AudioLyrics?, to url: URL) throws {
        throw MusTagError.message(L10n.text("This format cannot save lyrics.", "此格式无法保存歌词。"))
    }
}

enum MusTagError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

enum L10n {
    static var isChinese: Bool {
        Locale.preferredLanguages.first?.hasPrefix("zh") == true
    }
    static func text(_ english: String, _ chinese: String) -> String {
        isChinese ? chinese : english
    }
}

enum MusTagWebPage: String {
    case privacy, terms, support

    var title: String {
        switch self {
        case .privacy: L10n.text("Privacy policy", "隐私政策")
        case .terms: L10n.text("Terms of use", "用户条款")
        case .support: L10n.text("Technical support", "技术支持")
        }
    }

    func url(isChinese: Bool = L10n.isChinese) -> URL {
        let site = URL(string: "https://mustag.pages.dev")!
        return (isChinese ? site : site.appending(path: "en")).appending(path: rawValue)
    }
}

/// Built once for a library snapshot. Keep the persisted ordering in every scope.
struct LibraryGroup {
    var documents: [AudioDocument] = []
    var ids: Set<UUID> = []
    var changedIDs: [UUID] = []
    var pending: [AudioDocument] = []
    var completed: [AudioDocument] = []

    mutating func append(_ document: AudioDocument, complete: Bool, changed: Bool) {
        documents.append(document)
        ids.insert(document.id)
        if changed { changedIDs.append(document.id) }
        if complete { completed.append(document) } else { pending.append(document) }
    }
}

struct LibraryGroups {
    var byFolder: [String: LibraryGroup] = [:]
    var standalone = LibraryGroup()
    var ids: Set<UUID> = []
    var changedIDs: [UUID] = []
    var folderIDs: Set<String> = []
    var nameCounts: [String: Int] = [:]

    init(_ library: AudioLibrary, frozenCompletedIDs: Set<UUID>? = nil) {
        for folder in library.folders {
            folderIDs.insert(folder.id)
            nameCounts[folder.name, default: 0] += 1
        }
        for document in library.documents {
            let changed = document.hasChanges
            let complete = frozenCompletedIDs?.contains(document.id) ?? document.isScrapedOrComplete
            ids.insert(document.id)
            if changed { changedIDs.append(document.id) }
            if let folders = document.importFolderIDs, !folders.isEmpty {
                for id in folders {
                    byFolder[id, default: LibraryGroup()].append(document, complete: complete, changed: changed)
                }
            } else {
                standalone.append(document, complete: complete, changed: changed)
            }
        }
    }
}
