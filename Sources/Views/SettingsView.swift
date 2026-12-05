import SwiftUI

private enum SettingsDestination: Hashable {
    case scrapeScope, matchingRules, filename, backups, storage, licenses
    case license(String)
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var key = ""
    @State private var hasLoadedKey = false
    @State private var keyError: String?
    @FocusState private var keyIsFocused: Bool

    var body: some View {
        NavigationStack(path: $model.settingsNavigationPath) {
            Form {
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
                        LabeledContent("ShazamKit", value: L10n.text("No API key needed", "无需 API Key"))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("ShazamKit")
                            .accessibilityValue(L10n.text("No API key needed", "无需 API Key"))
                            .accessibilityIdentifier("recognitionStatus")
                    }
                } header: {
                    Text(L10n.text("Music recognition", "歌曲识别"))
                } footer: {
                    if model.recognitionProvider == .shazamKit {
                        Text(L10n.text("ShazamKit identifies selected files without using the microphone. Audio signatures are sent to Apple; the original audio is not uploaded. Apple Music can complete album, release date, track and disc details after you grant music access. Review matched tags and covers before saving.", "ShazamKit 直接识别所选文件，无需使用麦克风。音频签名会发送至 Apple，原音频不会上传。授予音乐访问权限后，可通过 Apple Music 补全专辑、发行日期、曲序和碟号。匹配的标签和封面需预览确认后保存。"))
                    }
                }

                Section {
                    NavigationLink(value: SettingsDestination.scrapeScope) {
                        LabeledContent {
                            Text(model.scrapeScope.shortLabel)
                                .foregroundStyle(.secondary)
                        } label: {
                            Label(ScrapeScope.settingLabel, systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                    .accessibilityValue(model.scrapeScope.label)
                    .accessibilityIdentifier("scrapeScopeButton")
                    NavigationLink(value: SettingsDestination.matchingRules) {
                        Label(L10n.text("Match write rules", "匹配写入规则"), systemImage: "slider.horizontal.3")
                    }
                    .accessibilityIdentifier("matchingRulesButton")
                    NavigationLink(value: SettingsDestination.filename) {
                        Label(SaveFilenamePolicy.settingLabel, systemImage: "character.cursor.ibeam")
                    }
                    .accessibilityValue(model.saveFilenamePolicy.label)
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
                        Text("AcoustID")
                    } footer: {
                        Text(L10n.text("Use an application key, not a user key. Recognition sends only the audio fingerprint and duration, and fills the available title and artist. Your key is stored securely on this device. ShazamKit and manual editing work without a key.", "请填写应用 Key，而非用户 Key。识别仅发送音频指纹和时长，填入可用的歌名与艺术家；Key 安全保存在此设备。未配置时仍可使用 ShazamKit 和手动编辑。"))
                    }
                }

                Section {
                    NavigationLink(value: SettingsDestination.backups) {
                        Label(L10n.text("Undo saved changes", "撤销已保存的修改"), systemImage: "clock.arrow.circlepath")
                    }
                    .accessibilityIdentifier("backupHistoryButton")
                    NavigationLink(value: SettingsDestination.storage) {
                        Label(L10n.text("Storage", "存储空间"), systemImage: "internaldrive")
                    }
                    .accessibilityIdentifier("storageSettingsButton")
                } footer: {
                    Text(L10n.text("Before each save, MusTag keeps the original tags and covers on this device. Undo requires the local audio file and app data. Deleting the file or uninstalling MusTag makes undo unavailable.", "每次保存前，MusTag 都会在本机保留原标签和封面。撤销需要保留对应的本地音频文件和 App 数据。删除音频或卸载 MusTag 后将无法撤销。"))
                }

                Section {
                    LabeledContent(L10n.text("Version", "版本"), value: "0.1.0")
                    NavigationLink(L10n.text("Open-source licenses", "开源许可"), value: SettingsDestination.licenses)
                        .accessibilityIdentifier("licensesButton")
                } footer: {
                    Text(L10n.text("Personal preview · \(AudioFormats.summary)", "个人预览版 · \(AudioFormats.summary)"))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L10n.text("Settings", "设置"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
            .navigationDestination(for: SettingsDestination.self) { destination in
                switch destination {
                case .scrapeScope: ScrapeScopeSettingsView()
                case .filename: FilenameSettingsView()
                case .matchingRules: MatchingRulesView()
                case .backups: BackupHistoryView()
                case .storage: StorageSettingsView()
                case .licenses: LicenseView()
                case .license(let name): LicenseTextView(name: name)
                }
            }
        }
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

    var body: some View {
        Form {
            Section {
                Picker(SaveFilenamePolicy.settingLabel, selection: $model.saveFilenamePolicy) {
                    ForEach(SaveFilenamePolicy.allCases, id: \.self) { policy in
                        Text(policy.label).tag(policy).accessibilityIdentifier("filenamePolicy_\(policy.rawValue)")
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
                } header: {
                    Text(L10n.text("Keep original on conflict", "发生冲突时保留"))
                } footer: {
                    Text(L10n.text("If any protected release detail conflicts, the album, album artist, release date, track and disc stay together, including empty values.",
                                   "保护专辑与发行信息时，只要其中一项冲突，就整组保留原专辑、专辑艺术家、发行日期、曲序和碟号，包括空值。"))
                }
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
