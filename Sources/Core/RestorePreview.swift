import Foundation

enum RestoreState {
    case ready, alreadyOriginal, newerSave, externallyChanged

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
        case .externallyChanged:
            L10n.text("The file changed outside MusTag. Restoration has stopped to protect it.",
                      "文件已被其他 App 或外部更改，恢复已停止以保护文件。")
        }
    }
}

struct RestorePreview: Sendable {
    let state: RestoreState
    let fields: [TagFieldDiff]
    let currentCover: AudioArtwork?
    let restoredCover: AudioArtwork?
    let coverChanged: Bool
    let hasTagComparison: Bool
    var onlyByteChanges: Bool { state == .ready && fields.isEmpty && !coverChanged }

    init(state: RestoreState, before: AudioTags?, after: AudioTags?,
         currentCover: AudioArtwork? = nil, restoredCover: AudioArtwork? = nil) {
        self.state = state
        hasTagComparison = before != nil && after != nil
        fields = if let before, let after { TagFieldDiff.changes(from: before, to: after) } else { [] }
        coverChanged = currentCover != restoredCover
        self.currentCover = coverChanged ? currentCover : nil
        self.restoredCover = coverChanged ? restoredCover : nil
    }
}
