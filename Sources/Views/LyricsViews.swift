import SwiftUI

/// Subtle inline lyrics indicator for library rows, shown only when lyrics exist or changed.
struct LyricsStatusBadge: View {
    let document: AudioDocument

    var body: some View {
        if let lyrics = document.draftLyrics {
            Label {
                Text(document.hasLyricsChanges
                     ? (lyrics.kind == .synced
                        ? L10n.text("Synced lyrics · unsaved", "同步歌词 · 未保存")
                        : L10n.text("Plain lyrics · unsaved", "纯文本歌词 · 未保存"))
                     : lyrics.kind.label)
            } icon: {
                Image(systemName: lyrics.kind == .synced ? "text.quote" : "doc.plaintext")
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(document.hasLyricsChanges ? Color.indigo : .secondary)
            .accessibilityIdentifier("lyricsBadge_\(document.fileName)")
        } else if document.hasLyricsChanges {
            Label(L10n.text("Lyrics removed · unsaved", "已清空歌词 · 未保存"), systemImage: "text.badge.minus")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.indigo)
                .accessibilityIdentifier("lyricsBadge_\(document.fileName)")
        }
    }
}

/// Full-screen / sheet editor for viewing, editing, or clearing a track's draft lyrics.
struct LyricsEditorSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let documentID: UUID
    let initialReference: LyricsReference?

    @State private var text = ""
    @State private var isLoading = true
    @State private var initialLoadFailed = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var parsedDraft: AudioLyrics? {
        AudioLyrics(text: text)
    }

    private var exceedsLimit: Bool {
        text.utf8.count > AudioLyrics.maximumByteCount
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    statusChip
                    Spacer()
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button(role: .destructive) {
                            text = ""
                        } label: {
                            Text(L10n.text("Clear", "清空"))
                                .font(.subheadline)
                        }
                        .accessibilityIdentifier("lyricsEditorClearButton")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemBackground))

                Divider()

                if isLoading {
                    ProgressView(L10n.text("Loading lyrics…", "正在加载歌词…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if initialLoadFailed {
                    Button(L10n.text("Retry", "重试")) { Task { await loadInitial() } }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TextEditor(text: $text)
                        .font(.system(.callout, design: .monospaced))
                        .padding(12)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("lyricsTextEditor")
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                } else if exceedsLimit {
                    Text(L10n.text("Lyrics exceed the 512 KB size limit.", "歌词内容超过 512 KB 限制。"))
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }

                Divider()
                Text(L10n.text(
                    "Lines starting with [mm:ss.xx] are saved as synced lyrics (ID3v2 writes both SYLT and USLT; FLAC/OGG/OPUS/M4A/APE/WV embed LRC). Removing all timestamps converts to plain lyrics.",
                    "以 [mm:ss.xx] 开头的歌词将按同步歌词嵌入（ID3v2 双写 SYLT + USLT；FLAC/OGG/OPUS/M4A/APE/WV 嵌入 LRC）。移除全部时间轴后将按纯文本保存。"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemBackground))
            }
            .navigationTitle(L10n.text("Edit lyrics", "编辑歌词"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel", "取消")) { dismiss() }
                        .accessibilityIdentifier("lyricsEditorCancelButton")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done", "完成")) { commitEdit() }
                        .disabled(isLoading || initialLoadFailed || isSaving || exceedsLimit)
                        .accessibilityIdentifier("lyricsEditorDoneButton")
                }
            }
            .task {
                await loadInitial()
            }
        }
    }

    @ViewBuilder
    private var statusChip: some View {
        if let parsed = parsedDraft {
            Label(parsed.summaryLabel, systemImage: parsed.kind == .synced ? "text.quote" : "doc.plaintext")
                .font(.caption.weight(.medium))
                .foregroundStyle(parsed.kind == .synced ? .indigo : .secondary)
                .accessibilityIdentifier("lyricsEditorStatus")
        } else {
            Label(L10n.text("No lyrics", "无歌词"), systemImage: "text.badge.minus")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("lyricsEditorStatus")
        }
    }

    private func loadInitial() async {
        isLoading = true
        initialLoadFailed = false
        errorMessage = nil
        defer { isLoading = false }
        guard let initialReference else {
            text = ""
            return
        }
        do {
            text = try await model.lyricsContent(initialReference).text
        } catch {
            initialLoadFailed = true
            errorMessage = error.localizedDescription
        }
    }

    private func commitEdit() {
        guard !isLoading, !initialLoadFailed, !isSaving, !exceedsLimit else { return }
        isSaving = true
        let trimmedEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let nextLyrics = trimmedEmpty ? nil : AudioLyrics(text: text)
        Task {
            do {
                try await model.updateDraftLyrics(nextLyrics, for: documentID)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}

/// Manual LRCLIB search sheet allowing users to adjust query parameters, preview full lyrics,
/// and apply a chosen version into the track's draft.
struct LyricsSearchSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let documentID: UUID
    let trackDuration: Double
    let preloadedCandidates: [LRCLIBRecord]

    @State private var trackName: String
    @State private var artistName: String
    @State private var albumName: String
    @State private var keyword = ""
    @State private var results: [LRCLIBRecord]
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var errorMessage: String?
    @State private var previewingRecord: LRCLIBRecord?
    @State private var isApplying = false

    init(documentID: UUID, initialTitle: String, initialArtist: String,
         initialAlbum: String, trackDuration: Double, preloadedCandidates: [LRCLIBRecord] = []) {
        self.documentID = documentID
        self.trackDuration = trackDuration
        self.preloadedCandidates = preloadedCandidates
        _trackName = State(initialValue: initialTitle)
        _artistName = State(initialValue: initialArtist)
        _albumName = State(initialValue: initialAlbum)
        _results = State(initialValue: preloadedCandidates)
        _hasSearched = State(initialValue: !preloadedCandidates.isEmpty)
    }

    private var canSearch: Bool {
        !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !trackName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !artistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField(L10n.text("Title", "歌名"), text: $trackName)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("lrclibSearchTitleField")
                    TextField(L10n.text("Artist", "艺术家"), text: $artistName)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("lrclibSearchArtistField")
                    TextField(L10n.text("Album (optional)", "专辑（可选）"), text: $albumName)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("lrclibSearchAlbumField")
                    TextField(L10n.text("Or free-text keyword", "或直接输入综合关键词"), text: $keyword)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("lrclibSearchKeywordField")
                    Button {
                        Task { await runSearch() }
                    } label: {
                        HStack {
                            Label(L10n.text("Search LRCLIB", "搜索 LRCLIB"), systemImage: "magnifyingglass")
                            Spacer()
                            if isSearching { ProgressView() }
                        }
                    }
                    .disabled(!canSearch || isSearching)
                    .accessibilityIdentifier("lrclibSearchSubmitButton")
                } footer: {
                    Text(L10n.text(
                        "Local audio duration: \(formatDuration(trackDuration)). Matches closer to this duration align better with synced timestamps.",
                        "本地音频时长：\(formatDuration(trackDuration))。选择时长更接近的版本可保证同步时间轴更准确。"
                    ))
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                }

                if !results.isEmpty {
                    Section {
                        ForEach(results) { record in
                            candidateRow(record)
                        }
                    } header: {
                        Text(L10n.text("LRCLIB results · \(results.count)", "LRCLIB 结果 · \(results.count)"))
                    }
                } else if hasSearched && !isSearching && errorMessage == nil {
                    Section {
                        ContentUnavailableView(
                            L10n.text("No lyrics found", "未找到歌词"),
                            systemImage: "text.magnifyingglass",
                            description: Text(L10n.text(
                                "Try simplifying the title, removing edition tags, or searching with a keyword.",
                                "可尝试简化歌名、去掉版本后缀，或改用综合关键词搜索。"
                            ))
                        )
                    }
                }
            }
            .navigationTitle(L10n.text("Search lyrics", "搜索歌词"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Close", "关闭")) { dismiss() }
                        .accessibilityIdentifier("lrclibSearchCloseButton")
                }
            }
            .task {
                if results.isEmpty && canSearch {
                    await runSearch()
                }
            }
            .sheet(item: $previewingRecord) { record in
                LRCLIBCandidatePreviewSheet(record: record, trackDuration: trackDuration) { chosen in
                    applyLyrics(chosen)
                }
            }
        }
    }

    private func candidateRow(_ record: LRCLIBRecord) -> some View {
        let lyrics = record.bestAvailableLyrics
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.trackName.isEmpty ? L10n.text("Untitled", "未命名") : record.trackName)
                        .font(.body.weight(.medium))
                    Text(record.artistName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let album = record.albumName, !album.isEmpty {
                        Text(album)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                typeBadge(for: record)
            }

            if let duration = record.duration, duration > 0 {
                Text(durationSummary(duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let lyrics {
                Text(lyrics.previewText(maxLines: 3))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(.top, 2)
                HStack(spacing: 14) {
                    Button(L10n.text("Preview", "预览全文")) {
                        previewingRecord = record
                    }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("lrclibPreview_\(record.id)")

                    Button(L10n.text("Use in draft", "填入草稿")) {
                        applyLyrics(lyrics)
                    }
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.borderless)
                    .disabled(isApplying)
                    .accessibilityIdentifier("lrclibApply_\(record.id)")
                }
                .padding(.top, 2)
            } else if record.instrumental {
                Text(L10n.text("Marked as instrumental on LRCLIB (no lyrics).", "LRCLIB 标记为纯音乐（无歌词）。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lrclibCandidate_\(record.id)")
    }

    @ViewBuilder
    private func typeBadge(for record: LRCLIBRecord) -> some View {
        let (label, color): (String, Color) = {
            if record.instrumental {
                return (L10n.text("Instrumental", "纯音乐"), .orange)
            } else if record.parsedSyncedLyrics != nil {
                return (L10n.text("Synced", "同步"), .indigo)
            } else if record.parsedPlainLyrics != nil {
                return (L10n.text("Plain", "纯文本"), .secondary)
            } else {
                return (L10n.text("Empty", "无内容"), .secondary)
            }
        }()
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }

    private func durationSummary(_ candidateDuration: Double) -> String {
        let base = formatDuration(candidateDuration)
        guard trackDuration > 0 else { return base }
        let delta = Int((candidateDuration - trackDuration).rounded())
        if delta == 0 {
            return base + " · " + L10n.text("exact length", "时长一致")
        }
        let sign = delta > 0 ? "+" : ""
        return base + " · \(sign)\(delta)s"
    }

    private func runSearch() async {
        guard canSearch else { return }
        isSearching = true
        errorMessage = nil
        defer {
            isSearching = false
            hasSearched = true
        }
        do {
            let found = try await model.searchLyrics(
                keyword: keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : keyword,
                trackName: trackName,
                artistName: artistName,
                albumName: albumName
            )
            try Task.checkCancellation()
            results = sortSearchResults(found)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func sortSearchResults(_ items: [LRCLIBRecord]) -> [LRCLIBRecord] {
        items.sorted { lhs, rhs in
            let lRank = lhs.parsedSyncedLyrics != nil ? 0 : (lhs.parsedPlainLyrics != nil ? 1 : 2)
            let rRank = rhs.parsedSyncedLyrics != nil ? 0 : (rhs.parsedPlainLyrics != nil ? 1 : 2)
            if lRank != rRank { return lRank < rRank }
            if trackDuration > 0, let ld = lhs.duration, let rd = rhs.duration {
                let lDiff = abs(ld - trackDuration)
                let rDiff = abs(rd - trackDuration)
                if abs(lDiff - rDiff) > 0.5 { return lDiff < rDiff }
            }
            return lhs.id < rhs.id
        }
    }

    private func applyLyrics(_ lyrics: AudioLyrics) {
        guard !isApplying else { return }
        isApplying = true
        Task {
            do {
                try await model.updateDraftLyrics(lyrics, for: documentID)
                previewingRecord = nil
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isApplying = false
            }
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct LRCLIBCandidatePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let record: LRCLIBRecord
    let trackDuration: Double
    let onApply: (AudioLyrics) -> Void

    @State private var showsPlain = false

    private var hasBoth: Bool {
        record.parsedSyncedLyrics != nil && record.parsedPlainLyrics != nil
    }

    private var activeLyrics: AudioLyrics? {
        if showsPlain {
            return record.parsedPlainLyrics ?? record.parsedSyncedLyrics
        }
        return record.parsedSyncedLyrics ?? record.parsedPlainLyrics
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if hasBoth {
                    Picker(L10n.text("Version", "版本"), selection: $showsPlain) {
                        Text(L10n.text("Synced (LRC)", "同步歌词 (LRC)")).tag(false)
                        Text(L10n.text("Plain text", "纯文本")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    Divider()
                }
                ScrollView {
                    if let activeLyrics {
                        Text(activeLyrics.text)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                }
            }
            .navigationTitle(record.trackName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Close", "关闭")) { dismiss() }
                }
                if let activeLyrics {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.text("Use in draft", "填入草稿")) {
                            onApply(activeLyrics)
                            dismiss()
                        }
                        .accessibilityIdentifier("lrclibPreviewApplyButton")
                    }
                }
            }
        }
    }
}

/// Compact, expandable lyrics diff card shared by ReviewSheet and RestorePreviewSheet.
struct LyricsDiffCard<Accessory: View>: View {
    @EnvironmentObject private var model: AppModel
    @State private var showsComparison = false

    let label: String
    let changeSummary: String
    let beforeSummary: String
    let afterSummary: String
    let beforeReference: LyricsReference?
    let afterReference: LyricsReference?
    let beforeContent: AudioLyrics?
    let afterContent: AudioLyrics?
    let beforeLabel: String
    let afterLabel: String
    @ViewBuilder var accessory: () -> Accessory

    init(diff: LyricsDiff, @ViewBuilder accessory: @escaping () -> Accessory) {
        self.label = L10n.text("Lyrics", "歌词")
        self.changeSummary = diff.changeLabel
        self.beforeSummary = diff.before?.summaryLabel ?? L10n.text("Empty", "无歌词")
        self.afterSummary = diff.after?.summaryLabel ?? L10n.text("Empty", "无歌词")
        self.beforeReference = diff.before
        self.afterReference = diff.after
        self.beforeContent = nil
        self.afterContent = nil
        self.beforeLabel = L10n.text("Original lyrics", "原歌词")
        self.afterLabel = L10n.text("After saving", "保存后")
        self.accessory = accessory
    }

    init(currentLyrics: AudioLyrics?, restoredLyrics: AudioLyrics?,
         recordedBefore: LyricsReference? = nil, recordedAfter: LyricsReference? = nil,
         beforeLabel: String, afterLabel: String) where Accessory == EmptyView {
        self.label = L10n.text("Lyrics", "歌词")
        let beforeText = currentLyrics?.summaryLabel ?? recordedBefore?.summaryLabel ?? L10n.text("Empty", "无歌词")
        let afterText = restoredLyrics?.summaryLabel ?? recordedAfter?.summaryLabel ?? L10n.text("Empty", "无歌词")
        self.changeSummary = L10n.text("Restore lyrics", "恢复歌词")
        self.beforeSummary = beforeText
        self.afterSummary = afterText
        self.beforeReference = nil
        self.afterReference = nil
        self.beforeContent = currentLyrics
        self.afterContent = restoredLyrics
        self.beforeLabel = beforeLabel
        self.afterLabel = afterLabel
        self.accessory = { EmptyView() }
    }

    private var canInspectFullText: Bool {
        beforeReference != nil || afterReference != nil || beforeContent != nil || afterContent != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(changeSummary)
                        .font(.subheadline.weight(.medium))
                    Text("\(beforeSummary) → \(afterSummary)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if canInspectFullText {
                        Button(L10n.text("Compare lyrics", "查看歌词对比")) {
                            showsComparison = true
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("compareLyricsButton")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                accessory()
            }
        }
        .sheet(isPresented: $showsComparison) {
            LyricsComparisonSheet(
                beforeLabel: beforeLabel,
                afterLabel: afterLabel,
                beforeReference: beforeReference,
                afterReference: afterReference,
                beforeContent: beforeContent,
                afterContent: afterContent
            )
        }
    }
}

private struct LyricsComparisonSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let beforeLabel: String
    let afterLabel: String
    let beforeReference: LyricsReference?
    let afterReference: LyricsReference?
    let beforeContent: AudioLyrics?
    let afterContent: AudioLyrics?

    @State private var loadedBefore: AudioLyrics?
    @State private var loadedAfter: AudioLyrics?
    @State private var isLoading = true
    @State private var selectedTab = 1

    private var displayedBefore: AudioLyrics? { beforeContent ?? loadedBefore }
    private var displayedAfter: AudioLyrics? { afterContent ?? loadedAfter }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(L10n.text("Version", "版本"), selection: $selectedTab) {
                    Text(beforeLabel).tag(0)
                    Text(afterLabel).tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                Divider()
                if isLoading {
                    ProgressView(L10n.text("Loading lyrics…", "正在加载歌词…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let current = selectedTab == 0 ? displayedBefore : displayedAfter
                    ScrollView {
                        if let current {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(current.summaryLabel)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Text(current.text)
                                    .font(.system(.callout, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(16)
                        } else {
                            ContentUnavailableView(
                                L10n.text("No lyrics", "无歌词"),
                                systemImage: "text.badge.minus"
                            )
                            .padding(.top, 40)
                        }
                    }
                }
            }
            .navigationTitle(L10n.text("Lyrics comparison", "歌词对比"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done", "完成")) { dismiss() }
                        .accessibilityIdentifier("lyricsComparisonDoneButton")
                }
            }
            .task {
                defer { isLoading = false }
                if beforeContent == nil, let ref = beforeReference {
                    loadedBefore = try? await model.lyricsContent(ref)
                }
                if afterContent == nil, let ref = afterReference {
                    loadedAfter = try? await model.lyricsContent(ref)
                }
                if displayedAfter == nil && displayedBefore != nil {
                    selectedTab = 0
                }
            }
        }
    }
}
