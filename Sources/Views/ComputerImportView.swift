import SwiftUI
import Darwin

private enum FileSharingApp: String, CaseIterable {
    case finder, devices, iTunes

    var title: String {
        switch self {
        case .finder: L10n.text("Finder", "访达")
        case .devices: L10n.text("Apple Devices", "Apple 设备")
        case .iTunes: "iTunes"
        }
    }

    var instructions: String {
        switch self {
        case .finder:
            L10n.text("On your Mac, select this device in Finder. Open Files and drag audio files onto MusTag.",
                      "在 Mac 的访达侧边栏选中这台设备，打开“文件”，将音频拖到 MusTag 上。")
        case .devices:
            L10n.text("On Windows, select this device in Apple Devices. Open Files and drag audio files onto MusTag.",
                      "在 Windows 的“Apple 设备”中选中这台设备，打开“文件”，将音频拖到 MusTag 上。")
        case .iTunes:
            L10n.text("Click the device icon in iTunes. Choose File Sharing, select MusTag and drag audio files into its Documents list.",
                      "点 iTunes 左上角的设备图标，在“文件共享”中选择 MusTag，将音频拖入右侧的文稿列表。")
        }
    }
}

struct ComputerImportView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var downloads: ConnectionDownloads
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("computer.fileSharingApp") private var source = FileSharingApp.iTunes
    @State private var entries: [LocalFileEntry] = []
    @State private var selected: Set<String> = []
    @State private var loading = true
    @State private var error: String?
    @State private var importedCount = 0
    @State private var revision = 0

    private var busy: Bool { model.isWorking || model.isImportingLocalFiles || downloads.isRunning }
    private var canScan: Bool { phase == .active && !busy && model.libraryLoadState == .ready }

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    ConnectionIntro(artwork: .computer, title: L10n.text("Connect to your computer", "连接到电脑"),
                                    detail: L10n.text("Connect this device with a USB cable and unlock it. Choose the app you use on your computer.",
                                                      "用 USB 数据线连接电脑并解锁设备。\n选择电脑上使用的应用。"), height: 112)
                    Group {
                        if typeSize > .large { appPicker.pickerStyle(.menu) }
                        else { appPicker.pickerStyle(.segmented) }
                    }.padding(.vertical, 3)
                    Text(source.instructions).font(.subheadline).lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 10)
            }
            pendingSection
        }
        .navigationTitle(L10n.text("USB Transfer", "USB 传歌"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { revision += 1 } label: {
                    Label(L10n.text("Refresh", "刷新"), systemImage: "arrow.clockwise")
                }
                .disabled(!canScan || loading)
                .accessibilityIdentifier("refreshUSBButton")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !entries.isEmpty && !busy {
                ConnectionPrimaryButton(title: L10n.text("Import Selected (\(selected.count))", "导入所选（\(selected.count)）"),
                                        action: startImport)
                    .disabled(selected.isEmpty || loading || !canScan)
                    .padding(.horizontal, 20).padding(.vertical, 8)
                    .accessibilityIdentifier("importUSBButton")
            }
        }
        .task(id: canScan) {
            guard canScan else { return }
            await reload()
            guard !Task.isCancelled else { return }
            for await _ in Self.changes(in: model.localLibraryDirectory) {
                revision += 1
            }
        }
        .task(id: revision) {
            guard revision > 0, canScan else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            await reload()
        }
        .refreshable { if canScan { await reload() } }
    }

    private var appPicker: some View {
        Picker(L10n.text("Computer app", "电脑应用"), selection: $source) {
            ForEach(FileSharingApp.allCases, id: \.self) { app in Text(app.title).tag(app) }
        }
    }

    private var pendingSection: some View {
        Section {
            if let error {
                Text(error).font(.subheadline).foregroundStyle(.red)
            }
            if importedCount > 0 {
                Button {
                    model.isShowingImportSources = false
                    model.selectedTab = .home
                } label: {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(L10n.text("Imported \(importedCount)", "已导入 \(importedCount) 首")).foregroundStyle(.primary)
                        Spacer()
                        Text(L10n.text("View in Home", "前往首页"))
                    }
                }
                .accessibilityIdentifier("usbImportResult")
            }
            if loading && entries.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            } else if entries.isEmpty && error == nil && importedCount == 0 {
                Label(L10n.text("No new audio files", "暂无待导入的音频"), systemImage: "tray")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("usbEmpty")
            }
            ForEach(entries) { entry in
                Button {
                    if !selected.insert(entry.id).inserted { selected.remove(entry.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected.contains(entry.id) ? Color.blue : Color.secondary)
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.name).lineLimit(2).truncationMode(.middle)
                            let path = (entry.relativePath as NSString).deletingLastPathComponent
                            Text([path, ByteCountFormatter.string(fromByteCount: entry.fileSize, countStyle: .file)]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityAddTraits(selected.contains(entry.id) ? .isSelected : [])
                .accessibilityIdentifier("usbFile_" + entry.relativePath)
            }
        } header: {
            HStack {
                ConnectionSectionTitle(L10n.text("Ready to import", "待导入"))
                Spacer()
                if !entries.isEmpty {
                    let all = selected.count == entries.count
                    Button(all ? L10n.text("Deselect All", "取消全选") : L10n.text("Select All", "全选")) {
                        selected = all ? [] : Set(entries.map(\.id))
                    }.disabled(busy)
                }
            }.textCase(nil)
        } footer: {
            Text(L10n.text("This list includes audio in the MusTag folder that isn’t in your library. Wait for copying to finish before importing. Pull down to refresh.",
                           "这里显示 MusTag 文件夹中尚未入库的音频。请等电脑拷贝完成后再导入，下拉可刷新。"))
        }
    }

    private func startImport() {
        let files = entries.filter { selected.contains($0.id) }.map(\.url)
        guard !files.isEmpty, canScan else { return }
        importedCount = 0
        error = nil
        let paths = selected
        model.enqueueLocalImports(files) { failures, _ in
            importedCount = model.documents.filter { paths.contains($0.libraryRelativePath ?? "") }.count
            if !failures.isEmpty { model.notice = failures.prefix(8).joined(separator: "\n") }
        }
    }

    private func reload() async {
        do {
            let pending = try await model.pendingSharedAudio()
            try Task.checkCancellation()
            let previous = Set(entries.map(\.id))
            let current = Set(pending.map(\.id))
            selected.formIntersection(current)
            selected.formUnion(current.subtracting(previous))
            entries = pending
            error = nil
        } catch {
            if Task.isCancelled { return }
            self.error = error.localizedDescription
            entries = []
            selected = []
        }
        loading = false
    }

    // Observe only the shared Documents directory while this page is visible.
    // A change is a prompt to refresh the list, never permission to import.
    private static func changes(in directory: URL) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let fd = open(directory.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { continuation.finish(); return }
            let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .rename, .delete], queue: .global(qos: .utility))
            watcher.setEventHandler { continuation.yield(()) }
            watcher.setCancelHandler { close(fd) }
            continuation.onTermination = { _ in watcher.cancel() }
            watcher.resume()
        }
    }
}
