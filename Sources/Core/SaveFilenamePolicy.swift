import Foundation

enum SaveFilenamePolicy: String, CaseIterable, Codable, Sendable {
    case keepOriginal, title, artistTitle, trackTitle

    static var settingLabel: String { L10n.text("Rename on save", "保存时重命名文件") }

    var label: String {
        switch self {
        case .keepOriginal: L10n.text("Keep original filename", "保留原文件名")
        case .title: L10n.text("Title", "歌名")
        case .artistTitle: L10n.text("Artist - Title", "艺术家 - 歌名")
        case .trackTitle: L10n.text("Track number - Title", "曲序 - 歌名")
        }
    }

    func stem(for tags: AudioTags) -> String? {
        guard self != .keepOriginal else { return nil }
        let title = Self.clean(tags.title)
        guard !title.isEmpty else { return nil }
        switch self {
        case .artistTitle:
            let artist = Self.clean(tags.artist)
            return artist.isEmpty ? title : artist + " - " + title
        case .trackTitle:
            let track = tags.trackNumber.components(separatedBy: "/")[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if track.wholeMatch(of: #/[0-9]+/#) != nil, let number = Int(track), number > 0 {
                return (number < 10 ? "0" : "") + String(number) + " - " + title
            }
        default: break
        }
        return title
    }

    private static let separators = CharacterSet(charactersIn: "/\\:*?\"<>|")
        .union(.whitespacesAndNewlines).union(.controlCharacters.subtracting(.init(charactersIn: "\u{200C}\u{200D}")))
    fileprivate static let edges = CharacterSet(charactersIn: ". ")

    private static func clean(_ text: String) -> String {
        text.components(separatedBy: separators).filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: edges)
    }
}

/// Only title-changing drafts participate. The view and store use the same input.
struct FilenameRenameInput: Equatable, Sendable {
    let id: UUID
    let url: URL
    let tags: AudioTags

    init?(_ document: AudioDocument) {
        guard document.hasChanges, document.original.title != document.draft.title,
              !document.draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        id = document.id
        url = document.url
        tags = document.draft
    }
}

struct PlannedFilename: Equatable, Sendable {
    let name: String
    let number: Int

    static func build(stem: String, ext: String, number: Int) -> Self? {
        let ending = (number == 1 ? "" : " (\(number))") + (ext.isEmpty ? "" : "." + ext)
        var remaining = 255 - ending.utf8.count
        var prefix = ""
        for character in stem {
            let size = character.utf8.count
            guard size <= remaining else { break }
            prefix.append(character)
            remaining -= size
        }
        prefix = prefix.trimmingCharacters(in: SaveFilenamePolicy.edges)
        return prefix.isEmpty ? nil : Self(name: prefix + ending, number: number)
    }
}

/// A directory listing includes hidden items, links and folders. Remove only the
/// source entry itself, even on volumes where two case variants can coexist.
struct FilenameDirectory {
    private var counts: [String: Int] = [:]
    private let caseSensitive: Bool

    init(names: [String], caseSensitive: Bool) {
        self.caseSensitive = caseSensitive
        for name in names { counts[key(name), default: 0] += 1 }
    }

    private func key(_ name: String) -> String {
        caseSensitive ? name : name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    mutating func plan(source: URL, stem: String, preferredNumber: Int = 1) -> PlannedFilename? {
        let original = source.lastPathComponent
        let originalKey = key(original)
        var number = preferredNumber
        while let candidate = PlannedFilename.build(stem: stem, ext: source.pathExtension, number: number) {
            let target = key(candidate.name)
            if counts[target, default: 0] <= (target == originalKey ? 1 : 0) {
                guard candidate.name != original else { return nil }
                counts[originalKey, default: 0] -= 1
                counts[target, default: 0] += 1
                return candidate
            }
            number += 1
        }
        return nil
    }
}
