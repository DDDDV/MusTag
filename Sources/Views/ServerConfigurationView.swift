import SwiftUI

struct ServerConfigurationView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var store: ConnectionStore
    private let existing: RemoteConnection?
    private let service: DiscoveredService?
    private var discovered: Bool { service != nil }
    private let close: () -> Void
    @State private var parameters: ServerParameters
    @State private var expanded: Bool
    @State private var name: String
    @State private var username: String
    @State private var password = ""
    @State private var rootPath: String
    @State private var domain: String
    @State private var error: String?
    @State private var checking: Task<Void, Never>?
    @State private var certificate: ServerCertificateError?
    @State private var loadedPassword = false
    @FocusState private var hostFocused: Bool

    init(existing: RemoteConnection, store: ConnectionStore, close: @escaping () -> Void) {
        self.store = store
        self.close = close
        self.existing = existing
        service = nil
        do {
            _parameters = State(initialValue: try ServerParameters(connection: existing))
        } catch {
            var draft = ServerParameters(kind: existing.kind)
            draft.host = existing.address
            _parameters = State(initialValue: draft)
            _error = State(initialValue: error.localizedDescription)
        }
        _expanded = State(initialValue: true)
        _name = State(initialValue: existing.name)
        _username = State(initialValue: existing.username)
        _rootPath = State(initialValue: existing.rootPath == "/" ? "" : existing.rootPath)
        _domain = State(initialValue: existing.domain)
    }

    init(parameters: ServerParameters, service: DiscoveredService?, deviceName: String?, store: ConnectionStore, close: @escaping () -> Void) {
        self.store = store
        self.close = close
        self.existing = nil
        self.service = service
        _parameters = State(initialValue: parameters)
        _expanded = State(initialValue: service == nil)
        _name = State(initialValue: deviceName ?? "")
        _username = State(initialValue: "")
        _rootPath = State(initialValue: "")
        _domain = State(initialValue: "")
    }

    var body: some View {
        Form {
            if discovered {
                Section {
                    if !expanded {
                        Text(parameters.kind.title + " · " + ((try? parameters.endpoint()) ?? parameters.host))
                            .multilineTextAlignment(.leading)
                    }
                    Button {
                        withAnimation { expanded.toggle() }
                    } label: {
                        HStack {
                            Text(L10n.text("Modify server settings", "修改服务器参数"))
                            Spacer()
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold)).accessibilityHidden(true)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(expanded ? L10n.text("Expanded", "已展开") : L10n.text("Collapsed", "已收起"))
                    .accessibilityIdentifier("serverDetailsDisclosure")
                    if expanded { serverFields }
                } footer: { serverFootnote }
            } else {
                Section { serverFields } footer: { serverFootnote }
            }
            Section {
                field(L10n.text("Name", "连接名称")) {
                    TextField(L10n.text("Connection name", "连接名称"), text: $name, axis: fieldAxis)
                        .accessibilityIdentifier("connectionNameField")
                }
            }
            Section {
                field(L10n.text("Username", "用户名")) {
                    TextField(L10n.text("Username", "用户名"), text: $username, prompt: Text(L10n.text("Account", "账号")))
                        .textContentType(.username)
                        .accessibilityIdentifier("connectionUsernameField")
                }
                field(L10n.text("Password", "密码")) {
                    SecureField(L10n.text("Password", "密码"), text: $password, prompt: Text(verbatim: ""))
                        .textContentType(.password)
                        .accessibilityIdentifier("connectionPasswordField")
                }
                if parameters.kind == .smb {
                    field(L10n.text("Domain", "域")) {
                        TextField(L10n.text("Domain", "域"), text: $domain, prompt: Text(optional))
                            .accessibilityIdentifier("connectionDomainField")
                    }
                }
                if hasSeparateFolder {
                    field(L10n.text("Starting folder", "起始文件夹")) {
                        TextField(L10n.text("Starting folder", "起始文件夹"), text: $rootPath, prompt: Text(optional), axis: fieldAxis)
                            .accessibilityIdentifier("connectionFolderField")
                    }
                }
            } footer: {
                if parameters.kind == .smb {
                    Text(L10n.text("Leave account details empty to connect as a guest.", "留空账号和密码可尝试访客连接。"))
                }
            }
            if let error {
                Section { Text(error).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("connectionError") }
            }
        }
        .listStyle(.insetGrouped)
        .multilineTextAlignment(.trailing)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .disabled(checking != nil)
        .navigationTitle(existing != nil ? L10n.text("Edit connection", "编辑连接") : L10n.text("Configure service", "配置服务"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if existing != nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel", "取消")) { stop(); close() }
                }
            }
            ToolbarItemGroup(placement: .confirmationAction) {
                if checking != nil {
                    ProgressView().accessibilityLabel(L10n.text("Checking connection", "正在验证连接"))
                    Button(L10n.text("Stop", "停止")) { stop() }
                        .accessibilityIdentifier("stopVerificationButton")
                } else {
                    Button(existing != nil ? L10n.text("Save", "保存") : L10n.text("Connect", "连接")) { connect() }
                        .disabled(parameters.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("saveConnectionButton")
                }
            }
        }
        .onAppear {
            guard !loadedPassword else { return }
            loadedPassword = true
            if let existing {
                do { password = try ConnectionPasswordStore.password(for: existing.id) }
                catch { self.error = error.localizedDescription }
            }
        }
        .onChange(of: suggestedName, initial: true) { previous, suggestion in
            if name.isEmpty || (existing == nil && name == previous) { name = suggestion }
        }
        .onChange(of: hostFocused) { _, focused in if !focused { normalizeHost() } }
        .onDisappear { stop() }
        .alert(certificateTitle, isPresented: Binding(get: { certificate != nil }, set: { if !$0 { certificate = nil } }),
               presenting: certificate) { issue in
            Button(L10n.text("Trust and connect", "信任并连接")) { connect(trusting: certificateInfo(issue)) }
            Button(L10n.text("Cancel", "取消"), role: .cancel) { }
        } message: { issue in
            Text(parameters.host + "\n\n" + certificateInfo(issue).displayDetails)
        }
    }

    private var fieldAxis: Axis { typeSize.isAccessibilitySize ? .vertical : .horizontal }

    @ViewBuilder private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).foregroundStyle(.secondary).accessibilityHidden(true)
                content().multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            LabeledContent(title, content: content)
        }
    }

    @ViewBuilder private var serverFields: some View {
        Picker(L10n.text("Service", "服务类型"), selection: $parameters.kind) {
            ForEach(ConnectionKind.allCases) { kind in Text(kind.title).tag(kind) }
        }
        .accessibilityIdentifier("connectionKindPicker")
        if parameters.kind != .smb && parameters.kind != .ftp {
            Picker(L10n.text("Protocol", "协议"), selection: $parameters.scheme) {
                Text("HTTPS").tag("https")
                Text("HTTP").tag("http")
            }
            .pickerStyle(.segmented).accessibilityIdentifier("connectionSchemePicker")
        }
        field(L10n.text("Host", "主机")) {
            TextField(L10n.text("Host", "主机"), text: Binding(get: { parameters.host }, set: setHost),
                      prompt: Text(verbatim: "nas.example.com"), axis: fieldAxis)
                .keyboardType(.URL).focused($hostFocused).onSubmit { normalizeHost() }
                .accessibilityIdentifier("connectionHostField")
        }
        field(L10n.text("Port", "端口")) {
            TextField(L10n.text("Port", "端口"), text: $parameters.port, prompt: Text(verbatim: String(parameters.defaultPort)))
                .keyboardType(.numberPad)
                .accessibilityIdentifier("connectionPortField")
        }
        let pathTitle = parameters.kind == .smb ? L10n.text("Share", "共享目录")
            : parameters.kind == .ftp ? L10n.text("Directory", "目录") : L10n.text("Path", "路径")
        field(pathTitle) {
            TextField(pathTitle, text: $parameters.path, prompt: Text(optional), axis: fieldAxis)
                .accessibilityIdentifier("connectionPathField")
        }
    }

    @ViewBuilder private var serverFootnote: some View {
        VStack(alignment: .leading, spacing: 3) {
            if expanded {
                if parameters.kind == .webDAV {
                    Text(L10n.text("Enter the WebDAV mount path, such as /dav.", "填写 WebDAV 挂载路径，例如 /dav。"))
                } else if parameters.kind.isMusicServer {
                    Text(L10n.text("Include the path if the server runs under a subdirectory.", "服务部署在子目录时，请填写对应路径。"))
                }
            }
            if let note = ConnectionSecurityText.note(kind: parameters.kind, scheme: parameters.scheme,
                                                      host: parameters.host, customTrust: false) {
                Text(note + L10n.text(". Connecting sends account details and files in cleartext.", "。连接时，账号信息和文件将以明文传输。"))
            } else if expanded && parameters.scheme == "http" && ConnectionAddress.isLocalHost(parameters.host) {
                Text(L10n.text("Local HTTP", "局域网 HTTP"))
            }
        }
        .multilineTextAlignment(.leading)
    }

    private var optional: String { L10n.text("Optional", "可选") }
    private var suggestedName: String {
        guard !parameters.host.isEmpty, !parameters.host.contains("/") else { return "" }
        return parameters.host + " · " + parameters.kind.title
    }
    private var hasSeparateFolder: Bool {
        parameters.kind == .webDAV || parameters.kind == .smb || (parameters.kind == .ftp && (!rootPath.isEmpty || discovered))
    }

    private func setHost(_ value: String) {
        if value.hasSuffix("\n") {
            parameters.host = String(value.dropLast())
            normalizeHost()
            hostFocused = false
            return
        }
        let previous = parameters.host
        parameters.host = value
        error = nil
        if value.contains("://") && abs(value.count - previous.count) > 1 { normalizeHost() }
    }

    private func normalizeHost() {
        guard parameters.host.contains("://") else { return }
        do { parameters.apply(try ConnectionAddress.parse(parameters.host)); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func stop() { checking?.cancel(); checking = nil }

    private func connect(trusting info: ServerCertificateInfo? = nil) {
        guard checking == nil else { return }
        do {
            if parameters.host.contains("://") { parameters.apply(try ConnectionAddress.parse(parameters.host)) }
            let endpoint = try parameters.endpoint()
            guard let url = URL(string: endpoint) else { throw RemoteTransportError.invalidAddress }
            if info == nil, let service, let scanned = service.certificate, scanned.pin(for: service.url).matchesOrigin(url) {
                certificate = .untrusted(scanned)
                return
            }
            var record = existing ?? RemoteConnection(kind: parameters.kind, name: "", address: "", username: "")
            record.kind = parameters.kind
            record.address = endpoint
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            record.name = trimmedName.isEmpty ? suggestedName : trimmedName
            record.username = username
            record.rootPath = parameters.kind.isMusicServer || rootPath.isEmpty ? "/" : try RemoteFilePaths.logical(rootPath)
            record.domain = parameters.kind == .smb ? domain : ""
            if let existing { record.preserveEquivalentLocation(from: existing) }
            record.allowsInsecureConnection = parameters.scheme == "http" || parameters.kind == .ftp
            if let info { record.certificatePin = info.pin(for: url) }
            else if record.certificatePin?.matchesOrigin(url) != true { record.certificatePin = nil }
            error = nil
            checking = Task {
                defer { if !Task.isCancelled { checking = nil } }
                do {
                    try await ConnectionProviderFactory.verify(record, password: password)
                    try Task.checkCancellation()
                    try store.save(record, password: password)
                    close()
                } catch where Task.isCancelled { }
                catch let issue as ServerCertificateError { certificate = issue }
                catch { self.error = error.localizedDescription }
            }
        } catch { self.error = error.localizedDescription }
    }

    private var certificateTitle: String {
        if case .changed = certificate { return L10n.text("Server certificate changed", "服务器证书已更换") }
        return L10n.text("Trust this server certificate?", "信任此服务器证书？")
    }

    private func certificateInfo(_ issue: ServerCertificateError) -> ServerCertificateInfo {
        switch issue {
        case .untrusted(let info), .changed(let info): info
        }
    }
}
