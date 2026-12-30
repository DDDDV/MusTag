import SwiftUI

// MARK: - Precomputed Diff Models

enum ReviewFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case overwrites
    case artwork
    case lyrics
    case additionsOnly
    case excluded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return L10n.text("All", "全部")
        case .overwrites: return L10n.text("Overwrites", "覆盖原值")
        case .artwork: return L10n.text("Covers", "封面变更")
        case .lyrics: return L10n.text("Lyrics", "歌词变更")
        case .additionsOnly: return L10n.text("Fill empty", "仅补全")
        case .excluded: return L10n.text("Skipped", "已跳过")
        }
    }
}

struct ReviewItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let renameInput: FilenameRenameInput?
    let fileName: String
    let metadataPreview: String
    let displayTitle: String
    let fieldDiffs: [TagFieldDiff]
    let hasArtworkChange: Bool
    let originalArtwork: ArtworkReference?
    let draftArtwork: ArtworkReference?
    let draftArtworkSource: DraftArtworkSource?
    let lyricsDiff: LyricsDiff?
    let draftShazamAttribution: ShazamAttribution?
    let originalShazamAttribution: ShazamAttribution?
    let addedCount: Int
    let modifiedCount: Int
    let clearedCount: Int
    let searchIndex: String

    var hasLyricsChange: Bool { lyricsDiff != nil }

    var hasOverwrite: Bool {
        modifiedCount > 0 || clearedCount > 0 || (hasArtworkChange && originalArtwork != nil)
            || (lyricsDiff?.isOverwrite == true)
    }

    var isAdditionsOnly: Bool {
        !hasOverwrite && (addedCount > 0 || (hasArtworkChange && originalArtwork == nil) || lyricsDiff?.kind == .added)
    }

    var changeSummary: String {
        var parts: [String] = []
        if hasArtworkChange {
            if draftArtwork == nil {
                parts.append(L10n.text("Remove cover", "移除封面"))
            } else if originalArtwork == nil {
                parts.append(L10n.text("Add cover", "新增封面"))
            } else {
                parts.append(L10n.text("Replace cover", "替换封面"))
            }
        }
        if let lyricsDiff {
            parts.append(lyricsDiff.changeLabel)
        }
        let count = fieldDiffs.count
        guard count > 0 else { return parts.joined(separator: " · ") }
        let tags = L10n.text(count == 1 ? "1 tag" : "\(count) tags", "\(count) 项标签")
        if addedCount == count {
            if hasArtworkChange && originalArtwork == nil && lyricsDiff == nil {
                return parts.joined() + L10n.text(" and ", "及 ") + tags
            }
            parts.append(L10n.text("Add ", "补全 ") + tags)
        } else if clearedCount == count {
            parts.append(L10n.text("Clear ", "清除 ") + tags)
        } else {
            parts.append(L10n.text("Edit ", "修改 ") + tags)
        }
        return parts.joined(separator: " · ")
    }

    init?(document: AudioDocument) {
        let diffs = TagFieldDiff.changes(from: document.original, to: document.draft)
        var added = 0
        var modified = 0
        var cleared = 0
        for diff in diffs {
            switch diff.kind {
            case .added: added += 1
            case .modified: modified += 1
            case .cleared: cleared += 1
            }
        }

        let artworkChanged = document.hasArtworkChanges
        let lyricsDiff = LyricsDiff(before: document.originalLyrics, after: document.draftLyrics)

        guard !diffs.isEmpty || artworkChanged || lyricsDiff != nil else { return nil }

        let trimmedTitle = document.draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedTitle.isEmpty ? document.fileName : trimmedTitle
        let folder = document.url.deletingLastPathComponent().lastPathComponent
        let keyValues = [document.draft.artist, document.draft.album, document.draft.year]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if keyValues.isEmpty, let other = diffs.first(where: {
            $0.field != .title && !$0.after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            metadataPreview = other.field.label + " · " + other.after
        } else {
            metadataPreview = keyValues.joined(separator: " · ")
        }

        let searchComponents = [
            document.fileName,
            folder,
            document.original.title,
            document.draft.title,
            document.original.artist,
            document.draft.artist,
            document.original.album,
            document.draft.album
        ]
        let searchIndex = searchComponents
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .lowercased()

        self.renameInput = FilenameRenameInput(document)
        self.id = document.id
        self.fileName = document.fileName
        self.displayTitle = title
        self.fieldDiffs = diffs
        self.hasArtworkChange = artworkChanged
        self.originalArtwork = document.originalArtwork
        self.draftArtwork = document.draftArtwork
        self.draftArtworkSource = document.draftArtworkSource
        self.lyricsDiff = lyricsDiff
        self.draftShazamAttribution = document.draftShazamAttribution
        self.originalShazamAttribution = document.originalShazamAttribution
        self.addedCount = added
        self.modifiedCount = modified
        self.clearedCount = cleared
        self.searchIndex = searchIndex
    }
}

struct ReviewSummary: Equatable, Sendable {
    var fileCount = 0
    var totalFieldChanges = 0
    var addedFieldCount = 0
    var modifiedFieldCount = 0
    var clearedFieldCount = 0
    var artworkChangeCount = 0
    var lyricsChangeCount = 0
    var overwriteFileCount = 0
    var additionsOnlyFileCount = 0
}

struct ReviewSelectionSummary: Equatable, Sendable {
    var fileCount = 0
    var fieldChangeCount = 0
    var artworkChangeCount = 0
    var lyricsChangeCount = 0
}

struct ReviewSnapshot: Equatable, Sendable {
    let items: [ReviewItem]
    let summary: ReviewSummary

    init(documents: [AudioDocument], targetIDs: [UUID]) {
        let allowed = Set(targetIDs)
        var built: [ReviewItem] = []
        built.reserveCapacity(min(documents.count, allowed.count))
        var summary = ReviewSummary()

        for document in documents where allowed.contains(document.id) {
            guard let item = ReviewItem(document: document) else { continue }
            built.append(item)
            summary.fileCount += 1
            summary.totalFieldChanges += item.fieldDiffs.count
            summary.addedFieldCount += item.addedCount
            summary.modifiedFieldCount += item.modifiedCount
            summary.clearedFieldCount += item.clearedCount
            if item.hasArtworkChange { summary.artworkChangeCount += 1 }
            if item.hasLyricsChange { summary.lyricsChangeCount += 1 }
            if item.hasOverwrite { summary.overwriteFileCount += 1 }
            if item.isAdditionsOnly { summary.additionsOnlyFileCount += 1 }
        }

        self.items = built
        self.summary = summary
    }

    func filteredItems(filter: ReviewFilter, query: String, excludedIDs: Set<UUID>, filenames: [UUID: PlannedFilename] = [:]) -> [ReviewItem] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasQuery = !trimmedQuery.isEmpty
        return items.filter { item in
            switch filter {
            case .all: break
            case .overwrites: if !item.hasOverwrite { return false }
            case .artwork: if !item.hasArtworkChange { return false }
            case .lyrics: if !item.hasLyricsChange { return false }
            case .additionsOnly: if !item.isAdditionsOnly { return false }
            case .excluded: if !excludedIDs.contains(item.id) { return false }
            }
            if hasQuery {
                return item.searchIndex.contains(trimmedQuery) || filenames[item.id]?.name.lowercased().contains(trimmedQuery) == true
            }
            return true
        }
    }

    func count(for filter: ReviewFilter, excludedIDs: Set<UUID>) -> Int {
        switch filter {
        case .all: return summary.fileCount
        case .overwrites: return summary.overwriteFileCount
        case .artwork: return summary.artworkChangeCount
        case .lyrics: return summary.lyricsChangeCount
        case .additionsOnly: return summary.additionsOnlyFileCount
        case .excluded:
            guard !excludedIDs.isEmpty else { return 0 }
            return items.reduce(into: 0) { count, item in
                if excludedIDs.contains(item.id) { count += 1 }
            }
        }
    }

    func availableFilters(excludedIDs: Set<UUID>) -> [ReviewFilter] {
        ReviewFilter.allCases.filter { filter in
            let matches = count(for: filter, excludedIDs: excludedIDs)
            return filter == .all || (matches > 0 && matches < items.count)
        }
    }

    func selectionSummary(excludedIDs: Set<UUID>) -> ReviewSelectionSummary {
        if excludedIDs.isEmpty {
            return ReviewSelectionSummary(fileCount: summary.fileCount, fieldChangeCount: summary.totalFieldChanges,
                                          artworkChangeCount: summary.artworkChangeCount,
                                          lyricsChangeCount: summary.lyricsChangeCount)
        }
        var result = ReviewSelectionSummary()
        for item in items where !excludedIDs.contains(item.id) {
            result.fileCount += 1
            result.fieldChangeCount += item.fieldDiffs.count
            if item.hasArtworkChange { result.artworkChangeCount += 1 }
            if item.hasLyricsChange { result.lyricsChangeCount += 1 }
        }
        return result
    }

    func selectedIDs(excludedIDs: Set<UUID>) -> Set<UUID> {
        var ids = Set<UUID>()
        ids.reserveCapacity(items.count)
        for item in items where !excludedIDs.contains(item.id) {
            ids.insert(item.id)
        }
        return ids
    }
}

private struct BackupInformation: ViewModifier {
    @Binding var showsAlert: Bool
    @Binding var showsSheet: Bool

    private let title = L10n.text("Safe local save", "安全本地保存")
    private let message = L10n.text(
        "Changes are saved to the MusTag folder in Files. MusTag backs up tags and covers on this device before each save. Restoring a backup requires Pro. Remote and imported source files are never changed.",
        "修改仅保存到本机 MusTag 文件夹。每次保存前会自动备份原标签和封面，从备份恢复需解锁 Pro。远程文件和导入来源的文件不会被修改。"
    )

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showsSheet) {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                            Text(message).font(.body)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                    Divider()
                    Button(L10n.text("Done", "完成")) { showsSheet = false }
                        .buttonStyle(PreviewPrimaryButtonStyle())
                        .accessibilityIdentifier("reviewBackupDoneButton")
                        .padding()
                }
                .presentationDragIndicator(.visible)
            }
            .alert(title, isPresented: $showsAlert) {
                Button(L10n.text("Done", "完成"), role: .cancel) {}
            } message: {
                Text(message)
            }
    }
}

struct ReviewSheet: View {
    let documentIDs: [UUID]
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    private struct FilenameRequest: Equatable {
        let inputs: [FilenameRenameInput]
        let policy: SaveFilenamePolicy
    }
    @State private var overridePolicy: SaveFilenamePolicy?
    @State private var keptNames: Set<UUID> = []
    @State private var plannedNames: [UUID: PlannedFilename] = [:]
    @State private var plannedRequest: FilenameRequest?
    @State private var planningError: String?
    @State private var cachedSnapshot: ReviewSnapshot?
    @State private var excludedIDs: Set<UUID> = []
    @State private var expandedIDs: Set<UUID>
    @State private var activeFilter: ReviewFilter = .all
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var showsBackupAlert = false
    @State private var showsBackupSheet = false

    init(documentIDs: [UUID]) {
        self.documentIDs = documentIDs
        _expandedIDs = State(initialValue: documentIDs.count == 1 ? Set(documentIDs) : [])
    }

    private var isBatch: Bool { documentIDs.count > 1 }
    private var currentPolicy: SaveFilenamePolicy {
        pro.isPro ? (overridePolicy ?? model.saveFilenamePolicy) : .keepOriginal
    }

    var body: some View {
        let snapshot = cachedSnapshot ?? ReviewSnapshot(documents: model.documents, targetIDs: documentIDs)
        let policy = currentPolicy
        let inputs = policy == .keepOriginal ? [] : snapshot.items.compactMap { item in
            excludedIDs.contains(item.id) || keptNames.contains(item.id) ? nil : item.renameInput
        }
        let request = FilenameRequest(inputs: inputs, policy: policy)
        let ready = inputs.isEmpty || (plannedRequest == request && planningError == nil)
        let names = inputs.isEmpty || plannedRequest != request ? [:] : plannedNames
        let filters = snapshot.availableFilters(excludedIDs: excludedIDs)
        let filter = filters.contains(activeFilter) ? activeFilter : .all
        let items = snapshot.filteredItems(filter: filter, query: searchText, excludedIDs: excludedIDs, filenames: names)
        let selection = snapshot.selectionSummary(excludedIDs: excludedIDs)
        NavigationStack {
            Group {
                if snapshot.items.isEmpty {
                    ContentUnavailableView {
                        Text(L10n.text("No pending changes", "已无待保存的修改"))
                    } actions: {
                        Button(L10n.text("Done", "完成")) { dismiss() }
                    }
                } else {
                    let list = reviewList(items, filters: isBatch ? filters : [], filter: filter,
                                          policy: policy, filenames: names)
                    let controls = VStack(spacing: 0) {
                        if !searchFocused {
                            PreviewActionBar {
                                if !typeSize.isAccessibilitySize {
                                    filenameSummary(policy: policy, count: names.count)
                                }
                                if !ready {
                                    if plannedRequest == request, let planningError {
                                        Text(planningError)
                                    } else { ProgressView(L10n.text("Checking filenames…", "正在核对文件名…")) }
                                }
                                if isBatch {
                                    Text(selection.summary(total: snapshot.items.count))
                                        .accessibilityIdentifier("reviewSelectionSummary")
                                }
                                if !typeSize.isAccessibilitySize { backupAccess }
                            } actionButton: {
                                Button(selection.fileCount > 1 && !pro.isPro
                                       ? L10n.text("Batch save · Pro", "批量保存 · Pro")
                                       : L10n.text("Save changes", "保存修改")) {
                                    let ids = snapshot.selectedIDs(excludedIDs: excludedIDs)
                                    guard !ids.isEmpty, !model.isWorking else { return }
                                    if model.save(ids, policy: policy, keepNames: keptNames, confirmedNames: names) {
                                        dismiss()
                                    }
                                }
                                .disabled(selection.fileCount == 0 || model.isWorking || !ready)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("confirmSaveButton")
                            }
                        }
                        if isBatch { searchBar }
                    }
                    .background(Color(uiColor: .systemBackground))
                    if typeSize.isAccessibilitySize {
                        // Large controls can take up more than half the sheet. Keep
                        // the scroll gesture area entirely above the controls.
                        VStack(spacing: 0) {
                            list
                            controls
                        }
                    } else {
                        list.safeAreaInset(edge: .bottom, spacing: 0) { controls }
                    }
                }
            }
            .navigationTitle(L10n.text("Review changes", "预览修改"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel", "取消")) { dismiss() }
                }
                if !snapshot.items.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        optionsMenu(snapshot: snapshot, visibleItems: items)
                    }
                }
            }
            .modifier(BackupInformation(showsAlert: $showsBackupAlert, showsSheet: $showsBackupSheet))
            .onChange(of: filters) { _, filters in
                if !filters.contains(activeFilter) { activeFilter = .all }
            }
        }
        .task(id: request) {
            // Returning to an earlier selection still needs a fresh directory listing.
            plannedRequest = nil
            guard !inputs.isEmpty else { return }
            do {
                let result = try await model.plannedFilenames(inputs, policy: policy)
                try Task.checkCancellation()
                plannedNames = result
                planningError = nil
            } catch {
                guard !Task.isCancelled else { return }
                plannedNames = [:]
                planningError = error.localizedDescription
            }
            plannedRequest = request
        }
        .tint(.primary)
        .presentationDragIndicator(.visible)
        .libraryNotice()
        .proOffers(for: [.batchSave, .rename])
        .onAppear { model.isShowingReview = true }
        .onDisappear { model.isShowingReview = false }
        .onReceive(model.$documents) { documents in
            let snapshot = ReviewSnapshot(documents: documents, targetIDs: documentIDs)
            let retained = Set(snapshot.items.map(\.id))
            keptNames.formIntersection(snapshot.items.compactMap { $0.renameInput?.id })
            excludedIDs.formIntersection(retained)
            expandedIDs.formIntersection(retained)
            cachedSnapshot = snapshot
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(L10n.text("Search files", "搜索文件"), text: $searchText)
                    .focused($searchFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { searchFocused = false }
                    .accessibilityAddTraits(.isSearchField)
                    .accessibilityHint(L10n.text("Filename, title, artist or album", "文件名、曲名、艺术家或专辑"))
                    .accessibilityIdentifier("reviewSearchField")
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(L10n.text("Clear search", "清除搜索"))
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, searchText.isEmpty ? 14 : 0)
            .frame(minHeight: 44)
            .background(Color(uiColor: .secondarySystemFill), in: Capsule())
            .contentShape(Capsule())
            .onTapGesture { searchFocused = true }
            if searchFocused {
                Button(L10n.text("Done", "完成")) { searchFocused = false }
                    .frame(minHeight: 44)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func filenameSummary(policy: SaveFilenamePolicy, count: Int) -> some View {
        if policy != .keepOriginal || overridePolicy != nil {
            Text(L10n.text("This save", "本次保存") + " · " + policy.label + " · " +
                 L10n.text("\(count) to rename", "将重命名 \(count) 个文件"))
                .accessibilityIdentifier("reviewFilenameSummary")
        }
    }

    @ViewBuilder
    private var backupAccess: some View {
        if !pro.isPro {
            Text(L10n.text("Automatic backup is free. Restoring requires Pro.",
                           "自动备份免费，从备份恢复需解锁 Pro。"))
                .accessibilityIdentifier("reviewBackupAccess")
        }
    }

    private func reviewList(_ items: [ReviewItem], filters: [ReviewFilter], filter: ReviewFilter,
                            policy: SaveFilenamePolicy, filenames: [UUID: PlannedFilename]) -> some View {
        List {
            Text(typeSize.isAccessibilitySize
                 ? L10n.text("Check your rights before saving or sharing.", "保存或分享前，请确认有相应授权。")
                 : L10n.text("Check the edition and your rights to save and share the tags, cover and lyrics. Only your local copy will change.",
                             "请核对发行版本，确认有权保存和分享标签、封面及歌词。仅修改本机副本。"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .listRowSeparator(.hidden)
                .accessibilityIdentifier("reviewContentRights")
            if typeSize.isAccessibilitySize {
                Group {
                    filenameSummary(policy: policy, count: filenames.count)
                    backupAccess
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .listRowSeparator(.hidden)
            }
            if filters.count > 1 {
                Menu {
                    ForEach(filters) { option in
                        Button(option.title) { activeFilter = option }
                            .accessibilityAddTraits(option == filter ? .isSelected : [])
                            .accessibilityIdentifier("reviewFilter_\(option.rawValue)")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(filter.title)
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Filter", "筛选") + " · " + filter.title)
                .accessibilityIdentifier("reviewFilterMenu")
                .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 16))
                .listRowSeparator(.hidden)
            }
            if items.isEmpty {
                VStack(spacing: 8) {
                    Text(L10n.text("No matching files", "没有符合条件的文件")).font(.headline)
                    Button(L10n.text("Show all", "显示全部")) {
                        activeFilter = .all
                        searchText = ""
                        searchFocused = false
                    }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                }
                .padding(.vertical)
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
            }
            ForEach(items) { item in
                let selected = !excludedIDs.contains(item.id)
                let expanded = expandedIDs.contains(item.id)
                ReviewTrackRows(item: item, isBatch: isBatch, selected: selected, expanded: expanded,
                                   showsSeparator: item.id != items.last?.id, isWorking: model.isWorking,
                                   filename: filenames[item.id],
                                   keepingName: selected && policy != .keepOriginal && keptNames.contains(item.id),
                                   toggleName: {
                    if keptNames.contains(item.id) { keptNames.remove(item.id) } else { keptNames.insert(item.id) }
                }, toggleSelection: {
                    if selected { excludedIDs.insert(item.id) } else { excludedIDs.remove(item.id) }
                }, toggleExpansion: {
                    withAnimation(.snappy(duration: 0.2)) {
                        if expanded { expandedIDs.remove(item.id) } else { expandedIDs.insert(item.id) }
                    }
                }, revertField: { model.revertField($0, for: item.id) },
                   resetCover: { model.resetArtwork(for: item.id) },
                   resetLyrics: { model.resetLyrics(for: item.id) },
                   discard: { model.discardChanges(for: item.id) })
                .listRowInsets(EdgeInsets(top: 0, leading: isBatch ? 4 : 16, bottom: 0, trailing: 16))
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("reviewList")
    }

    private func optionsMenu(snapshot: ReviewSnapshot, visibleItems: [ReviewItem]) -> some View {
        Menu {
            if isBatch {
                let ids = Set(visibleItems.map(\.id))
                let allSelected = excludedIDs.isDisjoint(with: ids)
                let allExpanded = ids.isSubset(of: expandedIDs)
                Button(allSelected ? L10n.text("Deselect current results", "取消选择当前结果")
                                   : L10n.text("Select current results", "全选当前结果")) {
                    if allSelected { excludedIDs.formUnion(ids) } else { excludedIDs.subtract(ids) }
                }
                .disabled(ids.isEmpty || model.isWorking)
                .accessibilityIdentifier("reviewSelectVisibleButton")

                Button(allExpanded ? L10n.text("Collapse current results", "收起当前结果")
                                   : L10n.text("Expand current results", "展开当前结果")) {
                    withAnimation(.snappy(duration: 0.2)) {
                        if allExpanded { expandedIDs.subtract(ids) } else { expandedIDs.formUnion(ids) }
                    }
                }
                .disabled(ids.isEmpty)
                .accessibilityIdentifier("reviewToggleExpandAllButton")

                if snapshot.summary.additionsOnlyFileCount > 0 && snapshot.summary.overwriteFileCount > 0 {
                    Button(L10n.text("Select fill-empty files only", "仅勾选补全文件")) {
                        excludedIDs = Set(snapshot.items.filter { !$0.isAdditionsOnly }.map(\.id))
                    }
                    .disabled(model.isWorking)
                }
                if !excludedIDs.isEmpty && ids.count < snapshot.items.count {
                    Button(L10n.text("Include all files", "重新勾选全部文件")) { excludedIDs.removeAll() }
                        .disabled(model.isWorking)
                }
                Divider()
            }
            Menu {
                ForEach(SaveFilenamePolicy.allCases, id: \.self) { policy in
                    Button {
                        guard policy == .keepOriginal || pro.require(.rename) else { return }
                        overridePolicy = policy
                    } label: {
                        if policy == currentPolicy {
                            Label(policy.label, systemImage: "checkmark")
                        } else if !pro.isPro {
                            Label(policy.label + " · Pro", systemImage: "lock.fill")
                        } else { Text(policy.label) }
                    }
                    .accessibilityIdentifier("reviewFilenamePolicy_\(policy.rawValue)")
                }
            } label: {
                Text(L10n.text("Filename for this save", "本次保存的文件名") + " · " + currentPolicy.label)
            }
            .accessibilityIdentifier("reviewFilenameMenu")
            Button(L10n.text("About saving and undo", "关于保存与撤销")) {
                if typeSize.isAccessibilitySize { showsBackupSheet = true } else { showsBackupAlert = true }
            }
            .accessibilityIdentifier("reviewBackupInfoButton")
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(L10n.text("Review options", "预览选项"))
        .accessibilityIdentifier("reviewMoreOptionsButton")
    }

}

private extension ReviewSelectionSummary {
    func summary(total: Int) -> String {
        let files = fileCount == total ? "\(fileCount)" : "\(fileCount)/\(total)"
        var parts = [L10n.text("\(files) selected", "已选 \(files) 个文件")]
        if fieldChangeCount > 0 {
            parts.append(L10n.text(fieldChangeCount == 1 ? "1 tag" : "\(fieldChangeCount) tags", "\(fieldChangeCount) 项标签"))
        }
        if artworkChangeCount > 0 {
            parts.append(L10n.text(artworkChangeCount == 1 ? "1 cover" : "\(artworkChangeCount) covers", "\(artworkChangeCount) 张封面"))
        }
        if lyricsChangeCount > 0 {
            parts.append(L10n.text(lyricsChangeCount == 1 ? "1 lyrics" : "\(lyricsChangeCount) lyrics", "\(lyricsChangeCount) 份歌词"))
        }
        return parts.joined(separator: " · ")
    }
}

private struct ReviewTrackRows: View {
    let item: ReviewItem
    let isBatch: Bool
    let selected: Bool
    let expanded: Bool
    let showsSeparator: Bool
    let isWorking: Bool
    let filename: PlannedFilename?
    let keepingName: Bool
    let toggleName: () -> Void
    let toggleSelection: () -> Void
    let toggleExpansion: () -> Void
    let revertField: (TagField) -> Void
    let resetCover: () -> Void
    let resetLyrics: () -> Void
    let discard: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    // Separate List rows keep the header anchored while the detail row is inserted or removed.
    var body: some View {
        header.overlay(alignment: .bottom) {
            if !expanded { separator }
        }
        if expanded {
            details.overlay(alignment: .bottom) { separator }
        }
    }

    @ViewBuilder private var separator: some View {
        if showsSeparator {
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 0.5)
                .padding(.leading, (isBatch ? 44 : 0) + (typeSize.isAccessibilitySize ? 0 : 60))
                .allowsHitTesting(false)
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            if isBatch {
                Button(action: toggleSelection) {
                    Image(systemName: selected ? "checkmark.circle" : "circle")
                        .font(.system(size: typeSize.isAccessibilitySize ? 22 : 17))
                        .foregroundStyle(Color(uiColor: selected ? .systemGreen : .tertiaryLabel))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isWorking)
                .accessibilityLabel(item.fileName)
                .accessibilityHint(selected ? L10n.text("Skip this file", "跳过此文件") : L10n.text("Include this file", "勾选此文件"))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("reviewSelect_\(item.id)")
            }
            Button(action: toggleExpansion) {
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                thumbnail
                                Spacer()
                                chevron
                            }
                            identity
                        }
                    } else {
                        HStack(spacing: 12) {
                            thumbnail
                            identity
                            chevron
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { fileActions }
            .accessibilityActions { fileActions }
            .accessibilityValue(expanded ? L10n.text("Expanded", "已展开") : L10n.text("Collapsed", "已收起"))
            .accessibilityIdentifier("reviewExpand_\(item.id)")
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let filename {
                TagFieldDiffRow(filename: FilenameDiff(before: item.fileName, after: filename.name)) {
                    nameButton(L10n.text("Keep name", "保留原名"))
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("reviewFilenameDiff_\(item.id)")
                if filename.number > 1 {
                    Text(L10n.text("A number was added because the name is taken in this folder.", "此文件夹内已有同名项目，已自动添加编号。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("reviewFilenameConflict_\(item.id)")
                }
            } else if keepingName {
                nameButton(L10n.text("Use rename rule", "恢复按规则命名"))
            }
            if item.hasArtworkChange {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                layout {
                    ComparisonCover(artwork: item.originalArtwork, label: L10n.text("Original cover", "原封面"),
                                    identifier: "originalArtworkPreview")
                    ComparisonCover(artwork: item.draftArtwork, label: L10n.text("After saving", "保存后"),
                                    identifier: "draftArtworkPreview")
                }
                if let source = item.draftArtworkSource {
                    Text(source.label)
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("reviewCoverSource_\(item.id)")
                }
            }
            if let lyricsDiff = item.lyricsDiff {
                LyricsDiffCard(diff: lyricsDiff) {
                    Button(L10n.text("Revert", "撤销"), action: resetLyrics)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 44)
                        .buttonStyle(.borderless)
                        .disabled(isWorking)
                        .accessibilityLabel(L10n.text("Revert lyrics", "恢复原歌词"))
                        .accessibilityIdentifier("reviewRevertLyrics_\(item.id)")
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("reviewLyricsDiff_\(item.id)")
            }
            ForEach(item.fieldDiffs) { diff in
                TagFieldDiffRow(diff: diff) {
                    Button(L10n.text("Revert", "撤销")) { revertField(diff.field) }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 44)
                        .buttonStyle(.borderless)
                        .disabled(isWorking)
                        .accessibilityLabel(L10n.text("Revert ", "恢复") + diff.field.label)
                        .accessibilityIdentifier("reviewRevertField_\(item.id)_\(diff.field.rawValue)")
                }
                if diff.reducesDateToYear {
                    Text(L10n.text("Saving only the year removes the month, day and any time. Tap Revert to keep the original date.",
                                   "仅保存年份会移除原有的月日和时间。点此行的“撤销”可保留原日期。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let record = item.draftShazamAttribution {
                ShazamAttributionView(attribution: record, context: L10n.text("Draft · Shazam recognition record", "草稿 · Shazam 识别记录"),
                                      linkIdentifier: "reviewDraftAppleMusicLink_\(item.id)")
            }
            if let record = item.originalShazamAttribution, record != item.draftShazamAttribution {
                ShazamAttributionView(attribution: record, context: L10n.text("Original · Shazam recognition record", "原始内容 · Shazam 识别记录"),
                                      linkIdentifier: "reviewOriginalAppleMusicLink_\(item.id)")
            }
        }
        .padding(.leading, isBatch ? 12 : 0)
        .padding(.bottom, 14)
    }

    private func nameButton(_ label: String) -> some View {
        Button(label, action: toggleName)
            .font(.caption).frame(minHeight: 44).buttonStyle(.borderless).disabled(isWorking)
            .accessibilityLabel(label + " · " + item.fileName)
            .accessibilityIdentifier("reviewToggleName_\(item.id)")
    }

    private var thumbnail: some View {
        ArtworkImage(artwork: item.draftArtwork, maximumPixelSize: 144, plainPlaceholder: true)
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: typeSize.isAccessibilitySize ? 16 : 12, weight: .medium))
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .accessibilityHidden(true)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.displayTitle)
                .font(.headline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !item.metadataPreview.isEmpty {
                Text(item.metadataPreview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }
            let showFilename = item.fileName != item.displayTitle
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(spacing: 4))
            layout {
                if showFilename {
                    Text(item.fileName)
                        .truncationMode(.middle)
                    if !typeSize.isAccessibilitySize { Text("·").accessibilityHidden(true) }
                }
                Text(item.changeSummary).layoutPriority(1)
            }
            .font(.caption)
            .foregroundStyle(Color(uiColor: .secondaryLabel).opacity(0.8))
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var fileActions: some View {
        if item.hasArtworkChange {
            Button(L10n.text("Keep original cover", "保留原封面"), action: resetCover)
                .disabled(isWorking)
                .accessibilityIdentifier("reviewResetArtwork_\(item.id)")
        }
        if item.hasLyricsChange {
            Button(L10n.text("Keep original lyrics", "保留原歌词"), action: resetLyrics)
                .disabled(isWorking)
                .accessibilityIdentifier("reviewResetLyrics_\(item.id)")
        }
        Button(L10n.text("Discard draft changes", "撤销此文件全部修改"), role: .destructive, action: discard)
            .disabled(isWorking)
    }

}
