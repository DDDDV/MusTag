import Foundation

enum ActiveTaskPhase: Equatable, Sendable {
    case scanning, downloading, verifying, importing, identifying, readingMatch, downloadingCover, fetchingLyrics
    case saving, restoring, checking, deleting

    var title: String {
        switch self {
        case .scanning: L10n.text("Scanning folders…", "正在扫描文件夹…")
        case .downloading: L10n.text("Downloading", "正在下载")
        case .verifying: L10n.text("Verifying and saving", "正在校验保存")
        case .importing: L10n.text("Importing into library…", "正在导入资料库…")
        case .identifying: L10n.text("Identifying", "正在识别")
        case .readingMatch: L10n.text("Loading match", "正在读取匹配结果")
        case .downloadingCover: L10n.text("Downloading cover", "正在下载封面")
        case .fetchingLyrics: L10n.text("Fetching lyrics", "正在获取歌词")
        case .saving: L10n.text("Saving", "正在保存")
        case .restoring: L10n.text("Restoring", "正在恢复")
        case .checking: L10n.text("Checking local files…", "正在检查本地文件…")
        case .deleting: L10n.text("Deleting local files", "正在删除本地文件")
        }
    }

    var fileLabel: String {
        switch self {
        case .scanning: L10n.text("Scanning", "扫描中")
        case .downloading: L10n.text("Downloading", "下载中")
        case .verifying: L10n.text("Verifying and saving", "校验保存中")
        case .importing: L10n.text("Importing", "导入中")
        case .identifying: L10n.text("Identifying", "识别中")
        case .readingMatch: L10n.text("Reading match", "读取匹配")
        case .downloadingCover: L10n.text("Downloading cover", "下载封面")
        case .fetchingLyrics: L10n.text("Fetching lyrics", "获取歌词")
        case .saving: L10n.text("Saving tags", "保存标签")
        case .restoring: L10n.text("Restoring", "恢复中")
        case .checking: L10n.text("Checking", "检查中")
        case .deleting: L10n.text("Deleting", "删除中")
        }
    }
}

struct ActiveTaskItem: Identifiable, Equatable, Sendable {
    let id: String
    let fileName: String
    var phase: ActiveTaskPhase
}

struct ActiveTaskBannerState: Equatable {
    enum Status: Equatable {
        case working(ActiveTaskPhase), ready(Int), saved(Int), failed, cancelled, noAudio
    }
    enum StopAction { case download, operation, deletionCheck }

    let status: Status
    var completed = 0
    var total = 0
    var receivedBytes: Int64?
    var expectedBytes: Int64?
    var items: [ActiveTaskItem] = []
    var failures: [String] = []
    var stopAction: StopAction?
    var savedFileName: String? = nil

    @MainActor
    static func current(model: AppModel, downloads: ConnectionDownloads) -> Self? {
        if downloads.isRunning {
            let phase: ActiveTaskPhase
            if downloads.isScanning { phase = .scanning }
            else if downloads.verifyingCount > 0 && downloads.downloadingCount == 0 { phase = .verifying }
            else { phase = .downloading }
            return Self(status: .working(phase), completed: downloads.completed, total: downloads.total,
                        receivedBytes: downloads.isScanning ? nil : downloads.receivedBytes,
                        expectedBytes: downloads.expectedBytes, items: downloads.activeTaskItems + model.activeTaskItems,
                        failures: downloads.failures, stopAction: .download)
        }

        let batch = downloads.completedBatch
        if let phase = model.taskPhase ?? (model.isImportingLocalFiles ? .importing : nil) {
            let items = model.activeTaskItems
            let displayedPhase = phase == .identifying && items.count == 1 ? items[0].phase : phase
            let useDownloadCounts = phase == .importing && batch != nil && batch?.id == model.activeImportBatchID
            return Self(status: .working(displayedPhase),
                        completed: useDownloadCounts ? downloads.completed : model.completedCount,
                        total: useDownloadCounts ? downloads.total : (model.operation == nil ? 0 : model.totalCount),
                        receivedBytes: useDownloadCounts ? downloads.receivedBytes : nil,
                        expectedBytes: useDownloadCounts ? downloads.expectedBytes : nil,
                        items: items, failures: useDownloadCounts ? downloads.failures : [],
                        stopAction: phase == .checking ? .deletionCheck : (model.canCancelOperation ? .operation : nil))
        }
        if let summary = model.saveSummary {
            let saved = model.exportableSavedDocuments
            if !saved.isEmpty {
                return Self(
                    status: .saved(saved.count),
                    completed: saved.count,
                    total: max(summary.totalCount, saved.count),
                    failures: summary.failures,
                    savedFileName: saved.count == 1 ? saved[0].exportDisplayTitle : nil
                )
            }
        }
        guard let batch, downloads.summary != nil else { return nil }
        let status: Status
        switch batch.outcome {
        case .completed: status = .ready(batch.savedCount)
        case .failed: status = .failed
        case .cancelled: status = .cancelled
        case .noSupportedAudio: status = .noAudio
        }
        let hasTransfer = downloads.receivedBytes > 0 || (downloads.expectedBytes ?? 0) > 0
        return Self(status: status, completed: downloads.completed, total: downloads.total,
                    receivedBytes: hasTransfer ? downloads.receivedBytes : nil, expectedBytes: downloads.expectedBytes,
                    failures: downloads.failures)
    }

    var heading: String {
        switch status {
        case .working(let phase): phase.title
        case .ready(let count): L10n.text(count == 1 ? "1 file ready" : "\(count) files ready", "\(count) 个文件已就绪")
        case .saved(let count): L10n.text(count == 1 ? "Saved 1 track" : "Saved \(count) tracks", "已保存 \(count) 首")
        case .failed: L10n.text("Download finished · \(failures.count) failed", "下载完成 · \(failures.count) 项失败")
        case .cancelled: L10n.text("Cancelled", "已取消")
        case .noAudio: L10n.text("No supported audio found", "未找到支持的音频文件")
        }
    }

    var countText: String? { total > 0 ? "\(completed)/\(total)" : nil }

    var title: String {
        switch status {
        case .working(.downloading), .working(.verifying), .working(.identifying),
             .working(.fetchingLyrics), .working(.saving), .working(.deleting):
            if let countText { return heading + " · " + countText }
        default: break
        }
        return heading
    }

    var bytesText: String? {
        guard let receivedBytes else { return nil }
        func bytes(_ count: Int64) -> String {
            ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
        }
        if let expectedBytes, expectedBytes > 0 { return "\(bytes(receivedBytes)) / \(bytes(expectedBytes))" }
        return L10n.text("Received \(bytes(receivedBytes))", "已接收 \(bytes(receivedBytes))")
    }

    var subtitle: String? {
        switch status {
        case .working(.downloading):
            let parallel = items.filter { $0.phase == .downloading || $0.phase == .verifying }.count
            let concurrency = parallel > 0 ? L10n.text("\(parallel) active", "\(parallel) 个并行") : nil
            return [bytesText, concurrency].compactMap { $0 }.joined(separator: " · ")
        case .working(let phase):
            let active = items.filter { $0.phase == phase || phase == .identifying || phase == .fetchingLyrics }
            guard let first = active.first else { return nil }
            return active.count == 1 ? first.fileName :
                L10n.text("\(first.fileName) and \(active.count - 1) more", "\(first.fileName) 等 \(active.count) 个文件")
        case .ready: return L10n.text("Imported into library", "已导入资料库")
        case .saved(let count):
            if count == 1, let savedFileName, !savedFileName.isEmpty {
                return savedFileName
            }
            if !failures.isEmpty {
                return L10n.text("\(failures.count) failed · tap for details", "\(failures.count) 项失败 · 轻点查看")
            }
            return L10n.text("Ready to share", "可立即分享")
        case .failed: return L10n.text("Tap to see failure details", "轻点查看失败原因")
        case .cancelled: return failures.isEmpty ? L10n.text("Completed files were kept", "已保留已完成的文件")
            : L10n.text("Tap to see failure details", "轻点查看失败原因")
        case .noAudio: return nil
        }
    }

    // A finished transfer can still be waiting for on-disk verification.
    var progress: Double? {
        switch status {
        case .working(.scanning), .working(.verifying), .working(.importing), .working(.checking): return nil
        case .working(.downloading):
            if let receivedBytes, receivedBytes > 0, let expectedBytes, expectedBytes > 0 {
                return min(1, Double(receivedBytes) / Double(expectedBytes))
            }
        case .working: break
        default: return nil
        }
        return completed > 0 && total > 0 ? min(1, Double(completed) / Double(total)) : nil
    }

    var detailProgress: Double? {
        guard isFinished else { return progress }
        return total > 0 ? min(1, Double(completed) / Double(total)) : nil
    }

    var canEdit: Bool {
        if case .ready(let count) = status { return count > 0 }
        return false
    }

    var canShareSaved: Bool {
        if case .saved(let count) = status { return count > 0 }
        return false
    }

    var isSingleSaved: Bool {
        if case .saved(1) = status { return true }
        return false
    }

    var savedCount: Int {
        if case .saved(let count) = status { return count }
        return 0
    }

    var isFinished: Bool {
        if case .working = status { return false }
        return true
    }
}
