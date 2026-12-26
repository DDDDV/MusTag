import SwiftUI

struct RestorePreviewSheet: View {
    let backup: BackupRecord
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var preview: RestorePreview?
    @State private var document: AudioDocument?
    @State private var error: String?

    private var beforeLabel: String { L10n.text("Current file", "当前文件") }
    private var afterLabel: String { L10n.text("Before saving", "保存前") }
    private var protection: some View {
        Text(L10n.text("MusTag checks the local file and save record again before restoring.",
                       "确认后会再次校验本地文件和保存记录，校验通过才会恢复。"))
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
                    VStack(alignment: .leading, spacing: 4) {
                        Text(backup.originalURL.lastPathComponent)
                            .font(.headline)
                        Text(backup.createdAt, format: .dateTime.year().month().day().hour().minute().second())
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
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
            .listStyle(.plain)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                PreviewActionBar {
                    if !typeSize.isAccessibilitySize { protection }
                } actionButton: {
                    Button(role: .destructive) {
                        guard preview?.state.canRestore == true, !model.isWorking else { return }
                        if model.restore(backup) { dismiss() }
                    } label: {
                        Text(pro.isPro ? L10n.text("Confirm restore", "确认恢复原文件")
                                       : L10n.text("Restore from backup · Pro", "从备份恢复 · Pro"))
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(preview?.state.canRestore != true || model.isWorking)
                    .accessibilityIdentifier("confirmRestoreButton")
                }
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
        .tint(.primary)
        .proOffers(for: [.restore])
    }

    private func notice(_ text: String, blocked: Bool) -> some View {
        Text(text)
            .font(.callout.weight(blocked ? .semibold : .regular))
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func comparison(_ preview: RestorePreview) -> some View {
        if preview.hasTagComparison && !preview.state.canRestore {
            Text(L10n.text("The current file has diverged. These tags show the recorded save, from written values back to original values.",
                           "当前文件已偏离。以下仅展示保存时记录的标签，从当时写入值对比至原值。"))
                .font(.callout)
        }
        if let change = preview.filename {
            TagFieldDiffRow(filename: change) { EmptyView() }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(FilenameDiff.label + " · " + change.before + " → " + change.after)
                .accessibilityIdentifier("restoreFilenameDiff")
        }
        if !preview.fields.isEmpty {
            comparisonHeading(preview.state.canRestore ? beforeLabel + " → " + afterLabel
                              : L10n.text("Recorded values → Original values", "当时写入值 → 原值"))
            ForEach(preview.fields) { diff in
                TagFieldDiffRow(diff: diff) { EmptyView() }
            }
        }
        if preview.coverChanged {
            comparisonHeading(L10n.text("Cover comparison", "封面对比"))
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
            layout {
                ComparisonCover(memoryArtwork: preview.currentCover, label: beforeLabel, identifier: "restoreCurrentCover")
                ComparisonCover(memoryArtwork: preview.restoredCover, label: afterLabel, identifier: "restoreOriginalCover")
            }
        }
        if preview.lyricsChanged {
            comparisonHeading(L10n.text("Lyrics comparison", "歌词对比"))
            LyricsDiffCard(
                currentLyrics: preview.currentLyrics,
                restoredLyrics: preview.restoredLyrics,
                recordedBefore: preview.recordedBeforeLyrics,
                recordedAfter: preview.recordedAfterLyrics,
                beforeLabel: preview.state.canRestore ? beforeLabel : L10n.text("Recorded lyrics", "当时写入歌词"),
                afterLabel: afterLabel
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("restoreLyricsDiff")
        }
        if preview.onlyByteChanges {
            notice(L10n.text("The eight tags, main cover and lyrics match. Restoring returns the underlying metadata to its exact pre-save bytes, including other frames, images and padding.",
                             "八项标签、主封面和歌词均相同。恢复会将其他标签帧、附加图片、填充等底层元数据精确还原到保存前的原始字节。"), blocked: false)
        }
        if preview.state.canRestore, document?.originalShazamAttribution != backup.originalShazamAttribution {
            comparisonHeading(L10n.text("Shazam recognition record", "Shazam 识别记录"))
            attribution(document?.originalShazamAttribution, label: beforeLabel, id: "restoreCurrentShazam")
            attribution(backup.originalShazamAttribution, label: afterLabel, id: "restoreOriginalShazam")
        }
    }

    private func comparisonHeading(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
            .listRowSeparator(.hidden)
    }

    @ViewBuilder private func attribution(_ value: ShazamAttribution?, label: String, id: String) -> some View {
        if let value {
            ShazamAttributionView(attribution: value, context: label, linkIdentifier: id)
        } else {
            Text(label + " · " + L10n.text("No record", "无识别记录")).font(.subheadline)
        }
    }

}
