import SwiftUI

struct ActiveTaskBanner: View {
    let state: ActiveTaskBannerState
    var floating = true
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var downloads: ConnectionDownloads
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingDetails = false

    var body: some View {
        HStack(spacing: 0) {
            Button { showingDetails = true } label: {
                HStack(spacing: 10) {
                    TaskIndicator(state: state)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.title)
                            .font(.subheadline.weight(.semibold))
                            .minimumScaleFactor(0.72)
                            .allowsTightening(true)
                            .truncationMode(.middle)
                        if let subtitle = state.subtitle {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .truncationMode(.middle)
                        }
                    }
                    .monospacedDigit()
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state.status)
                    .lineLimit(1)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityHint(L10n.text("Show task details", "查看任务详情"))
            .accessibilityIdentifier(state.status == .working(.checking) ? "preparingDeletionProgress" : "activeTaskDetailsButton")

            if let action = state.stopAction {
                iconButton("stop.fill", label: action.label, id: "activeTaskStopButton") { stop(action) }
            }
            if state.canEdit {
                Button(action: edit) {
                    bannerActionPill(L10n.text("Edit", "去编辑"))
                }
                .accessibilityIdentifier("activeTaskEditButton")
            } else if state.canShareSaved {
                if state.isSingleSaved {
                    Menu {
                        Button {
                            model.openSavedDocumentInOtherApp()
                        } label: {
                            Label(L10n.text("Open in other app", "使用其他应用打开"), systemImage: "arrow.up.forward.app")
                        }
                        .disabled(!model.canExportLocalFiles)
                        .accessibilityIdentifier("activeTaskSaveOpenInOtherAppButton")

                        Button {
                            model.shareSavedDocuments()
                        } label: {
                            Label(L10n.text("Share", "分享"), systemImage: "square.and.arrow.up")
                        }
                        .disabled(!model.canExportLocalFiles)
                        .accessibilityIdentifier("activeTaskSaveShareOptionButton")
                    } label: {
                        bannerActionPill(L10n.text("Open / Share", "打开/分享"))
                    }
                    .disabled(!model.canExportLocalFiles)
                    .accessibilityIdentifier("activeTaskSaveExportMenu")
                } else {
                    Button {
                        model.shareSavedDocuments()
                    } label: {
                        bannerActionPill(L10n.text("Share", "分享"))
                    }
                    .disabled(!model.canExportLocalFiles)
                    .accessibilityIdentifier("activeTaskSaveShareButton")
                }
            }
            if state.isFinished {
                iconButton("xmark", label: L10n.text("Dismiss summary", "关闭汇总"), id: "activeTaskDismissButton") {
                    downloads.dismissSummary()
                    model.dismissSaveSummary()
                }
            }
        }
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .frame(minHeight: floating ? 54 : 44)
        .background { if floating { capsuleBackground } }
        .sheet(isPresented: $showingDetails) {
            ActiveTaskDetails(
                stop: stop,
                edit: edit,
                openSaved: {
                    showingDetails = false
                    model.openSavedDocumentInOtherApp()
                },
                shareSaved: {
                    showingDetails = false
                    model.shareSavedDocuments()
                },
                done: {
                    showingDetails = false
                    downloads.dismissSummary()
                    model.dismissSaveSummary()
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func bannerActionPill(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(Color(uiColor: .systemBackground))
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary, in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    @ViewBuilder private var capsuleBackground: some View {
        if #available(iOS 26, *) {
            Capsule().fill(.clear).glassEffect(.regular.interactive(), in: .capsule)
        } else {
            Capsule()
                .fill(.regularMaterial)
                .overlay { Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
        }
    }

    private func iconButton(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 29, height: 29)
                .background(Color(uiColor: .secondarySystemFill), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func stop(_ action: ActiveTaskBannerState.StopAction) {
        switch action {
        case .download: downloads.cancel()
        case .operation: model.cancelOperation()
        case .deletionCheck: model.cancelDeletion()
        }
    }

    private func edit() {
        showingDetails = false
        model.isShowingImportSources = false
        model.selectedTab = .home
        downloads.dismissSummary()
    }
}

private extension ActiveTaskBannerState.StopAction {
    var label: String {
        switch self {
        case .download: L10n.text("Cancel download", "取消下载")
        case .operation: L10n.text("Stop task", "停止任务")
        case .deletionCheck: L10n.text("Stop checking files", "停止检查文件")
        }
    }
}

private struct TaskIndicator: View {
    let state: ActiveTaskBannerState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if state.isFinished {
                Image(systemName: (state.canEdit || state.canShareSaved) ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.system(size: 26, weight: .regular))
            } else {
                ZStack {
                    Circle().stroke(.primary.opacity(0.14), lineWidth: 2.5)
                    if let progress = state.progress {
                        arc(progress).rotationEffect(.degrees(-90))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: progress)
                    } else if reduceMotion {
                        arc(0.30).rotationEffect(.degrees(-90))
                    } else {
                        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                            let seconds = timeline.date.timeIntervalSinceReferenceDate
                            arc(0.30).rotationEffect(.degrees(seconds.truncatingRemainder(dividingBy: 1.3) / 1.3 * 360))
                        }
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state.progress == nil)
                .padding(1.25)
            }
        }
        .frame(width: 27, height: 27)
        .accessibilityHidden(true)
    }

    private func arc(_ fraction: Double) -> some View {
        Circle().trim(from: 0, to: fraction)
            .stroke(.primary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
    }
}

private struct ActiveTaskDetails: View {
    let stop: (ActiveTaskBannerState.StopAction) -> Void
    let edit: () -> Void
    let openSaved: () -> Void
    let shareSaved: () -> Void
    let done: () -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var downloads: ConnectionDownloads
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let state = ActiveTaskBannerState.current(model: model, downloads: downloads) {
            NavigationStack {
                VStack(spacing: 0) {
                    List {
                        Section {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(state.heading).font(.headline)
                                if let progress = state.detailProgress {
                                    ProgressView(value: progress)
                                } else if !state.isFinished {
                                    ProgressView().progressViewStyle(.linear)
                                }
                                if let count = state.countText {
                                    Text(L10n.text("\(count) completed", "已完成 \(count)"))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                if let bytes = state.bytesText {
                                    Text(bytes).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .monospacedDigit()
                            .padding(.vertical, 4)
                        }
                        if state.canShareSaved {
                            let savedDocs = model.exportableSavedDocuments
                            if !savedDocs.isEmpty {
                                Section(L10n.text("Saved tracks", "已保存的歌曲")) {
                                    ForEach(savedDocs) { doc in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(doc.exportDisplayTitle)
                                                .font(.subheadline.weight(.medium))
                                            if doc.exportDisplayTitle != doc.fileName {
                                                Text(doc.fileName)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .accessibilityIdentifier("savedTaskFile_\(doc.fileName)")
                                    }
                                }
                            }
                        }
                        if !state.failures.isEmpty {
                            Section(L10n.text("Failed items", "失败明细")) {
                                ForEach(state.failures.indices, id: \.self) { index in
                                    Text(state.failures[index]).font(.subheadline).textSelection(.enabled)
                                }
                            }
                        }
                        if !state.items.isEmpty {
                            Section(L10n.text("In progress", "正在处理的文件")) {
                                ForEach(state.items) { item in
                                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                        : AnyLayout(HStackLayout(spacing: 12))
                                    layout {
                                        Text(item.fileName).frame(maxWidth: .infinity, alignment: .leading)
                                        Text(item.phase.fileLabel).font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                                    }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityIdentifier("activeTaskFile_\(item.id)")
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .contentMargins(.top, 8, for: .scrollContent)
                    actions(for: state)
                }
                .navigationTitle(L10n.text("Task details", "任务详情"))
                .navigationBarTitleDisplayMode(.inline)
            }
            .tint(.primary)
        }
    }

    @ViewBuilder private func actions(for state: ActiveTaskBannerState) -> some View {
        Group {
            if let action = state.stopAction {
                Button(action.label) { stop(action) }
                    .buttonStyle(TaskDetailButtonStyle(primary: false))
                    .accessibilityIdentifier("taskDetailsStopButton")
            } else if state.canShareSaved {
                VStack(spacing: 8) {
                    if state.isSingleSaved {
                        Button(L10n.text("Open in other app", "使用其他应用打开"), action: openSaved)
                            .buttonStyle(TaskDetailButtonStyle(primary: true))
                            .disabled(!model.canExportLocalFiles)
                            .accessibilityIdentifier("taskDetailsOpenSavedButton")
                        Button(L10n.text("Share", "分享"), action: shareSaved)
                            .buttonStyle(TaskDetailButtonStyle(primary: false))
                            .disabled(!model.canExportLocalFiles)
                            .accessibilityIdentifier("taskDetailsShareSavedButton")
                    } else {
                        Button(L10n.text("Share \(state.savedCount) files", "分享 \(state.savedCount) 个文件"), action: shareSaved)
                            .buttonStyle(TaskDetailButtonStyle(primary: true))
                            .disabled(!model.canExportLocalFiles)
                            .accessibilityIdentifier("taskDetailsShareSavedButton")
                    }
                    Button(L10n.text("Done", "完成"), action: done)
                        .buttonStyle(TaskDetailButtonStyle(primary: false))
                        .accessibilityIdentifier("taskDetailsDoneButton")
                }
            } else if state.isFinished {
                Button(state.canEdit ? L10n.text("Edit on Home", "前往首页编辑") : L10n.text("Done", "完成"),
                       action: state.canEdit ? edit : done)
                    .buttonStyle(TaskDetailButtonStyle(primary: true))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

private struct TaskDetailButtonStyle: ButtonStyle {
    let primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(primary ? Color(uiColor: .systemBackground) : .primary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .padding(.vertical, 2)
            .background(primary ? Color.primary : Color(uiColor: .secondarySystemFill), in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
