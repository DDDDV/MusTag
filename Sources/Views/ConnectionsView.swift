import SwiftUI

private struct BrowserTarget {
    let connection: RemoteConnection
    var session: ConnectedServer?
    var folder: RemoteFile?
}

private enum SourcePage: String {
    case wifi, computer, local
}

struct ConnectionsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: ConnectionStore
    @EnvironmentObject private var downloads: ConnectionDownloads
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.scenePhase) private var phase
    @StateObject private var bonjour = BonjourDiscovery()
    @AppStorage("connections.discoverNearby") private var discover = false
    @AppStorage("connections.resume") private var resume = true
    var isImportSheet = false
    @State private var picker: AudioPickerRequest?
    @State private var localPage: SourcePage?
    @State private var editing: RemoteConnection?
    @State private var removing: RemoteConnection?
    @State private var request: ServerRequest?
    @State private var pendingBrowser: BrowserTarget?
    @State private var browser: BrowserTarget?
    @State private var address = ""
    @State private var addressError: String?
    @State private var managing = false
    @State private var showingHelp = false
    @State private var visible = false
    @FocusState private var addressFocused: Bool

    private var busy: Bool { downloads.isRunning || model.isImportingLocalFiles || model.isWorking }
    private var shouldDiscover: Bool {
        visible && phase == .active && discover && request == nil && editing == nil && picker == nil
    }

    var body: some View {
        NavigationStack {
            List {
                addressSection
                localSources
                transferOptions
                savedConnections
                nearbyDevices
                if let error = store.error { Text(error).foregroundStyle(.red).font(.footnote) }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(20)
            .scrollDismissesKeyboard(.interactively)
            .disabled(busy)
            .navigationTitle(isImportSheet ? L10n.text("Import music", "导入音乐") : L10n.text("Connections", "连接"))
            .navigationBarTitleDisplayMode(isImportSheet ? .inline : .large)
            .toolbar {
                ToolbarItem(placement: isImportSheet ? .topBarLeading : .topBarTrailing) {
                    optionsMenu.disabled(busy)
                }
                if isImportSheet {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.text("Done", "完成")) { dismiss() }
                            .accessibilityIdentifier("importSourcesDoneButton")
                    }
                }
            }
            .onAppear { visible = true }
            .onDisappear { visible = false; bonjour.stop() }
            .onChange(of: shouldDiscover, initial: true) { _, enabled in
                if enabled { bonjour.start() } else { bonjour.stop() }
            }
            .navigationDestination(item: $localPage) { page in
                switch page {
                case .wifi: WiFiImportView()
                case .computer: ComputerImportView()
                case .local: LocalMusicFilesView()
                }
            }
            .navigationDestination(isPresented: Binding(get: { browser != nil }, set: { if !$0 { browser = nil } })) {
                if let browser {
                    RemoteBrowserView(connection: browser.connection, downloads: downloads,
                                      folder: browser.folder, provider: browser.session?.provider,
                                      resumed: browser.folder != nil, initialEntries: browser.session?.rootEntries)
                }
            }
            .sheet(item: $picker) { selection in
                AudioDocumentPicker(request: selection, store: store, onPick: { urls in
                    model.importFiles(urls)
                    picker = nil
                }, onCancel: { picker = nil })
            }
            .sheet(item: $request, onDismiss: {
                if let target = pendingBrowser {
                    pendingBrowser = nil
                    browser = target
                    address = ""
                    managing = false
                }
            }) { request in
                serverSheet(request)
            }
            .sheet(isPresented: $showingHelp) { connectionHelp }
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
                    do {
                        try store.remove(connection)
                        if store.connections.isEmpty { managing = false }
                    } catch { store.error = error.localizedDescription }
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
        .proOffers(for: isImportSheet ? [.batchShare] : [])
        .audioExportFallbackAlert(isEnabled: isImportSheet)
    }

    private var addressSection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "link").font(.body.weight(.medium)).foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(L10n.text("Server address or IP", "输入或粘贴服务器地址"), text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($addressFocused).submitLabel(.go).onSubmit(connectAddress)
                    .onChange(of: address) { _, _ in addressError = nil }
                    .accessibilityIdentifier("quickServerAddress")
                if !address.isEmpty {
                    Button { address = ""; addressFocused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .accessibilityLabel(L10n.text("Clear address", "清除地址"))
                }
                Button(action: connectAddress) {
                    Image(systemName: "arrow.right.circle.fill").font(.title2)
                }
                .accessibilityLabel(L10n.text("Connect", "连接服务器"))
                .accessibilityIdentifier("quickConnectButton")
                .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .buttonStyle(.borderless)
            .frame(minHeight: 44)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 12))
        } footer: {
            if let addressError {
                Text(addressError).foregroundStyle(.red).accessibilityIdentifier("quickAddressError")
            } else if let input = try? ConnectionAddress.parseInput(address), let scheme = input.scheme {
                Text(scheme.uppercased() + " · " + input.host + (input.port.map { ":\($0)" } ?? "") + input.path)
            }
        }
    }

    private var localSources: some View {
        let columns = typeSize.isAccessibilitySize ? 1 : (typeSize > .xLarge ? 2 : 4)
        return Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 16) {
                Button { openPicker(.files) } label: {
                    shortcut(.file, L10n.text("Files", "导入文件"))
                }
                .accessibilityLabel(L10n.text("Import files", "导入文件"))
                .accessibilityIdentifier("connectionFilesButton")

                Button { openPicker(.folder) } label: {
                    shortcut(.folder, L10n.text("Folder", "导入文件夹"))
                }
                .accessibilityLabel(L10n.text("Import folder", "导入文件夹"))
                .accessibilityIdentifier("connectionFolderButton")

                Menu {
                    Section(L10n.text("In Browse, choose iCloud Drive.", "在“浏览”中选择“iCloud 云盘”")) {
                        Button(L10n.text("Choose Files…", "选择文件…"), systemImage: "doc.on.doc") { openPicker(.files, iCloud: true) }
                        Button(L10n.text("Choose Folder…", "选择文件夹…"), systemImage: "folder") { openPicker(.folder, iCloud: true) }
                    }
                } label: {
                    shortcut(.cloud, L10n.text("iCloud Drive", "iCloud 云盘"))
                }
                .menuOrder(.fixed)
                .accessibilityIdentifier("connectionLocation_iCloud")

                Button { openPage(.local) } label: {
                    shortcut(.music, L10n.text("On Device", "本机音乐"))
                }
                .accessibilityLabel(L10n.text("Local music folder", "本机音乐文件夹"))
                .accessibilityIdentifier("connectionLocalFolderButton")
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    private func shortcut(_ image: ConnectionArtwork.Kind, _ title: String) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 8))
        return layout {
            ConnectionArtwork(image, height: widthClass == .regular ? 72 : 54)
            Text(title)
                .font(widthClass == .regular ? .body.weight(.medium) : .subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(0.9)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .center)
        .contentShape(Rectangle())
    }

    private var transferOptions: some View {
        let layout = typeSize > .xLarge ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return Section {
            layout {
                Button { openPage(.wifi) } label: {
                    transferLabel(.wifi, title: L10n.text("Wi-Fi Transfer", "Wi-Fi 传歌"),
                                  detail: L10n.text("Web browser", "通过浏览器传输"))
                }
                .accessibilityIdentifier("connectionWiFiButton")
                Button { openPage(.computer) } label: {
                    transferLabel(.computer, title: L10n.text("USB Transfer", "USB 传歌"),
                                  detail: L10n.text("Mac or PC", "从电脑有线传输"))
                }
                .accessibilityIdentifier("connectionUSBButton")
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    private func transferLabel(_ image: ConnectionArtwork.Kind, title: String, detail: String) -> some View {
        VStack(spacing: 4) {
            ConnectionArtwork(image, height: widthClass == .regular ? 94 : 68).padding(.bottom, 6)
            Text(title).font(.headline)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, widthClass == .regular ? 22 : 16)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(Rectangle())
    }

    private func openPage(_ page: SourcePage) {
        addressFocused = false
        localPage = page
    }

    private func openPicker(_ mode: AudioPickerMode, iCloud: Bool = false) {
        addressFocused = false
        picker = AudioPickerRequest(mode: mode, iCloud: iCloud)
    }

    private var savedConnections: some View {
        Section {
            ForEach(ConnectionGroup.grouped(store.connections)) { group in
                if managing {
                    ForEach(group.connections) { connection in
                        connectionRow(connection, group: group)
                    }
                } else {
                    connectionRow(group.preferred, group: group)
                }
            }
            Button {
                startRequest(ServerRequest(input: address.trimmingCharacters(in: .whitespacesAndNewlines)))
            } label: {
                HStack(spacing: 12) {
                    ConnectionArtwork(.server, height: 38)
                    Text(L10n.text("Add NAS or server", "添加 NAS 或服务器")).foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(.tint, .quaternary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("addServerButton")
            if !discover {
                Button { discover = true } label: {
                    HStack(spacing: 12) {
                        ConnectionArtwork(.nearby, height: 38)
                        Text(L10n.text("Find nearby devices", "查找附近设备"))
                        Spacer()
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("startNearbyDiscovery")
            }
        } header: {
            HStack {
                Text(L10n.text("NAS & servers", "NAS 与服务器"))
                    .font(.title3.bold()).foregroundStyle(Color(uiColor: .label))
                if !store.connections.isEmpty {
                    Spacer()
                    Button(managing ? L10n.text("Done", "完成") : L10n.text("Edit", "编辑")) {
                        withAnimation { managing.toggle() }
                    }.accessibilityIdentifier("manageConnections")
                }
            }
            .textCase(nil)
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 6, trailing: 4))
        }
    }

    private func connectionRow(_ connection: RemoteConnection, group: ConnectionGroup) -> some View {
        HStack {
            Button {
                if managing { editing = connection } else { open(connection) }
            } label: {
                SavedConnectionLabel(connection: connection, pinned: group.pinned, resume: resume && !managing,
                                     grouped: !managing && group.connections.count > 1)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("savedConnection_\(connection.id)")
            if managing {
                Button(role: .destructive) { removing = connection } label: {
                    Image(systemName: "minus.circle.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L10n.text("Remove connection", "移除连接"))
            } else if group.connections.count > 1 || bonjour.devices.contains(where: { $0.host == group.id }) {
                serviceMenu(group)
            } else {
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
        .swipeActions {
            Button(L10n.text("Remove", "移除"), role: .destructive) { removing = connection }
            Button(L10n.text("Edit", "编辑")) { editing = connection }.tint(.blue)
        }
        .contextMenu {
            Button(group.pinned ? L10n.text("Unpin", "取消置顶") : L10n.text("Pin", "置顶"),
                   systemImage: group.pinned ? "pin.slash" : "pin") { store.setPinned(!group.pinned, for: group) }
            Button(L10n.text("Edit connection", "编辑连接"), systemImage: "pencil") { editing = connection }
            Button(L10n.text("Find other services", "查找其他服务"), systemImage: "network") { findServices(group) }
            Button(L10n.text("Remove connection", "移除连接"), systemImage: "trash", role: .destructive) { removing = connection }
        }
    }

    private func serviceMenu(_ group: ConnectionGroup) -> some View {
        Menu {
            ForEach(group.connections) { connection in
                Button { open(connection) } label: {
                    Text(connection.name)
                    Text([connection.kind.title, connection.address, connection.username, connection.lastVisit?.folderName ?? ""]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                    if connection.id == group.preferred.id { Image(systemName: "checkmark") }
                }
                .accessibilityIdentifier("useConnection_\(connection.id)")
            }
            Divider()
            Button(L10n.text("Find other services", "查找其他服务"), systemImage: "network") { findServices(group) }
        } label: {
            HStack(spacing: 4) {
                if !typeSize.isAccessibilitySize, group.connections.count > 1 {
                    Text(L10n.text("\(group.connections.count) saved", "\(group.connections.count) 项连接"))
                        .font(.subheadline)
                }
                Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold))
            }
            .fixedSize()
            .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(L10n.text("Switch service", "切换服务"))
        .accessibilityIdentifier("connectionServices_\(group.id)")
    }

    private func findServices(_ group: ConnectionGroup) {
        startRequest(ServerRequest(input: group.id, device: bonjour.devices.first { $0.host == group.id }))
    }

    @ViewBuilder private var nearbyDevices: some View {
        if discover { discoveredDevices }
    }

    private var discoveredDevices: some View {
        let saved = Set(store.connections.map(\.deviceID))
        let devices = bonjour.devices.filter { !saved.contains($0.host) }
        return Section {
            if devices.isEmpty {
                Text(bonjour.isUnavailable
                    ? L10n.text("Local network unavailable", "无法访问本地网络")
                    : L10n.text("No new devices found", "暂未发现新设备"))
                    .foregroundStyle(.secondary)
            }
            ForEach(devices) { device in
                Button {
                    startRequest(ServerRequest(input: device.host, device: device))
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.name).foregroundStyle(.primary)
                            Text(device.subtitle)
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "desktopcomputer").foregroundStyle(.tint)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("nearbyDevice_\(device.host)")
            }
        } header: {
            HStack {
                Text(L10n.text("Nearby devices", "附近设备"))
                    .font(.title3.bold()).foregroundStyle(Color(uiColor: .label))
                Spacer()
                Button {
                    bonjour.stop()
                    bonjour.start()
                } label: {
                    Label(L10n.text("Refresh", "刷新"), systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .accessibilityIdentifier("refreshNearbyDevices")
            }.textCase(nil)
        } footer: {
            Button(L10n.text("Can’t find a device?", "找不到设备？")) { showingHelp = true }
        }
    }

    private var optionsMenu: some View {
        Menu {
            Section(L10n.text("Add manually", "手动添加")) {
                ForEach(ConnectionKind.allCases) { kind in
                    Button(kind.title, systemImage: kind.symbol) { manual(kind) }
                }
            }
            Section {
                Toggle(L10n.text("Discover nearby devices", "自动发现附近设备"), isOn: $discover)
                Toggle(L10n.text("Reopen last folder", "打开上次浏览的位置"), isOn: $resume)
            }
            Button(L10n.text("Connection help", "连接帮助"), systemImage: "questionmark.circle") { showingHelp = true }
        } label: {
            Label(L10n.text("More", "更多"), systemImage: "ellipsis")
        }
        .accessibilityIdentifier("connectionOptions")
    }

    private var connectionHelp: some View {
        NavigationStack {
            List {
                Section {
                    helpRow(.cloud, title: L10n.text("iCloud Drive", "iCloud 云盘"),
                            detail: L10n.text("Choose files or a folder, then select iCloud Drive in Browse. Stay online until downloads finish.",
                                              "选择文件或文件夹，再从“浏览”打开 iCloud 云盘。下载完成前请保持联网。"))
                    helpRow(.wifi, title: L10n.text("Wi-Fi Transfer", "Wi-Fi 传歌"),
                            detail: L10n.text("Join the same Wi-Fi network on both devices. Start the transfer, open the address on your computer and enter the six-digit code.",
                                              "让电脑和本机连接同一 Wi-Fi。开启传歌后，在电脑浏览器中打开网址，输入 6 位配对码。"))
                    helpRow(.computer, title: L10n.text("USB Transfer", "USB 传歌"),
                            detail: L10n.text("Connect your device by cable and copy music to MusTag using Finder, Apple Devices or iTunes. Open USB Transfer to import it.",
                                              "用数据线连接电脑，通过访达、Apple 设备或 iTunes 将音频拷贝到 MusTag。再点“USB 传歌”导入。"))
                    helpRow(.music, title: L10n.text("Local music", "本机音乐"),
                            detail: L10n.text("Only local copies are edited. Find them in the MusTag folder in Files.",
                                              "只编辑本机副本。也可以在“文件”App 的 MusTag 文件夹中找到它们。"))
                } header: {
                    ConnectionSectionTitle(L10n.text("Import music", "导入音乐"))
                }
                Section {
                    helpRow(.nearby, title: L10n.text("Nearby devices", "附近设备"),
                            detail: L10n.text("Connect both devices to the same Wi-Fi network. Enable file sharing or the music service on your server.",
                                              "让两台设备连接同一 Wi-Fi，并在电脑或 NAS 上开启文件共享或音乐服务。"))
                    Link(L10n.text("Check local network access in Settings", "在系统设置中检查本地网络权限"),
                         destination: URL(string: UIApplication.openSettingsURLString)!)
                } header: {
                    ConnectionSectionTitle(L10n.text("NAS & servers", "NAS 与服务器"))
                }
                Section {
                    helpRow(.nas, title: L10n.text("Server address", "服务器地址"),
                            detail: L10n.text("Enter a host name, IP address or link. Use the More menu to select a service manually.",
                                              "输入主机名、IP 地址或完整链接。也可以从右上角的“更多”手动指定服务。"))
                    Text(verbatim: "smb://nas.local/Music").textSelection(.enabled)
                    Text(verbatim: "https://nas.example.com/dav").textSelection(.enabled)
                }
            }
            .navigationTitle(L10n.text("Connection help", "连接帮助"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(L10n.text("Done", "完成")) { showingHelp = false } }
        }
    }

    private func helpRow(_ kind: ConnectionArtwork.Kind, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ConnectionArtwork(kind, height: 36).frame(width: 54)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func connectAddress() {
        do {
            let input = try ConnectionAddress.parseInput(address)
            let matches = store.connections.filter { input.matches($0) }
            if matches.count == 1, let match = matches.first {
                open(match)
                return
            }
            let manual: ConnectionKind? = input.scheme == "smb" ? .smb : input.scheme == "ftp" ? .ftp : nil
            startRequest(ServerRequest(input: address, device: bonjour.devices.first { $0.host == input.groupingHost }, manualKind: manual))
        } catch { addressError = error.localizedDescription }
    }

    private func manual(_ kind: ConnectionKind) {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !input.isEmpty { _ = try ConnectionAddress.parseInput(input) }
            startRequest(ServerRequest(input: input, manualKind: kind))
        } catch { addressError = error.localizedDescription }
    }

    private func startRequest(_ server: ServerRequest) {
        addressFocused = false
        request = server
    }

    private func open(_ connection: RemoteConnection) {
        addressFocused = false
        address = ""
        browser = BrowserTarget(connection: connection, folder: resume ? connection.lastVisit?.folder : nil)
    }

    @ViewBuilder private func serverSheet(_ request: ServerRequest) -> some View {
        let close = { self.request = nil }
        let connected: (ConnectedServer) -> Void = { session in
            pendingBrowser = BrowserTarget(connection: session.connection, session: session)
        }
        if let kind = request.manualKind {
            NavigationStack {
                ServerConfigurationView(parameters: ServerParameters(kind: kind, address: try? ConnectionAddress.parseInput(request.input)),
                                        service: nil, deviceName: request.device?.name, store: store,
                                        close: close, connected: connected)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.text("Cancel", "取消"), action: close)
                        }
                    }
            }
        } else {
            ServerDiscoveryView(store: store, request: request, close: close, connected: connected)
        }
    }
}

private struct SavedConnectionLabel: View {
    let connection: RemoteConnection
    let pinned: Bool
    let resume: Bool
    let grouped: Bool

    var body: some View {
        let endpoint = try? ConnectionAddress.parse(connection.address)
        Label {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(connection.name).foregroundStyle(.primary)
                    if pinned {
                        Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel(L10n.text("Pinned", "已置顶"))
                    }
                }
                let note = ConnectionSecurityText.note(kind: connection.kind, scheme: endpoint?.scheme,
                                                       host: endpoint?.host, customTrust: connection.certificatePin != nil)
                let location = resume ? connection.lastVisit?.folderName : nil
                let detail = [subtitle(endpoint), location, note].compactMap { $0 }.joined(separator: " · ")
                Group {
                    if grouped {
                        ViewThatFits(in: .horizontal) {
                            Text(detail)
                            Text([subtitle(endpoint, includePath: false), location, note].compactMap { $0 }.joined(separator: " · "))
                                .accessibilityLabel(detail)
                        }
                    } else {
                        Text(detail)
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: connection.kind.symbol).foregroundStyle(.tint)
        }
        .accessibilityElement(children: .combine)
    }

    private func subtitle(_ endpoint: ConnectionAddress?, includePath: Bool = true) -> String {
        guard let endpoint else { return connection.kind.title }
        let host = endpoint.host.contains(":") ? "[\(endpoint.host)]" : endpoint.host
        let address = host + (endpoint.port.map { ":\($0)" } ?? "") + (includePath && endpoint.path != "/" ? endpoint.path : "")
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
    @EnvironmentObject private var store: ConnectionStore
    @AppStorage("connections.resume") private var resume = true
    let connection: RemoteConnection
    @ObservedObject var downloads: ConnectionDownloads
    @State var folder: RemoteFile?
    @State var provider: (any RemoteFileProvider)?
    var resumed = false
    var initialEntries: [RemoteFile]?
    @State private var entries: [RemoteFile] = []
    @State private var selected: Set<String> = []
    @State private var activeBatchID: UUID?
    @State private var loading = true
    @State private var loaded = false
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
                if resumed, folder != nil {
                    Button {
                        folder = nil
                        entries = []
                        selected = []
                        loaded = false
                    } label: {
                        Label(L10n.text("Go to root", "返回根目录"), systemImage: "arrow.up.to.line")
                    }
                    .disabled(controlsDisabled)
                    .accessibilityIdentifier("remoteBrowserRoot")
                }
                if loading {
                    ProgressView(L10n.text("Loading…", "正在读取…"))
                } else if error == nil && entries.isEmpty {
                    ConnectionIntro(artwork: .folder,
                                    title: L10n.text("This folder is empty.", "此文件夹为空。"),
                                    detail: L10n.text("Pull down to refresh.", "下拉刷新，查看服务器上的新文件。"), height: 72)
                        .padding(.vertical, 16)
                } else if !entries.isEmpty {
                    Label(L10n.text("Select files or folders to download. Only local copies will be edited.", "选择文件或文件夹下载，之后仅编辑本机副本。"),
                          systemImage: "arrow.down.circle")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                    Button(L10n.text("Retry", "重试")) { Task { await load() } }
                        .disabled(controlsDisabled)
                }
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
            if !entries.isEmpty && !downloads.isRunning && !model.isImportingLocalFiles && !model.isWorking,
               downloads.summary == nil || !selected.isEmpty {
                ConnectionPrimaryButton(title: L10n.text("Download selected (\(selected.count))", "下载所选（\(selected.count)）")) {
                    guard let provider else { return }
                    activeBatchID = downloads.start(connection: connection, provider: provider,
                                                    entries: entries.filter { selected.contains($0.id) }, parent: folder)
                }
                .disabled(selected.isEmpty || loading)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .accessibilityIdentifier("downloadSelectedButton")
            }
        }
        .task(id: folder?.id) { if !loaded { await load() } }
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
            BrowserFileIcon(isDirectory: file.isDirectory, isAudio: file.isSupportedAudio)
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
            let result: [RemoteFile]
            if !loaded, let initialEntries { result = initialEntries }
            else { result = try await provider.listDirectory(path: folder?.id ?? "/") }
            try Task.checkCancellation()
            entries = result.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            selected.formIntersection(Set(entries.filter(selectable).map(\.id)))
            loaded = true
            store.recordVisit(connection, folder: resume ? folder : nil)
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct BrowserFileIcon: View {
    let isDirectory: Bool
    let isAudio: Bool

    var body: some View {
        if isDirectory || isAudio {
            ConnectionArtwork(isDirectory ? .folder : .file, height: 34)
        } else {
            Image(systemName: "doc").font(.title2).foregroundStyle(.secondary)
                .frame(width: 38).accessibilityHidden(true)
        }
    }
}

struct LocalMusicFilesView: View {
    @Environment(\.taskHidesBatchActions) private var taskHidesBatchActions
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var pro: ProStore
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
                    HStack(spacing: 14) {
                        ConnectionArtwork(.music, height: 52)
                        Text(L10n.text("Tracks removed from the library list still appear here. Deleting a file here permanently removes the local copy.", "这里也能找到仅从资料库列表移除的音频。在此删除文件会永久移除本地副本。"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    Button(L10n.text("Refresh local files", "刷新本地文件"), systemImage: "arrow.clockwise") {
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
                ConnectionIntro(artwork: .folder, title: L10n.text("No local files", "暂无本地文件"),
                                detail: L10n.text("Pull down to refresh.", "下拉刷新，查看新文件。"), height: 72)
                    .padding(.vertical, 16)
                    .accessibilityElement(children: .combine)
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
                            .proLock(selectedEntries.count > 1 && !pro.isPro)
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
            BrowserFileIcon(isDirectory: entry.isDirectory, isAudio: AudioFormats.supports(entry.url.pathExtension))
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
