import SwiftUI
import UniformTypeIdentifiers

struct TrackEditorView: View {
    @Environment(\.taskHidesBatchActions) private var taskHidesBatchActions
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    @ScaledMetric(relativeTo: .subheadline) private var labelWidth: CGFloat = L10n.isChinese ? 84 : 98
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let documentID: UUID
    @State private var showsReview = false
    @State private var choosingCover = false
    @State private var showsDiscard = false
    @State private var showsLyricsEditor = false
    @State private var showsLyricsSearch = false
    @State private var lyricsPreview: String?
    @FocusState private var focusedField: TagField?

    var body: some View {
        Group {
            if let document = model.document(documentID) {
                Form {
                    fileSection(for: document)
                    if let error = document.error {
                        Section {
                            Label(error, systemImage: "exclamationmark.circle")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section {
                        tagInput(.title, document: document)
                        tagInput(.artist, document: document)
                        tagInput(.album, document: document)
                        tagInput(.albumArtist, document: document)
                    } header: {
                        Text(L10n.text("Song", "歌曲信息")).groupedPageHeading()
                    }

                    Section {
                        tagInput(.year, document: document)
                        tagInput(.trackNumber, document: document)
                        tagInput(.discNumber, document: document)
                        tagInput(.genre, document: document)
                    } header: {
                        Text(L10n.text("Release", "发行信息")).groupedPageHeading()
                    } footer: {
                        if document.original != document.draft {
                            Text(L10n.text("Swipe left on a tag with a blue dot to revert it. Changes are written only after you review and save.",
                                           "左滑带蓝点的标签可撤销该项修改。预览并确认保存后才会写入文件。"))
                        } else {
                            Text(L10n.text("Changes stay in the draft until you review and save.", "修改先保存在草稿中，预览确认后才会写入文件。"))
                        }
                    }

                    coverSection(for: document)
                    lyricsSection(for: document)

                    if let candidates = model.candidates[documentID], !candidates.isEmpty {
                        Section {
                            ForEach(candidates) { candidate in
                                candidateView(candidate)
                            }
                        } header: {
                            Text(L10n.text("Matching candidates", "匹配候选")).groupedPageHeading()
                        } footer: {
                            VStack(alignment: .leading, spacing: 6) {
                                if candidates.contains(where: { $0.score != nil }) {
                                    Text(L10n.text("Fingerprint matches are sorted by similarity. Tied matches or matches below 90% need manual selection. AcoustID supplies the available title and artist; other fields keep their original values.", "指纹候选按相似度从高到低排列。最高分并列或低于 90% 时需手动选择。AcoustID 提供可用的歌名和艺术家，其余字段保留原文件内容。"))
                                }
                                if candidates.contains(where: { $0.source == .shazamKit }) {
                                    Text(L10n.text("Shazam identifies the recording. Apple Music can supply release details. Check the edition before saving.", "Shazam 识别录音，Apple Music 可补充发行信息。保存前请核对版本。"))
                                }
                                Text(L10n.text("Matches follow your match write rules in Settings. Review draft changes before saving.", "候选按设置中的匹配写入规则填入草稿。预览确认后保存。"))
                            }
                        }
                    } else {
                        Section {
                            EmptyView()
                        } footer: {
                            Text(model.recognitionHint)
                        }
                    }
                }
                .contentMargins(.top, 12, for: .scrollContent)
                .listSectionSpacing(18)
                .scrollDismissesKeyboard(.interactively)
                .frame(maxWidth: 800)
                .frame(maxWidth: .infinity)
                .background(Color(uiColor: .systemGroupedBackground))
                .disabled(model.isWorking)
                .navigationTitle(L10n.text("Edit tags", "编辑标签"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    let canShowExport = AudioExportEligibility.canExport(document)
                    if focusedField != nil {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L10n.text("Done", "完成")) { focusedField = nil }
                                .fontWeight(.semibold)
                                .accessibilityIdentifier("dismissKeyboardButton")
                        }
                    }
                    if canShowExport && focusedField == nil {
                        ToolbarItem(placement: .topBarTrailing) {
                            Menu {
                                Button {
                                    focusedField = nil
                                    model.requestOpenInOtherApp(documentID: documentID)
                                } label: {
                                    Label(L10n.text("Open in other app", "使用其他应用打开"), systemImage: "arrow.up.forward.app")
                                }
                                .disabled(!model.canExportLocalFiles)
                                .accessibilityIdentifier("trackOpenInOtherAppButton")

                                Button {
                                    focusedField = nil
                                    model.requestShare(documentIDs: [documentID])
                                } label: {
                                    Label(L10n.text("Share", "分享"), systemImage: "square.and.arrow.up")
                                }
                                .disabled(!model.canExportLocalFiles)
                                .accessibilityIdentifier("trackShareButton")
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .disabled(!model.canExportLocalFiles)
                            .accessibilityLabel(L10n.text("Open or share", "打开或分享"))
                            .accessibilityIdentifier("trackExportMenuButton")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            if canShowExport {
                                Button {
                                    focusedField = nil
                                    model.requestOpenInOtherApp(documentID: documentID)
                                } label: {
                                    Label(L10n.text("Open in other app", "使用其他应用打开"), systemImage: "arrow.up.forward.app")
                                }
                                .disabled(!model.canExportLocalFiles)
                                .accessibilityIdentifier("trackMoreOpenInOtherAppButton")

                                Button {
                                    focusedField = nil
                                    model.requestShare(documentIDs: [documentID])
                                } label: {
                                    Label(L10n.text("Share", "分享"), systemImage: "square.and.arrow.up")
                                }
                                .disabled(!model.canExportLocalFiles)
                                .accessibilityIdentifier("trackMoreShareButton")

                                Divider()
                            }
                            Button(role: .destructive) { showsDiscard = true } label: {
                                Label(L10n.text("Discard draft", "撤销草稿修改"), systemImage: "arrow.uturn.backward")
                            }
                            .disabled(!document.hasChanges || model.isWorking)
                            Button(role: .destructive) {
                                focusedField = nil
                                model.prepareDeletion(documentIDs: [documentID])
                            } label: {
                                Label(L10n.text("Delete local file", "删除本地文件"), systemImage: "trash")
                            }
                            .disabled(!model.canDeleteLocalFiles)
                            .accessibilityIdentifier("trackDeleteButton")
                        } label: { Image(systemName: "ellipsis") }
                        .accessibilityLabel(L10n.text("More options", "更多操作"))
                        .accessibilityIdentifier("trackMoreButton")
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !taskHidesBatchActions && focusedField == nil {
                        trackActionBar(for: document)
                    }
                }
                .confirmationDialog(L10n.text("Discard unsaved changes?", "撤销尚未写入的修改？"), isPresented: $showsDiscard, titleVisibility: .visible) {
                    Button(L10n.text("Discard changes", "撤销修改"), role: .destructive) { model.discardChanges(for: documentID) }
                }
                .sheet(isPresented: $showsReview) { ReviewSheet(documentIDs: [documentID]) }
                .fileImporter(isPresented: $choosingCover, allowedContentTypes: [.jpeg, .png]) { result in
                    switch result {
                    case .success(let url): model.importCover(from: url, for: documentID)
                    case .failure(let error): model.notice = error.localizedDescription
                    }
                }
                .sheet(isPresented: $showsLyricsEditor) {
                    LyricsEditorSheet(documentID: documentID, initialReference: document.draftLyrics)
                }
                .sheet(isPresented: $showsLyricsSearch) {
                    LyricsSearchSheet(
                        documentID: documentID,
                        initialTitle: document.draft.title,
                        initialArtist: document.draft.artist,
                        initialAlbum: document.draft.album,
                        trackDuration: document.duration,
                        preloadedCandidates: model.lyricsCandidates[documentID] ?? []
                    )
                }
                .task(id: document.draftLyrics) {
                    if let ref = document.draftLyrics,
                       let content = try? await model.lyricsContent(ref) {
                        lyricsPreview = content.previewText(maxLines: 4)
                    } else {
                        lyricsPreview = nil
                    }
                }
            } else {
                ContentUnavailableView(L10n.text("File removed", "文件已移除"), systemImage: "doc")
            }
        }
        .onChange(of: model.document(documentID) == nil) { _, missing in
            if missing { dismiss() }
        }
    }

    @ViewBuilder
    private func fileSection(for document: AudioDocument) -> some View {
        if widthClass == .regular, typeSize < .xxLarge, let attribution = document.draftShazamAttribution {
            Section {
                HStack(spacing: 20) {
                    TrackFileHeader(document: document)
                    Divider()
                    TrackRecognitionRecord(attribution: attribution)
                }
                .padding(.vertical, 4)
            }
        } else {
            Section {
                TrackFileHeader(document: document)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 4))
            }
            if let attribution = document.draftShazamAttribution {
                Section {
                    TrackRecognitionRecord(attribution: attribution)
                        .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 16, trailing: 18))
                }
            }
        }
    }

    private func coverSection(for document: AudioDocument) -> some View {
        Section {
            if let artwork = document.draftArtwork {
                HStack(spacing: 16) {
                    ArtworkPreviewButton(artwork: artwork, size: 72, cornerRadius: 10)
                        .accessibilityIdentifier("artworkPreviewButton")
                    VStack(alignment: .leading, spacing: 5) {
                        Text(document.hasArtworkChanges
                             ? L10n.text("New cover · not saved", "新封面 · 尚未保存")
                             : L10n.text("Current cover", "当前封面"))
                            .font(.body.weight(.medium))
                        if document.hasArtworkChanges, let source = document.draftArtworkSource {
                            Text(source.label).font(.subheadline).foregroundStyle(.secondary)
                                .accessibilityIdentifier("draftCoverSource")
                        }
                        Text(ByteCountFormatter.string(fromByteCount: Int64(artwork.byteCount), countStyle: .file))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "photo").accessibilityHidden(true)
                    Text(L10n.text("No embedded cover", "文件暂无内嵌封面"))
                }
                .foregroundStyle(.secondary)
            }
            Button {
                focusedField = nil
                choosingCover = true
            } label: {
                Label(L10n.text("Choose cover from Files", "从“文件”选择封面"), systemImage: "folder")
            }
            .accessibilityIdentifier("chooseCoverFromFiles")
            if document.hasArtworkChanges {
                Button {
                    model.resetArtwork(for: documentID)
                } label: {
                    Label(document.originalArtwork == nil
                          ? L10n.text("Discard cover change", "撤销封面修改")
                          : L10n.text("Keep original cover", "保留原封面"), systemImage: "arrow.uturn.backward")
                }
                .accessibilityIdentifier("resetArtworkButton")
            }
        } header: {
            Text(L10n.text("Cover", "封面")).groupedPageHeading()
        } footer: {
            Text(L10n.text("Choose a JPEG or PNG you have permission to use, up to 8 MB. Matching keeps the cover you choose until you save or revert it.",
                           "请选择有权使用的 JPEG 或 PNG 图片，最大 8 MB。保存或撤销前，重新匹配会保留你选的封面。"))
        }
    }

    private func lyricsSection(for document: AudioDocument) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                if let lyrics = document.draftLyrics {
                    HStack(spacing: 8) {
                        Label(lyrics.summaryLabel,
                              systemImage: lyrics.kind == .synced ? "text.quote" : "doc.plaintext")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(lyrics.kind == .synced ? Color.blue : .primary)
                            .accessibilityIdentifier("trackLyricsStatus")
                        Spacer()
                        if document.hasLyricsChanges {
                            Text(L10n.text("Not saved", "未保存"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.blue)
                        }
                    }
                    if let lyricsPreview, !lyricsPreview.isEmpty {
                        Text(lyricsPreview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 2)
                            .accessibilityIdentifier("trackLyricsPreview")
                    }
                } else if document.hasLyricsChanges {
                    Label(L10n.text("Lyrics cleared · not saved", "已清空歌词 · 尚未保存"),
                          systemImage: "text.badge.minus")
                        .font(.subheadline)
                        .foregroundStyle(.blue)
                        .accessibilityIdentifier("trackLyricsStatus")
                } else {
                    Label(L10n.text("No embedded lyrics", "文件暂无内嵌歌词"), systemImage: "text.quote")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("trackLyricsStatus")
                }

                if let lyricsNotice = model.lyricsNotices[documentID], !lyricsNotice.isEmpty {
                    Text(lyricsNotice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("trackLyricsNotice")
                }

                if let offer = model.retainedLyricsOffers[documentID] {
                    Button {
                        model.applyRetainedLyrics(for: documentID)
                    } label: {
                        Label(
                            L10n.text("Use matched lyrics (\(offer.kind.shortLabel))",
                                      "采用匹配歌词（\(offer.kind.shortLabel)）"),
                            systemImage: "arrow.down.circle"
                        )
                        .font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("applyRetainedLyricsButton")
                }

                if let ambiguous = model.lyricsCandidates[documentID], !ambiguous.isEmpty {
                    Button {
                        showsLyricsSearch = true
                    } label: {
                        Label(
                            L10n.text("Choose from \(ambiguous.count) LRCLIB versions",
                                      "查看 \(ambiguous.count) 个 LRCLIB 候选版本"),
                            systemImage: "list.bullet"
                        )
                        .font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("chooseAmbiguousLyricsButton")
                }
            }
            .padding(.vertical, 4)

            Button {
                showsLyricsEditor = true
            } label: {
                Label(document.draftLyrics == nil
                      ? L10n.text("Add or paste lyrics", "手动添加或粘贴歌词")
                      : L10n.text("View or edit lyrics", "查看或编辑歌词"),
                      systemImage: "square.and.pencil")
            }
            .accessibilityIdentifier("editLyricsButton")

            Button {
                model.fetchLyrics([documentID], respectScrapeScope: false)
            } label: {
                Label(L10n.text("Auto-match lyrics (LRCLIB)", "自动匹配歌词（LRCLIB）"),
                      systemImage: "text.quote")
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier("autoMatchLyricsButton")

            Button {
                showsLyricsSearch = true
            } label: {
                Label(L10n.text("Search LRCLIB lyrics…", "手动搜索 LRCLIB 歌词…"),
                      systemImage: "magnifyingglass")
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier("searchLyricsButton")

            if document.hasLyricsChanges {
                Button {
                    model.resetLyrics(for: documentID)
                } label: {
                    Text(document.originalLyrics == nil
                         ? L10n.text("Discard lyrics change", "撤销歌词修改")
                         : L10n.text("Keep original lyrics", "保留原歌词"))
                }
                .accessibilityIdentifier("resetLyricsButton")
            }
        } header: {
            Text(L10n.text("Lyrics", "歌词")).groupedPageHeading()
        } footer: {
            Text(L10n.text(
                "LRCLIB matches lyrics by title, artist, album and duration. Review and save to embed the lyrics.",
                "LRCLIB 根据歌名、艺术家、专辑和时长匹配歌词。确认保存后，歌词会写入文件。"
            ))
        }
    }

    private func trackActionBar(for document: AudioDocument) -> some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Button {
                model.identify([documentID], automaticallyApply: true)
            } label: {
                Label(document.isScrapedOrComplete
                      ? L10n.text("Re-match", "重新匹配")
                      : L10n.text("Auto-match", "自动匹配"), systemImage: "waveform")
                    .foregroundStyle(document.hasChanges ? Color.blue : .white)
                    .frame(maxWidth: .infinity)
            }
            .tint(document.hasChanges ? Color.blue.opacity(0.12) : .blue)
            .disabled(model.isWorking)
            .accessibilityIdentifier("trackIdentifyButton")

            Button { showsReview = true } label: {
                Text(L10n.text("Review changes", "预览修改"))
                    .frame(maxWidth: .infinity)
            }
            .tint(.blue)
            .disabled(!document.hasChanges)
            .accessibilityIdentifier("trackReviewButton")
        }
        .font(.headline)
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .frame(maxWidth: 600)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .overlay(alignment: .top) { Divider() }
    }

    private func candidateView(_ candidate: MetadataCandidate) -> some View {
        let applied = model.appliedCandidates[documentID]
        let isApplied = applied?.id == candidate.id
        return VStack(alignment: .leading, spacing: 10) {
            Button { model.useCandidate(candidate, for: documentID) } label: {
                MetadataCandidateRow(candidate: candidate, isApplied: isApplied)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("metadataCandidate_\(candidate.id)")
            .accessibilityAddTraits(isApplied ? [.isSelected] : [])
            if isApplied, let labels = applied?.retainedLabels, !labels.isEmpty {
                Text(L10n.text("Kept original: " + labels.joined(separator: ", "),
                               "已保留原信息：" + labels.joined(separator: "、")))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("retainedMetadata_\(candidate.id)")
                Button(L10n.text("Use all matched information", "全部采用匹配信息")) {
                    model.useCandidate(candidate, for: documentID, useAllMatchedInfo: true)
                }
                .font(.subheadline)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("useAllMatchedInfo_\(candidate.id)")
            }
            if let appleMusicURL = candidate.appleMusicURL {
                Link(destination: appleMusicURL) {
                    Label(L10n.text("Listen on Apple Music", "在 Apple Music 中聆听"), systemImage: "arrow.up.right")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("appleMusicLink_\(candidate.id)")
            }
        }
    }

    private func tagInput(_ field: TagField, document: AudioDocument) -> some View {
        let original = field.value(in: document.original)
        let draft = field.value(in: document.draft)
        let changed = original != draft
        let stacked = typeSize >= .xxLarge
        let width = widthClass == .regular ? max(labelWidth, 122) : labelWidth
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        let input = Binding<String>(get: {
            model.document(documentID).map { field.value(in: $0.draft) } ?? ""
        }, set: { value in
            guard let current = model.document(documentID) else { return }
            var tags = current.draft
            field.set(value, in: &tags)
            model.updateDraft(tags, for: documentID)
        })

        return HStack(spacing: 8) {
            layout {
                Text(field.label)
                    .font(.subheadline)
                    .foregroundStyle(focusedField == field ? Color.blue : .secondary)
                    .frame(width: stacked ? nil : width, alignment: .leading)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    TextField(field.label, text: input,
                              prompt: Text(changed && draft.isEmpty
                                           ? L10n.text("Will be cleared", "将清空")
                                           : L10n.text("Not set", "未填写")), axis: .vertical)
                        .lineLimit(1...3)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($focusedField, equals: field)
                        .accessibilityIdentifier("tag_\(field.rawValue)")
                        .accessibilityHint(changed ? L10n.text("Modified", "已修改") : "")
                    if changed && !original.isEmpty {
                        Text(L10n.text("Was: ", "原值：") + original)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if changed {
                Circle().fill(.blue).frame(width: 7, height: 7).accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .padding(.vertical, stacked || (changed && !original.isEmpty) ? 8 : 3)
        .contentShape(Rectangle())
        .onTapGesture { focusedField = field }
        .listRowInsets(EdgeInsets(top: 1, leading: 18, bottom: 1, trailing: 18))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if changed {
                Button {
                    model.revertField(field, for: documentID)
                } label: {
                    Label(L10n.text("Revert", "撤销"), systemImage: "arrow.uturn.backward")
                }
                .tint(.blue)
                .accessibilityIdentifier("trackRevert_\(field.rawValue)")
            }
        }
    }
}

private struct TrackFileHeader: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    let document: AudioDocument

    private var changeCount: Int {
        TagFieldDiff.changes(from: document.original, to: document.draft).count
            + (document.hasArtworkChanges ? 1 : 0)
            + (document.hasLyricsChanges ? 1 : 0)
    }

    var body: some View {
        let stacked = typeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                             : AnyLayout(HStackLayout(spacing: 18))
        let size: CGFloat = widthClass == .regular ? 84 : 76
        layout {
            if let artwork = document.draftArtwork {
                ZStack(alignment: .leading) {
                    VinylRecord(diameter: size * 0.94).offset(x: size * 0.48)
                    ArtworkPreviewButton(artwork: artwork, size: size, cornerRadius: size * 0.13)
                        .shadow(color: .black.opacity(0.18), radius: 4, y: 3)
                        .accessibilityIdentifier("trackCoverPreview")
                }
                .frame(width: size * 1.42, alignment: .leading)
            } else {
                WelcomeIllustration()
                    .scaleEffect(size / 137)
                    .frame(width: size * 1.52, height: size * 1.2)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(document.fileName)
                    .font(.title2.bold())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                let metadata = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                       : AnyLayout(HStackLayout(spacing: 14))
                metadata {
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                        Text(document.url.deletingLastPathComponent().lastPathComponent)
                            .lineLimit(stacked ? nil : 1)
                            .truncationMode(.middle)
                    }
                    if document.duration.isFinite, document.duration > 0 {
                        let duration = Duration.seconds(document.duration.rounded(.down))
                        HStack(spacing: 5) {
                            Image(systemName: "clock")
                            Text(duration.formatted(.time(pattern: duration >= .seconds(3600) ? .hourMinuteSecond : .minuteSecond)))
                                .monospacedDigit()
                        }
                        .fixedSize()
                    }
                }
                .imageScale(.small)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                let count = changeCount
                if count > 0 {
                    HStack(spacing: 6) {
                        Circle().frame(width: 7, height: 7)
                        Text(L10n.text(count == 1 ? "1 pending change" : "\(count) pending changes", "\(count) 项修改待确认"))
                            .font(.subheadline.weight(.medium))
                            .accessibilityIdentifier("trackPendingChanges")
                    }
                    .foregroundStyle(.blue)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Keep the recognized track distinct from the current, editable tags.
private struct TrackRecognitionRecord: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsDetails = false
    let attribution: ShazamAttribution

    var body: some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        VStack(alignment: .leading, spacing: 6) {
            layout {
                HStack(spacing: 6) {
                    Image(systemName: "shazam.logo.fill")
                        .font(.title3)
                        .foregroundStyle(.blue.gradient)
                        .accessibilityHidden(true)
                    Text(L10n.text("Shazam recognition record", "Shazam 识别记录"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if attribution.metadata != nil || attribution.appleMusicMetadata != nil {
                    Button { showsDetails = true } label: {
                        HStack(spacing: 4) {
                            Text(L10n.text("Details", "识别详情"))
                            Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                        }
                        .font(.subheadline)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L10n.text("Recognition details", "识别详情"))
                    .accessibilityIdentifier("shazamMetadataDetailsButton")
                }
            }
            layout {
                VStack(alignment: .leading, spacing: 3) {
                    if !attribution.title.isEmpty {
                        Text(attribution.title).font(.headline)
                    }
                    if !attribution.artist.isEmpty {
                        Text(attribution.artist).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let url = attribution.appleMusicURL {
                    Link(destination: url) {
                        HStack(spacing: 5) {
                            Text("Apple Music")
                            Image(systemName: "arrow.up.right").font(.caption.bold())
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.pink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.pink.opacity(0.11), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                    .accessibilityLabel(L10n.text("Listen on Apple Music", "在 Apple Music 中聆听"))
                    .accessibilityIdentifier("draftAppleMusicLink")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $showsDetails) {
            RecognitionMetadataDetailsView(attribution: attribution)
        }
    }
}

struct ShazamAttributionView: View {
    let attribution: ShazamAttribution
    @State private var showsMetadataDetails = false
    // A later manual edit or another match may preserve only some matched fields.
    // Describe the persisted match as a record, not as the source of every current tag.
    var context: String = L10n.text("Shazam recognition record", "Shazam 识别记录")
    let linkIdentifier: String

    private var summaryLine: String {
        [attribution.title, attribution.artist].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(context)
                .font(.caption)
                .foregroundStyle(.secondary)
            if !summaryLine.isEmpty {
                Text(summaryLine).font(.subheadline)
            }
            if let url = attribution.appleMusicURL {
                Link(destination: url) {
                    Label(L10n.text("Listen on Apple Music", "在 Apple Music 中聆听"), systemImage: "arrow.up.right")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier(linkIdentifier)
            }
            if attribution.metadata != nil || attribution.appleMusicMetadata != nil {
                Button(L10n.text("Recognition details", "识别详情")) { showsMetadataDetails = true }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("shazamMetadataDetailsButton")
            }
        }
        .padding(.vertical, 3)
        .sheet(isPresented: $showsMetadataDetails) {
            RecognitionMetadataDetailsView(attribution: attribution)
        }
    }
}

private struct RecognitionMetadataDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    let attribution: ShazamAttribution

    var body: some View {
        NavigationStack {
            Form {
                if let metadata = attribution.metadata {
                    Section {
                        metadataRow("title", L10n.text("Title", "歌名"), metadata.title)
                        metadataRow("artist", L10n.text("Artist", "艺术家"), metadata.artist)
                        metadataRow("subtitle", L10n.text("Subtitle", "副标题"), metadata.subtitle)
                        metadataRow("isrc", "ISRC", metadata.isrc)
                        metadataRow("appleMusicID", L10n.text("Apple Music song ID", "Apple Music 歌曲标识"), metadata.appleMusicID)
                        metadataRow("shazamID", L10n.text("Shazam ID", "Shazam 标识"), metadata.id)
                        metadataRow("genres", L10n.text("Genres", "流派"), metadata.genres.joined(separator: " · "))
                    } header: {
                        Text("Shazam")
                    } footer: {
                        Text(L10n.text("This is the recognition record. Later edits may change the tags in your file.", "此处显示识别时的记录，后续编辑可能改变文件中的标签。"))
                    }
                }
                if let metadata = attribution.appleMusicMetadata {
                    Section {
                        metadataRow("catalogID", L10n.text("Song ID", "歌曲标识"), metadata.id)
                        metadataRow("album", L10n.text("Album", "专辑"), metadata.albumTitle)
                        metadataRow("albumArtist", L10n.text("Album artist", "专辑艺术家"), metadata.albumArtist)
                        metadataRow("releaseDate", L10n.text("Release date", "发行日期"), metadata.tagReleaseDate)
                        metadataRow("trackNumber", L10n.text("Track", "曲序"), metadata.trackNumber.map(String.init))
                        metadataRow("discNumber", L10n.text("Disc", "碟号"), metadata.discNumber.map(String.init))
                    } header: {
                        Text("Apple Music")
                    } footer: {
                        Text(L10n.text("The date, track and disc describe this Apple Music edition. They may differ from the original release or your physical disc.", "日期、曲序及碟号属于此 Apple Music 发行版本，可能与最初发行版本或实体唱片不同。"))
                    }
                }
            }
            .navigationTitle(L10n.text("Recognition details", "识别详情"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done", "完成")) { dismiss() }
                        .accessibilityIdentifier("shazamMetadataDetailsDoneButton")
                }
            }
        }
    }

    @ViewBuilder
    private func metadataRow(_ key: String, _ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(label, value: value)
                .textSelection(.enabled)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityValue(value)
                .accessibilityIdentifier("shazamMetadata_\(key)")
        }
    }
}

private struct MetadataCandidateRow: View {
    let candidate: MetadataCandidate
    let isApplied: Bool

    private var similarity: String? {
        guard let score = candidate.score, score.isFinite, (0...1).contains(score) else { return nil }
        // Truncate instead of rounding a sub-threshold score up to 90%.
        return String(format: "%.2f%%", (score * 10_000).rounded(.down) / 100)
    }

    private var editionDetails: String {
        var parts: [String] = []
        if !candidate.tags.year.isEmpty {
            parts.append(candidate.tags.year.count == 4
                ? L10n.text("Year \(candidate.tags.year)", "年份 \(candidate.tags.year)")
                : L10n.text("Released \(candidate.tags.year)", "发行于 \(candidate.tags.year)"))
        }
        if !candidate.tags.discNumber.isEmpty {
            parts.append(L10n.text("Disc \(candidate.tags.discNumber)", "碟号 \(candidate.tags.discNumber)"))
        }
        if !candidate.tags.trackNumber.isEmpty {
            parts.append(L10n.text("Track \(candidate.tags.trackNumber)", "曲序 \(candidate.tags.trackNumber)"))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(candidate.tags.title).foregroundStyle(.primary).fontWeight(.medium)
                Text(candidate.tags.artist).font(.subheadline).foregroundStyle(.secondary)
                if candidate.source == .shazamKit {
                    Text(L10n.text("Recognized with Shazam", "由 Shazam 识别"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.blue)
                }
                if !candidate.tags.album.isEmpty {
                    Text(candidate.tags.album).font(.subheadline).foregroundStyle(.primary)
                }
                if !editionDetails.isEmpty {
                    Text(editionDetails).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if !candidate.detail.isEmpty {
                    Text(candidate.detail).font(.caption).foregroundStyle(.secondary)
                }
                if let notice = candidate.supplementationNotice, !notice.isEmpty {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("metadataSupplementationNotice_\(candidate.id)")
                }
                if let similarity {
                    Text(L10n.text("Fingerprint similarity \(similarity)", "指纹相似度 \(similarity)"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if isApplied {
                    Text(L10n.text("Applied to draft", "已填入草稿"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.blue)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: isApplied ? "checkmark.circle.fill" : "arrow.down.to.line")
                .font(.subheadline)
                .foregroundStyle(isApplied ? Color.blue : Color.secondary)
                .padding(.top, 3)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 3)
    }
}

func displayTag(_ value: String) -> String {
    value.isEmpty ? L10n.text("Empty", "空") : value
}
