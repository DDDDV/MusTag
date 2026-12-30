import SwiftUI

@MainActor
enum AppInfo {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    static let feedbackAddress = "support@netmusicapp.com"

    static var versionDetails: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let appVersion = build.map { "\(version) (\($0))" } ?? version
        let device = UIDevice.current
        return "MusTag \(appVersion)\r\n\(device.systemName) \(device.systemVersion)"
    }

    static var feedbackURL: URL? {
        var mail = URLComponents()
        mail.scheme = "mailto"
        mail.path = feedbackAddress
        let prompt = L10n.text("Describe the problem:", "问题描述：")
        mail.queryItems = [
            URLQueryItem(name: "subject", value: L10n.text("MusTag issue report", "MusTag 问题反馈")),
            URLQueryItem(name: "body", value: "\(prompt)\r\n\r\n\r\n\(versionDetails)")
        ]
        return mail.url
    }
}

private enum SettingsDestination: Hashable {
    case pro, scrapeScope, matchingRules, lyrics, filename, backups, storage, licenses
    case license(String)
}

#if DEBUG
private extension ProStore.DebugMode {
    var title: String {
        switch self {
        case .storeKit: L10n.text("Follow StoreKit", "跟随 StoreKit")
        case .free: L10n.text("Force Free", "强制免费版")
        case .pro: L10n.text("Force Pro", "强制 Pro 版")
        }
    }
}
#endif

struct SettingsIcon: View {
    enum Kind {
        case pro, scope, rules, lyrics, filename, undo, storage, privacy, terms, version, licenses, help, feedback
        #if DEBUG
        case debug
        #endif

        var design: (symbol: String, top: Color, bottom: Color) {
            switch self {
            case .pro: ("sparkles", .pink, .indigo)
            #if DEBUG
            case .debug: ("ladybug.fill", .orange, .red)
            #endif
            case .scope: ("scope", .cyan, .blue)
            case .rules: ("slider.horizontal.3", Color(red: 0.60, green: 0.53, blue: 1), .indigo)
            case .lyrics: ("text.quote", Color(red: 1, green: 0.48, blue: 0.43), .pink)
            case .filename: ("character.cursor.ibeam", .yellow, .orange)
            case .undo: ("clock.arrow.circlepath", .mint, Color(red: 0.01, green: 0.63, blue: 0.51))
            case .storage: ("internaldrive.fill", Color(white: 0.68), Color(white: 0.37))
            case .privacy: ("hand.raised.fill", .cyan, .blue)
            case .terms: ("doc.plaintext.fill", .purple, .indigo)
            case .version: ("info.circle", .cyan, .blue)
            case .licenses: ("doc.text.fill", Color(white: 0.68), Color(white: 0.37))
            case .help: ("questionmark", .cyan, .blue)
            case .feedback: ("envelope.fill", .mint, .teal)
            }
        }
    }

    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 30
    let kind: Kind

    init(_ kind: Kind) { self.kind = kind }

    var body: some View {
        let design = kind.design
        let size = min(iconSize, 38)
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        shape
            .fill(LinearGradient(colors: [design.top, design.bottom], startPoint: .top, endPoint: .bottom))
            .overlay { shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5) }
            .overlay {
                Image(systemName: design.symbol)
                    .resizable().scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: size * 0.65, height: size * 0.62)
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct SettingsRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let icon: SettingsIcon.Kind
    let title: String
    var value: String? = nil

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 12) {
                    SettingsIcon(icon)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let value {
                            Text(value).font(.subheadline).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } else {
                Label {
                    HStack(spacing: 8) {
                        Text(title)
                        if let value {
                            Spacer(minLength: 0)
                            Text(value).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    SettingsIcon(icon)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value ?? "")
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var pro: ProStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var showMailFallback = false
    @State private var paywall: LifetimeOffer?
    @State private var openingPro = false
    @State private var showProProgress = false
    @State private var key = ""
    @State private var hasLoadedKey = false
    @State private var keyError: String?
    @FocusState private var keyIsFocused: Bool

    var body: some View {
        NavigationStack(path: $model.settingsNavigationPath) {
            List {
                #if DEBUG
                if typeSize.isAccessibilitySize {
                    if pro.isEnabled { Section { proButton } }
                } else {
                    debugProSection
                }
                #else
                if pro.isEnabled { Section { proButton } }
                #endif
                Section {
                    Picker(L10n.text("Recognition service", "识别服务"), selection: $model.recognitionProvider) {
                        ForEach(RecognitionProvider.allCases) { provider in
                            Text(provider.title).tag(provider)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("recognitionProviderPicker")
                    .disabled(model.isWorking)
                    if model.recognitionProvider == .shazamKit {
                        LabeledContent {
                            Text(L10n.text("No API key needed", "无需 API Key"))
                                .font(.subheadline).foregroundStyle(.secondary)
                        } label: {
                            HStack(spacing: 12) {
                                ConnectionArtwork(.recognition, height: 42)
                                Text("ShazamKit").font(.headline)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("ShazamKit")
                        .accessibilityValue(L10n.text("No API key needed", "无需 API Key"))
                        .accessibilityIdentifier("recognitionStatus")
                    }
                } header: {
                    Text(L10n.text("Music recognition", "歌曲识别")).groupedPageHeading()
                } footer: {
                    if model.recognitionProvider == .shazamKit {
                        Text(L10n.text("ShazamKit sends Apple an audio signature, without uploading the recording or using the microphone. Music access is optional. Choose whether to look up Apple Music details or download covers in Match write rules.",
                                       "ShazamKit 向 Apple 发送音频签名，无需麦克风，也不上传原音频。音乐访问权限可选。在“匹配写入规则”中可分别设置 Apple Music 补全和封面下载。"))
                    }
                }

                Section {
                    NavigationLink(value: SettingsDestination.scrapeScope) {
                        SettingsRow(icon: .scope, title: ScrapeScope.settingLabel, value: model.scrapeScope.shortLabel)
                    }
                    .accessibilityValue(model.scrapeScope.label)
                    .accessibilityIdentifier("scrapeScopeButton")
                    NavigationLink(value: SettingsDestination.matchingRules) {
                        SettingsRow(icon: .rules, title: L10n.text("Match write rules", "匹配写入规则"))
                    }
                    .accessibilityIdentifier("matchingRulesButton")
                    NavigationLink(value: SettingsDestination.lyrics) {
                        if typeSize.isAccessibilitySize {
                            SettingsRow(icon: .lyrics, title: L10n.text("Lyrics", "歌词"), value: "LRCLIB · " + lyricsSettingsSummary)
                        } else {
                            SettingsRow(icon: .lyrics, title: L10n.text("Lyrics (LRCLIB)", "歌词（LRCLIB）"), value: lyricsSettingsSummary)
                        }
                    }
                    .accessibilityValue(typeSize.isAccessibilitySize ? "LRCLIB · " + lyricsSettingsSummary : lyricsSettingsSummary)
                    .accessibilityIdentifier("lyricsSettingsButton")
                    NavigationLink(value: SettingsDestination.filename) {
                        SettingsRow(icon: .filename, title: SaveFilenamePolicy.settingLabel, value: pro.isPro ? nil : "Pro")
                    }
                    .accessibilityValue(pro.isPro ? model.saveFilenamePolicy.label : "Pro")
                    .accessibilityIdentifier("renameOnSaveButton")
                }

                if model.recognitionProvider == .acoustID {
                    Section {
                        SecureField(L10n.text("Application API key", "Application API Key"), text: $key)
                            .textContentType(.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($keyIsFocused)
                            .accessibilityIdentifier("apiKeyField")
                        if key != model.apiKey {
                            Button(L10n.text("Save key", "保存 Key")) {
                                do {
                                    try model.saveAPIKey(key)
                                    key = model.apiKey
                                    keyError = nil
                                    keyIsFocused = false
                                }
                                catch { keyError = error.localizedDescription }
                            }
                            .accessibilityIdentifier("saveKeyButton")
                        }
                        if let keyError {
                            Text(keyError).font(.footnote).foregroundStyle(.red)
                        }
                        LabeledContent(L10n.text("Fingerprint recognition", "指纹识别")) {
                            Text(model.hasAPIKey ? L10n.text("Configured", "已配置") : L10n.text("Key required", "需要配置 Key"))
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(L10n.text("Fingerprint recognition", "指纹识别"))
                        .accessibilityValue(model.hasAPIKey ? L10n.text("Configured", "已配置") : L10n.text("Key required", "需要配置 Key"))
                        .accessibilityIdentifier("recognitionStatus")
                        Link(L10n.text("Get an AcoustID application key", "获取 AcoustID 应用 Key"), destination: URL(string: "https://acoustid.org/new-application")!)
                    } header: {
                        ConnectionSectionTitle("AcoustID")
                    } footer: {
                        Text(L10n.text("Use an application key, not a user key. Recognition sends only the audio fingerprint and duration, and fills the available title and artist. Your key is stored securely on this device. ShazamKit and manual editing work without a key.", "请填写应用 Key，而非用户 Key。识别仅发送音频指纹和时长，填入可用的歌名与艺术家；Key 安全保存在此设备。未配置时仍可使用 ShazamKit 和手动编辑。"))
                    }
                }

                Section {
                    NavigationLink(value: SettingsDestination.backups) {
                        SettingsRow(icon: .undo, title: L10n.text("Undo saved changes", "撤销已保存的修改"),
                                    value: pro.isPro ? nil : "Pro")
                    }
                    .accessibilityIdentifier("backupHistoryButton")
                    NavigationLink(value: SettingsDestination.storage) {
                        SettingsRow(icon: .storage, title: L10n.text("Storage", "存储空间"))
                    }
                    .accessibilityIdentifier("storageSettingsButton")
                } footer: {
                    Text(L10n.text("Automatic backups and previews are free. Restoring from a backup requires Pro and the local audio file and app data. Deleting the file or uninstalling MusTag makes undo unavailable.", "自动备份和查看预览免费，从备份恢复需解锁 Pro，并保留对应的本地音频文件和 App 数据。删除音频或卸载 MusTag 后将无法撤销。"))
                }

                Section {
                    LabeledContent {
                        Text(AppInfo.version)
                    } label: {
                        SettingsRow(icon: .version, title: L10n.text("Version", "版本"))
                    }
                    NavigationLink(value: SettingsDestination.licenses) {
                        SettingsRow(icon: .licenses, title: L10n.text("Open-source licenses", "开源许可"))
                    }
                    .accessibilityIdentifier("licensesButton")
                } footer: {
                    Text(L10n.text("Personal preview · \(AudioFormats.summary)", "个人预览版 · \(AudioFormats.summary)"))
                }

                Section {
                    websiteLink(.privacy, icon: .privacy)
                    websiteLink(.terms, icon: .terms)
                    websiteLink(.support, icon: .help)
                    feedbackButton
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(20)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L10n.text("Settings", "设置"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                #if DEBUG
                if typeSize.isAccessibilitySize {
                    ToolbarItem(placement: .topBarTrailing) { debugProMenu }
                }
                #endif
                if keyIsFocused {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button(L10n.text("Done", "完成")) { keyIsFocused = false }
                            .accessibilityIdentifier("dismissKeyboardButton")
                    }
                }
            }
            .onAppear {
                guard !hasLoadedKey else { return }
                key = model.apiKey
                hasLoadedKey = true
            }
            .task(id: pro.canShowPaywall && scenePhase == .active) {
                if scenePhase == .active { pro.preparePaywall() }
                else { pro.discardPreparedPaywall() }
            }
            .task(id: openingPro) {
                guard openingPro else { return }
                let content = await pro.loadPaywall()
                guard !Task.isCancelled else { return }
                openingPro = false
                showProProgress = false
                guard model.selectedTab == .settings, model.settingsNavigationPath.isEmpty else { return }
                paywall = content
                model.settingsNavigationPath.append(SettingsDestination.pro)
            }
            .onDisappear {
                openingPro = false
                showProProgress = false
                pro.discardPreparedPaywall()
            }
            .navigationDestination(for: SettingsDestination.self) { destination in
                switch destination {
                case .pro: ProView(paywall: $paywall)
                case .scrapeScope: ScrapeScopeSettingsView()
                case .filename: FilenameSettingsView()
                case .matchingRules: MatchingRulesView()
                case .lyrics: LyricsSettingsView()
                case .backups: BackupHistoryView()
                case .storage: StorageSettingsView()
                case .licenses: LicenseView()
                case .license(let name): LicenseTextView(name: name)
                }
            }
        }
    }

    private func websiteLink(_ page: MusTagWebPage, icon: SettingsIcon.Kind) -> some View {
        Link(destination: page.url()) {
            externalLinkLabel(icon: icon, title: page.title)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("\(page.rawValue)Link")
    }

    private var feedbackButton: some View {
        Button {
            guard let url = AppInfo.feedbackURL else {
                showMailFallback = true
                return
            }
            openURL(url) { opened in
                if !opened { showMailFallback = true }
            }
        } label: {
            externalLinkLabel(icon: .feedback, title: L10n.text("Report a problem by email", "遇到问题联系我"))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("feedbackButton")
        .alert(L10n.text("Couldn’t open an email app", "无法打开邮件应用"), isPresented: $showMailFallback) {
            Button(L10n.text("Copy email address", "复制邮箱地址")) {
                UIPasteboard.general.string = AppInfo.feedbackAddress
            }
            Button(L10n.text("Copy version info", "复制版本信息")) {
                UIPasteboard.general.string = AppInfo.versionDetails
            }
            Button(L10n.text("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text("\(AppInfo.feedbackAddress)\n\n\(AppInfo.versionDetails)")
        }
    }

    private func externalLinkLabel(icon: SettingsIcon.Kind, title: String) -> some View {
        HStack {
            SettingsRow(icon: icon, title: title)
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    #if DEBUG
    private var debugProSection: some View {
        Section {
            if pro.isEnabled { proButton }
            debugProMenu
        } footer: {
            if pro.debugMode != .storeKit {
                Text(L10n.text("This setting only affects this device. Select Follow StoreKit to verify a purchase or restore.",
                               "仅影响本机。要验证购买或恢复结果，请选「跟随 StoreKit」。"))
            }
        }
    }

    private var debugProMenu: some View {
        let title = L10n.text("Pro (Debug)", "Pro 状态调试")
        return Menu {
            Picker(title, selection: $pro.debugMode) {
                ForEach(ProStore.DebugMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.inline)
        } label: {
            if typeSize.isAccessibilitySize {
                Image(systemName: "ladybug.fill")
                    .foregroundStyle(pro.debugMode == .storeKit ? Color.secondary : .orange)
            } else {
                HStack {
                    SettingsRow(icon: .debug, title: title, value: pro.debugMode.title)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(pro.debugMode.title)
        .accessibilityIdentifier("debugProModePicker")
        .disabled(openingPro || pro.action != nil)
    }
    #endif

    private var proButton: some View {
        Button {
            guard !openingPro, pro.action == nil else { return }
            openingPro = true
        } label: {
            HStack {
                SettingsRow(icon: .pro, title: "MusTag Pro", value: pro.settingsLabel)
                if showProProgress {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("MusTag Pro")
        .accessibilityValue(showProProgress ? L10n.text("Loading", "正在加载") : pro.settingsLabel)
        .accessibilityIdentifier("proSettingsButton")
        .task(id: openingPro) {
            guard openingPro else { return }
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled && openingPro { showProProgress = true }
        }
    }

    private var lyricsSettingsSummary: String {
        if !model.lyricsSettings.autoFetchDuringMatch {
            return L10n.text("Manual only", "仅手动")
        }
        return model.lyricsSettings.syncedOnly
            ? L10n.text("Synced only", "仅同步")
            : L10n.text("Auto", "自动")
    }
}

private struct LyricsSettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle(
                    L10n.text("Auto-fetch lyrics during match", "自动匹配时同时刮削歌词"),
                    isOn: $model.lyricsSettings.autoFetchDuringMatch
                )
                .accessibilityIdentifier("lyricsAutoFetchToggle")

                Toggle(
                    L10n.text("Synced lyrics only", "仅获取同步歌词"),
                    isOn: $model.lyricsSettings.syncedOnly
                )
                .accessibilityIdentifier("lyricsSyncedOnlyToggle")
            } header: {
                Text("LRCLIB")
            } footer: {
                Text(L10n.text(
                    "LRCLIB is free and requires no API key. MusTag sends only the track's title, artist, album and duration—never your audio. When \"Synced lyrics only\" is off, plain lyrics are used if no synced LRC version is available. Tracks marked as instrumental are skipped.\n\nYou can also fetch lyrics independently from the library bar, multi-select bar, or track details without running ShazamKit or AcoustID.",
                    "LRCLIB 免费且无需 API Key。MusTag 仅发送歌名、艺术家、专辑与时长，绝不上传音频。关闭「仅获取同步歌词」时，无同步版本会自动回退到纯文本歌词；纯音乐曲目将自动跳过。\n\n你也可以随时在首页、文件夹、多选底栏或单曲详情页独立触发「仅刮削歌词」，无需重新识别音频。"
                ))
            }

            Section {
                LabeledContent("MP3 / WAV / AIFF / DSF", value: "ID3v2 (SYLT + USLT)")
                LabeledContent("FLAC / OGG / OPUS", value: "Vorbis (LYRICS)")
                LabeledContent("M4A", value: "MP4 (©lyr)")
                LabeledContent("APE / WavPack", value: "APEv2 (Lyrics)")
            } header: {
                Text(L10n.text("Format embedding specs", "各格式歌词嵌入规范"))
            } footer: {
                Text(L10n.text(
                    "ID3v2 synced lyrics write both binary SYLT (milliseconds) and USLT (LRC) for maximum player compatibility while keeping original ID3v2.3/v2.4 versions. Plain lyrics remove any stale SYLT frame.",
                    "ID3v2 同步歌词同时写入标准二进制 SYLT（毫秒时间戳）与 USLT（LRC 原文），兼顾各类播放器兼容性并保留原有 ID3v2.3/v2.4 版本；写入纯文本或清空时自动清理旧的 SYLT 帧。"
                ))
            }
        }
        .disabled(model.isWorking)
        .navigationTitle(L10n.text("Lyrics (LRCLIB)", "歌词（LRCLIB）"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct RecentlyDeletedNotice: View {
    let bytes: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L10n.text("Recently Deleted", "最近删除"), systemImage: "trash.circle")
                .font(.headline).foregroundStyle(.orange)
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            Text(L10n.text(
                "These files still occupy " + size + " on this device. In Files → Browse → Recently Deleted, you can recover them for 30 days or permanently delete selected items to free space.",
                "这些文件仍占用本应用 " + size + " 空间。请前往系统「文件」App → 浏览 → 最近删除，可在 30 天内恢复，或选择要永久删除的项目以释放空间。"))
                .font(.subheadline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("recentlyDeletedNotice")
    }
}

private struct StorageSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var usage: StorageUsage?
    @State private var confirmation: Cleanup?

    private enum Cleanup: String, Identifiable {
        case unused, all
        var id: Self { self }
        var title: String {
            switch self {
            case .unused: L10n.text("Clean up unused undo history", "清理已失效和已恢复的历史")
            case .all: L10n.text("Clear all undo history", "清空全部撤销历史")
            }
        }
        var message: String {
            switch self {
            case .unused: L10n.text("Remove unused backups and completed records. History needed to undo remaining edits will be kept.",
                                    "移除不再使用的备份及已完成的记录，保留撤销其他修改所需的历史。")
            case .all: L10n.text("This permanently deletes every undo record and backup. Your audio files stay on this device. Saved edits can no longer be undone.",
                                 "将永久删除所有撤销记录及备份。音频文件仍保留在本机，此前保存的修改将无法撤销。")
            }
        }
    }

    var body: some View {
        Form {
            Section {
                if let usage {
                    row(L10n.text("Visible local audio", "可见本地音频"), bytes: usage.music)
                    row(L10n.text("Other visible files", "其他可见文件"), bytes: usage.otherVisibleFiles)
                    row(L10n.text("Undo backups and history", "撤销备份与历史"), bytes: usage.undo)
                    row(L10n.text("Stored covers", "封面文件"), bytes: usage.artwork)
                    row(L10n.text("Stored lyrics", "歌词文件"), bytes: usage.lyrics)
                    row(L10n.text("Recently Deleted", "最近删除"), bytes: usage.recentlyDeleted)
                } else {
                    ProgressView(L10n.text("Measuring storage…", "正在统计存储空间…"))
                }
            } footer: {
                Text(L10n.text("File sizes include items removed from the library list. iPhone Storage may also include system and temporary data.",
                               "按文件大小统计，包括仅从资料库列表移除的文件。iPhone 储存空间还可能计入系统和临时数据。"))
            }
            if let bytes = usage?.recentlyDeleted, bytes > 0 {
                Section { RecentlyDeletedNotice(bytes: bytes) }
            }
            Section {
                Button(Cleanup.unused.title) { confirmation = .unused }
                    .accessibilityIdentifier("cleanUnusedUndoButton")
                Button(Cleanup.all.title, role: .destructive) { confirmation = .all }
                    .accessibilityIdentifier("clearAllUndoButton")
            }
            .disabled(!model.canDeleteLocalFiles)
        }
        .navigationTitle(L10n.text("Storage", "存储空间"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.isWorking) {
            if !model.isWorking { await refresh() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .refreshable { await refresh() }
        .alert(item: $confirmation) { action in
            Alert(title: Text(action.title), message: Text(action.message),
                  primaryButton: .destructive(Text(action == .all ? L10n.text("Clear history", "清空历史") : L10n.text("Clean up", "清理"))) {
                      Task { await model.cleanBackupHistory(clearAll: action == .all); await refresh() }
                  }, secondaryButton: .cancel(Text(L10n.text("Cancel", "取消"))))
        }
    }

    private func row(_ name: String, bytes: Int64?) -> some View {
        LabeledContent(name, value: bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
                       ?? L10n.text("Unavailable", "无法读取"))
    }

    private func refresh() async {
        let result = await model.storageUsage()
        if !Task.isCancelled { usage = result }
    }
}

private struct ScrapeScopeSettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                Picker(L10n.text("Batch matching", "批量匹配范围"), selection: $model.scrapeScope) {
                    ForEach(ScrapeScope.allCases) { scope in
                        Text(scope.label).tag(scope)
                            .accessibilityIdentifier("scrapeScope_\(scope.rawValue)")
                    }
                }
                .pickerStyle(.inline)
            } footer: {
                Text(L10n.text(
                    "\"Missing tags or cover only\" matches tracks missing any of the 8 tag fields (title, artist, album, album artist, release date, track, disc, genre) or cover art, including previously matched tracks that still have gaps. \"Re-scrape all tracks\" re-matches every track in the batch regardless of existing tags or scraping status.\n\nApplies to batch auto-match in the library and folders (including multi-select). Single-track details can always be re-matched. How matched tags are written still follows Match write rules.",
                    "「仅刮削缺失」会对缺失任意 8 项标签（歌名、艺术家、专辑、专辑艺术家、发行日期、曲序、碟号、流派）或封面的歌曲执行批量匹配（包含此前已刮削但仍有缺失的歌曲），仅跳过标签与封面均完整的歌曲。「全部重新刮削」会无视已有完整标签或刮削记录，对范围内的全部歌曲重新识别。\n\n此设置作用于首页、文件夹及多选的批量匹配；单曲详情页仍可随时重新匹配。匹配后的写入方式仍遵循「匹配写入规则」。"
                ))
            }
        }
        .disabled(model.isWorking)
        .navigationTitle(ScrapeScope.settingLabel)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct FilenameSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var pro: ProStore

    var body: some View {
        Form {
            Section {
                Picker(SaveFilenamePolicy.settingLabel, selection: $model.saveFilenamePolicy) {
                    ForEach(SaveFilenamePolicy.allCases, id: \.self) { policy in
                        Text(policy.label + (policy != .keepOriginal && !pro.isPro ? " · Pro" : ""))
                            .tag(policy).accessibilityIdentifier("filenamePolicy_\(policy.rawValue)")
                    }
                }
                .pickerStyle(.inline)
            } footer: {
                Text(L10n.text("Applies when you save changes to a file with a usable title. Files that already match the rule keep their name. If a name is taken in the same folder, MusTag adds a number and keeps both files. Undo also restores the original filename.",
                               "保存修改时按所选规则重命名（需已有有效歌名；文件名已符合规则时保持不变）。同一文件夹内遇到重名会自动编号，保留已有文件。撤销保存时也会恢复原文件名。"))
            }
            Section(L10n.text("Example", "示例")) {
                let tags = AudioTags(title: L10n.text("Sunny Day", "晴天"), artist: L10n.text("Jay Chou", "周杰伦"), trackNumber: "1")
                let stem = model.saveFilenamePolicy.stem(for: tags)
                Text("Track01.flac → " + (stem.map { $0 + ".flac" } ?? "Track01.flac"))
                    .accessibilityIdentifier("filenamePolicyExample")
            }
        }
        .navigationTitle(SaveFilenamePolicy.settingLabel)
        .navigationBarTitleDisplayMode(.inline)
        .proOffers(for: model.selectedTab == .settings ? [.rename] : [])
    }
}

private struct MatchingRulesView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                Picker(L10n.text("Apply matches", "写入方式"), selection: $model.metadataApplicationPolicy.mode) {
                    ForEach(MetadataApplicationPolicy.Mode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                            .accessibilityIdentifier("matchingRule_\(mode.rawValue)")
                    }
                }
                .pickerStyle(.inline)
            } footer: {
                Text(L10n.text("Matches fill empty fields. Changes to these rules apply only to future matches.",
                               "原文件为空的字段会自动补全。更改规则仅影响后续匹配。"))
            }
            if model.metadataApplicationPolicy.mode == .keepSelected {
                Section {
                    ForEach(MetadataApplicationPolicy.Group.allCases, id: \.self) { group in
                        Toggle(group.label, isOn: Binding(get: {
                            model.metadataApplicationPolicy.protectedGroups.contains(group)
                        }, set: { enabled in
                            if enabled { model.metadataApplicationPolicy.protectedGroups.insert(group) }
                            else { model.metadataApplicationPolicy.protectedGroups.remove(group) }
                        }))
                        .accessibilityIdentifier("protectMetadata_\(group.rawValue)")
                    }
                    if model.metadataApplicationPolicy.protectedGroups.contains(.lyrics) {
                        Toggle(
                            L10n.text("Allow synced lyrics to upgrade plain lyrics", "允许同步歌词升级覆盖纯文本"),
                            isOn: $model.metadataApplicationPolicy.upgradePlainLyricsWithSynced
                        )
                        .accessibilityIdentifier("upgradePlainLyricsToggle")
                    }
                } header: {
                    Text(L10n.text("Keep original on conflict", "发生冲突时保留"))
                } footer: {
                    Text(L10n.text("If any protected release detail conflicts, the album, album artist, release date, track and disc stay together, including empty values. When protecting lyrics, you can still allow synced LRC lyrics to upgrade existing plain-text lyrics.",
                                   "保护专辑与发行信息时，只要其中一项冲突，就整组保留原专辑、专辑艺术家、发行日期、曲序和碟号，包括空值。保护歌词时，默认仍允许用同步歌词升级已有的纯文本歌词。"))
                }
            }
            Section {
                Toggle(L10n.text("Look up Apple Music details", "查询 Apple Music 发行信息"),
                       isOn: $model.metadataApplicationPolicy.lookUpAppleMusic)
                    .accessibilityIdentifier("lookUpAppleMusic")
                Toggle(L10n.text("Download matched covers", "下载匹配封面"),
                       isOn: $model.metadataApplicationPolicy.downloadMatchedCovers)
                    .accessibilityIdentifier("downloadMatchedCovers")
            } header: {
                Text(L10n.text("Shazam matches", "Shazam 匹配"))
            } footer: {
                Text(L10n.text("With music access, MusTag can look up the album, release date, track and disc by song ID. Covers can come from Apple Music or Shazam. Turn off both to use just the Shazam tags. Existing drafts stay as they are.",
                               "允许访问音乐后，可按歌曲标识查询专辑、日期、曲序和碟号。封面来自 Apple Music 或 Shazam。两项均关闭时只采用 Shazam 的基础标签，不影响现有草稿。"))
            }
        }
        .disabled(model.isWorking)
        .navigationTitle(L10n.text("Match write rules", "匹配写入规则"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseView: View {
    var body: some View {
        List {
            Section {
                NavigationLink("TagLib · MPL 1.1", value: SettingsDestination.license("TagLib-MPL-1.1"))
                    .accessibilityIdentifier("taglibLicenseButton")
                NavigationLink("TagLib · LGPL", value: SettingsDestination.license("TagLib-LGPL"))
                NavigationLink("Chromaprint · LGPL 2.1", value: SettingsDestination.license("Chromaprint"))
                NavigationLink("utf8cpp · Boost Software License", value: SettingsDestination.license("utf8cpp"))
                ForEach(["Ogg", "Vorbis", "Opus", "OpusFile", "WavPack", "MonkeysAudio"], id: \.self) { name in
                    NavigationLink("\(name == "MonkeysAudio" ? "Monkey’s Audio" : name) · \(name == "Opus" ? "BSD-3-Clause / BSD-2-Clause" : "BSD-3-Clause")", value: SettingsDestination.license(name))
                        .accessibilityIdentifier("license-" + name)
                }
                NavigationLink("SMBClient · MIT", value: SettingsDestination.license("SMBClient"))
            }
            Section {
                Link("ShazamKit", destination: URL(string: "https://developer.apple.com/shazamkit/")!)
                Link("AcoustID", destination: URL(string: "https://acoustid.org/")!)
                Link("MusicKit", destination: URL(string: "https://developer.apple.com/musickit/")!)
                Link("LRCLIB", destination: URL(string: "https://lrclib.net/")!)
            } header: { Text(L10n.text("Metadata services", "元数据服务")) }
        }
        .navigationTitle(L10n.text("Acknowledgements", "致谢"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseTextView: View {
    let name: String
    private var contents: String {
        let url = Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "Resources/Licenses")
            ?? Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "Licenses")
            ?? Bundle.main.url(forResource: name, withExtension: "txt")
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else {
            return L10n.text("License file unavailable.", "未找到许可文件。")
        }
        return text
    }
    var body: some View {
        ScrollView {
            Text(contents)
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding()
                .accessibilityIdentifier("licenseText")
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
