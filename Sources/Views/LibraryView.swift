import SwiftUI

struct LibraryView: View {
    var body: some View {
        NavigationStack {
            LibraryContentsView()
                .navigationDestination(for: UUID.self) { id in
                    TrackEditorView(documentID: id)
                }
                .navigationDestination(for: AudioFolder.self) { folder in
                    LibraryContentsView(folder: folder)
                }
        }
    }
}

struct LibrarySearchView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var result: (request: Request, tracks: [AudioDocument])?

    private struct Request: Equatable {
        let query: String
        let revision: UInt64
    }

    private var placement: SearchFieldPlacement {
        if #available(iOS 26.0, *) { return .automatic }
        return .navigationBarDrawer(displayMode: .always)
    }

    var body: some View {
        let request = Request(query: query.trimmingCharacters(in: .whitespacesAndNewlines), revision: model.revision)
        // Keep the list steady while typing, but never show tracks from an older library.
        let matches = result?.request.revision == request.revision ? result?.tracks : nil
        let rows = request.query.isEmpty ? model.documents : matches
        NavigationStack {
            List {
                if let rows, !rows.isEmpty {
                    Section {
                        ForEach(rows) { document in
                            NavigationLink(value: document.id) {
                                AudioRow(document: document, candidateCount: model.candidates[document.id]?.count,
                                         issue: model.matchBatch?.issue(for: document.id), showsPath: true)
                            }
                            .accessibilityIdentifier("audioRow_\(document.fileName)")
                        }
                    } header: {
                        Text(request.query.isEmpty
                             ? L10n.text("All tracks · \(rows.count)", "全部曲目 · \(rows.count)")
                             : L10n.text("Results · \(rows.count)", "搜索结果 · \(rows.count)"))
                    }
                }
            }
            .overlay {
                if model.documents.isEmpty {
                    ContentUnavailableView(L10n.text("No music yet", "资料库暂无音乐"), systemImage: "music.note",
                                           description: Text(L10n.text("Import music from Home to search here.", "在首页导入音乐后，即可在这里搜索。")))
                } else if rows?.isEmpty == true && result?.request == request {
                    ContentUnavailableView(L10n.text("No matching tracks", "没有匹配的曲目"), systemImage: "magnifyingglass",
                                           description: Text(L10n.text("Try a different song, artist or file name.", "试试其他歌名、艺术家或文件名。")))
                        .accessibilityIdentifier("librarySearchNoResults")
                } else if rows == nil {
                    ProgressView()
                }
            }
            .navigationTitle(L10n.text("Search", "搜索"))
            .searchable(text: $query, placement: placement, prompt: L10n.text("Song, artist, album or file", "歌名、艺术家、专辑或文件名"))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .scrollDismissesKeyboard(.interactively)
            .navigationDestination(for: UUID.self) { id in
                TrackEditorView(documentID: id)
            }
            .task(id: request) {
                guard !request.query.isEmpty else {
                    result = nil
                    return
                }
                guard let tracks = try? await model.documents.matchingTracks(request.query), !Task.isCancelled else { return }
                result = (request, tracks)
            }
        }
    }
}

private struct LibraryContentsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.taskHidesBatchActions) private var taskHidesBatchActions
    @Environment(\.saveSummaryHidesLibraryBar) private var saveSummaryHidesLibraryBar
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var model: AppModel
    var folder: AudioFolder? = nil
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var selectedFolders: Set<String> = []
    @State private var review: ReviewRequest?
    @State private var showsFAQ = false
    @State private var showsMatchIssues = false
    @State private var expandsPending = false
    @State private var removalIDs: Set<UUID>?

    private var matchBatch: MatchBatch? {
        guard let batch = model.matchBatch, batch.folderID == folder?.id else { return nil }
        return batch
    }

    // The home page acts on the whole library; a folder acts only on its own files.
    private var scopeDocuments: [AudioDocument] {
        if let folder { return model.documents(in: folder) }
        return model.documents
    }
    private var group: LibraryGroup {
        if let folder { return model.groups.byFolder[folder.id] ?? LibraryGroup() }
        return model.groups.standalone
    }
    private var scopeIDs: Set<UUID> { folder == nil ? model.groups.ids : group.ids }
    private var scopeFolderIDs: Set<String> { folder == nil ? model.groups.folderIDs : [] }
    private var targetIDs: Set<UUID> {
        guard selecting else { return scopeIDs }
        var ids = selected
        for id in selectedFolders { ids.formUnion(model.groups.byFolder[id]?.ids ?? []) }
        return ids.intersection(scopeIDs)
    }
    private var allSelected: Bool { targetIDs == scopeIDs && selectedFolders == scopeFolderIDs }
    private var changedTargetIDs: [UUID] {
        let changed = folder == nil ? model.groups.changedIDs : group.changedIDs
        guard selecting else { return changed }
        let targets = targetIDs
        return changed.filter(targets.contains)
    }
    private var isEmpty: Bool {
        guard model.libraryLoadState == .ready else { return false }
        return folder == nil ? model.documents.isEmpty && model.folders.isEmpty : scopeDocuments.isEmpty
    }
    private var showsWelcome: Bool { folder == nil && isEmpty }
    private var showsRecognitionHint: Bool {
        model.libraryLoadState == .ready && model.startupDirectory == nil && !scopeDocuments.isEmpty
    }
    private var navigationTitleText: String {
        if showsWelcome { return "" }
        guard selecting else { return folder?.name ?? "MusTag" }
        let count = targetIDs.count
        let folderCount = selectedFolders.count
        if count == 0 && folderCount == 0 {
            return L10n.text("Select items", "选择项目")
        }
        if count == 0 {
            return L10n.text(folderCount == 1 ? "1 folder" : "\(folderCount) folders", "已选 \(folderCount) 个文件夹")
        }
        if #available(iOS 26.0, *) {
            return L10n.text("\(count) selected", "已选 \(count) 个文件")
        } else if folderCount > 0 {
            return L10n.text("\(count) selected · \(folderCount) folders", "已选 \(count) 个 · \(folderCount) 文件夹")
        }
        return L10n.text("\(count) selected", "已选 \(count) 个文件")
    }
    private var navigationSubtitleText: String {
        guard selecting else { return "" }
        let count = targetIDs.count
        let folderCount = selectedFolders.count
        if folderCount > 0 {
            if count == 0 {
                return L10n.text("0 audio files", "0 个音频文件")
            }
            return L10n.text(folderCount == 1 ? "1 folder" : "\(folderCount) folders", "含 \(folderCount) 个文件夹")
        }
        if let folder {
            return count == 0
                ? "\(folder.name) · " + L10n.text("\(scopeDocuments.count) files", "共 \(scopeDocuments.count) 个文件")
                : folder.name
        }
        if count == 0 {
            return L10n.text("\(scopeDocuments.count) files", "共 \(scopeDocuments.count) 个文件")
        }
        return ""
    }

    var body: some View {
        Group {
            if isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    let hasAudioSections = model.startupDirectory == nil && (!group.pending.isEmpty || !group.completed.isEmpty)
                    List {
                        if let batch = matchBatch {
                            Section {
                                MatchBatchCard(batch: batch, showIssues: { showsMatchIssues = true }) { ids in
                                    review = ReviewRequest(ids: ids)
                                }
                                .id("matchBatchCard")
                            }
                        }
                        if folder == nil, !model.folders.isEmpty {
                            Section {
                                ForEach(model.folders) { folder in
                                    folderRow(folder)
                                }
                            } header: {
                                Text(L10n.text("Folders", "文件夹"))
                            } footer: {
                                if showsRecognitionHint && !hasAudioSections {
                                    recognitionFooter
                                }
                            }
                        }
                        if let directory = model.startupDirectory {
                            if folder != nil || directory.standalone.files > 0 {
                                Section {
                                    ProgressView(L10n.text("Loading tracks…", "正在读取曲目…"))
                                        .accessibilityIdentifier("folderDetailsLoading")
                                } header: {
                                    if folder == nil {
                                        let count = directory.standalone.files
                                        Text(L10n.text("Individual files · \(count)", "独立文件 · \(count)"))
                                    }
                                }
                            }
                        } else {
                            groupedAudioSections(proxy)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .onChange(of: matchBatch?.runID) { _, run in
                        if run != nil { proxy.scrollTo("matchBatchCard", anchor: .top) }
                    }
                }
            }
        }
        .navigationTitle(navigationTitleText)
        .optionalNavigationSubtitle(navigationSubtitleText)
        .navigationBarTitleDisplayMode(showsWelcome ? .inline : .large)
        .navigationBarBackButtonHidden(folder != nil && selecting)
        .toolbar(selecting && !taskHidesBatchActions ? .hidden : .visible, for: .tabBar)
        .toolbar {
            if showsWelcome {
                welcomeBrandItem
            } else {
                if folder != nil, selecting {
                    ToolbarItem(placement: .topBarLeading) {
                        selectAllButton
                    }
                }
                if model.libraryLoadState == .ready && (!scopeDocuments.isEmpty || !scopeFolderIDs.isEmpty) {
                    ToolbarItem(placement: folder == nil ? .topBarLeading : .topBarTrailing) {
                        Button(selecting ? L10n.text("Done", "完成") : L10n.text("Select", "选择")) {
                            if !selecting {
                                model.dismissSaveSummary()
                            }
                            withAnimation(.snappy(duration: 0.22)) {
                                selecting.toggle()
                                selected = []
                                selectedFolders = []
                            }
                        }
                        .disabled(model.isWorking)
                        .accessibilityIdentifier("librarySelectButton")
                    }
                }
                if folder == nil, selecting {
                    ToolbarItem(placement: .topBarTrailing) {
                        selectAllButton
                    }
                } else if folder == nil, !isEmpty, model.libraryLoadState == .ready {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button(FAQView.title, systemImage: "questionmark.circle") { showsFAQ = true }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("libraryFAQButton")
                        addButton.disabled(model.isWorking)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            let hidesIdleBrowsingBar = !selecting && changedTargetIDs.isEmpty && saveSummaryHidesLibraryBar
            if !taskHidesBatchActions && !hidesIdleBrowsingBar && model.libraryLoadState == .ready && (!scopeDocuments.isEmpty || (selecting && !scopeFolderIDs.isEmpty)) {
                batchActions
            }
        }
        .onChange(of: model.saveSummary?.id) { _, id in
            if id != nil, selecting {
                withAnimation(.snappy(duration: 0.22)) {
                    selecting = false
                    selected = []
                    selectedFolders = []
                }
            }
        }
        .onChange(of: folder.map { current in model.folders.contains { $0.id == current.id } }, initial: true) { _, exists in
            if exists == false { dismiss() }
        }
        .onChange(of: scopeIDs) { _, ids in
            selected.formIntersection(ids)
            if ids.isEmpty && scopeFolderIDs.isEmpty { selecting = false }
        }
        .onChange(of: scopeFolderIDs) { _, ids in
            selectedFolders.formIntersection(ids)
            if ids.isEmpty && scopeIDs.isEmpty { selecting = false }
        }
        .navigationDestination(isPresented: $showsMatchIssues) { MatchIssuesView() }
        .sheet(item: $review) { request in ReviewSheet(documentIDs: request.ids) }
        .sheet(isPresented: $showsFAQ) { FAQView() }
        .sheet(isPresented: $model.isShowingImportSources) { ConnectionsView(isImportSheet: true) }
        .alert(
            L10n.text("Remove \(removalIDs?.count ?? 0) selected files?", "移除选中的 \(removalIDs?.count ?? 0) 个文件？"),
            isPresented: Binding(get: { removalIDs != nil }, set: { if !$0 { removalIDs = nil } }),
            presenting: removalIDs
        ) { ids in
            Button(L10n.text("Remove from list only", "仅从列表移除"), role: .destructive) {
                guard !model.isWorking else { return }
                model.remove(ids.intersection(scopeIDs))
                selected = []
                selectedFolders = []
                selecting = false
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier("confirmRemoveButton")
            Button(L10n.text("Cancel", "取消"), role: .cancel) { }
        } message: { _ in
            Text(L10n.text(
                "These files will be removed from the MusTag list and their unsaved changes discarded. Local audio files and their undo history will be kept.",
                "这些文件将从 MusTag 列表移除，尚未保存的修改将丢弃。本地音频文件和撤销记录会保留。"
            ))
        }
    }

    @ViewBuilder
    private func groupedAudioSections(_ proxy: ScrollViewProxy) -> some View {
        let pending = group.pending
        let completed = group.completed
        let canCollapse = !completed.isEmpty && !selecting
        let matching = model.matchBatch?.isRunning == true
        let pendingLabel = matching ? L10n.text("Tracks", "曲目") : L10n.text("To improve", "待完善")
        if !completed.isEmpty {
            Section {
                ForEach(completed) { document in audioRow(document) }
            } header: {
                HStack {
                    Label {
                        Text(L10n.text("Matched or complete", "已匹配或标签完整") + " · \(completed.count)")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("scrapedSectionHeader")
                    if !pending.isEmpty && !selecting {
                        Spacer()
                        Button {
                            expandsPending = true
                            proxy.scrollTo("pendingSection", anchor: .top)
                        } label: {
                            Label(pendingLabel + " \(pending.count)", systemImage: "arrow.down")
                                .font(.footnote)
                                .foregroundStyle(.indigo)
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("showPendingTracks")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .textCase(nil)
            } footer: {
                if showsRecognitionHint && pending.isEmpty { recognitionFooter }
            }
        }
        if !pending.isEmpty {
            Section {
                if !canCollapse || expandsPending {
                    ForEach(pending) { document in audioRow(document) }
                }
            } header: {
                let title = pendingLabel + " · \(pending.count)"
                Group {
                    if canCollapse {
                        Button {
                            expandsPending.toggle()
                        } label: {
                            HStack {
                                Text(title)
                                Spacer()
                                Image(systemName: expandsPending ? "chevron.up" : "chevron.down")
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityValue(expandsPending ? L10n.text("Expanded", "已展开") : L10n.text("Collapsed", "已折叠"))
                    } else {
                        Text(title)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .textCase(nil)
                .accessibilityIdentifier("pendingScrapeSectionHeader")
            } footer: {
                if showsRecognitionHint { recognitionFooter }
            }
            .id("pendingSection")
        }
    }

    private var recognitionFooter: some View {
        Text(model.recognitionHint)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }

    private var selectAllButton: some View {
        Button(allSelected ? L10n.text("Deselect all", "取消全选") : L10n.text("Select all", "全选")) {
            let deselect = allSelected
            selected = deselect ? [] : scopeIDs
            selectedFolders = deselect ? [] : scopeFolderIDs
        }
        .disabled(model.isWorking || model.isPreparingDeletion)
        .accessibilityIdentifier("selectAllButton")
    }

    @ToolbarContentBuilder
    private var welcomeBrandItem: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarLeading) { welcomeBrand }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarLeading) { welcomeBrand }
        }
    }

    private var welcomeBrand: some View {
        // Keep the wordmark visible when the navigation bar adapts toolbar labels.
        Label {
            Text("MusTag")
                .font(.system(.title3, design: .rounded).weight(.bold))
                .foregroundStyle(.primary)
        } icon: {
            Image(systemName: "tag.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.indigo)
        }
        .labelStyle(.titleAndIcon)
        .fixedSize(horizontal: true, vertical: false)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("MusTag")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("welcomeBrandLabel")
    }

    @ViewBuilder
    private var emptyState: some View {
        if folder != nil {
            ContentUnavailableView {
                Label(L10n.text("No audio files", "暂无音频文件"), systemImage: "folder")
            } description: {
                Text(L10n.text("This folder has no imported \(AudioFormats.english) files. Choose it again from the home page to refresh its contents.", "此文件夹中暂无已导入的 \(AudioFormats.chinese) 文件。可在首页重新选择此文件夹以刷新内容。"))
            }
            .accessibilityIdentifier("folderEmptyState")
        } else {
            WelcomeView(isImporting: model.isWorking,
                        onImport: { model.isShowingImportSources = true },
                        onShowFAQ: { showsFAQ = true })
        }
    }

    private func folderRow(_ folder: AudioFolder) -> some View {
        let group = model.groups.byFolder[folder.id]
        let counts = model.startupDirectory?.counts[folder.id]
        let count = counts?.files ?? group?.documents.count ?? 0
        let changedCount = counts?.changes ?? group?.changedIDs.count ?? 0
        let ids = group?.ids ?? []
        let selectedCount = selecting ? targetIDs.intersection(ids).count : 0
        let folderSelected = selectedFolders.contains(folder.id)
        return HStack(spacing: 12) {
            if selecting {
                Button {
                    if folderSelected {
                        selectedFolders.remove(folder.id)
                        selected.subtract(ids)
                    } else { selectedFolders.insert(folder.id) }
                } label: {
                    Image(systemName: folderSelected ? "checkmark.circle.fill" : selectedCount > 0 ? "minus.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(folderSelected || selectedCount > 0 ? Color.accentColor : .secondary)
                        .frame(minWidth: 32, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .disabled(model.isWorking || model.isPreparingDeletion)
                .accessibilityIdentifier("folderSelection_\(folder.name)")
                .accessibilityLabel(L10n.text("Select folder \(folder.name)", "选择文件夹“\(folder.name)”"))
                .accessibilityAddTraits(folderSelected ? [.isSelected] : [])
                .accessibilityValue(L10n.text("\(selectedCount) of \(ids.count) selected", "已选 \(selectedCount) 个，共 \(ids.count) 个"))
            }
            NavigationLink(value: folder) {
                HStack(spacing: 12) {
                    Image(systemName: "folder.fill")
                        .font(.title2)
                        .foregroundStyle(.indigo)
                        .frame(width: 44, height: 44)
                        .background(.indigo.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(folder.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(L10n.text("\(count) audio files", "\(count) 个音频文件"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if (model.groups.nameCounts[folder.name] ?? 0) > 1 {
                            Text(folder.url.deletingLastPathComponent().path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if changedCount > 0 {
                            Text(L10n.text("\(changedCount) changes to review", "\(changedCount) 个文件有待确认的修改"))
                                .font(.caption)
                                .foregroundStyle(.indigo)
                        }
                    }
                }
                .padding(.vertical, 3)
            }
            .accessibilityIdentifier("folderRow_\(folder.name)")
        }
        .swipeActions(allowsFullSwipe: false) {
            if !selecting, model.libraryLoadState == .ready {
                Button(role: .destructive) { model.prepareDeletion(folderIDs: [folder.id]) } label: {
                    Label(L10n.text("Delete local folder", "删除本地文件夹"), systemImage: "trash")
                }
                .disabled(!model.canDeleteLocalFiles)
                .accessibilityIdentifier("folderDelete_\(folder.name)")
            }
        }
        .contextMenu {
            if !selecting, model.libraryLoadState == .ready {
                if let exportable = AudioExportEligibility.exportableDocuments(in: folder, groups: model.groups) {
                    Button {
                        model.requestShare(documentIDs: exportable.map(\.id), collectionTitle: folder.name)
                    } label: {
                        Label(
                            L10n.text(
                                exportable.count == 1 ? "Share audio (1 file)" : "Share audio (\(exportable.count) files)",
                                "分享文件夹内音频（\(exportable.count) 首）"
                            ),
                            systemImage: "square.and.arrow.up"
                        )
                    }
                    .disabled(!model.canExportLocalFiles)
                    .accessibilityIdentifier("folderShare_\(folder.name)")

                    Divider()
                }
                Button(role: .destructive) { model.prepareDeletion(folderIDs: [folder.id]) } label: {
                    Label(L10n.text("Delete local folder", "删除本地文件夹"), systemImage: "trash")
                }
                .disabled(!model.canDeleteLocalFiles)
                Button { model.removeFolder(folder) } label: {
                    Label(L10n.text("Remove from list only", "仅从列表移除"), systemImage: "minus.circle")
                }
                .disabled(model.isWorking || model.isPreparingDeletion)
            }
        }
    }

    @ViewBuilder
    private func audioRow(_ document: AudioDocument) -> some View {
        let row = AudioRow(document: document, candidateCount: model.candidates[document.id]?.count,
                           issue: model.matchBatch?.issue(for: document.id))
        if selecting {
            Button {
                if selected.contains(document.id) { selected.remove(document.id) }
                else { selected.insert(document.id) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selected.contains(document.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected.contains(document.id) ? Color.accentColor : .secondary)
                    row
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isWorking)
            .accessibilityAddTraits(selected.contains(document.id) ? [.isSelected] : [])
            .accessibilityIdentifier("audioRow_\(document.fileName)")
        } else {
            NavigationLink(value: document.id) {
                row
            }
            .accessibilityIdentifier("audioRow_\(document.fileName)")
            .swipeActions(allowsFullSwipe: false) {
                Button(role: .destructive) { model.prepareDeletion(documentIDs: [document.id]) } label: {
                    Label(L10n.text("Delete local file", "删除本地文件"), systemImage: "trash")
                }
                .disabled(!model.canDeleteLocalFiles)
                .accessibilityIdentifier("songDelete_\(document.fileName)")
            }
            .contextMenu {
                if AudioExportEligibility.canExport(document) {
                    Button {
                        model.requestOpenInOtherApp(documentID: document.id)
                    } label: {
                        Label(L10n.text("Open in other app", "使用其他应用打开"), systemImage: "arrow.up.forward.app")
                    }
                    .disabled(!model.canExportLocalFiles)
                    .accessibilityIdentifier("songOpenInOtherApp_\(document.fileName)")

                    Button {
                        model.requestShare(documentIDs: [document.id])
                    } label: {
                        Label(L10n.text("Share", "分享"), systemImage: "square.and.arrow.up")
                    }
                    .disabled(!model.canExportLocalFiles)
                    .accessibilityIdentifier("songShare_\(document.fileName)")

                    Divider()
                }
                Button {
                    model.fetchLyrics([document.id], respectScrapeScope: false)
                } label: {
                    Label(L10n.text("Match lyrics", "匹配歌词"), systemImage: "text.quote")
                }
                .disabled(model.isWorking)
                .accessibilityIdentifier("songMatchLyrics_\(document.fileName)")
                Button(role: .destructive) { model.prepareDeletion(documentIDs: [document.id]) } label: {
                    Label(L10n.text("Delete local file", "删除本地文件"), systemImage: "trash")
                }
                .disabled(!model.canDeleteLocalFiles)
                Button { removalIDs = [document.id] } label: {
                    Label(L10n.text("Remove from list only", "仅从列表移除"), systemImage: "minus.circle")
                }
                .disabled(model.isWorking || model.isPreparingDeletion)
            }
        }
    }

    @ViewBuilder
    private var batchActions: some View {
        let targets = targetIDs
        let changed = changedTargetIDs
        Group {
            if selecting {
                selectionActionBar(targets: targets, changed: changed)
            } else {
                browsingActionBar(targets: targets, changed: changed)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, selecting ? 10 : 8)
    }

    private func match(_ targets: Set<UUID>) {
        model.identify(targets, automaticallyApply: true, respectScrapeScope: true, folderID: folder?.id)
    }

    private func selectionActionBar(targets: Set<UUID>, changed: [UUID]) -> some View {
        let canRemove = !targets.isEmpty && !model.isPreparingDeletion
        let canDelete = (!selected.isEmpty || !selectedFolders.isEmpty) && model.canDeleteLocalFiles
        let canCleanup = canRemove || canDelete
        let exportable = AudioExportEligibility.exportableDocuments(for: targets, in: scopeDocuments)
        return FloatingGlassGroup(spacing: 10) {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 10) {
                    if !changed.isEmpty {
                        selectionReviewButton(changed: changed)
                    }
                    HStack(spacing: 10) {
                        cleanupMenuButton(targets: targets, canRemove: canRemove, canDelete: canDelete, canCleanup: canCleanup)
                        selectionLyricsButton(targets: targets)
                        selectionIdentifyButton(targets: targets, compact: false)
                        if let exportable {
                            selectionExportButton(for: exportable)
                        }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    cleanupMenuButton(targets: targets, canRemove: canRemove, canDelete: canDelete, canCleanup: canCleanup)
                    selectionLyricsButton(targets: targets)
                    if changed.isEmpty {
                        selectionIdentifyButton(targets: targets, compact: false)
                        if let exportable {
                            selectionExportButton(for: exportable)
                        }
                    } else {
                        selectionIdentifyButton(targets: targets, compact: true)
                        selectionReviewButton(changed: changed)
                    }
                }
            }
        }
    }

    private func selectionLyricsButton(targets: Set<UUID>) -> some View {
        let enabled = !targets.isEmpty
        return Button {
            model.fetchLyrics(targets, respectScrapeScope: true)
        } label: {
            Image(systemName: "text.quote")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(enabled ? Color.indigo : Color.secondary.opacity(0.45))
                .frame(width: 50, height: 50)
                .floatingGlassCircle(colorScheme: colorScheme, interactive: enabled)
                .contentShape(Circle())
        }
        .buttonStyle(FloatingGlassButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(L10n.text("Fetch lyrics", "仅刮削歌词"))
        .accessibilityIdentifier("fetchLyricsButton")
    }

    @ViewBuilder
    private func selectionExportButton(for exportable: [AudioDocument]) -> some View {
        let enabled = model.canExportLocalFiles
        let circleIcon = Image(systemName: "square.and.arrow.up")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(enabled ? Color.indigo : Color.secondary.opacity(0.45))
            .frame(width: 50, height: 50)
            .floatingGlassCircle(colorScheme: colorScheme, interactive: enabled)
            .contentShape(Circle())
        if exportable.count == 1, let single = exportable.first {
            Menu {
                Button {
                    model.requestOpenInOtherApp(documentID: single.id)
                } label: {
                    Label(L10n.text("Open in other app", "使用其他应用打开"), systemImage: "arrow.up.forward.app")
                }
                .disabled(!enabled)
                .accessibilityIdentifier("batchOpenInOtherAppButton")

                Button {
                    model.requestShare(documentIDs: [single.id])
                } label: {
                    Label(L10n.text("Share", "分享"), systemImage: "square.and.arrow.up")
                }
                .disabled(!enabled)
                .accessibilityIdentifier("batchShareOptionButton")
            } label: {
                circleIcon
            }
            .disabled(!enabled)
            .accessibilityLabel(L10n.text("Open or share selected file", "打开或分享所选文件"))
            .accessibilityIdentifier("batchExportMenu")
        } else {
            Button {
                let title: String?
                if let folder {
                    title = folder.name
                } else if selectedFolders.count == 1, selected.isEmpty, let folderID = selectedFolders.first {
                    title = model.folders.first { $0.id == folderID }?.name
                } else {
                    title = nil
                }
                model.requestShare(documentIDs: exportable.map(\.id), collectionTitle: title)
            } label: {
                circleIcon
            }
            .buttonStyle(FloatingGlassButtonStyle())
            .disabled(!enabled)
            .accessibilityLabel(L10n.text("Share \(exportable.count) files", "分享 \(exportable.count) 个文件"))
            .accessibilityIdentifier("batchShareButton")
        }
    }

    private func cleanupMenuButton(targets: Set<UUID>, canRemove: Bool, canDelete: Bool, canCleanup: Bool) -> some View {
        Menu {
            Button {
                removalIDs = targets
            } label: {
                Label(L10n.text("Remove from list only", "仅从列表移除"), systemImage: "minus.circle")
            }
            .disabled(!canRemove)
            .accessibilityIdentifier("batchRemoveButton")

            Button(role: .destructive) {
                model.prepareDeletion(documentIDs: selected.intersection(scopeIDs), folderIDs: selectedFolders)
            } label: {
                Label(L10n.text("Permanently delete from device…", "从本机永久删除…"), systemImage: "trash")
            }
            .tint(.red)
            .disabled(!canDelete)
            .accessibilityIdentifier("batchDeleteButton")
        } label: {
            Image(systemName: "trash")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(canCleanup ? Color.red : Color.secondary.opacity(0.45))
                .frame(width: 50, height: 50)
                .floatingGlassCircle(colorScheme: colorScheme, interactive: canCleanup)
                .contentShape(Circle())
        }
        .disabled(!canCleanup)
        .accessibilityLabel(L10n.text("Remove or delete selected items", "移除或删除所选项目"))
        .accessibilityIdentifier("batchCleanupMenu")
    }

    @ViewBuilder
    private func selectionIdentifyButton(targets: Set<UUID>, compact: Bool) -> some View {
        let enabled = !targets.isEmpty
        if compact {
            Button {
                match(targets)
            } label: {
                Image(systemName: "waveform")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(enabled ? Color.indigo : Color.secondary.opacity(0.45))
                    .frame(width: 50, height: 50)
                    .floatingGlassCircle(colorScheme: colorScheme, interactive: enabled)
                    .contentShape(Circle())
            }
            .buttonStyle(FloatingGlassButtonStyle())
            .disabled(!enabled)
            .accessibilityLabel(L10n.text("Auto-match", "自动匹配"))
            .accessibilityIdentifier("identifyButton")
        } else {
            Button {
                match(targets)
            } label: {
                Label(
                    enabled
                        ? L10n.text("Auto-match (\(targets.count))", "自动匹配 (\(targets.count))")
                        : L10n.text("Auto-match", "自动匹配"),
                    systemImage: "waveform"
                )
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(enabled ? Color.white : Color.secondary.opacity(0.6))
                .frame(maxWidth: .infinity, minHeight: 50)
                .padding(.horizontal, 16)
                .floatingGlassCapsule(colorScheme: colorScheme, tint: enabled ? .indigo : nil, interactive: enabled)
                .contentShape(Capsule())
            }
            .buttonStyle(FloatingGlassButtonStyle())
            .disabled(!enabled)
            .accessibilityIdentifier("identifyButton")
        }
    }

    private func selectionReviewButton(changed: [UUID]) -> some View {
        Button {
            review = ReviewRequest(ids: changed)
        } label: {
            Text(L10n.text("Review \(changed.count)", "预览修改 \(changed.count)"))
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 50)
                .padding(.horizontal, 16)
                .floatingGlassCapsule(colorScheme: colorScheme, tint: .indigo, interactive: true)
                .contentShape(Capsule())
        }
        .buttonStyle(FloatingGlassButtonStyle())
        .accessibilityIdentifier("reviewButton")
    }

    private func browsingActionBar(targets: Set<UUID>, changed: [UUID]) -> some View {
        let summaryText = changed.isEmpty
            ? (folder == nil
               ? L10n.text("Library · \(targets.count) files", "全部资料库 · \(targets.count) 个文件")
               : L10n.text("Folder · \(targets.count) files", "当前文件夹 · \(targets.count) 个文件"))
            : L10n.text("\(changed.count) to review", "\(changed.count) 个待保存")

        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    browsingStatusLabel(text: summaryText, hasChanges: !changed.isEmpty)
                    if !changed.isEmpty {
                        browsingReviewPill(changed: changed, fullWidth: true)
                    }
                    browsingIdentifyPill(targets: targets, prominent: changed.isEmpty, fullWidth: true)
                    browsingLyricsPill(targets: targets)
                }
                .padding(14)
                .floatingGlassContainer(colorScheme: colorScheme, capsule: false)
            } else {
                HStack(spacing: 8) {
                    browsingStatusLabel(text: summaryText, hasChanges: !changed.isEmpty)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    browsingLyricsIconButton(targets: targets)
                    if changed.isEmpty {
                        browsingIdentifyPill(targets: targets, prominent: true, fullWidth: false)
                    } else {
                        Button {
                            match(targets)
                        } label: {
                            Image(systemName: "waveform")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 34, height: 34)
                                .background(Color(uiColor: .secondarySystemFill), in: Circle())
                                .frame(minWidth: 40, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(FloatingGlassButtonStyle())
                        .disabled(targets.isEmpty)
                        .accessibilityLabel(L10n.text("Auto-match", "自动匹配"))
                        .accessibilityIdentifier("identifyButton")

                        browsingReviewPill(changed: changed, fullWidth: false)
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 8)
                .frame(minHeight: 54)
                .floatingGlassContainer(colorScheme: colorScheme, capsule: true)
            }
        }
    }

    private func browsingStatusLabel(text: String, hasChanges: Bool) -> some View {
        HStack(spacing: 8) {
            if hasChanges {
                Circle()
                    .fill(.indigo)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.subheadline.weight(hasChanges ? .medium : .regular))
                .monospacedDigit()
                .foregroundStyle(hasChanges ? .primary : .secondary)
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.82)
        }
    }

    private func browsingLyricsIconButton(targets: Set<UUID>) -> some View {
        Button {
            model.fetchLyrics(targets, respectScrapeScope: true)
        } label: {
            Image(systemName: "text.quote")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(Color(uiColor: .secondarySystemFill), in: Circle())
                .frame(minWidth: 40, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(FloatingGlassButtonStyle())
        .disabled(targets.isEmpty)
        .accessibilityLabel(L10n.text("Fetch lyrics", "仅刮削歌词"))
        .accessibilityIdentifier("fetchLyricsButton")
    }

    private func browsingLyricsPill(targets: Set<UUID>) -> some View {
        Button {
            model.fetchLyrics(targets, respectScrapeScope: true)
        } label: {
            Label(L10n.text("Fetch lyrics", "仅刮削歌词"), systemImage: "text.quote")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(uiColor: .secondarySystemFill), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(FloatingGlassButtonStyle())
        .disabled(targets.isEmpty)
        .accessibilityIdentifier("fetchLyricsButton")
    }

    private func browsingIdentifyPill(targets: Set<UUID>, prominent: Bool, fullWidth: Bool) -> some View {
        Button {
            match(targets)
        } label: {
            Label(L10n.text("Auto-match", "自动匹配"), systemImage: "waveform")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(prominent ? Color.indigo : Color(uiColor: .secondarySystemFill), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(FloatingGlassButtonStyle())
        .disabled(targets.isEmpty)
        .contextMenu {
            Button {
                match(targets)
            } label: {
                Label(L10n.text("Auto-match tags & lyrics", "自动匹配标签与歌词"), systemImage: "waveform")
            }
            Button {
                model.fetchLyrics(targets, respectScrapeScope: true)
            } label: {
                Label(L10n.text("Fetch lyrics only", "仅刮削歌词"), systemImage: "text.quote")
            }
        }
        .accessibilityIdentifier("identifyButton")
    }

    private func browsingReviewPill(changed: [UUID], fullWidth: Bool) -> some View {
        Button {
            review = ReviewRequest(ids: changed)
        } label: {
            Text(L10n.text("Review \(changed.count)", "预览修改 \(changed.count)"))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.indigo, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(FloatingGlassButtonStyle())
        .accessibilityIdentifier("reviewButton")
    }

    private var addButton: some View {
        Button { model.isShowingImportSources = true } label: {
            Label(L10n.text("Add audio", "添加音频"), systemImage: "plus")
        }
        .accessibilityIdentifier("addAudioButton")
    }
}

struct FloatingGlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

struct FloatingGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

extension View {
    @ViewBuilder
    func optionalNavigationSubtitle(_ subtitle: String) -> some View {
        if #available(iOS 26.0, *) {
            self.navigationSubtitle(subtitle)
        } else {
            self
        }
    }

    @ViewBuilder
    func floatingGlassContainer(colorScheme: ColorScheme, capsule: Bool) -> some View {
        if #available(iOS 26.0, *) {
            if capsule {
                self.glassEffect(.regular, in: .capsule)
            } else {
                self.glassEffect(.regular, in: .rect(cornerRadius: 24))
            }
        } else if capsule {
            self.background {
                Capsule()
                    .fill(.regularMaterial)
                    .overlay {
                        Capsule().strokeBorder(
                            colorScheme == .dark ? .white.opacity(0.22) : .black.opacity(0.08),
                            lineWidth: 0.5
                        )
                    }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 8, y: 3)
            }
        } else {
            self.background {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(
                            colorScheme == .dark ? .white.opacity(0.22) : .black.opacity(0.08),
                            lineWidth: 0.5
                        )
                    }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 8, y: 3)
            }
        }
    }

    @ViewBuilder
    func floatingGlassCircle(colorScheme: ColorScheme, interactive: Bool) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: .circle)
        } else {
            self.background {
                Circle()
                    .fill(.regularMaterial)
                    .overlay {
                        Circle().strokeBorder(
                            colorScheme == .dark ? .white.opacity(0.22) : .black.opacity(0.08),
                            lineWidth: 0.5
                        )
                    }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 8, y: 3)
            }
        }
    }

    @ViewBuilder
    func floatingGlassCapsule(colorScheme: ColorScheme, tint: Color?, interactive: Bool) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                self.glassEffect(interactive ? .regular.tint(tint).interactive() : .regular.tint(tint), in: .capsule)
            } else {
                self.glassEffect(interactive ? .regular.interactive() : .regular, in: .capsule)
            }
        } else {
            self.background {
                if let tint {
                    Capsule()
                        .fill(tint)
                        .shadow(color: tint.opacity(0.28), radius: 8, y: 3)
                } else {
                    Capsule()
                        .fill(.regularMaterial)
                        .overlay {
                            Capsule().strokeBorder(
                                colorScheme == .dark ? .white.opacity(0.22) : .black.opacity(0.08),
                                lineWidth: 0.5
                            )
                        }
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 8, y: 3)
                }
            }
        }
    }
}

private struct AudioRow: View {
    let document: AudioDocument
    let candidateCount: Int?
    let issue: MatchBatch.Issue?
    var showsPath = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ArtworkImage(artwork: document.draftArtwork, maximumPixelSize: 144)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if showsPath {
                    if document.displayPath != title {
                        Text(document.displayPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } else if !missingMetadataLabels.isEmpty {
                    MissingMetadataBadges(labels: missingMetadataLabels)
                        .padding(.top, 3)
                }
                if document.draftLyrics != nil || document.hasLyricsChanges {
                    LyricsStatusBadge(document: document)
                }
                if let error = document.error {
                    let failed = issue == .failed || (issue == nil && candidateCount == nil && !document.isScraped)
                    Label(issue?.title ?? error, systemImage: failed ? "exclamationmark.circle" : "info.circle")
                        .font(.caption)
                        .foregroundStyle(failed ? Color.red : .secondary)
                        .lineLimit(2)
                } else if document.hasChanges {
                    Text(L10n.text("Changes to review", "有待确认的修改"))
                        .font(.caption)
                        .foregroundStyle(.indigo)
                } else if let candidateCount, candidateCount > 1 {
                    Text(L10n.text("\(candidateCount) matches · choose a release", "\(candidateCount) 个匹配 · 请选择版本"))
                        .font(.caption)
                        .foregroundStyle(.indigo)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
    }

    private var title: String {
        let title = document.draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? document.fileName : title
    }

    private var missingMetadataLabels: [String] {
        (document.isMissingArtwork ? [L10n.text("Cover", "封面")] : [])
            + document.missingTagFields.map(\.label)
    }

    private var subtitle: String {
        let values = [document.draft.artist, document.draft.album]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !values.isEmpty { return values.joined(separator: " · ") }
        let minutes = Int(document.duration) / 60
        let seconds = Int(document.duration) % 60
        return document.url.pathExtension.uppercased() + (document.duration > 0 ? String(format: " · %d:%02d", minutes, seconds) : "")
    }
}

private struct MissingMetadataBadges: View {
    let labels: [String]
    @Environment(\.colorScheme) private var colorScheme

    private var tint: Color {
        colorScheme == .dark
            ? Color(red: 1, green: 0.77, blue: 0.38)
            : Color(red: 0.48, green: 0.28, blue: 0.04)
    }

    var body: some View {
        MetadataBadgeLayout(spacing: 5) {
            Text(L10n.text("Missing", "待补充"))
                .foregroundStyle(.secondary)
                .padding(.vertical, 3)
            ForEach(labels, id: \.self) { label in
                Text(label)
                    .foregroundStyle(tint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(tint.opacity(colorScheme == .dark ? 0.14 : 0.08), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(tint.opacity(0.18), lineWidth: 0.5)
                    }
            }
        }
        .font(.caption2.weight(.medium))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Missing metadata", "缺失元数据"))
        .accessibilityValue(labels.joined(separator: L10n.text(", ", "、")))
    }
}

/// Keep every field visible, including in selection mode and at larger text sizes.
private struct MetadataBadgeLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrangement(width: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated() {
            let frame = result.frames[index]
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let limit = max(0, width ?? .infinity)
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = subview.sizeThatFits(ProposedViewSize(width: min(ideal.width, limit), height: nil))
            if x > 0 && x + size.width > limit {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: usedWidth, height: y + rowHeight), frames)
    }
}

struct ReviewRequest: Identifiable {
    let id = UUID()
    let ids: [UUID]
}
