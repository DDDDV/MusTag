import Foundation

struct SaveSummary: Identifiable, Equatable, Sendable {
    let id: UUID
    var savedIDs: [UUID]
    let totalCount: Int
    let failures: [String]
    let cancelled: Bool

    init(id: UUID = UUID(), savedIDs: [UUID], totalCount: Int, failures: [String] = [], cancelled: Bool = false) {
        self.id = id
        self.savedIDs = savedIDs
        self.totalCount = totalCount
        self.failures = failures
        self.cancelled = cancelled
    }

    var isEmpty: Bool { savedIDs.isEmpty }
}

enum AudioExportKind: Equatable, Sendable {
    case openInOtherApp
    case share
}

// The system can read an item long after the share sheet opens.
final class AudioExportCopies: Equatable, Sendable {
    let directory: URL

    init(in temporaryDirectory: URL) throws {
        directory = temporaryDirectory.appendingPathComponent("MusTag-export-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        let directory = directory
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: directory) }
    }

    static func == (lhs: AudioExportCopies, rhs: AudioExportCopies) -> Bool { lhs === rhs }
}

struct AudioExportItem: Equatable, Sendable {
    let url: URL
    let title: String
    let artist: String
    let album: String
    let fileName: String
    let formatLabel: String
    let fileSize: Int64?
    let artwork: ArtworkReference?
    private let copies: AudioExportCopies?

    init(document: AudioDocument, url: URL? = nil, fileSize: Int64? = nil, copies: AudioExportCopies? = nil) {
        self.copies = copies
        let resolvedURL = url ?? document.url
        self.url = resolvedURL
        self.title = document.original.title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.artist = document.original.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        self.album = document.original.album.trimmingCharacters(in: .whitespacesAndNewlines)
        self.fileName = resolvedURL.lastPathComponent
        self.formatLabel = Self.formatLabel(for: resolvedURL)
        self.fileSize = fileSize
        self.artwork = document.originalArtwork
    }

    init(localURL: URL, fileSize: Int64? = nil) {
        self.copies = nil
        self.url = localURL
        self.title = ""
        self.artist = ""
        self.album = ""
        self.fileName = localURL.lastPathComponent
        self.formatLabel = Self.formatLabel(for: localURL)
        self.fileSize = fileSize
        self.artwork = nil
    }

    var displayTitle: String {
        title.isEmpty ? fileName : title
    }

    var shareHeadline: String {
        if !title.isEmpty && !artist.isEmpty {
            return "\(title) · \(artist)"
        }
        return displayTitle
    }

    var fileSummary: String {
        var parts: [String] = []
        if !formatLabel.isEmpty { parts.append(formatLabel) }
        if let fileSize, fileSize >= 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    static func formatLabel(for url: URL) -> String {
        let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ext.isEmpty else { return L10n.text("file", "文件") }
        return ext.uppercased()
    }
}

struct AudioExportRequest: Identifiable, Equatable, Sendable {
    let id: UUID
    let kind: AudioExportKind
    let items: [AudioExportItem]
    let collectionTitle: String?
    let dismissesSaveSummaryOnComplete: Bool

    init(id: UUID = UUID(),
         kind: AudioExportKind,
         items: [AudioExportItem],
         collectionTitle: String? = nil,
         dismissesSaveSummaryOnComplete: Bool = false) {
        self.id = id
        self.kind = kind
        self.items = items
        self.collectionTitle = collectionTitle
        self.dismissesSaveSummaryOnComplete = dismissesSaveSummaryOnComplete
    }

    var primaryItem: AudioExportItem? { items.first }

    var shareSummaryTitle: String {
        let allAudio = items.allSatisfy { AudioFormats.supports($0.url.pathExtension) }
        let countLabel: String
        if allAudio {
            countLabel = L10n.text(
                items.count == 1 ? "1 audio file" : "\(items.count) audio files",
                "\(items.count) 首音频"
            )
        } else {
            countLabel = L10n.text(
                items.count == 1 ? "1 file" : "\(items.count) files",
                "\(items.count) 个文件"
            )
        }
        let trimmed = collectionTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? countLabel : "\(trimmed) · \(countLabel)"
    }
}

struct AudioExportFallback: Identifiable, Equatable, Sendable {
    let id: UUID
    let item: AudioExportItem
    let dismissesSaveSummaryOnComplete: Bool

    init(id: UUID = UUID(), item: AudioExportItem, dismissesSaveSummaryOnComplete: Bool = false) {
        self.id = id
        self.item = item
        self.dismissesSaveSummaryOnComplete = dismissesSaveSummaryOnComplete
    }
}

enum AudioExportEligibility {
    /// Unsaved drafts must never expose open-in or share actions because disk files still hold pre-edit tags.
    static func canExport(_ document: AudioDocument) -> Bool {
        !document.hasChanges
    }

    static func exportableDocuments(in folder: AudioFolder, groups: LibraryGroups) -> [AudioDocument]? {
        guard let group = groups.byFolder[folder.id], !group.documents.isEmpty, group.changedIDs.isEmpty else {
            return nil
        }
        return group.documents
    }

    static func exportableDocuments(for ids: Set<UUID>, in documents: [AudioDocument]) -> [AudioDocument]? {
        let docs = documents.filter { ids.contains($0.id) }
        guard !docs.isEmpty, docs.allSatisfy(canExport) else { return nil }
        return docs
    }

    static func exportableDocuments(forOrderedIDs ids: [UUID], in documents: [AudioDocument]) -> [AudioDocument] {
        guard !ids.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        var seen = Set<UUID>()
        var result: [AudioDocument] = []
        result.reserveCapacity(ids.count)
        for id in ids where seen.insert(id).inserted {
            if let document = byID[id], canExport(document) {
                result.append(document)
            }
        }
        return result
    }
}

extension AudioDocument {
    var exportDisplayTitle: String {
        let trimmed = original.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fileName : trimmed
    }
}
