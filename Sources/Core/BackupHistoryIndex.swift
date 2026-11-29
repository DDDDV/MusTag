import Foundation

enum BackupStatusFilter: String, CaseIterable {
    case all, pending, restored

    var title: String {
        switch self {
        case .all: L10n.text("All", "全部")
        case .pending: L10n.text("Pending", "待恢复")
        case .restored: L10n.text("Restored", "已恢复")
        }
    }
}

// Lexical keys only. Resolving symlinks or consulting file attributes here would turn
// a legacy journal lookup into filesystem work on every library refresh.
private func pathKey(_ path: String) -> String {
    var components: [Substring] = []
    for component in path.split(separator: "/") {
        switch component {
        case ".": continue
        case "..": if !components.isEmpty { components.removeLast() }
        default: components.append(component)
        }
    }
    return components.joined(separator: "/")
}

struct BackupDocuments {
    private let documents: [AudioDocument]
    private var byID: [UUID: Int] = [:]
    private var byPath: [String: Int] = [:]
    private var byRelativePath: [String: Int] = [:]

    init(_ documents: [AudioDocument]) {
        self.documents = documents
        for (index, doc) in documents.enumerated() {
            byID[doc.id] = index
            byPath[pathKey(doc.url.path)] = index
            if let path = doc.libraryRelativePath { byRelativePath[pathKey(path)] = index }
        }
    }

    static func document(for record: BackupRecord, in documents: [AudioDocument]) async -> AudioDocument? {
        if let match = documents.first(where: { $0.id == record.documentID }) { return match }
        return Self(documents).document(for: record)
    }

    func document(for record: BackupRecord) -> AudioDocument? {
        let index = byID[record.documentID] ?? record.writtenPath.flatMap { byRelativePath[pathKey($0)] }
            ?? byPath[pathKey(record.originalURL.path)]
        return index.map { documents[$0] }
    }
}

private func folded(_ value: String) -> String {
    value.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive],
                  locale: Locale(identifier: "en_US_POSIX"))
}

struct BackupHistorySnapshot: Sendable {
    final class Row: Identifiable, Sendable {
        let record: BackupRecord
        let text: String
        var id: UUID { record.id }

        init(_ record: BackupRecord, text: String) {
            self.record = record
            self.text = text
        }
    }

    let id = UUID()
    let rows: [Row]
    let restoredCount: Int
    fileprivate let awaitingPinyin: [Int]

    func count(_ filter: BackupStatusFilter) -> Int {
        switch filter {
        case .all: rows.count
        case .pending: rows.count - restoredCount
        case .restored: restoredCount
        }
    }

    // Nonisolated async work runs on the cooperative executor, independently of enrichment.
    func matches(query: String, filter: BackupStatusFilter) async throws -> [Row] {
        let terms = folded(query).split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty && filter == .all { return rows }
        var result: [Row] = []
        for (index, row) in rows.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            if filter == .pending && row.record.restored || filter == .restored && !row.record.restored { continue }
            if terms.allSatisfy({ row.text.range(of: $0, options: .literal) != nil }) { result.append(row) }
        }
        return result
    }
}

actor BackupHistoryIndex {
    private struct Content: Equatable {
        let url: URL
        let relativePath: String?
        let writtenPath: String?
        let before: AudioTags?
        let after: AudioTags?
    }

    private struct Cached {
        let content: Content
        var text: String
        var hanFields: [String]
    }

    private var cache: [UUID: Cached] = [:]

    func basic(records: [BackupRecord], documents: [AudioDocument]) throws -> BackupHistorySnapshot {
        var library: BackupDocuments?
        var retained: Set<UUID> = []
        var rows: [BackupHistorySnapshot.Row] = []
        var pending: [Int] = []
        var restored = 0
        for record in records.sorted(by: { $0.createdAt > $1.createdAt }) {
            try Task.checkCancellation()
            var doc: AudioDocument?
            if record.originalTags == nil && record.writtenTags == nil {
                if library == nil { library = BackupDocuments(documents) }
                doc = library?.document(for: record)
            }
            let content = Content(url: record.originalURL, relativePath: record.libraryRelativePath ?? doc?.libraryRelativePath,
                                  writtenPath: record.writtenLibraryRelativePath,
                                  before: record.originalTags ?? doc?.original, after: record.writtenTags ?? doc?.draft)
            let entry: Cached
            if let existing = cache[record.id], existing.content == content {
                entry = existing
            } else {
                var fields = [content.url.lastPathComponent, content.relativePath ?? content.url.path]
                if let path = content.writtenPath {
                    let filename = (path as NSString).lastPathComponent
                    fields += [path, filename, content.url.path,
                               content.url.deletingLastPathComponent().appendingPathComponent(filename, isDirectory: false).path]
                }
                for tags in [content.before, content.after].compactMap({ $0 }) {
                    fields += TagField.allCases.map { $0.value(in: tags) }
                }
                let unique = Set(fields.filter { !$0.isEmpty })
                entry = Cached(content: content, text: folded(unique.joined(separator: "\n")),
                               hanFields: unique.filter(Self.containsHan))
                cache[record.id] = entry
            }
            retained.insert(record.id)
            if record.restored { restored += 1 }
            if !entry.hanFields.isEmpty { pending.append(rows.count) }
            rows.append(.init(record, text: entry.text))
        }
        if cache.count != retained.count { cache = cache.filter { retained.contains($0.key) } }
        return BackupHistorySnapshot(rows: rows, restoredCount: restored, awaitingPinyin: pending)
    }

    func enriched(_ basic: BackupHistorySnapshot) throws -> BackupHistorySnapshot? {
        guard !basic.awaitingPinyin.isEmpty else { return nil }
        var rows = basic.rows
        var transliterations: [String: String] = [:]
        for index in basic.awaitingPinyin {
            try Task.checkCancellation()
            let row = rows[index]
            guard var entry = cache[row.id] else { continue }
            for field in entry.hanFields {
                let pinyin: String
                if let cached = transliterations[field] {
                    pinyin = cached
                } else {
                    let latin = folded(field.applyingTransform(.mandarinToLatin, reverse: false) ?? field)
                    let words = latin.split { !$0.isLetter && !$0.isNumber }
                    pinyin = words.joined() + "\n" + String(words.compactMap(\.first))
                    transliterations[field] = pinyin
                }
                entry.text += "\n" + pinyin
            }
            entry.hanFields.removeAll()
            cache[row.id] = entry
            rows[index] = .init(row.record, text: entry.text)
        }
        return BackupHistorySnapshot(rows: rows, restoredCount: basic.restoredCount, awaitingPinyin: [])
    }

    private static func containsHan(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            switch $0.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: true
            default: false
            }
        }
    }
}
