import Foundation

enum RestoreState {
    case ready, alreadyOriginal, newerSave, externallyChanged, destinationOccupied

    var canRestore: Bool { self == .ready || self == .alreadyOriginal }

    var message: String {
        switch self {
        case .ready: L10n.text("Ready to restore.", "可以恢复原文件。")
        case .alreadyOriginal:
            L10n.text("This file already matches its pre-save state. Confirm to mark this change as undone.",
                      "当前文件已与保存前一致。确认后会将这条记录标记为已恢复。")
        case .newerSave:
            L10n.text("Undo newer saves first, starting with the most recent.",
                      "存在更新的未撤销修改，请从最近一次保存开始倒序撤销。")
        case .destinationOccupied:
            L10n.text("Another item is using the original filename. Move it or rename it before undoing this save.",
                      "原文件名已被其他项目占用。请先移走该项目或为其改名，再撤销此次保存。")
        case .externallyChanged:
            L10n.text("The file changed outside MusTag. Restoration has stopped to protect it.",
                      "文件已被其他 App 或外部更改，恢复已停止以保护文件。")
        }
    }
}

struct FilenameDiff: Equatable, Sendable {
    let before: String
    let after: String
    static var label: String { L10n.text("Filename", "文件名") }
}

struct RestorePreview: Sendable {
    let state: RestoreState
    let fields: [TagFieldDiff]
    let currentCover: AudioArtwork?
    let restoredCover: AudioArtwork?
    let coverChanged: Bool
    let currentLyrics: AudioLyrics?
    let restoredLyrics: AudioLyrics?
    let recordedBeforeLyrics: LyricsReference?
    let recordedAfterLyrics: LyricsReference?
    let lyricsChanged: Bool
    let hasTagComparison: Bool
    let filename: FilenameDiff?
    var onlyByteChanges: Bool {
        state == .ready && fields.isEmpty && !coverChanged && !lyricsChanged && filename == nil
    }

    init(state: RestoreState, before: AudioTags?, after: AudioTags?,
         currentCover: AudioArtwork? = nil, restoredCover: AudioArtwork? = nil,
         currentLyrics: AudioLyrics? = nil, restoredLyrics: AudioLyrics? = nil,
         recordedBeforeLyrics: LyricsReference? = nil, recordedAfterLyrics: LyricsReference? = nil,
         filename: FilenameDiff? = nil) {
        self.filename = filename
        self.state = state
        hasTagComparison = before != nil && after != nil
        fields = if let before, let after { TagFieldDiff.changes(from: before, to: after) } else { [] }
        coverChanged = currentCover != restoredCover
        self.currentCover = coverChanged ? currentCover : nil
        self.restoredCover = coverChanged ? restoredCover : nil
        let liveLyricsChanged = currentLyrics != restoredLyrics
        let recordedLyricsChanged = recordedBeforeLyrics != recordedAfterLyrics
        lyricsChanged = state.canRestore ? liveLyricsChanged : recordedLyricsChanged
        self.currentLyrics = liveLyricsChanged ? currentLyrics : nil
        self.restoredLyrics = liveLyricsChanged ? restoredLyrics : nil
        self.recordedBeforeLyrics = recordedLyricsChanged ? recordedBeforeLyrics : nil
        self.recordedAfterLyrics = recordedLyricsChanged ? recordedAfterLyrics : nil
    }
}
