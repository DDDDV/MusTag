import SwiftUI

struct BackupHistoryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var filter = BackupStatusFilter.all
    @State private var restoring: BackupRecord?
    @State private var matches: [BackupHistorySnapshot.Row] = []
    @State private var completed: Request?

    private struct Request: Equatable {
        let snapshotID: UUID?
        let filter: BackupStatusFilter
        let query: String
    }

    var body: some View {
        let snapshot = model.backupHistory
        let request = Request(snapshotID: snapshot?.id, filter: filter, query: query)
        let showAll = query.isEmpty && filter == .all
        let rows = showAll ? snapshot?.rows ?? [] : matches
        List {
            if let snapshot, !snapshot.rows.isEmpty {
                statusFilter(snapshot)
                ForEach(rows) { row in
                    BackupHistoryRow(backup: row.record, missing: model.missingBackupAudioIDs.contains(row.id),
                                     isWorking: model.isWorking) { restoring = row.record }
                        .equatable()
                }
                if rows.isEmpty && completed == request {
                    ContentUnavailableView {
                        Label(L10n.text("No matching backups", "没有匹配的备份"), systemImage: "magnifyingglass")
                    } actions: {
                        Button(L10n.text("Reset search and filter", "重置搜索和筛选")) { query = ""; filter = .all }
                            .accessibilityIdentifier("resetBackupSearch")
                    }
                }
            }
        }
        .overlay {
            if snapshot?.rows.isEmpty == true {
                ContentUnavailableView(L10n.text("No saved changes yet", "尚无已保存的修改"), systemImage: "clock.arrow.circlepath",
                                       description: Text(L10n.text("Original tags and covers are backed up before each save.", "每次保存前会自动备份原标签和封面。")))
            } else if snapshot == nil { ProgressView() }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: L10n.text("File, folder or tags", "文件名、目录或标签"))
        .scrollDismissesKeyboard(.interactively)
        .task(id: request) {
            guard let snapshot, !showAll else { return }
            guard let result = try? await snapshot.matches(query: query, filter: filter), !Task.isCancelled else { return }
            matches = result
            completed = request
        }
        .navigationTitle(L10n.text("Undo changes", "撤销修改"))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { if model.isWorking { OperationFooter() } }
        .sheet(item: $restoring) { backup in RestorePreviewSheet(backup: backup) }
    }

    private func statusFilter(_ snapshot: BackupHistorySnapshot) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                ForEach(BackupStatusFilter.allCases, id: \.self) { status in
                    Button { filter = status } label: {
                        Text("\(status.title) \(snapshot.count(status))")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(status == filter ? Color.indigo.opacity(0.15) : .clear, in: Capsule())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityAddTraits(status == filter ? .isSelected : [])
                }
            }
            .fixedSize()
            Picker(L10n.text("Status", "状态"), selection: $filter) {
                ForEach(BackupStatusFilter.allCases, id: \.self) { status in
                    Text("\(status.title) \(snapshot.count(status))").tag(status)
                }
            }
            .pickerStyle(.menu)
        }
    }
}

extension BackupRecord {
    var kindDescription: String {
        backupHash == nil ? L10n.text("Full-file backup · older version", "完整文件备份 · 旧版")
            : L10n.text("Metadata backup · tags and covers", "元数据包 · 标签和封面")
    }
}

private struct BackupHistoryRow: View, Equatable {
    let backup: BackupRecord
    let missing: Bool
    let isWorking: Bool
    let restore: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.backup == rhs.backup && lhs.missing == rhs.missing && lhs.isWorking == rhs.isWorking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(backup.originalURL.lastPathComponent).font(.body.weight(.medium))
            Text(backup.createdAt, format: .dateTime.year().month().day().hour().minute())
                .font(.caption).foregroundStyle(.secondary)
            Text(backup.kindDescription).font(.caption).foregroundStyle(.secondary)
            if missing {
                Label(L10n.text("Local audio is missing · restore unavailable", "本地音频已删除或缺失 · 无法恢复"), systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("backupAudioMissing_\(backup.id)")
            }
            let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                if backup.restored {
                    Label(L10n.text("Restored", "已恢复"), systemImage: "checkmark").foregroundStyle(.secondary)
                } else {
                    Button(L10n.text("Restore original", "恢复原文件"), action: restore).disabled(isWorking)
                }
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                ShareLink(item: backup.backupURL, preview: SharePreview(backup.originalURL.lastPathComponent)) {
                    Label(L10n.text("Export backup", "导出备份"), systemImage: "square.and.arrow.up")
                }
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 3)
    }
}
