import SwiftUI

// MARK: - Precomputed Diff Models

enum ReviewDiffKind: Equatable, Sendable {
    case added
    case modified
    case cleared
}

struct ReviewFieldDiff: Identifiable, Equatable, Sendable {
    let field: TagField
    let original: String
    let draft: String
    let kind: ReviewDiffKind

    var id: TagField { field }

    init(field: TagField, original: String, draft: String) {
        self.field = field
        self.original = original
        self.draft = draft
        let originalEmpty = original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let draftEmpty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if originalEmpty && !draftEmpty {
            self.kind = .added
        } else if !originalEmpty && draftEmpty {
            self.kind = .cleared
        } else {
            self.kind = .modified
        }
    }
}

enum ReviewFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case overwrites
    case artwork
    case additionsOnly
    case excluded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return L10n.text("All", "全部")
        case .overwrites: return L10n.text("Overwrites", "覆盖原值")
        case .artwork: return L10n.text("Covers", "封面变更")
        case .additionsOnly: return L10n.text("Fill empty", "仅补全")
        case .excluded: return L10n.text("Skipped", "已跳过")
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "tray.full"
        case .overwrites: return "pencil.line"
        case .artwork: return "photo"
        case .additionsOnly: return "plus.circle"
        case .excluded: return "minus.circle"
        }
    }
}

struct ReviewArtworkPair {
    let original: AudioArtwork?
    let draft: AudioArtwork?
}

struct ReviewItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let fileName: String
    let folderName: String
    let fileExtension: String
    let displayTitle: String
    let fieldDiffs: [ReviewFieldDiff]
    let hasArtworkChange: Bool
    let originalArtworkKey: ArtworkCacheKey?
    let draftArtworkKey: ArtworkCacheKey?
    let originalArtworkBytes: Int?
    let draftArtworkBytes: Int?
    let draftShazamAttribution: ShazamAttribution?
    let originalShazamAttribution: ShazamAttribution?
    let addedCount: Int
    let modifiedCount: Int
    let clearedCount: Int
    let searchIndex: String

    var hasOverwrite: Bool {
        modifiedCount > 0 || clearedCount > 0 || (hasArtworkChange && originalArtworkKey != nil)
    }

    var isAdditionsOnly: Bool {
        !hasOverwrite && (addedCount > 0 || (hasArtworkChange && originalArtworkKey == nil))
    }

    var totalChangeCount: Int {
        fieldDiffs.count + (hasArtworkChange ? 1 : 0)
    }

    init?(document: AudioDocument) {
        var diffs: [ReviewFieldDiff] = []
        diffs.reserveCapacity(TagField.allCases.count)
        var added = 0
        var modified = 0
        var cleared = 0
        for field in TagField.allCases {
            let original = field.value(in: document.original)
            let draft = field.value(in: document.draft)
            guard original != draft else { continue }
            let diff = ReviewFieldDiff(field: field, original: original, draft: draft)
            diffs.append(diff)
            switch diff.kind {
            case .added: added += 1
            case .modified: modified += 1
            case .cleared: cleared += 1
            }
        }

        let originalKey = document.originalArtwork.flatMap { $0.data.isEmpty ? nil : ArtworkCacheKey(data: $0.data) }
        let draftKey = document.draftArtwork.flatMap { $0.data.isEmpty ? nil : ArtworkCacheKey(data: $0.data) }
        let artworkChanged: Bool
        if originalKey == nil && draftKey == nil {
            artworkChanged = false
        } else if originalKey != draftKey {
            artworkChanged = true
        } else {
            artworkChanged = document.hasArtworkChanges
        }

        guard !diffs.isEmpty || artworkChanged else { return nil }

        let trimmedTitle = document.draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedTitle.isEmpty ? document.fileName : trimmedTitle
        let folder = document.url.deletingLastPathComponent().lastPathComponent
        let ext = document.url.pathExtension.uppercased()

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

        self.id = document.id
        self.fileName = document.fileName
        self.folderName = folder
        self.fileExtension = ext
        self.displayTitle = title
        self.fieldDiffs = diffs
        self.hasArtworkChange = artworkChanged
        self.originalArtworkKey = originalKey
        self.draftArtworkKey = draftKey
        self.originalArtworkBytes = document.originalArtwork?.data.count
        self.draftArtworkBytes = document.draftArtwork?.data.count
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
    var overwriteFileCount = 0
    var additionsOnlyFileCount = 0
}

struct ReviewSelectionSummary: Equatable, Sendable {
    var fileCount = 0
    var fieldChangeCount = 0
    var artworkChangeCount = 0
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
            if item.hasOverwrite { summary.overwriteFileCount += 1 }
            if item.isAdditionsOnly { summary.additionsOnlyFileCount += 1 }
        }

        self.items = built
        self.summary = summary
    }

    func filteredItems(filter: ReviewFilter, query: String, excludedIDs: Set<UUID>) -> [ReviewItem] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasQuery = !trimmedQuery.isEmpty
        return items.filter { item in
            switch filter {
            case .all: break
            case .overwrites: if !item.hasOverwrite { return false }
            case .artwork: if !item.hasArtworkChange { return false }
            case .additionsOnly: if !item.isAdditionsOnly { return false }
            case .excluded: if !excludedIDs.contains(item.id) { return false }
            }
            if hasQuery {
                return item.searchIndex.contains(trimmedQuery)
            }
            return true
        }
    }

    func count(for filter: ReviewFilter, excludedIDs: Set<UUID>) -> Int {
        switch filter {
        case .all: return summary.fileCount
        case .overwrites: return summary.overwriteFileCount
        case .artwork: return summary.artworkChangeCount
        case .additionsOnly: return summary.additionsOnlyFileCount
        case .excluded:
            guard !excludedIDs.isEmpty else { return 0 }
            return items.reduce(into: 0) { count, item in
                if excludedIDs.contains(item.id) { count += 1 }
            }
        }
    }

    func selectionSummary(excludedIDs: Set<UUID>) -> ReviewSelectionSummary {
        var result = ReviewSelectionSummary()
        for item in items where !excludedIDs.contains(item.id) {
            result.fileCount += 1
            result.fieldChangeCount += item.fieldDiffs.count
            if item.hasArtworkChange { result.artworkChangeCount += 1 }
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

// MARK: - Review Sheet

struct ReviewSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let documentIDs: [UUID]

    /// Auto-expand cards up to this threshold so small reviews are scannable immediately,
    /// while large batches (e.g. 50–600 tracks) open in high-density summary mode.
    private static let autoExpandThreshold = 12
    private static let inlineSearchThreshold = 5

    @State private var cachedSnapshot: ReviewSnapshot?
    @State private var artworkMap: [UUID: ReviewArtworkPair] = [:]
    @State private var excludedIDs: Set<UUID> = []
    @State private var expandedIDs: Set<UUID> = []
    @State private var activeFilter: ReviewFilter = .all
    @State private var searchText = ""
    @State private var showsSearchField = false
    @FocusState private var searchFocused: Bool
    @State private var showsBackupAlert = false
    @State private var showsBackupSheet = false
    @State private var initializedExpansion = false

    private var snapshot: ReviewSnapshot {
        cachedSnapshot ?? ReviewSnapshot(documents: model.documents, targetIDs: documentIDs)
    }

    private var isBatch: Bool {
        documentIDs.count > 1
    }

    private var showsSearch: Bool {
        isBatch && (showsSearchField || snapshot.items.count >= Self.inlineSearchThreshold || !searchText.isEmpty)
    }

    var body: some View {
        let currentSnapshot = snapshot
        let items = currentSnapshot.filteredItems(filter: activeFilter, query: searchText, excludedIDs: excludedIDs)
        let selectedStats = currentSnapshot.selectionSummary(excludedIDs: excludedIDs)
        let batch = isBatch
        let header = reviewHeader(snapshot: currentSnapshot, isBatch: batch, visibleItems: items,
                                  selectedFileCount: selectedStats.fileCount)

        NavigationStack {
            VStack(spacing: 0) {
                if currentSnapshot.items.isEmpty {
                    emptyReviewState
                } else {
                    VStack(spacing: 0) {
                        if !dynamicTypeSize.isAccessibilitySize {
                            header
                            Divider()
                        }
                        List {
                            if dynamicTypeSize.isAccessibilitySize {
                                header
                                    .listRowInsets(EdgeInsets())
                                    .listRowSeparator(.hidden)
                            }
                            if items.isEmpty {
                                filteredEmptyState
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                            reviewRows(items: items, isBatch: batch)
                            if dynamicTypeSize.isAccessibilitySize {
                                saveSummary(snapshot: currentSnapshot, selected: selectedStats, visibleCount: items.count, isBatch: batch)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                        }
                        .listStyle(.plain)
                        .accessibilityIdentifier("reviewList")
                        .scrollContentBackground(.hidden)
                        .scrollDismissesKeyboard(.interactively)
                        .environment(\.defaultMinListRowHeight, 10)
                    }
                    .background(Color(uiColor: .systemGroupedBackground))
                }
                if !currentSnapshot.items.isEmpty && !searchFocused {
                    bottomSaveBar(snapshot: currentSnapshot, selected: selectedStats, visibleCount: items.count, isBatch: batch)
                }
            }
            .navigationTitle(L10n.text("Review changes", "预览修改"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel", "取消")) { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if batch && !currentSnapshot.items.isEmpty && currentSnapshot.items.count < Self.inlineSearchThreshold {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                showsSearchField.toggle()
                                if !showsSearchField { searchText = "" }
                            }
                        } label: {
                            Image(systemName: showsSearchField ? "magnifyingglass.circle.fill" : "magnifyingglass")
                        }
                        .accessibilityLabel(L10n.text("Search files", "搜索文件"))
                        .accessibilityIdentifier("reviewSearchToggleButton")
                    }
                    if batch && !currentSnapshot.items.isEmpty {
                        batchOptionsMenu(snapshot: currentSnapshot, visibleItems: items)
                    } else if !currentSnapshot.items.isEmpty {
                        Button(action: showBackupInfo) {
                            Image(systemName: "info.circle")
                        }
                        .accessibilityLabel(L10n.text("Backup information", "备份说明"))
                        .accessibilityIdentifier("reviewBackupInfoButton")
                    }
                }
            }
            .modifier(BackupInformation(showsAlert: $showsBackupAlert, showsSheet: $showsBackupSheet))
        }
        .onAppear {
            rebuildSnapshot(initializeExpansion: !initializedExpansion)
        }
        .onReceive(model.$documents.dropFirst()) { updatedDocuments in
            rebuildSnapshot(from: updatedDocuments, initializeExpansion: false)
        }
    }

    private func showBackupInfo() {
        if dynamicTypeSize.isAccessibilitySize {
            showsBackupSheet = true
        } else {
            showsBackupAlert = true
        }
    }

    // MARK: - Header & Filters

    private func reviewHeader(
        snapshot: ReviewSnapshot,
        isBatch: Bool,
        visibleItems: [ReviewItem],
        selectedFileCount: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ReviewSummaryStrip(
                summary: snapshot.summary,
                selectedFileCount: selectedFileCount,
                isBatch: isBatch,
                onTapInfo: showBackupInfo
            )
            .padding(.horizontal, 16)

            if isBatch {
                filterBar(snapshot: snapshot)

                if showsSearch {
                    ReviewSearchBar(text: $searchText, focused: $searchFocused)
                        .padding(.horizontal, 16)
                }

                batchQuickControls(visibleItems: visibleItems, totalCount: snapshot.items.count)
                    .padding(.horizontal, 16)
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private func filterBar(snapshot: ReviewSnapshot) -> some View {
        let availableFilters = ReviewFilter.allCases.filter { filter in
            if filter == .all { return true }
            return snapshot.count(for: filter, excludedIDs: excludedIDs) > 0 || activeFilter == filter
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(availableFilters) { filter in
                    let count = snapshot.count(for: filter, excludedIDs: excludedIDs)
                    let selected = activeFilter == filter
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            activeFilter = filter
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: filter.systemImage)
                                .font(.caption2.weight(.semibold))
                            Text(filter.title)
                                .font(.caption.weight(.medium))
                            Text("\(count)")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    selected ? Color.white.opacity(0.22) : Color(uiColor: .tertiarySystemFill),
                                    in: Capsule()
                                )
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .foregroundStyle(selected ? .white : .primary)
                        .background(
                            selected ? Color.indigo : Color(uiColor: .tertiarySystemGroupedBackground),
                            in: Capsule()
                        )
                        .overlay {
                            if !selected {
                                Capsule().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("reviewFilter_\(filter.rawValue)")
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func batchQuickControls(visibleItems: [ReviewItem], totalCount: Int) -> some View {
        let allSelected = !visibleItems.isEmpty && visibleItems.allSatisfy { !excludedIDs.contains($0.id) }
        let allExpanded = !visibleItems.isEmpty && visibleItems.allSatisfy { expandedIDs.contains($0.id) }
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button {
                let ids = visibleItems.map(\.id)
                if allSelected {
                    excludedIDs.formUnion(ids)
                } else {
                    excludedIDs.subtract(ids)
                }
            } label: {
                Label(
                    allSelected
                        ? L10n.text("Deselect visible", "取消当前选择")
                        : L10n.text("Select visible", "全选当前"),
                    systemImage: allSelected ? "checkmark.circle.fill" : "circle"
                )
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.indigo)
            .disabled(visibleItems.isEmpty)
            .accessibilityIdentifier("reviewSelectVisibleButton")

            if !dynamicTypeSize.isAccessibilitySize { Spacer() }

            if visibleItems.count != totalCount {
                Text(L10n.text("Showing \(visibleItems.count)/\(totalCount)", "显示 \(visibleItems.count)/\(totalCount)"))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Button {
                let ids = visibleItems.map(\.id)
                withAnimation(.snappy(duration: 0.22)) {
                    if allExpanded {
                        expandedIDs.subtract(ids)
                    } else {
                        expandedIDs.formUnion(ids)
                    }
                }
            } label: {
                Label(
                    allExpanded
                        ? L10n.text("Collapse all", "全部收起")
                        : L10n.text("Expand all", "全部展开"),
                    systemImage: allExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                )
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(visibleItems.isEmpty)
            .accessibilityIdentifier("reviewToggleExpandAllButton")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func batchOptionsMenu(snapshot: ReviewSnapshot, visibleItems: [ReviewItem]) -> some View {
        let allExpanded = !visibleItems.isEmpty && visibleItems.allSatisfy { expandedIDs.contains($0.id) }
        return Menu {
            if snapshot.summary.additionsOnlyFileCount > 0 && snapshot.summary.overwriteFileCount > 0 {
                Button {
                    excludedIDs = Set(snapshot.items.filter { !$0.isAdditionsOnly }.map(\.id))
                } label: {
                    Label(L10n.text("Select fill-empty only", "仅勾选“仅补全”文件"), systemImage: "plus.circle")
                }
            }
            if !excludedIDs.isEmpty {
                Button {
                    excludedIDs.removeAll()
                } label: {
                    Label(L10n.text("Include all files", "重新勾选全部文件"), systemImage: "checkmark.circle")
                }
            }
            Button {
                let ids = visibleItems.map(\.id)
                withAnimation(.snappy(duration: 0.22)) {
                    if allExpanded {
                        expandedIDs.subtract(ids)
                    } else {
                        expandedIDs.formUnion(ids)
                    }
                }
            } label: {
                Label(
                    allExpanded ? L10n.text("Collapse all", "全部收起") : L10n.text("Expand all", "全部展开"),
                    systemImage: allExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                )
            }
            Divider()
            Button(action: showBackupInfo) {
                Label(L10n.text("Backup & safety info", "备份与安全说明"), systemImage: "checkmark.shield")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel(L10n.text("Review options", "预览选项"))
        .accessibilityIdentifier("reviewMoreOptionsButton")
    }

    // MARK: - Virtualized Card List

    private func reviewRows(items: [ReviewItem], isBatch: Bool) -> some View {
        ForEach(items) { item in
            let isExpanded = !isBatch || expandedIDs.contains(item.id)
            let isSelected = !excludedIDs.contains(item.id)
            let artworks = resolveArtwork(for: item.id)

            ReviewItemCard(
                item: item,
                artworks: artworks,
                isBatch: isBatch,
                isSelected: isSelected,
                isExpanded: isExpanded,
                isWorking: model.isWorking,
                onToggleSelect: {
                    if excludedIDs.contains(item.id) {
                        excludedIDs.remove(item.id)
                    } else {
                        excludedIDs.insert(item.id)
                    }
                },
                onToggleExpand: {
                    withAnimation(.snappy(duration: 0.22)) {
                        if expandedIDs.contains(item.id) {
                            expandedIDs.remove(item.id)
                        } else {
                            expandedIDs.insert(item.id)
                        }
                    }
                },
                onRevertField: { field in
                    withAnimation(.snappy(duration: 0.2)) {
                        model.revertField(field, for: item.id)
                    }
                },
                onResetArtwork: {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.resetArtwork(for: item.id)
                    }
                },
                onDiscardFile: {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.discardChanges(for: item.id)
                    }
                }
            )
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 14))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.discardChanges(for: item.id)
                    }
                } label: {
                    Label(L10n.text("Discard", "撤销草稿"), systemImage: "arrow.uturn.backward")
                }
                .disabled(model.isWorking)

                if isBatch {
                    Button {
                        if excludedIDs.contains(item.id) {
                            excludedIDs.remove(item.id)
                        } else {
                            excludedIDs.insert(item.id)
                        }
                    } label: {
                        Label(
                            isSelected ? L10n.text("Skip", "跳过") : L10n.text("Include", "勾选"),
                            systemImage: isSelected ? "minus.circle" : "checkmark.circle"
                        )
                    }
                    .tint(.indigo)
                }
            }
        }
    }

    // MARK: - Empty States

    private var emptyReviewState: some View {
        ContentUnavailableView {
            Label(L10n.text("No pending changes", "已无待保存的修改"), systemImage: "checkmark.circle")
        } description: {
            Text(L10n.text("All draft edits in this review have been reverted.", "此次预览中的所有草稿修改均已恢复。"))
        } actions: {
            Button(L10n.text("Done", "完成")) { dismiss() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    @ViewBuilder private var filteredEmptyState: some View {
        let title = L10n.text("No matching files", "没有符合条件的文件")
        if searchFocused {
            VStack(spacing: 6) {
                Text(title).font(.headline)
                showAllButton
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } else {
            ContentUnavailableView {
                Label(title, systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(L10n.text("Try clearing your search or switching the filter.", "尝试清空搜索词或切换筛选条件。"))
            } actions: {
                showAllButton
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var showAllButton: some View {
        Button(L10n.text("Show all", "显示全部")) {
            withAnimation(.snappy(duration: 0.2)) {
                activeFilter = .all
                searchText = ""
                searchFocused = false
            }
        }
        .buttonStyle(.bordered)
    }

    // MARK: - Bottom Save Bar

    private func bottomSaveBar(
        snapshot: ReviewSnapshot,
        selected: ReviewSelectionSummary,
        visibleCount: Int,
        isBatch: Bool
    ) -> some View {
        VStack(spacing: 8) {
            if !dynamicTypeSize.isAccessibilitySize {
                saveSummary(snapshot: snapshot, selected: selected, visibleCount: visibleCount, isBatch: isBatch)
            }

            Button {
                let ids = snapshot.selectedIDs(excludedIDs: excludedIDs)
                guard !ids.isEmpty else { return }
                model.save(ids)
                dismiss()
            } label: {
                Text(L10n.text(
                    "Save \(selected.fileCount) file\(selected.fileCount == 1 ? "" : "s")",
                    "保存 \(selected.fileCount) 个文件"
                ))
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(selected.fileCount == 0 || model.isWorking)
            .accessibilityIdentifier("confirmSaveButton")
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(.bar)
    }

    private func saveSummary(
        snapshot: ReviewSnapshot, selected: ReviewSelectionSummary, visibleCount: Int, isBatch: Bool
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "checkmark.shield")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if isBatch {
                Text(batchFooterText(snapshot: snapshot, selected: selected, visibleCount: visibleCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L10n.text(
                    "Saves to local Music · Backed up for undo",
                    "仅写入本机 Music · 保存前自动备份，可随时撤销"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if isBatch && selected.fileCount < snapshot.items.count {
                Button(L10n.text("Include all", "全选")) {
                    excludedIDs.removeAll()
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.borderless)
                .fixedSize()
            }
        }
    }

    private func batchFooterText(snapshot: ReviewSnapshot, selected: ReviewSelectionSummary, visibleCount: Int) -> String {
        var parts: [String] = [
            L10n.text(
                "\(selected.fileCount)/\(snapshot.items.count) selected",
                "已选 \(selected.fileCount)/\(snapshot.items.count) 个文件"
            )
        ]
        if selected.fieldChangeCount > 0 {
            parts.append(L10n.text(selected.fieldChangeCount == 1 ? "1 tag" : "\(selected.fieldChangeCount) tags",
                                   "\(selected.fieldChangeCount) 项标签"))
        }
        if selected.artworkChangeCount > 0 {
            parts.append(L10n.text(selected.artworkChangeCount == 1 ? "1 cover" : "\(selected.artworkChangeCount) covers",
                                   "\(selected.artworkChangeCount) 张封面"))
        }
        if visibleCount != snapshot.items.count {
            parts.append(L10n.text("filter active", "已筛选"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Snapshot Sync

    private func rebuildSnapshot(from documents: [AudioDocument]? = nil, initializeExpansion: Bool) {
        let sourceDocuments = documents ?? model.documents
        let built = ReviewSnapshot(documents: sourceDocuments, targetIDs: documentIDs)
        let retainedIDs = Set(built.items.map(\.id))

        var map: [UUID: ReviewArtworkPair] = [:]
        map.reserveCapacity(built.items.count)
        for document in sourceDocuments where retainedIDs.contains(document.id) {
            map[document.id] = ReviewArtworkPair(original: document.originalArtwork, draft: document.draftArtwork)
        }

        cachedSnapshot = built
        artworkMap = map
        excludedIDs.formIntersection(retainedIDs)
        expandedIDs.formIntersection(retainedIDs)

        if initializeExpansion {
            initializedExpansion = true
            if built.items.count <= Self.autoExpandThreshold {
                expandedIDs = retainedIDs
            } else {
                expandedIDs = []
            }
        }

        if activeFilter != .all && built.count(for: activeFilter, excludedIDs: excludedIDs) == 0 {
            activeFilter = .all
        }
    }

    private func resolveArtwork(for id: UUID) -> ReviewArtworkPair {
        if let pair = artworkMap[id] { return pair }
        if let doc = model.document(id) {
            return ReviewArtworkPair(original: doc.originalArtwork, draft: doc.draftArtwork)
        }
        return ReviewArtworkPair(original: nil, draft: nil)
    }
}

// MARK: - Summary Strip & Search

private struct ReviewSummaryStrip: View {
    let summary: ReviewSummary
    let selectedFileCount: Int
    let isBatch: Bool
    let onTapInfo: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if isBatch {
                        metricPill(
                            value: "\(selectedFileCount)/\(summary.fileCount)",
                            label: L10n.text(summary.fileCount == 1 ? "file" : "files", "文件"),
                            tint: .indigo
                        )
                    }
                    if summary.addedFieldCount > 0 {
                        metricPill(
                            value: "+\(summary.addedFieldCount)",
                            label: L10n.text("added", "补全"),
                            tint: addedTint
                        )
                    }
                    if summary.modifiedFieldCount > 0 {
                        metricPill(
                            value: "~\(summary.modifiedFieldCount)",
                            label: L10n.text("edited", "替换"),
                            tint: modifiedTint
                        )
                    }
                    if summary.clearedFieldCount > 0 {
                        metricPill(
                            value: "−\(summary.clearedFieldCount)",
                            label: L10n.text("cleared", "清空"),
                            tint: .red
                        )
                    }
                    if summary.artworkChangeCount > 0 {
                        metricPill(
                            value: "\(summary.artworkChangeCount)",
                            label: L10n.text(summary.artworkChangeCount == 1 ? "cover" : "covers", "封面"),
                            tint: .indigo,
                            icon: "photo"
                        )
                    }
                }
            }
            if isBatch {
                Button(action: onTapInfo) {
                    Image(systemName: "checkmark.shield")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Backup information", "备份说明"))
            }
        }
    }

    private var addedTint: Color {
        colorScheme == .dark ? Color(red: 0.35, green: 0.85, blue: 0.58) : Color(red: 0.08, green: 0.50, blue: 0.28)
    }

    private var modifiedTint: Color {
        colorScheme == .dark ? Color(red: 1.0, green: 0.72, blue: 0.30) : Color(red: 0.72, green: 0.38, blue: 0.02)
    }

    private func metricPill(value: String, label: String, tint: Color, icon: String? = nil) -> some View {
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
            }
            Text(value)
                .font(.caption.monospacedDigit().weight(.semibold))
            Text(label)
                .font(.caption2)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tint.opacity(colorScheme == .dark ? 0.16 : 0.10), in: Capsule())
    }
}

private struct ReviewSearchBar: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let prompt = L10n.text("Filter by file, title, artist, album", "搜索文件名、歌名、艺术家或专辑")
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            TextField(dynamicTypeSize.isAccessibilitySize ? L10n.text("Search", "搜索") : prompt, text: $text)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused(focused)
                .submitLabel(.search)
                .onSubmit { focused.wrappedValue = false }
                .accessibilityLabel(prompt)
                .accessibilityIdentifier("reviewSearchField")
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Clear search", "清空搜索"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct BackupInformation: ViewModifier {
    @Binding var showsAlert: Bool
    @Binding var showsSheet: Bool

    private let title = L10n.text("Safe local save", "安全本地保存")
    private let message = L10n.text(
        "Changes are saved to this device’s Music folder. Tags and covers are backed up for undo. Remote and imported source files are never changed.",
        "修改仅保存到本机 Music 文件夹，并备份标签和封面以便撤销。远程文件和导入来源的文件不会被修改。"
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
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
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

// MARK: - Track Diff Card

private struct ReviewItemCard: View, Equatable {
    let item: ReviewItem
    let artworks: ReviewArtworkPair
    let isBatch: Bool
    let isSelected: Bool
    let isExpanded: Bool
    let isWorking: Bool
    let onToggleSelect: () -> Void
    let onToggleExpand: () -> Void
    let onRevertField: (TagField) -> Void
    let onResetArtwork: () -> Void
    let onDiscardFile: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    static func == (lhs: ReviewItemCard, rhs: ReviewItemCard) -> Bool {
        lhs.item == rhs.item
            && lhs.isBatch == rhs.isBatch
            && lhs.isSelected == rhs.isSelected
            && lhs.isExpanded == rhs.isExpanded
            && lhs.isWorking == rhs.isWorking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardHeader

            if !isExpanded {
                collapsedDiffPreview
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            } else {
                Divider()
                    .padding(.horizontal, 12)

                VStack(alignment: .leading, spacing: 10) {
                    if item.hasArtworkChange {
                        coverDiffStrip
                    }

                    if !item.fieldDiffs.isEmpty {
                        fieldDiffTable
                    }

                    if let attribution = item.draftShazamAttribution {
                        ShazamAttributionView(
                            attribution: attribution,
                            context: L10n.text("Draft · Shazam recognition record", "草稿 · Shazam 识别记录"),
                            linkIdentifier: "reviewDraftAppleMusicLink_\(item.id)",
                            compact: true
                        )
                    }
                    if let attribution = item.originalShazamAttribution,
                       attribution != item.draftShazamAttribution {
                        ShazamAttributionView(
                            attribution: attribution,
                            context: L10n.text("Original · Shazam recognition record", "原始内容 · Shazam 识别记录"),
                            linkIdentifier: "reviewOriginalAppleMusicLink_\(item.id)",
                            compact: true
                        )
                    }
                }
                .padding(12)
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isSelected ? 0.75 : 0.5)
        }
    }

    private var borderColor: Color {
        if isBatch && !isSelected {
            return .primary.opacity(0.05)
        }
        return item.hasOverwrite
            ? Color.orange.opacity(colorScheme == .dark ? 0.28 : 0.22)
            : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07)
    }

    // MARK: Card Header

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var cardHeader: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        if isBatch { selectionButton }
                        headerThumbnail
                        Spacer()
                        cardActions
                    }
                    trackIdentity
                    compactCountBadges
                }
            } else {
                HStack(spacing: 10) {
                    if isBatch { selectionButton }
                    HStack(spacing: 10) {
                        headerThumbnail
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                trackIdentity
                                compactCountBadges
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                trackIdentity
                                compactCountBadges
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if isBatch { onToggleExpand() } }
                    cardActions
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var selectionButton: some View {
        Button(action: onToggleSelect) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Color.indigo : Color.secondary)
                .frame(minWidth: 28, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
        .accessibilityLabel(
            isSelected
                ? L10n.text("Skip \(item.fileName)", "跳过 \(item.fileName)")
                : L10n.text("Include \(item.fileName)", "勾选 \(item.fileName)")
        )
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("reviewSelect_\(item.id)")
    }

    private var trackIdentity: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.displayTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(isExpanded || dynamicTypeSize.isAccessibilitySize ? nil : 2)

            HStack(spacing: 5) {
                Text(item.fileName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(isExpanded || dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .truncationMode(.middle)
                if !item.fileExtension.isEmpty {
                    Text(item.fileExtension)
                        .font(.caption2.weight(.semibold))
                        .fixedSize()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cardActions: some View {
        HStack(spacing: 4) {
            Menu {
                if isBatch {
                    Button(action: onToggleSelect) {
                        Label(
                            isSelected ? L10n.text("Skip this file", "跳过此文件") : L10n.text("Include this file", "勾选此文件"),
                            systemImage: isSelected ? "minus.circle" : "checkmark.circle"
                        )
                    }
                }
                if item.hasArtworkChange {
                    Button(action: onResetArtwork) {
                        Label(L10n.text("Keep original cover", "保留原封面"), systemImage: "photo")
                    }
                }
                Button(role: .destructive, action: onDiscardFile) {
                    Label(L10n.text("Discard draft changes", "撤销此文件全部修改"), systemImage: "arrow.uturn.backward")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 28, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
            .accessibilityLabel(L10n.text("Actions for \(item.fileName)", "\(item.fileName) 的操作"))
            .accessibilityIdentifier("reviewCardMenu_\(item.id)")

            if isBatch {
                Button(action: onToggleExpand) {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .frame(minWidth: 26, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    isExpanded
                        ? L10n.text("Collapse \(item.fileName)", "收起 \(item.fileName)")
                        : L10n.text("Expand \(item.fileName)", "展开 \(item.fileName)")
                )
                .accessibilityIdentifier("reviewExpand_\(item.id)")
            }
        }
    }

    private var headerThumbnail: some View {
        let displayedArtwork = artworks.draft ?? artworks.original
        let displayedKey = item.draftArtworkKey ?? item.originalArtworkKey
        return ZStack(alignment: .bottomTrailing) {
            ArtworkImage(artwork: displayedArtwork, maximumPixelSize: 114, cacheKey: displayedKey)
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                }

            if item.hasArtworkChange {
                Image(systemName: "sparkles")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(Color.indigo, in: Circle())
                    .offset(x: 3, y: 3)
                    .accessibilityHidden(true)
            }
        }
    }

    private var compactCountBadges: some View {
        HStack(spacing: 4) {
            if item.addedCount > 0 {
                Text("+\(item.addedCount)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(addedTint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(addedTint.opacity(colorScheme == .dark ? 0.18 : 0.11), in: Capsule())
            }
            if item.modifiedCount > 0 {
                Text("~\(item.modifiedCount)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(modifiedTint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(modifiedTint.opacity(colorScheme == .dark ? 0.18 : 0.11), in: Capsule())
            }
            if item.clearedCount > 0 {
                Text("−\(item.clearedCount)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.red.opacity(colorScheme == .dark ? 0.18 : 0.11), in: Capsule())
            }
        }
    }

    // MARK: Collapsed Summary Chips (High-Density Batch Scanning)

    private var collapsedDiffPreview: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if item.hasArtworkChange {
                    HStack(spacing: 3) {
                        Image(systemName: "photo.fill")
                            .font(.system(size: 9))
                        Text(item.originalArtworkKey == nil
                             ? L10n.text("New cover", "新增封面")
                             : L10n.text("Replace cover", "替换封面"))
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.indigo)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.indigo.opacity(colorScheme == .dark ? 0.18 : 0.10), in: Capsule())
                }
                ForEach(item.fieldDiffs) { diff in
                    let tint = tintFor(diff.kind)
                    HStack(spacing: 3) {
                        Text(symbolFor(diff.kind))
                            .fontWeight(.bold)
                        Text(diff.field.label)
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(tint.opacity(colorScheme == .dark ? 0.16 : 0.09), in: Capsule())
                }
            }
        }
    }

    // MARK: Expanded Cover Diff Strip

    private var coverDiffStrip: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                coverPair
                coverDescription
                resetCoverButton
            }
            VStack(alignment: .leading, spacing: 10) {
                coverPair
                HStack {
                    coverDescription
                    resetCoverButton
                }
            }
        }
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var coverPair: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 4) {
                ArtworkPreviewButton(
                    artwork: artworks.original,
                    size: 58,
                    cornerRadius: 9,
                    cacheKey: item.originalArtworkKey,
                    label: L10n.text("Preview original cover", "预览原封面")
                )
                .accessibilityIdentifier("originalArtworkPreview")

                Text(item.originalArtworkKey == nil
                     ? L10n.text("No original cover", "原文件无封面")
                     : L10n.text("Original", "原封面"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 58)
            }

            Image(systemName: "arrow.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 22)
                .accessibilityHidden(true)

            VStack(spacing: 4) {
                ArtworkPreviewButton(
                    artwork: artworks.draft,
                    size: 58,
                    cornerRadius: 9,
                    cacheKey: item.draftArtworkKey,
                    label: L10n.text("Preview new cover", "预览新封面")
                )
                .accessibilityIdentifier("draftArtworkPreview")

                Text(L10n.text("New cover", "新封面"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.indigo)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 58)
            }
        }
    }

    private var coverDescription: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.originalArtworkKey == nil
                 ? L10n.text("Embed cover", "嵌入新封面")
                 : L10n.text("Replace cover", "替换封面"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)

            if let sizeText = artworkSizeCaption {
                Text(sizeText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text(L10n.text("Tap to zoom", "点击可放大"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var resetCoverButton: some View {
        Button(action: onResetArtwork) {
            Image(systemName: "arrow.uturn.backward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(minWidth: 30, minHeight: 30)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
        .accessibilityLabel(L10n.text("Keep original cover", "保留原封面"))
        .accessibilityIdentifier("reviewResetArtwork_\(item.id)")
    }

    private var artworkSizeCaption: String? {
        guard let draftBytes = item.draftArtworkBytes, draftBytes > 0 else { return nil }
        let draftSize = ByteCountFormatter.string(fromByteCount: Int64(draftBytes), countStyle: .file)
        if let originalBytes = item.originalArtworkBytes, originalBytes > 0 {
            let originalSize = ByteCountFormatter.string(fromByteCount: Int64(originalBytes), countStyle: .file)
            return "\(originalSize) → \(draftSize)"
        }
        return draftSize
    }

    // MARK: Expanded Structured Field Diff Table

    private var fieldDiffTable: some View {
        VStack(spacing: 0) {
            ForEach(Array(item.fieldDiffs.enumerated()), id: \.element.id) { index, diff in
                if index > 0 {
                    Divider()
                        .padding(.leading, 10)
                }
                ReviewFieldDiffRow(
                    documentID: item.id,
                    diff: diff,
                    tint: tintFor(diff.kind),
                    symbol: symbolFor(diff.kind),
                    isWorking: isWorking,
                    onRevert: { onRevertField(diff.field) }
                )
            }
        }
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: Semantic Colors

    private var addedTint: Color {
        colorScheme == .dark ? Color(red: 0.35, green: 0.85, blue: 0.58) : Color(red: 0.08, green: 0.50, blue: 0.28)
    }

    private var modifiedTint: Color {
        colorScheme == .dark ? Color(red: 1.0, green: 0.72, blue: 0.30) : Color(red: 0.72, green: 0.38, blue: 0.02)
    }

    private func tintFor(_ kind: ReviewDiffKind) -> Color {
        switch kind {
        case .added: return addedTint
        case .modified: return modifiedTint
        case .cleared: return .red
        }
    }

    private func symbolFor(_ kind: ReviewDiffKind) -> String {
        switch kind {
        case .added: return "+"
        case .modified: return "~"
        case .cleared: return "−"
        }
    }
}

// MARK: - Single Field Diff Row

private struct ReviewFieldDiffRow: View {
    let documentID: UUID
    let diff: ReviewFieldDiff
    let tint: Color
    let symbol: String
    let isWorking: Bool
    let onRevert: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        fieldLabel
                        Spacer()
                        revertButton
                    }
                    diffValueView
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 8) {
                    fieldLabel
                    diffValueView
                        .frame(maxWidth: .infinity, alignment: .leading)
                    revertButton
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var fieldLabel: some View {
        HStack(spacing: 4) {
            Text(symbol)
                .font(.caption2.monospaced().weight(.bold))
                .foregroundStyle(tint)
                .padding(2)
                .background(tint.opacity(colorScheme == .dark ? 0.18 : 0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .accessibilityHidden(true)

            Text(diff.field.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 68, alignment: .leading)
    }

    private var revertButton: some View {
        Button(action: onRevert) {
            Image(systemName: "arrow.uturn.backward")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
        .accessibilityLabel(L10n.text("Revert \(diff.field.label)", "恢复\(diff.field.label)"))
        .accessibilityIdentifier("reviewRevertField_\(documentID)_\(diff.field.rawValue)")
    }

    private var diffValueView: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(displayTag(diff.original))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .strikethrough(diff.kind != .added)
                    .textSelection(.enabled)
                Image(systemName: "arrow.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text(displayTag(diff.draft))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(draftColor)
                    .textSelection(.enabled)
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayTag(diff.original))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .strikethrough(diff.kind != .added)
                    .textSelection(.enabled)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text(displayTag(diff.draft))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(draftColor)
                        .textSelection(.enabled)
                }
            }
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var draftColor: Color {
        diff.kind == .cleared ? .red : .indigo
    }
}
