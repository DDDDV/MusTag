import SwiftUI

/// The empty library is also the first-run entry point. Importing music from
/// any source naturally replaces this page with the library, without a setup gate.
struct WelcomeView: View {
    let isImporting: Bool
    let onImport: () -> Void
    let onShowFAQ: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        colorScheme == .dark
            ? Color(red: 0.65, green: 0.66, blue: 1)
            : Color(red: 0.32, green: 0.30, blue: 0.82)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 8)

                    WelcomeIllustration()
                        .frame(width: illustrationWidth(in: geometry),
                               height: illustrationWidth(in: geometry) * 0.84)
                        .padding(.bottom, 22)

                    VStack(spacing: 14) {
                        Text(L10n.text(
                            "Identify and complete song information with audio fingerprinting.",
                            "通过音频指纹技术识别并补全歌曲信息"))
                            .font(.system(.largeTitle, design: .rounded).weight(.bold))
                            .tracking(-0.7)
                            .foregroundStyle(.primary)
                            .accessibilityAddTraits(.isHeader)

                        Text(L10n.text(
                            "Batch-identify music in \(AudioFormats.summary) to fill in titles, artists, albums, release dates, genres and covers, or edit tags manually. All files are copied to this device. Review and confirm before saving to the MusTag folder in Files.",
                            "支持 \(AudioFormats.summary)，批量识别并补全歌名、艺术家、专辑、发行日期、流派与封面，也可手动编辑标签。所有文件先复制到本机，预览确认后保存到 MusTag 文件夹。"))
                            .font(.subheadline)
                            .lineSpacing(5)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 30)

                    actions
                }
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .frame(maxWidth: 480)
                .frame(minHeight: geometry.size.height)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(uiColor: .systemBackground))
        .accessibilityIdentifier("welcomeScreen")
    }

    private func illustrationWidth(in geometry: GeometryProxy) -> CGFloat {
        min(max(geometry.size.width - 56, 0), min(geometry.size.height * 0.49, 400))
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button(action: onImport) {
                Label(L10n.text("Import music", "导入音乐"), systemImage: "plus")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .padding(.vertical, 17)
                    .foregroundStyle(.white)
                    .background {
                        RoundedRectangle(cornerRadius: 17)
                            .fill(LinearGradient(
                                colors: [Color(red: 0.38, green: 0.36, blue: 0.94),
                                         Color(red: 0.29, green: 0.29, blue: 0.82)],
                                startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 17))
            }
            .buttonStyle(.plain)
            .disabled(isImporting)
            .opacity(isImporting ? 0.6 : 1)
            .accessibilityIdentifier("addAudioButton")

            Button(action: onShowFAQ) {
                Text(FAQView.title)
                    .font(.headline)
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .padding(.vertical, 15)
                    .background(accent.opacity(0.055), in: RoundedRectangle(cornerRadius: 17))
                    .overlay {
                        RoundedRectangle(cornerRadius: 17)
                            .strokeBorder(accent.opacity(0.26), lineWidth: 1)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 17))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("welcomeFAQButton")

            Label(L10n.text("Original tags and covers are kept on this device before each save.", "每次保存前，本机会自动保留原标签和封面"),
                  systemImage: "checkmark.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }
    }
}

struct FAQView: View {
    static var title: String { L10n.text("Good to know", "常见问题") }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.text("A little care for your collection.", "从一首歌开始，整理你的珍藏。"))
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text(L10n.text("Import → Identify → Review & save", "导入音乐 → 识别补全 → 预览保存"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 4)

                    answer("folder", question: L10n.text("Which files can I import?", "可以导入哪些音乐？"),
                           text: L10n.text(
                            "MusTag supports \(AudioFormats.english). Import files or folders, receive music over Wi-Fi, or download from WebDAV, SMB, FTP, Subsonic, Navidrome and FeiNiu Music in Connections. All files are saved locally.",
                            "支持 \(AudioFormats.chinese)。可导入文件或文件夹、使用 WiFi 传歌，或在“连接”中从 WebDAV、SMB、FTP、Subsonic、Navidrome、飞牛音乐下载。所有文件均保存在本机。"))

                    answer("waveform", question: L10n.text("How does recognition work?", "如何识别并补全标签？"),
                           text: L10n.text(
                            "After importing, tap Auto-match for your library, a folder or selected files. ShazamKit identifies songs without an API key or microphone. Available titles, artists, covers and album details are added to drafts for you to review. You can also edit tags manually.",
                            "导入后，点击“自动匹配”，即可处理全部音乐、当前文件夹或所选文件。默认通过 ShazamKit 识别，无需填写 API Key，也不使用麦克风。可用的歌名、艺术家、封面和专辑信息会填入草稿，等待你预览确认；也可以手动编辑标签。"))

                    answer("doc.on.doc", question: L10n.text("What if a match is wrong?", "匹配错了会影响原始文件吗？"),
                           text: L10n.text(
                            "Matches can be wrong, but your original files stay unchanged. You can review and correct the results before saving. MusTag updates only the copies in the MusTag folder.",
                            "自动匹配结果可能存在错误，但不会修改你的原始文件。你可以在保存前核对并更正结果。确认保存后，只会更新 MusTag 文件夹中的副本。"))

                    answer("checkmark.shield", question: L10n.text("Will my original audio change?", "会改变原来的音质吗？"),
                           text: L10n.text(
                            "When you confirm a save, MusTag updates the local copy and preserves the encoded audio. Before each save, it keeps the original tags and covers on this device so you can undo the change in Settings. Undo requires the local file and app data. Deleting the audio file or uninstalling MusTag makes undo unavailable.",
                            "确认保存后，MusTag 只会更新本机副本，保留原有的音频编码。每次保存前都会在本机保留原标签和封面，方便你在设置中撤销。撤销需要保留本地音频文件和 App 数据。删除音频或卸载 MusTag 后将无法撤销。"))

                    answer("square.and.pencil", question: L10n.text("What if a song isn't recognized?", "没有匹配结果怎么办？"),
                           text: L10n.text(
                            "Your existing tags are kept. Open a track to edit its details manually. Matches depend on the recognition service's catalog; covers and album details may not be available for every song. Lyrics are not currently supported.",
                            "原有标签会保留，可以点开歌曲手动编辑。匹配结果取决于识别服务的曲库，部分歌曲可能缺少封面或专辑信息。目前暂不支持歌词。"))
                }
                .padding(24)
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("welcomeFAQContent")
            .navigationTitle(Self.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done", "完成")) { dismiss() }
                        .accessibilityIdentifier("welcomeFAQDoneButton")
                }
            }
        }
    }

    private func answer(_ symbol: String, question: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(question, systemImage: symbol)
                .font(.headline)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
