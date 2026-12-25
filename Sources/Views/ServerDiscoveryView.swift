import SwiftUI

enum ConnectionSecurityText {
    static func note(kind: ConnectionKind, scheme: String?, host: String?, customTrust: Bool) -> String? {
        if customTrust { return L10n.text("Manually trusted certificate", "已手动信任证书") }
        if kind == .ftp || (scheme == "http" && host.map(ConnectionAddress.isLocalHost) == false) {
            return L10n.text("Unencrypted transfer", "未加密传输")
        }
        return nil
    }

    static func transport(_ scheme: String, host: String) -> String {
        scheme == "http" && ConnectionAddress.isLocalHost(host)
            ? L10n.text("Local HTTP", "局域网 HTTP") : scheme.uppercased()
    }
}

struct ServerRequest: Identifiable {
    let id = UUID()
    var input = ""
    var device: BonjourDevice?
    var manualKind: ConnectionKind?
}

extension ConnectionKind {
    var symbol: String {
        switch self {
        case .smb: "externaldrive.connected.to.line.below"
        case .webDAV: "network"
        case .ftp: "server.rack"
        case .navidrome, .subsonic, .feiniu: "music.note.list"
        }
    }
}

struct ServerDiscoveryView: View {
    @ObservedObject var store: ConnectionStore
    let request: ServerRequest
    let close: () -> Void
    let connected: (ConnectedServer) -> Void
    @StateObject private var bonjour = BonjourDiscovery()
    @State private var started = false
    @State private var input = ""
    @State private var results: [DiscoveredService] = []
    @State private var scanTask: Task<Void, Never>?
    @State private var scannedAddress: ConnectionAddress?
    @State private var canExpandScan = false
    @State private var stopped = false
    @State private var inputError: String?
    @State private var configuration: ServerParameters?
    @State private var selection: DiscoveredService?
    @State private var suggestedDeviceName: String?
    @FocusState private var addressFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                addressSection
                if scannedAddress != nil { scanResults }
                Section {
                    Button { openManual() } label: {
                        row(title: L10n.text("Specify service manually", "手动指定服务"),
                            subtitle: L10n.text("WebDAV, SMB, FTP or a music service", "WebDAV、SMB、FTP 或音乐服务"),
                            icon: "slider.horizontal.3")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("manualServiceButton")
                }
                if scannedAddress == nil { localDevices }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(20)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L10n.text("Add NAS or server", "添加 NAS 或服务器"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel", "取消")) { close() }
                }
            }
            .onAppear {
                if !started {
                    started = true
                    input = request.input
                    if !input.isEmpty { scanInput() }
                }
                if scannedAddress == nil { bonjour.start() }
            }
            .onDisappear { stopScan(); bonjour.stop() }
            .navigationDestination(isPresented: Binding(get: { configuration != nil },
                                                       set: { if !$0 { configuration = nil } })) {
                if let configuration {
                    ServerConfigurationView(parameters: configuration, service: selection, deviceName: suggestedDeviceName,
                                            store: store, close: close, connected: connected)
                }
            }
        }
        .tint(.blue)
    }

    private var addressSection: some View {
        Section {
            VStack(spacing: 16) {
                if scannedAddress == nil && !addressFocused {
                    let title = L10n.text("Find a server", "查找服务器")
                    let detail = L10n.text("Enter a host name, IP address or link. You can also choose a device on your network below.",
                                           "输入主机名、IP 地址或完整链接，\n也可以从下方选择附近的设备。")
                    ViewThatFits(in: .horizontal) {
                        ConnectionIntro(artwork: .nas, title: title, detail: detail, sideBySide: true)
                            .frame(width: 430)
                        ConnectionIntro(artwork: .nas, title: title, detail: detail)
                    }
                }
                HStack(spacing: 9) {
                    Image(systemName: "link").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField(L10n.text("192.168.1.10 or nas.example.com", "192.168.1.10 或 nas.local"),
                              text: Binding(get: { input }, set: { value in
                                  resetScan()
                                  input = value
                              }))
                        .accessibilityLabel(L10n.text("Server address", "服务器地址"))
                        .accessibilityIdentifier("discoveryAddressField")
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL).focused($addressFocused)
                        .submitLabel(.search).onSubmit { scanInput() }
                    if !input.isEmpty {
                        Button {
                            input = ""
                            resetScan()
                            addressFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("Clear address", "清除地址"))
                    }
                }
                .padding(.vertical, 12).padding(.horizontal, 14)
                .background(Color(uiColor: .tertiarySystemFill),
                            in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                if let inputError {
                    Text(inputError).foregroundStyle(.red).font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("discoveryAddressError")
                }
                if scanTask != nil {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Scanning…", "正在扫描…")).foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.text("Stop", "停止")) { stopped = true; stopScan() }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule)
                            .accessibilityIdentifier("stopScanningButton")
                    }
                } else {
                    let title = scannedAddress == nil ? L10n.text("Scan services", "扫描服务") : L10n.text("Scan again", "重新扫描")
                    ConnectionPrimaryButton(title: title, action: scanInput)
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("scanServicesButton")
                }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: 480).frame(maxWidth: .infinity)
        }
    }

    private var localDevices: some View {
        Section {
            if bonjour.devices.isEmpty {
                HStack(spacing: 12) {
                    ConnectionArtwork(.nearby, height: 38)
                    Text(bonjour.isUnavailable
                         ? L10n.text("Local discovery is unavailable. You can enter an address above.", "无法访问本地网络，可在上方输入地址。")
                         : L10n.text("No devices found. Check that both devices are on the same Wi-Fi network.",
                                     "暂未发现设备，请确认两台设备已连接同一 Wi-Fi。"))
                        .foregroundStyle(.secondary).font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(bonjour.devices) { device in
                Button {
                    input = device.host
                    scanInput()
                } label: {
                    row(title: device.name, subtitle: device.subtitle)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bonjourDevice_\(device.host)")
            }
        } header: {
            HStack {
                ConnectionSectionTitle(L10n.text("Nearby devices", "附近设备"))
                Spacer()
                Button {
                    bonjour.stop()
                    bonjour.start()
                } label: {
                    Label(L10n.text("Refresh", "刷新"), systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .accessibilityIdentifier("refreshLocalDiscovery")
            }
        }
    }

    @ViewBuilder private var scanResults: some View {
        if scanTask == nil || !results.isEmpty { servicesSection }
    }

    private var servicesSection: some View {
        Section {
            if results.isEmpty {
                Label(stopped ? L10n.text("Scan stopped.", "扫描已停止。")
                      : L10n.text("No services found. Check the address or choose a service manually.",
                                  "未发现服务。请检查地址，或在下方手动指定服务。"),
                      systemImage: stopped ? "pause.circle" : "magnifyingglass")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(results) { service in
                Button {
                    do {
                        let address = try ConnectionAddress.parse(service.url.absoluteString)
                        openConfiguration(ServerParameters(kind: service.kind, address: address), service: service)
                    } catch { inputError = error.localizedDescription }
                } label: {
                    let url = service.url
                    let scheme = url.scheme ?? ""
                    let transport = ConnectionSecurityText.transport(scheme, host: url.host ?? "")
                    let parts = [transport == service.kind.title ? nil : transport,
                                 url.port.map(String.init), url.path.isEmpty || url.path == "/" ? nil : url.path]
                    let warning = service.requiresTrust ? L10n.text("Certificate needs review", "需核验证书")
                        : ConnectionSecurityText.note(kind: service.kind, scheme: scheme, host: url.host, customTrust: false)
                    let purpose = service.kind.isMusicServer ? L10n.text("Browse albums", "浏览专辑") : L10n.text("Browse folders", "浏览文件夹")
                    row(title: service.kind.title, subtitle: ([purpose] + parts.compactMap { $0 }).joined(separator: " · "),
                        icon: service.kind.symbol, warning: warning)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("discoveredService_\(service.id)")
            }
            if canExpandScan, scanTask == nil, let scannedAddress {
                Button(L10n.text("Scan other common ports on this host", "扫描此主机其他常用端口")) {
                    startScan(scannedAddress, otherPorts: true)
                }.accessibilityIdentifier("scanOtherPortsButton")
            }
        } header: {
            ConnectionSectionTitle(L10n.text("Services", "扫描结果"))
        }
    }

    private func row(title: String, subtitle: String, icon: String? = nil, warning: String? = nil) -> some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.blue)
                    .frame(width: 40, height: 40)
                    .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                ConnectionArtwork(.computer, height: 33)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                if !subtitle.isEmpty { Text(subtitle).foregroundStyle(.secondary).font(.subheadline) }
                if let warning { Text(warning).foregroundStyle(.orange).font(.subheadline) }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func openManual() {
        do {
            let address = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil : try ConnectionAddress.parseInput(input)
            openConfiguration(ServerParameters(address: address))
        } catch { inputError = error.localizedDescription }
    }

    private func openConfiguration(_ parameters: ServerParameters, service: DiscoveredService? = nil) {
        suggestedDeviceName = device(for: parameters.host)?.name
        stopped = scanTask != nil
        stopScan()
        bonjour.stop()
        addressFocused = false
        selection = service
        configuration = parameters
    }

    private func scanInput() {
        do { startScan(try ConnectionAddress.parseInput(input)) }
        catch { resetScan(); inputError = error.localizedDescription }
    }

    private func device(for host: String) -> BonjourDevice? {
        if let device = request.device, device.host == host { return device }
        return bonjour.devices.first { $0.host == host }
    }

    private func startScan(_ address: ConnectionAddress, otherPorts: Bool = false) {
        stopScan()
        addressFocused = false
        inputError = nil
        stopped = false
        if !otherPorts { results = [] }
        scannedAddress = address
        canExpandScan = !otherPorts && address.port != nil
        let hints = device(for: address.host)?.services ?? []
        scanTask = Task {
            let stream = ServerDiscoveryScanner().scan(host: address.host,
                                                       port: otherPorts ? nil : address.port,
                                                       scheme: otherPorts ? nil : address.scheme,
                                                       path: otherPorts ? "/" : address.path, advertised: hints,
                                                       excluding: otherPorts ? Set([address.port].compactMap { $0 }) : [])
            for await service in stream {
                guard !Task.isCancelled else { return }
                if !results.contains(where: { $0.id == service.id }) {
                    results.append(service)
                    results.sort(by: DiscoveredService.precedes)
                }
            }
            if !Task.isCancelled { scanTask = nil }
        }
    }

    private func stopScan() { scanTask?.cancel(); scanTask = nil }
    private func resetScan() {
        stopScan()
        bonjour.start()
        scannedAddress = nil
        canExpandScan = false
        results = []
        inputError = nil
    }
}
