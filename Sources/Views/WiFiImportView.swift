import SwiftUI

struct WiFiImportView: View {
    @StateObject private var service = WiFiImportService()
    @State private var port = "8080"
    @State private var copied = false
    @FocusState private var portFocused: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { proxy in
            if let fold = activeFold(in: proxy) {
                let vertical = fold.height > fold.width
                let layout = vertical ? AnyLayout(HStackLayout(spacing: fold.width)) : AnyLayout(VStackLayout(spacing: fold.height))
                layout {
                    List { connectionSection(separateActions: true) }
                        .frame(width: vertical ? fold.minX : nil, height: vertical ? nil : fold.minY)
                    List {
                        if let session = service.session, session.address.host != "127.0.0.1" {
                            Section {
                                directLinkActions(session.directLink).padding(.vertical, 10)
                            }
                        }
                        controlsAndFiles(separateActions: true)
                    }
                }
            } else {
                List {
                    connectionSection(separateActions: false)
                    controlsAndFiles(separateActions: false)
                }
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
        .listStyle(.insetGrouped)
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(L10n.text("Wi-Fi Transfer", "Wi-Fi 传歌"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if portFocused {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.text("Done", "完成")) { portFocused = false }
                }
            }
        }
        .onDisappear { stop() }
        .onChange(of: phase) { _, phase in if phase == .background { stop() } }
    }

    // Keep the address and code together on one flat surface when the display bends.
    private func activeFold(in proxy: GeometryProxy) -> CGRect? {
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            let bounds = CGRect(origin: .zero, size: proxy.size)
            if let region = proxy.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed)
                .first(where: { $0.isActive && $0.frame.intersects(bounds) }) {
                let fold = region.frame.intersection(bounds)
                if fold.height > fold.width {
                    return fold.minX > 0 && fold.maxX < bounds.width ? fold : nil
                }
                return fold.minY > 0 && fold.maxY < bounds.height ? fold : nil
            }
        }
        #endif
        return nil
    }

    private func connectionSection(separateActions: Bool) -> some View {
        Section {
            VStack(spacing: 20) {
                if let session = service.session {
                    addressView(session, separateActions: separateActions)
                } else {
                    ConnectionIntro(artwork: .wifi,
                                    title: L10n.text("Transfer from a browser", "通过浏览器传歌"),
                                    detail: L10n.text("Connect your computer to the same Wi-Fi network. Start the transfer to get a web address and pairing code.",
                                                      "让电脑和本机连接同一 Wi-Fi。\n开启后，你会看到传歌网址和配对码。"))
                    if service.isStarting {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(L10n.text("Starting…", "正在开启…")).foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 44)
                    } else {
                        ConnectionPrimaryButton(title: L10n.text("Start Wi-Fi transfer", "开启 Wi-Fi 传歌"), action: start)
                            .accessibilityIdentifier("startWiFiTransferButton")
                    }
                }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: 480).frame(maxWidth: .infinity)
        } footer: {
            if !separateActions { transferNotice }
        }
    }

    private var transferNotice: some View {
        Text(L10n.text("Use a trusted network. Transfers use HTTP and stop when you leave this page or put MusTag in the background.",
                       "请在可信网络中使用。传输采用 HTTP，离开此页或切到后台会停止接收。"))
    }

    @ViewBuilder
    private func controlsAndFiles(separateActions: Bool) -> some View {
        if service.session != nil || service.isStarting {
            Section {
                Button(role: .destructive) { stop() } label: {
                    Text(L10n.text("Stop transfer service", "停止传歌")).frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("stopWiFiTransferButton")
            } footer: {
                if separateActions { transferNotice }
            }
        } else {
            Section {
                HStack {
                    Label(L10n.text("Port", "端口"), systemImage: "number")
                        .accessibilityHidden(true)
                    TextField(L10n.text("Port", "端口"), text: $port)
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        .focused($portFocused).monospacedDigit()
                        .accessibilityLabel(L10n.text("Port", "端口"))
                        .onChange(of: port) { _, _ in service.error = nil }
                }
            } footer: {
                if let error = service.error {
                    Text(error).foregroundStyle(.red).accessibilityIdentifier("wifiTransferError")
                } else {
                    Text(L10n.text("The default port is 8080. Change it if another app is using it.",
                                   "默认端口为 8080，端口被占用时可以更换。"))
                }
                if separateActions { transferNotice }
            }
        }
        if !service.imported.isEmpty {
            Section {
                ForEach(Array(service.imported.enumerated()), id: \.offset) { _, name in
                    HStack(spacing: 12) {
                        ConnectionArtwork(.file, height: 36)
                        Text(name).lineLimit(2).truncationMode(.middle)
                        Spacer()
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            .accessibilityHidden(true)
                    }
                }
            } header: {
                ConnectionSectionTitle(L10n.text("Received (\(service.imported.count))", "已接收（\(service.imported.count)）"))
            } footer: {
                Text(L10n.text("Saved in Files → MusTag → WiFi Transfer.", "已保存到“文件”里的 MusTag → WiFi Transfer。"))
            }
        }
    }

    @ViewBuilder
    private func addressView(_ session: WiFiImportService.Session, separateActions: Bool) -> some View {
        if session.address.host == "127.0.0.1" {
            ConnectionIntro(artwork: .wifi, title: L10n.text("Check Wi-Fi", "请检查 Wi-Fi"),
                            detail: L10n.text("No network address found. Join Wi-Fi and restart the transfer.",
                                              "未获取到局域网地址，请连接 Wi-Fi 后重新开启传歌。"), height: 88)
        } else {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    ConnectionArtwork(.wifi, height: 54)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(service.hasPaired ? L10n.text("Paired", "已配对") : L10n.text("Ready to pair", "等待电脑连接"))
                            .font(.title3.bold())
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("wifiTransferStatus")
                        Text(service.hasPaired
                             ? L10n.text("Choose files or a folder in your browser.", "请在网页上选择歌曲或文件夹。")
                             : L10n.text("Join the same Wi-Fi network on both devices.", "请让电脑和本机连接同一 Wi-Fi。"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    step(1, L10n.text("Open in your computer’s browser", "在电脑浏览器中打开"))
                    browserAddress(session.address)
                }
                VStack(alignment: .leading, spacing: 12) {
                    step(2, L10n.text("Enter this code on the web page", "在网页上输入配对码"))
                    Text(verbatim: "\(session.code.prefix(3)) \(session.code.suffix(3))")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .monospacedDigit().tracking(4)
                        .foregroundStyle(.tint)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(session.code.map(String.init).joined(separator: " "))
                        .accessibilityIdentifier("wifiPairingCode")
                }
                if !separateActions {
                    Divider()
                    directLinkActions(session.directLink)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func browserAddress(_ address: URL) -> some View {
        let url = address.absoluteString
        let host = address.host ?? ""
        let port = address.port.map { ":\($0)" } ?? ""
        return ViewThatFits(in: .horizontal) {
            Text(verbatim: url).fixedSize()
            Text(verbatim: "http://\n\(host)\(port)").fixedSize()
            Text(verbatim: "http://\n\(host)\n\(port)")
        }
        .font(.system(.title3, design: .rounded, weight: .semibold))
        .monospacedDigit()
        .multilineTextAlignment(.center)
        .textSelection(.enabled)
        .padding(.horizontal, 8).padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityLabel(url)
        .accessibilityIdentifier("wifiTransferURL")
    }

    private func step(_ number: Int, _ instruction: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(verbatim: String(number))
                .font(.subheadline.bold()).foregroundStyle(.tint)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.tint.opacity(0.12), in: Circle())
            Text(instruction).font(.headline)
        }
        .accessibilityElement(children: .combine)
    }

    private func directLinkActions(_ url: URL) -> some View {
        let layout = typeSize > .xLarge ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        return VStack(spacing: 10) {
            layout {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copied = true
                } label: {
                    Label(copied ? L10n.text("Copied", "已复制") : L10n.text("Copy link", "复制链接"),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("copyWiFiAddress")
                ShareLink(item: url) {
                    Label(L10n.text("Share", "分享"), systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(L10n.text("Share address", "分享地址"))
            }
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.medium))
            .buttonBorderShape(.capsule)
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                copied = false
            }
            Text(L10n.text("This link skips pairing. Only share it with people you trust.",
                           "通过链接可免输配对码，请仅分享给信任的人。"))
                .font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func start() {
        portFocused = false
        guard let value = UInt16(port), value > 0 else {
            service.error = L10n.text("Enter a port from 1 to 65535.", "请输入 1–65535 之间的端口。")
            return
        }
        service.start(port: value)
    }

    private func stop() {
        copied = false
        service.stop()
    }
}
