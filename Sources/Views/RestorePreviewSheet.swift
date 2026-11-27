import SwiftUI

struct RestorePreviewSheet: View {
    let backup: BackupRecord
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var preview: RestorePreview?
    @State private var document: AudioDocument?
    @State private var error: String?

    private var beforeLabel: String { L10n.text("Before restore · current file", "恢复前 · 当前文件") }
    private var afterLabel: String { L10n.text("After restore · original backup", "恢复后 · 原备份") }
    private var protection: some View {
        Text(L10n.text("MusTag verifies the backup and file again before restoring.",
                       "确认后将再次校验备份与本地文件，校验通过才会恢复。"))
            .font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        NavigationStack {
            List {
                if let error { notice(error, blocked: true) }
                if let preview, preview.state != .ready {
                    notice(preview.state.message, blocked: !preview.state.canRestore)
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(backup.originalURL.lastPathComponent).font(.headline)
                        Text(backup.createdAt, format: .dateTime.year().month().day().hour().minute().second())
                        Text(backup.kindDescription)
                        if let preview, preview.state.canRestore {
                            Text(L10n.text("\(preview.fields.count) tag changes", "\(preview.fields.count) 项标签变更")
                                 + " · " + (preview.coverChanged ? L10n.text("Cover changed", "封面有变更")
                                                               : L10n.text("Cover unchanged", "封面相同")))
                                .font(.subheadline.weight(.medium))
                        }
                    }
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if document?.hasChanges == true {
                    notice(L10n.text("Restoring also discards this file’s unsaved draft changes.",
                                     "恢复原文件也会丢弃此文件尚未保存的草稿修改。"), blocked: false)
                }
                if let preview {
                    comparison(preview)
                } else if error == nil {
                    ProgressView(L10n.text("Verifying files…", "正在校验文件…"))
                }
                if typeSize.isAccessibilitySize { protection }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    if !typeSize.isAccessibilitySize { protection }
                    Button(role: .destructive) {
                        guard preview?.state.canRestore == true, !model.isWorking else { return }
                        dismiss()
                        model.restore(backup)
                    } label: {
                        Text(L10n.text("Confirm restore", "确认恢复原文件"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(preview?.state.canRestore != true || model.isWorking)
                    .accessibilityIdentifier("confirmRestoreButton")
                }
                .padding().background(.bar)
            }
            .navigationTitle(L10n.text("Restore preview", "恢复预览"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel", "取消")) { dismiss() }
                }
            }
            .task {
                do {
                    document = await BackupDocuments.document(for: backup, in: model.documents)
                    try Task.checkCancellation()
                    let result = try await model.previewRestore(backup)
                    try Task.checkCancellation()
                    preview = result
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func notice(_ text: String, blocked: Bool) -> some View {
        Label(text, systemImage: blocked ? "exclamationmark.shield.fill" : "info.circle")
            .foregroundStyle(blocked ? Color.red : Color.primary)
            .font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func comparison(_ preview: RestorePreview) -> some View {
        if preview.hasTagComparison && !preview.state.canRestore {
            Text(L10n.text("The current file has diverged. These tags show the recorded save, from written values back to original values.",
                           "当前文件已偏离。以下仅展示保存时记录的标签，从当时写入值对比至原值。"))
                .font(.callout)
        }
        if !preview.fields.isEmpty {
            Section {
                ForEach(preview.fields) { diff in
                    TagFieldDiffRow(diff: diff) { EmptyView() }
                }
            } header: {
                if preview.state.canRestore {
                    Text(L10n.text("Before restore (current file) → After restore (original backup)",
                                   "恢复前（当前文件）→ 恢复后（原备份）"))
                } else {
                    Text(L10n.text("Recorded values → Original values", "当时写入值 → 原值"))
                }
            }
        }
        if preview.coverChanged {
            Section(L10n.text("Cover comparison", "封面对比")) {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                layout {
                    cover(preview.currentCover, label: beforeLabel, id: "restoreCurrentCover")
                    cover(preview.restoredCover, label: afterLabel, id: "restoreOriginalCover")
                }
            }
        }
        if preview.onlyByteChanges {
            notice(L10n.text("The eight tags and main cover match. Restoring returns the underlying metadata to its exact pre-save bytes, including other frames, images and padding.",
                             "八项标签和主封面均相同。恢复会将其他标签帧、附加图片、填充等底层元数据精确还原到保存前的原始字节。"), blocked: false)
        }
        if preview.state.canRestore, document?.originalShazamAttribution != backup.originalShazamAttribution {
            Section(L10n.text("Shazam recognition record", "Shazam 识别记录")) {
                attribution(document?.originalShazamAttribution, label: beforeLabel, id: "restoreCurrentShazam")
                attribution(backup.originalShazamAttribution, label: afterLabel, id: "restoreOriginalShazam")
            }
        }
    }

    @ViewBuilder private func attribution(_ value: ShazamAttribution?, label: String, id: String) -> some View {
        if let value {
            ShazamAttributionView(attribution: value, context: label, linkIdentifier: id, compact: true)
        } else {
            Text(label + " · " + L10n.text("No record", "无识别记录")).font(.subheadline)
        }
    }

    private func cover(_ artwork: AudioArtwork?, label: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption.weight(.medium))
            if let artwork {
                ArtworkPreviewButton(memoryArtwork: artwork, size: 92, label: label)
                    .accessibilityIdentifier(id)
            } else {
                Label(L10n.text("No cover", "无封面"), systemImage: "photo")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
