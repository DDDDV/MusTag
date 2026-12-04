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

struct ServerDiscoveryView: View {
    @ObservedObject var store: ConnectionStore
    let close: () -> Void
    @StateObject private var bonjour = BonjourDiscovery()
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
                Section {
                    TextField(L10n.text("192.168.1.10 or nas.example.com", "192.168.1.10 或 nas.example.com"),
                              text: Binding(get: { input }, set: { value in
                                  resetScan()
                                  input = value
                              }))
                        .accessibilityLabel(L10n.text("Server address", "服务器地址"))
                        .accessibilityIdentifier("discoveryAddressField")
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL).focused($addressFocused)
                        .submitLabel(.search).onSubmit { scanInput() }
                    Button(L10n.text("Scan services", "扫描服务")) { scanInput() }
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || scanTask != nil)
                        .accessibilityIdentifier("scanServicesButton")
                } footer: {
                    if let inputError { Text(inputError).foregroundStyle(.red) }
                }

                if scannedAddress != nil { scanResults }

                Section(L10n.text("Local devices", "局域网设备")) {
                    if bonjour.devices.isEmpty {
                        Text(bonjour.isUnavailable
                             ? L10n.text("Local discovery is unavailable. You can enter an address above.", "局域网发现不可用，可在上方输入地址。")
                             : L10n.text("No devices found yet.", "暂未发现设备。"))
                            .foregroundStyle(.secondary).font(.subheadline)
                    }
                    ForEach(bonjour.devices) { device in
                        Button {
                            input = device.host
                            scanInput()
                        } label: {
                            let services = Set(device.services.map(\.displayName)).sorted()
                            let showsHost = [input, device.name].allSatisfy { $0.caseInsensitiveCompare(device.host) != .orderedSame }
                            row(title: device.name, subtitle: ((showsHost ? [device.host] : []) + services).joined(separator: " · "))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("bonjourDevice_\(device.host)")
                    }
                }
                Section {
                    Button(L10n.text("Specify service manually", "手动指定服务")) { openManual() }
                        .accessibilityIdentifier("manualServiceButton")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L10n.text("Add NAS or server", "添加 NAS 或服务器"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel", "取消")) { close() }
                }
            }
            .onAppear { bonjour.start() }
            .onDisappear { stopScan(); bonjour.stop() }
            .navigationDestination(isPresented: Binding(get: { configuration != nil },
                                                       set: { if !$0 { configuration = nil } })) {
                if let configuration {
                    ServerConfigurationView(parameters: configuration, service: selection, deviceName: suggestedDeviceName,
                                            store: store, close: close)
                }
            }
        }
        .tint(.blue)
    }

    private var scanResults: some View {
        Section(L10n.text("Services", "扫描结果")) {
            if scanTask != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(L10n.text("Scanning…", "正在扫描…")).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.text("Stop", "停止")) { stopped = true; stopScan() }
                        .buttonStyle(.borderless).accessibilityIdentifier("stopScanningButton")
                }
            } else if results.isEmpty {
                Text(stopped ? L10n.text("Scan stopped.", "扫描已停止。")
                     : L10n.text("No services found. You can specify one manually.", "未发现服务，可手动指定。"))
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
                    row(title: service.kind.title, subtitle: parts.compactMap { $0 }.joined(separator: " · "), warning: warning)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("discoveredService_\(service.id)")
            }
            if canExpandScan, scanTask == nil, let scannedAddress {
                Button(L10n.text("Scan other common ports on this host", "扫描此主机其他常用端口")) {
                    startScan(scannedAddress, otherPorts: true)
                }.accessibilityIdentifier("scanOtherPortsButton")
            }
        }
    }

    private func row(title: String, subtitle: String, warning: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).foregroundStyle(.primary)
            let detail = [subtitle, warning].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            if !detail.isEmpty { Text(detail).foregroundStyle(.secondary).font(.subheadline) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func openManual() {
        do {
            let address = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil : try ConnectionAddress.parse(input)
            openConfiguration(ServerParameters(address: address))
        } catch { inputError = error.localizedDescription }
    }

    private func openConfiguration(_ parameters: ServerParameters, service: DiscoveredService? = nil) {
        suggestedDeviceName = bonjour.devices.first { $0.host.caseInsensitiveCompare(parameters.host) == .orderedSame }?.name
        stopped = scanTask != nil
        stopScan()
        bonjour.stop()
        addressFocused = false
        selection = service
        configuration = parameters
    }

    private func scanInput() {
        do { startScan(try ConnectionAddress.parse(input)) }
        catch { resetScan(); inputError = error.localizedDescription }
    }

    private func startScan(_ address: ConnectionAddress, otherPorts: Bool = false) {
        stopScan()
        addressFocused = false
        inputError = nil
        stopped = false
        if !otherPorts { results = [] }
        scannedAddress = address
        canExpandScan = !otherPorts && address.port != nil
        let hints = bonjour.devices.first { $0.host.caseInsensitiveCompare(address.host) == .orderedSame }?.services ?? []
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
        scannedAddress = nil
        canExpandScan = false
        results = []
        inputError = nil
    }
}
