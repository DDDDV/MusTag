import SwiftUI

struct ConnectionsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: ConnectionStore
    @EnvironmentObject private var downloads: ConnectionDownloads
    @Environment(\.dismiss) private var dismiss
    var isImportSheet = false
    @State private var picker: AudioPickerMode?
    @State private var editing: RemoteConnection?
    @State private var removing: RemoteConnection?
    @State private var addingServer = false

    private var busy: Bool { downloads.isRunning || model.isImportingLocalFiles || model.isWorking }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.connections) { connection in
                        NavigationLink { RemoteBrowserView(connection: connection, downloads: downloads) } label: {
                            SavedConnectionLabel(connection: connection)
                        }
                        .accessibilityIdentifier("savedConnection_\(connection.id)")
                        .swipeActions {
                            Button(L10n.text("Remove", "移除"), role: .destructive) { removing = connection }
                            Button(L10n.text("Edit", "编辑")) { editing = connection }
                        }
                        .contextMenu {
                            Button(L10n.text("Edit connection", "编辑连接")) { editing = connection }
                            Button(L10n.text("Remove connection", "移除连接"), role: .destructive) { removing = connection }
                        }
                    }
                    Button(L10n.text("Add NAS or server", "添加 NAS 或服务器")) { addingServer = true }
                        .accessibilityIdentifier("addServerButton")
                } header: {
                    Text(L10n.text("NAS & servers", "NAS 与服务器"))
                } footer: {
                    if store.connections.isEmpty {
                        Text(L10n.text("Connect to browse and download your music.", "连接后即可浏览和下载音乐。"))
                    }
                }
                Section {
                    importButton(.files, title: L10n.text("Import files", "导入文件"))
                    importButton(.folder, title: L10n.text("Import folder", "导入文件夹"))
                    NavigationLink { WiFiImportView() } label: {
                        Text(L10n.text("Wi-Fi Transfer", "Wi-Fi 传歌"))
                    }.accessibilityIdentifier("connectionWiFiButton")
                    NavigationLink { LocalMusicFilesView() } label: {
                        Text(L10n.text("Local music folder", "本机音乐文件夹"))
                    }.accessibilityIdentifier("connectionLocalFolderButton")
                } header: { Text(L10n.text("Local sources", "本地来源")) }
                footer: {
                    let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
                    Text(L10n.text("Files are copied here for editing. Find them in Files → On My \(device) → MusTag.",
                                   "导入后仅编辑本机副本。文件位于“文件”→“我的 \(device)”→ MusTag。"))
                }
                if let error = store.error { Text(error).foregroundStyle(.red).font(.footnote) }
            }
            .listStyle(.insetGrouped)
            .disabled(busy)
            .navigationTitle(isImportSheet ? L10n.text("Import music", "导入音乐") : L10n.text("Connections", "连接"))
            .toolbar {
                if isImportSheet {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.text("Done", "完成")) { dismiss() }
                            .accessibilityIdentifier("importSourcesDoneButton")
                    }
                }
            }
            .sheet(item: $picker) { mode in
                AudioDocumentPicker(mode: mode, onPick: { urls in model.importFiles(urls); picker = nil }, onCancel: { picker = nil })
            }
            .sheet(isPresented: $addingServer) {
                ServerDiscoveryView(store: store) { addingServer = false }
            }
            .sheet(item: $editing) { connection in
                NavigationStack {
                    ServerConfigurationView(existing: connection, store: store) { editing = nil }
                }
                .tint(.blue)
            }
            .confirmationDialog(L10n.text("Remove this connection?", "移除此连接？"), isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible, presenting: removing) { connection in
                Button(L10n.text("Remove connection", "移除连接"), role: .destructive) {
                    do { try store.remove(connection) } catch { store.error = error.localizedDescription }
                }
            } message: { _ in Text(L10n.text("Downloaded files and local edits will be kept.", "已下载的文件和本地修改会保留。")) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isImportSheet, let state = ActiveTaskBannerState.current(model: model, downloads: downloads) {
                ActiveTaskBanner(state: state)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
        .tint(.blue)
        .localDeletionConfirmation(isEnabled: isImportSheet)
        .libraryNotice(isEnabled: isImportSheet)
        .audioExportFallbackAlert(isEnabled: isImportSheet)
    }

    private func importButton(_ mode: AudioPickerMode, title: String) -> some View {
        Button(title) { picker = mode }
            .foregroundStyle(.primary)
            .accessibilityIdentifier(mode == .files ? "connectionFilesButton" : "connectionFolderButton")
    }
}

private struct SavedConnectionLabel: View {
    let connection: RemoteConnection

    var body: some View {
        let endpoint = try? ConnectionAddress.parse(connection.address)
        VStack(alignment: .leading, spacing: 3) {
            Text(connection.name).foregroundStyle(.primary)
            let note = ConnectionSecurityText.note(kind: connection.kind, scheme: endpoint?.scheme,
                                                   host: endpoint?.host, customTrust: connection.certificatePin != nil)
            Text([subtitle(endpoint), note].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func subtitle(_ endpoint: ConnectionAddress?) -> String {
        guard let endpoint else { return connection.kind.title }
        let host = endpoint.host.contains(":") ? "[\(endpoint.host)]" : endpoint.host
        let address = host + (endpoint.port.map { ":\($0)" } ?? "") + (endpoint.path == "/" ? "" : endpoint.path)
        if connection.name == endpoint.host + " · " + connection.kind.title {
            let scheme = endpoint.scheme ?? ""
            return [scheme.uppercased() == connection.kind.title ? nil : ConnectionSecurityText.transport(scheme, host: endpoint.host),
                    (endpoint.port ?? ConnectionAddress.standardPort(for: scheme)).map(String.init),
                    endpoint.path.isEmpty || endpoint.path == "/" ? nil : endpoint.path]
                .compactMap { $0 }.joined(separator: " · ")
        }
        return connection.name == connection.kind.title ? address : connection.kind.title + " · " + address
    }
}

private struct RemoteBrowserView: View {
    @EnvironmentObject private var model: AppModel
    let connection: RemoteConnection
    @ObservedObject var downloads: ConnectionDownloads
    var folder: RemoteFile?
    @State var provider: (any RemoteFileProvider)?
    @State private var entries: [RemoteFile] = []
    @State private var selected: Set<String> = []
    @State private var activeBatchID: UUID?
    @State private var loading = true
    @State private var error: String?

    private var controlsDisabled: Bool {
        loading || downloads.isRunning || model.isImportingLocalFiles || model.isWorking
    }
    private var finishedBatch: ConnectionDownloads.BatchResult? {
        guard let batch = downloads.completedBatch, batch.id == activeBatchID,
              !model.isImportingDownload(batch.id) else { return nil }
        return batch
    }

    var body: some View {
        List {
            Section {
                Text(L10n.text("Select files or folders to download. Only local copies will be edited.", "选择文件或文件夹下载，之后仅编辑本机副本。"))
                    .font(.footnote).foregroundStyle(.secondary)
                if loading { ProgressView(L10n.text("Loading…", "正在读取…")) }
                if let error {
                    Text(error).foregroundStyle(.red)
                    Button(L10n.text("Retry", "重试")) { Task { await load() } }
                        .disabled(controlsDisabled)
                }
                if !loading && error == nil && entries.isEmpty { Text(L10n.text("This folder is empty.", "此文件夹为空。")) }
            }
            Section {
                ForEach(entries) { file in
                    HStack(spacing: 12) {
                        Button { toggle(file) } label: {
                            Image(systemName: selected.contains(file.id) ? "checkmark.circle.fill" : "circle").font(.title3).frame(width: 28, height: 32)
                        }.buttonStyle(.plain)
                            .accessibilityLabel(L10n.text("Select ", "选择 ") + file.name)
                            .disabled(!selectable(file))
                        if file.isDirectory, let provider, file.unavailableReason == nil {
                            NavigationLink {
                                RemoteBrowserView(connection: connection, downloads: downloads, folder: file, provider: provider)
                            } label: { entryLabel(file) }
                        } else {
                            Button { toggle(file) } label: { entryLabel(file) }
                                .buttonStyle(.plain).disabled(!selectable(file))
                        }
                    }
                    .disabled(controlsDisabled)
                }
            }
        }
        .navigationTitle(folder?.name ?? connection.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(L10n.text("Select all", "全选")) { selected = Set(entries.filter(selectable).map(\.id)) }
                    .disabled(controlsDisabled)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !downloads.isRunning && !model.isImportingLocalFiles && !model.isWorking,
               downloads.summary == nil || !selected.isEmpty {
                Button {
                    guard let provider else { return }
                    activeBatchID = downloads.start(connection: connection, provider: provider,
                                                    entries: entries.filter { selected.contains($0.id) }, parent: folder)
                } label: {
                    Text(L10n.text("Download selected (\(selected.count))", "下载所选（\(selected.count)）"))
                }
                .buttonStyle(PreviewPrimaryButtonStyle())
                .disabled(selected.isEmpty || loading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .accessibilityIdentifier("downloadSelectedButton")
            }
        }
        .task { await load() }
        .refreshable { if !controlsDisabled { await load() } }
        .onChange(of: finishedBatch, initial: true) { _, batch in
            guard let batch else { return }
            if batch.clearsSelection { selected.removeAll() }
            activeBatchID = nil
        }
    }

    private func selectable(_ file: RemoteFile) -> Bool { file.unavailableReason == nil && (file.isDirectory || file.isSupportedAudio) }
    private func toggle(_ file: RemoteFile) {
        guard selectable(file) else { return }
        if selected.contains(file.id) { selected.remove(file.id) } else { selected.insert(file.id) }
    }
    private func entryLabel(_ file: RemoteFile) -> some View {
        HStack(spacing: 10) {
            Image(systemName: file.isDirectory ? "folder.fill" : "music.note").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name).foregroundStyle(.primary).lineLimit(2)
                if let reason = file.unavailableReason { Text(reason).font(.caption).foregroundStyle(.secondary) }
                else if !file.isDirectory && !file.isSupportedAudio {
                    Text(L10n.text("Supports \(AudioFormats.english)", "支持 \(AudioFormats.chinese)")).font(.caption).foregroundStyle(.secondary)
                } else if let size = file.size {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            if provider == nil { provider = try ConnectionProviderFactory.make(connection, password: ConnectionPasswordStore.password(for: connection.id)) }
            guard let provider else { return }
            let result = try await provider.listDirectory(path: folder?.id ?? "/")
            try Task.checkCancellation()
            entries = result.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            selected.formIntersection(Set(entries.filter(selectable).map(\.id)))
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct LocalMusicFilesView: View {
    @Environment(\.taskHidesBatchActions) private var taskHidesBatchActions
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    var directory: URL? = nil
    @State private var entries: [LocalFileEntry] = []
    @State private var selected: Set<String> = []
    @State private var selecting = false
    @State private var loading = true
    @State private var loadError: String?
    @State private var trashBytes: Int64?
    private var currentDirectory: URL { directory ?? model.localLibraryDirectory }
    private var allIDs: Set<String> { Set(entries.map(\.id)) }

    var body: some View {
        List {
            if directory == nil {
                if let trashBytes, trashBytes > 0 {
                    Section { RecentlyDeletedNotice(bytes: trashBytes) }
                }
                Section {
                    Text(L10n.text("Browse local files, including audio removed from the library list. Deleting a file here permanently removes the local copy.", "这里也能找到仅从资料库列表移除的音频。在此删除文件会永久移除本地副本。"))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button(L10n.text("Refresh local files", "刷新本地文件")) {
                        model.enqueueLocalImports([model.localLibraryDirectory])
                        Task { await reload() }
                    }
                    .disabled(model.isWorking || model.isPreparingDeletion)
                    .accessibilityIdentifier("refreshLocalFilesButton")
                }
            }
            if loading {
                ProgressView(L10n.text("Loading files…", "正在读取文件…"))
            } else if let loadError {
                Text(loadError).foregroundStyle(.secondary)
            } else if entries.isEmpty {
                ContentUnavailableView(L10n.text("No local files", "暂无本地文件"), systemImage: "folder")
                    .accessibilityIdentifier("localFilesEmptyState")
            } else {
                if selecting {
                    Section {
                        HStack {
                            Text(L10n.text("\(selected.count) selected", "已选 \(selected.count) 项"))
                                .accessibilityIdentifier("localFilesSelectedCount")
                            Spacer()
                            Button(selected == allIDs ? L10n.text("Deselect all", "取消全选") : L10n.text("Select all", "全选")) {
                                selected = selected == allIDs ? [] : allIDs
                            }
                            .disabled(model.isWorking || model.isPreparingDeletion)
                            .accessibilityIdentifier("localFilesSelectAllButton")
                        }
                    }
                }
                Section {
                    ForEach(entries) { entry in localRow(entry) }
                } footer: {
                    Text(L10n.text("Deleting a folder also deletes all its subfolders and local contents. Server files are unaffected.", "删除文件夹会同时删除其中的全部子文件夹和本地内容，不影响服务器上的文件。"))
                }
            }
        }
        .navigationTitle(directory?.lastPathComponent ?? L10n.text("Local files", "本地文件"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(selecting ? L10n.text("Done", "完成") : L10n.text("Select", "选择")) {
                    if !selecting {
                        model.dismissSaveSummary()
                    }
                    selecting.toggle()
                    selected = []
                }
                .disabled(entries.isEmpty || model.isWorking || model.isPreparingDeletion)
                .accessibilityIdentifier("localFilesSelectButton")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting && !taskHidesBatchActions {
                let selectedEntries = entries.filter { selected.contains($0.id) }
                let selectedURLs = selectedEntries.map(\.url)
                let canShowExport = !selectedEntries.isEmpty && selectedEntries.allSatisfy(canShare)
                let isSingleFile = selectedEntries.count == 1 && !selectedEntries[0].isDirectory
                HStack(spacing: 12) {
                    Button(role: .destructive) {
                        model.prepareDeletion(urls: selectedURLs)
                    } label: {
                        Label(canShowExport ? L10n.text("Delete", "删除") : L10n.text("Delete selected items", "删除所选文件与文件夹"),
                              systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).tint(.red).controlSize(.large)
                    .disabled(selected.isEmpty || !model.canDeleteLocalFiles)
                    .accessibilityLabel(L10n.text("Delete selected items", "删除所选文件与文件夹"))
                    .accessibilityIdentifier("localFilesBatchDeleteButton")

                    if canShowExport {
                        if isSingleFile, let single = selectedEntries.first {
                            Menu {
                                Button {
                                    model.requestOpenInOtherApp(localURL: single.url)
                                } label: {
                                    Label(L10n.text("Open in other app", "使用其他应用打开"), systemImage: "arrow.up.forward.app")
                                }
                                .disabled(!model.canExportLocalFiles)
                                .accessibilityIdentifier("localFilesBatchOpenInOtherAppButton")

                                Button {
                                    model.requestShare(localURLs: [single.url])
                                } label: {
                                    Label(L10n.text("Share", "分享"), systemImage: "square.and.arrow.up")
                                }
                                .disabled(!model.canExportLocalFiles)
                                .accessibilityIdentifier("localFilesBatchShareOptionButton")
                            } label: {
                                Label(L10n.text("Open / Share", "打开/分享"), systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(!model.canExportLocalFiles)
                            .accessibilityIdentifier("localFilesBatchExportMenu")
                        } else {
                            Button {
                                let title = selectedEntries.count == 1 && selectedEntries[0].isDirectory ? selectedEntries[0].name : nil
                                model.requestShare(localURLs: selectedURLs, collectionTitle: title)
                            } label: {
                                Label(L10n.text("Share", "分享"), systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(!model.canExportLocalFiles)
                            .accessibilityIdentifier("localFilesBatchShareButton")
                        }
                    }
                }
                .padding().background(.bar)
            }
        }
        .task(id: "\(model.localFilesRevision)-\(model.isWorking)") {
            if !model.isWorking { await reload() }
        }
        .refreshable { await reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await reload() } }
        }
    }

    @ViewBuilder
    private func localRow(_ entry: LocalFileEntry) -> some View {
        Group {
            if selecting {
                Button {
                    if selected.contains(entry.id) { selected.remove(entry.id) }
                    else { selected.insert(entry.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected.contains(entry.id) ? Color.accentColor : .secondary)
                        entryLabel(entry)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isWorking || model.isPreparingDeletion)
                .accessibilityAddTraits(selected.contains(entry.id) ? [.isSelected] : [])
                .accessibilityIdentifier("localFileSelection_\(entry.name)")
            } else if entry.isDirectory {
                NavigationLink { LocalMusicFilesView(directory: entry.url) } label: { entryLabel(entry) }
                    .accessibilityIdentifier("localFileRow_\(entry.name)")
            } else {
                entryLabel(entry)
                    .accessibilityIdentifier("localFileRow_\(entry.name)")
            }
        }
        .swipeActions(allowsFullSwipe: false) {
            if !selecting {
                Button(role: .destructive) { model.prepareDeletion(urls: [entry.url]) } label: {
                    Label(L10n.text("Delete", "删除"), systemImage: "trash")
                }
                .disabled(!model.canDeleteLocalFiles)
                .accessibilityIdentifier("localFileDelete_\(entry.name)")
            }
        }
        .contextMenu {
            if !selecting {
                if canShare(entry) {
                    if !entry.isDirectory {
                        Button {
                            model.requestOpenInOtherApp(localURL: entry.url)
                        } label: {
                            Label(L10n.text("Open in other app", "使用其他应用打开"), systemImage: "arrow.up.forward.app")
                        }
                        .disabled(!model.canExportLocalFiles)
                        .accessibilityIdentifier("localFileOpenInOtherApp_\(entry.name)")

                        Button {
                            model.requestShare(localURLs: [entry.url])
                        } label: {
                            Label(L10n.text("Share", "分享"), systemImage: "square.and.arrow.up")
                        }
                        .disabled(!model.canExportLocalFiles)
                        .accessibilityIdentifier("localFileShare_\(entry.name)")

                        Divider()
                    } else {
                        Button {
                            model.requestShare(localURLs: [entry.url], collectionTitle: entry.name)
                        } label: {
                            Label(L10n.text("Share files in folder", "分享文件夹内文件"), systemImage: "square.and.arrow.up")
                        }
                        .disabled(!model.canExportLocalFiles)
                        .accessibilityIdentifier("localFolderShare_\(entry.name)")

                        Divider()
                    }
                }
                Button(role: .destructive) { model.prepareDeletion(urls: [entry.url]) } label: {
                    Label(L10n.text("Delete from this device", "从本机删除"), systemImage: "trash")
                }
                .disabled(!model.canDeleteLocalFiles)
            }
        }
    }

    private func canShare(_ entry: LocalFileEntry) -> Bool {
        entry.containsExportableFile && !model.hasUnsavedDraft(at: entry.url, isDirectory: entry.isDirectory)
    }

    private func entryLabel(_ entry: LocalFileEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                .foregroundStyle(.indigo)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).foregroundStyle(.primary)
                if !entry.isDirectory {
                    Text(ByteCountFormatter.string(fromByteCount: entry.fileSize, countStyle: .file))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    @MainActor
    private func reload() async {
        do {
            entries = try await model.localFiles(in: currentDirectory)
            selected.formIntersection(allIDs)
            if entries.isEmpty { selecting = false }
            loadError = nil
        } catch { loadError = error.localizedDescription }
        loading = false
        if directory == nil {
            let bytes = await model.recentlyDeletedBytes()
            if !Task.isCancelled { trashBytes = bytes }
        }
    }
}
