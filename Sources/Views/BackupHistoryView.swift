import SwiftUI

struct BackupHistoryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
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
                        Label(L10n.text("No matching saves", "没有匹配的保存记录"), systemImage: "magnifyingglass")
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
                                       description: Text(L10n.text("MusTag keeps the original tags and covers on this device before each save.", "每次保存前，MusTag 都会在本机保留原标签和封面。")))
            } else if snapshot == nil { ProgressView() }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: L10n.text("File, folder or tags", "文件名、目录或标签"))
        .scrollDismissesKeyboard(.interactively)
        .task(id: scenePhase) {
            if scenePhase == .active { await model.refreshMissingBackupAudio() }
        }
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

private struct BackupHistoryRow: View, Equatable {
    let backup: BackupRecord
    let missing: Bool
    let isWorking: Bool
    let restore: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.backup == rhs.backup && lhs.missing == rhs.missing && lhs.isWorking == rhs.isWorking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(backup.originalURL.lastPathComponent).font(.body.weight(.medium))
            if let name = backup.renamedFilename {
                Text("→ " + name).font(.subheadline)
                    .accessibilityLabel(L10n.text("Saved as ", "保存后文件名为") + name)
                    .accessibilityIdentifier("backupWrittenName_\(backup.id)")
            }
            Text(backup.createdAt, format: .dateTime.year().month().day().hour().minute())
                .font(.caption).foregroundStyle(.secondary)
            if missing {
                Label(L10n.text("Local audio file is missing", "本地音频文件缺失"), systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("backupAudioMissing_\(backup.id)")
            }
            if backup.restored {
                Label(L10n.text("Restored", "已恢复"), systemImage: "checkmark")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Button(L10n.text("Restore original", "恢复原文件"), action: restore)
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                    .disabled(isWorking || missing)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 3)
    }
}
