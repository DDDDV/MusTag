import SwiftUI

struct MatchBatchCard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let batch: MatchBatch
    let showIssues: () -> Void
    let review: ([UUID]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(status)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .accessibilityIdentifier("matchBatchStatus")
                Spacer(minLength: 0)
                if !batch.isRunning {
                    Button(action: model.dismissMatchBatch) {
                        Image(systemName: "xmark.circle.fill")
                            .symbolRenderingMode(.hierarchical)
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .padding(.vertical, -10)
                    .padding(.trailing, -10)
                    .accessibilityLabel(L10n.text("Dismiss results", "关闭匹配结果"))
                    .accessibilityIdentifier("dismissMatchBatch")
                }
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Label {
                        Text(headline)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: batch.matched)
                    } icon: {
                        Image(systemName: batch.matched > 0 ? "checkmark.circle.fill" : "waveform")
                            .foregroundStyle(batch.matched > 0 ? Color.green : .indigo)
                    }
                    .font(.title2.bold())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(headline)
                    .accessibilityIdentifier("matchBatchHeadline")
                    if !gains.isEmpty {
                        Text(gains)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("matchBatchGains")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !typeSize.isAccessibilitySize && !batch.covers.isEmpty { covers }
            }
            if batch.isRunning {
                ProgressView(value: Double(model.completedCount), total: Double(max(1, model.totalCount)))
                    .tint(.indigo)
                    .accessibilityLabel(L10n.text("Matching progress", "匹配进度"))
                    .accessibilityIdentifier("matchBatchProgress")
            }
            if !batch.recent.isEmpty || batch.pending > 0 {
                HStack(spacing: 6) {
                    if !batch.recent.isEmpty {
                        Text(L10n.text("Latest matches", "最近匹配"))
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer(minLength: 0)
                    if batch.pending > 0 {
                        Button(action: showIssues) {
                            HStack(spacing: 4) {
                                Text(L10n.text(batch.pending == 1 ? "1 needs attention" : "\(batch.pending) need attention", "待处理 \(batch.pending) 首"))
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.indigo)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .padding(.vertical, -8)
                        .accessibilityIdentifier("matchBatchIssues")
                    }
                }
                ForEach(batch.recent) { track in
                    highlight(track)
                }
            }
            if !notes.isEmpty {
                Text(notes)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("matchBatchNotes")
            }
            if !batch.isRunning {
                let ids = model.groups.changedIDs.filter(batch.changedIDs.contains)
                if !ids.isEmpty {
                    Button { review(ids) } label: {
                        Text(L10n.text("Review batch changes (\(ids.count))", "预览本次修改 \(ids.count)"))
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(.indigo)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("matchBatchReview")
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 6)
    }

    private var status: String {
        if batch.isRunning {
            let label = batch.isRetrying ? L10n.text("Retrying", "正在重试") : L10n.text("Matching", "正在匹配")
            return "\(label) · \(model.completedCount)/\(model.totalCount)"
        }
        let count = batch.processed
        if batch.stopped {
            return L10n.text("Stopped · \(count)/\(batch.total) processed", "已停止 · 已处理 \(count)/\(batch.total) 首")
        }
        return L10n.text(count == 1 ? "1 track processed" : "\(count) tracks processed", "本次处理 \(count) 首")
    }

    private var headline: String {
        if batch.matched > 0 { return L10n.text("\(batch.matched) matched", "已匹配 \(batch.matched) 首") }
        if batch.isRunning { return L10n.text("Identifying tracks", "正在识别歌曲") }
        if batch.processed == 0 { return L10n.text("Matching stopped", "匹配已停止") }
        return L10n.text("No automatic matches", "暂无自动匹配结果")
    }

    private var gains: String {
        var parts: [String] = []
        let covers = batch.addedCovers, lyrics = batch.addedLyrics
        if covers > 0 {
            parts.append(L10n.text(covers == 1 ? "1 new cover" : "\(covers) new covers", "\(covers) 首新增封面"))
        }
        if lyrics > 0 {
            parts.append(L10n.text(lyrics == 1 ? "Lyrics added to 1 track" : "Lyrics added to \(lyrics) tracks", "\(lyrics) 首补全歌词"))
        }
        return parts.joined(separator: " · ")
    }

    private var notes: String {
        var parts: [String] = []
        let unchanged = batch.unchanged
        if !batch.isRunning && unchanged > 0 {
            parts.append(L10n.text("\(unchanged) unchanged", "\(unchanged) 首无新修改"))
        }
        if batch.skipped > 0 {
            parts.append(L10n.text("Skipped (complete tags): \(batch.skipped)", "标签完整，已跳过 \(batch.skipped) 首"))
        }
        if batch.warnings > 0 {
            parts.append(L10n.text("\(batch.warnings) with additional notices", "\(batch.warnings) 首有补全提示"))
        }
        if !batch.isRunning && batch.unprocessed > 0 {
            parts.append(L10n.text("\(batch.unprocessed) unprocessed", "\(batch.unprocessed) 首尚未处理"))
        }
        return parts.joined(separator: " · ")
    }

    private var covers: some View {
        let count = batch.covers.count
        return ZStack {
            ForEach(Array(batch.covers.enumerated().reversed()), id: \.element) { index, artwork in
                let position = CGFloat(index) - CGFloat(count - 1) / 2
                ArtworkImage(artwork: artwork, maximumPixelSize: 192)
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .shadow(color: .black.opacity(0.16), radius: 3, y: 2)
                    .rotationEffect(.degrees(Double(position) * 9))
                    .offset(x: position * 16)
            }
        }
        .frame(width: 64 + CGFloat(count - 1) * 16, height: 64)
        .accessibilityHidden(true)
    }

    private func highlight(_ track: MatchBatch.Highlight) -> some View {
        HStack(spacing: 10) {
            ArtworkImage(artwork: track.artwork, maximumPixelSize: 144)
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.subheadline.weight(.medium)).lineLimit(1)
                if !track.artist.isEmpty {
                    Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if typeSize.isAccessibilitySize { gainLabel(track) }
            }
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize { gainLabel(track) }
        }
        .accessibilityElement(children: .combine)
    }

    private func gainLabel(_ track: MatchBatch.Highlight) -> some View {
        let label: String
        if track.addedCover && track.addedLyrics { label = L10n.text("Cover & lyrics added", "新增封面、歌词") }
        else if track.addedCover { label = L10n.text("Cover added", "新增封面") }
        else if track.addedLyrics { label = L10n.text("Lyrics added", "新增歌词") }
        else if track.changedTags { label = L10n.text("Tags updated", "更新标签") }
        else { label = L10n.text("Matched", "已匹配") }
        return Text(label).font(.caption.weight(.medium)).foregroundStyle(.indigo)
    }
}

struct MatchIssuesView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if let batch = model.matchBatch, batch.pending > 0 {
                ForEach(MatchBatch.Issue.allCases, id: \.self) { issue in
                    if let ids = batch.issues[issue], !ids.isEmpty {
                        Section {
                            ForEach(model.documents.filter { ids.contains($0.id) }) { track in
                                NavigationLink {
                                    TrackEditorView(documentID: track.id)
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(track.fileName).font(.body.weight(.medium))
                                        if let error = track.error {
                                            Text(error).font(.footnote).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .accessibilityIdentifier("matchIssue_\(track.fileName)")
                            }
                            if issue == .failed && !batch.isRunning {
                                Button(L10n.text("Retry failed (\(ids.count))", "仅重试失败的 \(ids.count) 首")) {
                                    dismiss()
                                    model.retryFailedMatches()
                                }
                                .disabled(model.isWorking)
                                .accessibilityIdentifier("retryFailedMatches")
                            }
                        } header: {
                            Text("\(issue.title) · \(ids.count)").textCase(nil)
                        }
                    }
                }
            } else {
                ContentUnavailableView(L10n.text("All caught up", "没有待处理的歌曲"), systemImage: "checkmark.circle")
            }
        }
        .navigationTitle(L10n.text("Needs attention", "待处理"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension MatchBatch.Issue {
    var title: String {
        switch self {
        case .chooseVersion: L10n.text("Choose a version", "待选版本")
        case .noMatch: L10n.text("No match found", "未找到匹配")
        case .failed: L10n.text("Processing failed", "处理失败")
        }
    }
}
