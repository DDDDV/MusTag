import SwiftUI

// MARK: - Precomputed Diff Models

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
}

struct ReviewItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let fileName: String
    let metadataPreview: String
    let displayTitle: String
    let fieldDiffs: [TagFieldDiff]
    let hasArtworkChange: Bool
    let originalArtwork: ArtworkReference?
    let draftArtwork: ArtworkReference?
    let draftShazamAttribution: ShazamAttribution?
    let originalShazamAttribution: ShazamAttribution?
    let addedCount: Int
    let modifiedCount: Int
    let clearedCount: Int
    let searchIndex: String

    var hasOverwrite: Bool {
        modifiedCount > 0 || clearedCount > 0 || (hasArtworkChange && originalArtwork != nil)
    }

    var isAdditionsOnly: Bool {
        !hasOverwrite && (addedCount > 0 || (hasArtworkChange && originalArtwork == nil))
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
        let count = fieldDiffs.count
        guard count > 0 else { return parts.joined() }
        let tags = L10n.text(count == 1 ? "1 tag" : "\(count) tags", "\(count) 项标签")
        if addedCount == count {
            if hasArtworkChange && originalArtwork == nil {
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

        guard !diffs.isEmpty || artworkChanged else { return nil }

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

        self.id = document.id
        self.fileName = document.fileName
        self.displayTitle = title
        self.fieldDiffs = diffs
        self.hasArtworkChange = artworkChanged
        self.originalArtwork = document.originalArtwork
        self.draftArtwork = document.draftArtwork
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

    func availableFilters(excludedIDs: Set<UUID>) -> [ReviewFilter] {
        ReviewFilter.allCases.filter { filter in
            let matches = count(for: filter, excludedIDs: excludedIDs)
            return filter == .all || (matches > 0 && matches < items.count)
        }
    }

    func selectionSummary(excludedIDs: Set<UUID>) -> ReviewSelectionSummary {
        if excludedIDs.isEmpty {
            return ReviewSelectionSummary(fileCount: summary.fileCount, fieldChangeCount: summary.totalFieldChanges,
                                          artworkChangeCount: summary.artworkChangeCount)
        }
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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var cachedSnapshot: ReviewSnapshot?
    @State private var excludedIDs: Set<UUID> = []
    @State private var expandedIDs: Set<UUID>
    @State private var activeFilter: ReviewFilter = .all
    @State private var searchText = ""
    @State private var searchPresented = false
    @FocusState private var searchFocused: Bool
    @State private var showsSearch = false
    @State private var listIsAtTop = true
    @State private var showsBackupAlert = false
    @State private var showsBackupSheet = false

    init(documentIDs: [UUID]) {
        self.documentIDs = documentIDs
        _expandedIDs = State(initialValue: documentIDs.count == 1 ? Set(documentIDs) : [])
    }

    private var isBatch: Bool { documentIDs.count > 1 }

    var body: some View {
        let snapshot = cachedSnapshot ?? ReviewSnapshot(documents: model.documents, targetIDs: documentIDs)
        let filters = snapshot.availableFilters(excludedIDs: excludedIDs)
        let filter = filters.contains(activeFilter) ? activeFilter : .all
        let items = snapshot.filteredItems(filter: filter, query: searchText, excludedIDs: excludedIDs)
        let selection = snapshot.selectionSummary(excludedIDs: excludedIDs)
        NavigationStack {
            Group {
                if snapshot.items.isEmpty {
                    ContentUnavailableView {
                        Text(L10n.text("No pending changes", "已无待保存的修改"))
                    } actions: {
                        Button(L10n.text("Done", "完成")) { dismiss() }
                    }
                } else if isBatch {
                    let list = reviewList(items, filters: filters, filter: filter)
                    if typeSize.isAccessibilitySize || showsSearch {
                        list.searchable(text: $searchText, isPresented: $searchPresented,
                                        placement: .navigationBarDrawer(displayMode: .automatic),
                                        prompt: L10n.text("Filename, title, artist or album", "文件名、曲名、艺术家或专辑"))
                            .searchFocused($searchFocused)
                            .searchPresentationToolbarBehavior(.avoidHidingContent)
                            .task { if showsSearch { searchPresented = true } }
                            .onChange(of: searchPresented) { _, presented in
                                if !presented && searchText.isEmpty { showsSearch = false }
                            }
                    } else {
                        list.scrollBounceBehavior(.always, axes: .vertical)
                            .onScrollGeometryChange(for: Bool.self) { geometry in
                                geometry.contentOffset.y + geometry.contentInsets.top <= 1
                            } action: { _, atTop in
                                listIsAtTop = atTop
                            }
                            .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { drag in
                                let distance = drag.translation
                                if listIsAtTop && distance.height >= 8 && distance.height > 2 * abs(distance.width) {
                                    openSearch()
                                }
                            })
                    }
                } else {
                    reviewList(items, filters: [], filter: .all)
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !snapshot.items.isEmpty && !searchFocused {
                    PreviewActionBar {
                        if isBatch {
                            Text(selection.summary(total: snapshot.items.count))
                                .accessibilityIdentifier("reviewSelectionSummary")
                        }
                    } actionButton: {
                        Button(L10n.text("Save changes", "保存修改")) {
                            let ids = snapshot.selectedIDs(excludedIDs: excludedIDs)
                            guard !ids.isEmpty, !model.isWorking else { return }
                            model.save(ids)
                            dismiss()
                        }
                        .disabled(selection.fileCount == 0 || model.isWorking)
                        .accessibilityIdentifier("confirmSaveButton")
                    }
                }
            }
            .modifier(BackupInformation(showsAlert: $showsBackupAlert, showsSheet: $showsBackupSheet))
            .onChange(of: filters) { _, filters in
                if !filters.contains(activeFilter) { activeFilter = .all }
            }
        }
        .tint(.primary)
        .presentationContentInteraction(.scrolls)
        .onReceive(model.$documents) { documents in
            let snapshot = ReviewSnapshot(documents: documents, targetIDs: documentIDs)
            let retained = Set(snapshot.items.map(\.id))
            excludedIDs.formIntersection(retained)
            expandedIDs.formIntersection(retained)
            cachedSnapshot = snapshot
        }
    }

    private func reviewList(_ items: [ReviewItem], filters: [ReviewFilter], filter: ReviewFilter) -> some View {
        List {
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
                        searchPresented = false
                        showsSearch = false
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
                ReviewTrackRow(item: item, isBatch: isBatch, selected: selected, expanded: expanded,
                               isWorking: model.isWorking, toggleSelection: {
                    if selected { excludedIDs.insert(item.id) } else { excludedIDs.remove(item.id) }
                }, toggleExpansion: {
                    withAnimation(.snappy(duration: 0.2)) {
                        if expanded { expandedIDs.remove(item.id) } else { expandedIDs.insert(item.id) }
                    }
                }, revertField: { model.revertField($0, for: item.id) },
                   resetCover: { model.resetArtwork(for: item.id) },
                   discard: { model.discardChanges(for: item.id) })
                .overlay(alignment: .bottom) {
                    if item.id != items.last?.id {
                        Rectangle()
                            .fill(Color(uiColor: .separator))
                            .frame(height: 0.5)
                            .padding(.leading, (isBatch ? 44 : 0) + (typeSize.isAccessibilitySize ? 0 : 60))
                            .allowsHitTesting(false)
                    }
                }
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
                if !searchFocused {
                    Button(L10n.text("Search", "搜索"), action: openSearch)
                        .accessibilityIdentifier("reviewSearchOption")
                    Divider()
                }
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
            Button(L10n.text("Backup & safety info", "备份与安全说明")) {
                if typeSize.isAccessibilitySize { showsBackupSheet = true } else { showsBackupAlert = true }
            }
            .accessibilityIdentifier("reviewBackupInfoButton")
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(L10n.text("Review options", "预览选项"))
        .accessibilityIdentifier("reviewMoreOptionsButton")
    }

    private func openSearch() {
        if showsSearch || typeSize.isAccessibilitySize {
            searchPresented = true
            searchFocused = true
        } else {
            showsSearch = true
        }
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
        return parts.joined(separator: " · ")
    }
}

private struct ReviewTrackRow: View {
    let item: ReviewItem
    let isBatch: Bool
    let selected: Bool
    let expanded: Bool
    let isWorking: Bool
    let toggleSelection: () -> Void
    let toggleExpansion: () -> Void
    let revertField: (TagField) -> Void
    let resetCover: () -> Void
    let discard: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                if isBatch {
                    Button(action: toggleSelection) {
                        Image(systemName: selected ? "checkmark.circle" : "circle")
                            .font(.system(size: typeSize.isAccessibilitySize ? 22 : 17))
                            .foregroundStyle(selected ? .secondary : .tertiary)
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

            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    if item.hasArtworkChange {
                        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                            : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                        layout {
                            ComparisonCover(artwork: item.originalArtwork, label: L10n.text("Original cover", "原封面"),
                                            identifier: "originalArtworkPreview")
                            ComparisonCover(artwork: item.draftArtwork, label: L10n.text("After saving", "保存后"),
                                            identifier: "draftArtworkPreview")
                        }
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
        }
    }

    private var thumbnail: some View {
        ArtworkImage(artwork: item.draftArtwork, maximumPixelSize: 144, plainPlaceholder: true)
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private var chevron: some View {
        Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.system(size: typeSize.isAccessibilitySize ? 16 : 12, weight: .medium))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.displayTitle)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(typeSize.isAccessibilitySize || expanded ? nil : 1)
            if !item.metadataPreview.isEmpty {
                Text(item.metadataPreview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }
            let showFilename = item.fileName != item.displayTitle
            if showFilename || !expanded {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                    : AnyLayout(HStackLayout(spacing: 4))
                layout {
                    if showFilename {
                        Text(item.fileName)
                            .truncationMode(.middle)
                    }
                    if !expanded {
                        if showFilename && !typeSize.isAccessibilitySize { Text("·").accessibilityHidden(true) }
                        Text(item.changeSummary).layoutPriority(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(Color(uiColor: .secondaryLabel).opacity(0.8))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var fileActions: some View {
        if item.hasArtworkChange {
            Button(L10n.text("Keep original cover", "保留原封面"), action: resetCover)
                .disabled(isWorking)
                .accessibilityIdentifier("reviewResetArtwork_\(item.id)")
        }
        Button(L10n.text("Discard draft changes", "撤销此文件全部修改"), role: .destructive, action: discard)
            .disabled(isWorking)
    }

}
