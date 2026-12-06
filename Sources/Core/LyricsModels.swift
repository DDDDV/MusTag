import CryptoKit
import Foundation

enum LyricsKind: String, Codable, Hashable, Sendable {
    case synced
    case plain

    var label: String {
        switch self {
        case .synced: L10n.text("Synced lyrics", "同步歌词")
        case .plain: L10n.text("Plain lyrics", "纯文本歌词")
        }
    }

    var shortLabel: String {
        switch self {
        case .synced: L10n.text("Synced", "同步")
        case .plain: L10n.text("Plain", "纯文本")
        }
    }
}

struct LyricsLine: Equatable, Hashable, Sendable {
    let timeMilliseconds: UInt32
    let text: String
}

/// Normalized embedded lyrics content. Synced vs plain is derived strictly from the text itself
/// so manual edits that add or remove timestamps always stay consistent with container encoding.
struct AudioLyrics: Codable, Equatable, Hashable, Sendable {
    static let maximumByteCount = 512 * 1024

    let text: String
    let kind: LyricsKind

    init?(text raw: String) {
        let normalized = LRCParser.normalize(raw)
        guard !normalized.isEmpty, normalized.utf8.count <= Self.maximumByteCount else { return nil }
        self.text = normalized
        self.kind = LRCParser.containsSyncedLines(normalized) ? .synced : .plain
    }

    init?(syncedLines: [LyricsLine]) {
        guard !syncedLines.isEmpty else { return nil }
        let formatted = LRCParser.formatLRC(from: syncedLines)
        self.init(text: formatted)
    }

    var syncedLines: [LyricsLine] {
        kind == .synced ? LRCParser.parseSyncedLines(text) : []
    }

    var lineCount: Int {
        LRCParser.lineCount(in: text)
    }

    var plainText: String {
        kind == .synced ? LRCParser.plainText(from: text) : text
    }

    var previewLines: [String] {
        let source = kind == .synced ? plainText : text
        return source
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    func previewText(maxLines: Int = 4) -> String {
        let lines = previewLines
        if !lines.isEmpty {
            return lines.prefix(maxLines).joined(separator: "\n")
        }
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .prefix(maxLines)
            .map(String.init)
            .joined(separator: "\n")
    }

    var summaryLabel: String {
        L10n.text("\(kind.label) · \(lineCount) \(lineCount == 1 ? "line" : "lines")",
                  "\(kind.label) · \(lineCount) 行")
    }

    private enum CodingKeys: String, CodingKey { case text, kind }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decode(String.self, forKey: .text)
        guard let parsed = AudioLyrics(text: raw) else {
            throw DecodingError.dataCorruptedError(forKey: .text, in: container,
                                                   debugDescription: "Invalid lyrics text")
        }
        self = parsed
    }
}

/// Content-addressed handle for stored lyrics, mirroring `ArtworkReference` so `documents.json`
/// stays compact even for large libraries with embedded lyrics.
struct LyricsReference: Codable, Hashable, Sendable {
    let digest: String
    let kind: LyricsKind
    let lineCount: Int
    let byteCount: Int

    init(_ lyrics: AudioLyrics) {
        let data = Data(lyrics.text.utf8)
        digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        kind = lyrics.kind
        lineCount = lyrics.lineCount
        byteCount = data.count
    }

    var summaryLabel: String {
        L10n.text("\(kind.label) · \(lineCount) \(lineCount == 1 ? "line" : "lines")",
                  "\(kind.label) · \(lineCount) 行")
    }

    private enum CodingKeys: String, CodingKey { case digest, kind, lineCount, byteCount }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        digest = try fields.decode(String.self, forKey: .digest)
        kind = try fields.decode(LyricsKind.self, forKey: .kind)
        lineCount = try fields.decode(Int.self, forKey: .lineCount)
        byteCount = try fields.decode(Int.self, forKey: .byteCount)
        guard SHA256.isDigest(digest), byteCount > 0, byteCount <= AudioLyrics.maximumByteCount, lineCount >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .digest, in: fields,
                                                   debugDescription: "Invalid lyrics reference")
        }
    }
}

enum LyricsDiffKind: Equatable, Sendable {
    case added
    case upgradedToSynced
    case modified
    case cleared
}

struct LyricsDiff: Equatable, Sendable {
    let before: LyricsReference?
    let after: LyricsReference?
    let kind: LyricsDiffKind

    init?(before: LyricsReference?, after: LyricsReference?) {
        guard before != after else { return nil }
        self.before = before
        self.after = after
        switch (before, after) {
        case (.none, .some):
            kind = .added
        case (.some, .none):
            kind = .cleared
        case (.some(let old), .some(let new)):
            kind = (old.kind == .plain && new.kind == .synced) ? .upgradedToSynced : .modified
        case (.none, .none):
            return nil
        }
    }

    var changeLabel: String {
        switch kind {
        case .added: L10n.text("Add lyrics", "新增歌词")
        case .upgradedToSynced: L10n.text("Upgrade to synced lyrics", "升级为同步歌词")
        case .modified: L10n.text("Replace lyrics", "替换歌词")
        case .cleared: L10n.text("Remove lyrics", "移除歌词")
        }
    }

    var isOverwrite: Bool {
        before != nil
    }
}

enum LRCParser {
    // Matches leading timestamp tokens such as [00:12.34], [01:02.345], [0:05:10], or [02:30].
    private static let leadingTimestampRegex = try! NSRegularExpression(
        pattern: #"^\[(\d{1,3}):([0-5]\d)(?:[.:](\d{1,3}))?\]"#
    )
    // Matches enhanced word-level timestamps like <00:12.34> so SYLT gets clean line text.
    private static let inlineWordTagRegex = try! NSRegularExpression(
        pattern: #"<(\d{1,3}):([0-5]\d)(?:[.:](\d{1,3}))?>"#
    )
    // Standard LRC metadata header lines like [ar:Artist], [ti:Title], [offset:+100].
    private static let metadataHeaderRegex = try! NSRegularExpression(
        pattern: #"^\[[a-zA-Z]{2,12}:[^\]]*\]$"#
    )
    // Standard LRC global millisecond timing offset header (positive = earlier, negative = later).
    private static let offsetHeaderRegex = try! NSRegularExpression(
        pattern: #"^\[offset:\s*([+-]?\d+)\s*\]$"#,
        options: [.caseInsensitive]
    )

    static func normalize(_ raw: String) -> String {
        let unified = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let trimmed = unified.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        // Trim only leading/trailing empty lines while keeping intentional indentation inside lines.
        var lines = unified.components(separatedBy: "\n")
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    static func lineCount(in text: String) -> Int {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .count
    }

    static func containsSyncedLines(_ text: String) -> Bool {
        !parseSyncedLines(text).isEmpty
    }

    /// Parses LRC text into ordered millisecond entries suitable for ID3v2 SYLT.
    /// Multi-timestamp lines are expanded, `[offset:±ms]` headers are applied,
    /// redundant empty entries sharing a timestamp with non-empty lyrics are dropped,
    /// and equal timestamps retain their original order.
    static func parseSyncedLines(_ text: String) -> [LyricsLine] {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return [] }
        let rawLines = normalized.components(separatedBy: "\n")
        var offsetMilliseconds: Int64 = 0
        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            if let match = offsetHeaderRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
               match.numberOfRanges >= 2,
               let parsed = Int64(ns.substring(with: match.range(at: 1))) {
                offsetMilliseconds = parsed
            }
        }
        var indexed: [(order: Int, line: LyricsLine)] = []
        var order = 0
        for rawLine in rawLines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            var cursor = line
            var timestamps: [UInt32] = []
            while true {
                let ns = cursor as NSString
                let range = NSRange(location: 0, length: ns.length)
                guard let match = leadingTimestampRegex.firstMatch(in: cursor, range: range) else { break }
                if let ms = milliseconds(from: match, in: ns) {
                    timestamps.append(applyingOffset(offsetMilliseconds, to: ms))
                }
                cursor = ns.substring(from: match.range.length)
            }
            guard !timestamps.isEmpty else { continue }
            let cleaned = stripInlineWordTags(cursor).trimmingCharacters(in: .whitespaces)
            for ms in timestamps {
                indexed.append((order, LyricsLine(timeMilliseconds: ms, text: cleaned)))
                order += 1
            }
        }
        indexed.sort { lhs, rhs in
            if lhs.line.timeMilliseconds != rhs.line.timeMilliseconds {
                return lhs.line.timeMilliseconds < rhs.line.timeMilliseconds
            }
            return lhs.order < rhs.order
        }
        let nonEmptyTimestamps = Set(indexed.lazy.filter { !$0.line.text.isEmpty }.map(\.line.timeMilliseconds))
        var result: [LyricsLine] = []
        result.reserveCapacity(indexed.count)
        for item in indexed {
            let line = item.line
            if line.text.isEmpty {
                if nonEmptyTimestamps.contains(line.timeMilliseconds) { continue }
                if let previous = result.last, previous.text.isEmpty,
                   previous.timeMilliseconds == line.timeMilliseconds { continue }
            }
            result.append(line)
        }
        return result
    }

    /// Reconstructs logical lyric lines from raw ID3v2 SYLT entries.
    /// Supports both spec-compliant `$0A`-delimited line/syllable streams and legacy newline-free line entries.
    static func linesFromSYLT(_ entries: [LyricsLine]) -> [LyricsLine] {
        guard !entries.isEmpty else { return [] }
        let hasNewline = entries.contains { $0.text.contains("\n") || $0.text.contains("\r") }
        guard hasNewline else { return entries }

        var result: [LyricsLine] = []
        var currentTime: UInt32?
        var currentText = ""

        func flush() {
            guard let time = currentTime else { return }
            result.append(LyricsLine(timeMilliseconds: time, text: currentText.trimmingCharacters(in: .whitespaces)))
            currentTime = nil
            currentText = ""
        }

        for entry in entries {
            let normalized = entry.text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            if normalized.isEmpty {
                if currentTime == nil {
                    currentTime = entry.timeMilliseconds
                }
                continue
            }
            if normalized == "\n" {
                let hadOpenLine = currentTime != nil
                flush()
                if hadOpenLine || !result.isEmpty {
                    result.append(LyricsLine(timeMilliseconds: entry.timeMilliseconds, text: ""))
                }
                continue
            }
            let parts = normalized.components(separatedBy: "\n")
            for (index, part) in parts.enumerated() {
                if index > 0 {
                    flush()
                }
                guard !part.isEmpty else { continue }
                if currentTime == nil {
                    currentTime = entry.timeMilliseconds
                }
                currentText += part
            }
        }
        flush()
        return result
    }

    /// Formats ID3v2 SYLT millisecond entries back into standard LRC text.
    static func formatLRC(from lines: [LyricsLine]) -> String {
        guard !lines.isEmpty else { return "" }
        let ordered = lines.enumerated().sorted { lhs, rhs in
            if lhs.element.timeMilliseconds != rhs.element.timeMilliseconds {
                return lhs.element.timeMilliseconds < rhs.element.timeMilliseconds
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
        return ordered.map { entry in
            let totalSeconds = entry.timeMilliseconds / 1000
            let minutes = totalSeconds / 60
            let seconds = totalSeconds % 60
            let remainder = entry.timeMilliseconds % 1000
            let stamp: String
            if remainder % 10 == 0 {
                stamp = String(format: "[%02u:%02u.%02u]", minutes, seconds, remainder / 10)
            } else {
                stamp = String(format: "[%02u:%02u.%03u]", minutes, seconds, remainder)
            }
            let text = entry.text.replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? stamp : "\(stamp) \(text)"
        }.joined(separator: "\n")
    }

    /// Strips LRC timestamps and metadata header tags for readable previews or text normalization.
    static func plainText(from lrc: String) -> String {
        let normalized = normalize(lrc)
        guard !normalized.isEmpty else { return "" }
        var output: [String] = []
        for rawLine in normalized.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                output.append("")
                continue
            }
            let nsFull = trimmed as NSString
            if metadataHeaderRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: nsFull.length)) != nil,
               leadingTimestampRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: nsFull.length)) == nil {
                continue
            }
            var cursor = trimmed
            var hadTimestamp = false
            while true {
                let ns = cursor as NSString
                guard let match = leadingTimestampRegex.firstMatch(in: cursor, range: NSRange(location: 0, length: ns.length)) else { break }
                hadTimestamp = true
                cursor = ns.substring(from: match.range.length)
            }
            let text = stripInlineWordTags(cursor).trimmingCharacters(in: .whitespaces)
            if hadTimestamp && text.isEmpty { continue }
            output.append(text)
        }
        return normalize(output.joined(separator: "\n"))
    }

    static func normalizedComparisonText(_ lyrics: AudioLyrics) -> String {
        let source = lyrics.kind == .synced ? lyrics.text : lyrics.plainText
        return source
            .precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    private static func stripInlineWordTags(_ text: String) -> String {
        let ns = text as NSString
        return inlineWordTagRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: ""
        )
    }

    private static func applyingOffset(_ offsetMilliseconds: Int64, to timeMilliseconds: UInt32) -> UInt32 {
        guard offsetMilliseconds != 0 else { return timeMilliseconds }
        let raw = Int64(timeMilliseconds)
        // LRC [offset:+N] shifts lyrics earlier by N ms; [offset:-N] delays lyrics by N ms.
        let (adjusted, overflow) = raw.subtractingReportingOverflow(offsetMilliseconds)
        if overflow {
            return offsetMilliseconds > 0 ? 0 : UInt32.max
        }
        if adjusted <= 0 { return 0 }
        if adjusted >= Int64(UInt32.max) { return UInt32.max }
        return UInt32(adjusted)
    }

    private static func milliseconds(from match: NSTextCheckingResult, in text: NSString) -> UInt32? {
        guard match.numberOfRanges >= 3,
              let minutes = UInt64(text.substring(with: match.range(at: 1))),
              let seconds = UInt64(text.substring(with: match.range(at: 2))) else { return nil }
        var ms: UInt64 = 0
        if match.numberOfRanges >= 4, match.range(at: 3).location != NSNotFound {
            let frac = text.substring(with: match.range(at: 3))
            guard let raw = UInt64(frac) else { return nil }
            switch frac.count {
            case 1: ms = raw * 100
            case 2: ms = raw * 10
            case 3: ms = raw
            default: return nil
            }
        }
        let total = (minutes * 60 + seconds) * 1000 + ms
        guard total <= UInt64(UInt32.max) else { return nil }
        return UInt32(total)
    }
}
