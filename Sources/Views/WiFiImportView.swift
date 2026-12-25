import SwiftUI

struct WiFiImportView: View {
    @StateObject private var service = WiFiImportService()
    @State private var port = "8080"
    @State private var copied = false
    @FocusState private var portFocused: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        List {
            Section {
                VStack(spacing: 20) {
                    if let address = service.address {
                        addressView(address)
                    } else {
                        ConnectionIntro(artwork: .wifi,
                                        title: L10n.text("Transfer from a browser", "通过浏览器传歌"),
                                        detail: L10n.text("Connect both devices to the same Wi-Fi network. Start the transfer to get a link for your computer.",
                                                          "让电脑和本机连接同一 Wi-Fi。\n开启传歌后，在电脑浏览器中打开传输地址。"))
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
                Text(L10n.text("Use a trusted network. Transfers use HTTP and stop when you leave this page or put MusTag in the background.",
                               "请在可信网络中使用。传输采用 HTTP，离开此页或切到后台会停止接收。"))
            }
            if service.isRunning || service.isStarting {
                Section {
                    Button(role: .destructive) { stop() } label: {
                        Text(L10n.text("Stop transfer service", "停止传歌")).frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("stopWiFiTransferButton")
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
        .listStyle(.insetGrouped)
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

    private func addressView(_ address: URL) -> some View {
        let layout = typeSize > .xLarge ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        let loopback = address.host == "127.0.0.1"
        return VStack(spacing: 16) {
            ConnectionIntro(artwork: .wifi, title: loopback ? L10n.text("Check Wi-Fi", "请检查 Wi-Fi")
                            : L10n.text("Wi-Fi transfer is on", "Wi-Fi 传歌已开启"),
                            detail: loopback
                            ? L10n.text("No network address found. Join Wi-Fi and restart the transfer.",
                                        "未获取到局域网地址，请连接 Wi-Fi 后重新开启传歌。")
                            : L10n.text("Keep this page open. Open the full address in a browser on your computer.",
                                        "保持此页面打开，在电脑浏览器中访问下方完整地址。"), height: 88)
            if !loopback {
                Text(verbatim: address.absoluteString)
                    .font(.system(.subheadline, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityIdentifier("wifiTransferURL")
                layout {
                    Button {
                        UIPasteboard.general.string = address.absoluteString
                        copied = true
                    } label: {
                        Label(copied ? L10n.text("Copied", "已复制") : L10n.text("Copy link", "复制地址"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                            .frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("copyWiFiAddress")
                    ShareLink(item: address) {
                        Label(L10n.text("Share", "分享"), systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(L10n.text("Share address", "分享地址"))
                }
                .buttonBorderShape(.capsule)
                .task(id: copied) {
                    guard copied else { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    copied = false
                }
                Text(L10n.text("This link contains your session key. Share only with people you trust.",
                               "地址含本次访问码，请仅分享给信任的人。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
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
