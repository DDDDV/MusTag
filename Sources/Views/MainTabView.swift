import SwiftUI

extension EnvironmentValues {
    @Entry var taskHidesBatchActions = false
    @Entry var saveSummaryHidesLibraryBar = false
}

/// Delay only the indicator. The library and guide tasks start immediately.
struct StartupProgress<Content: View>: View {
    let delay: Duration
    @ViewBuilder let content: () -> Content
    @State private var isVisible = false

    var body: some View {
        ZStack {
            if isVisible { content() }
        }
        .task {
            do { try await Task.sleep(for: delay) } catch { return }
            isVisible = true
        }
    }
}

struct MainTabView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @StateObject private var connectionStore = ConnectionStore()
    @StateObject private var connectionDownloads = ConnectionDownloads()

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var tabBottoms: [AppTab: CGFloat] = [:]
    @State private var bannerHeight: CGFloat = 54

    private var banner: ActiveTaskBannerState? { .current(model: model, downloads: connectionDownloads) }
    private var usesNativeAccessory: Bool {
        if #available(iOS 26.1, *) { return !typeSize.isAccessibilitySize }
        return false
    }

    var body: some View {
        Group {
            switch model.libraryLoadState {
            case .loading:
                StartupProgress(delay: .milliseconds(200)) {
                    ProgressView(L10n.text("Loading library…", "正在读取资料库…"))
                        .accessibilityIdentifier("libraryLoadingState")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            case .failed(let message):
                ContentUnavailableView {
                    Label(L10n.text("Couldn’t load library", "无法读取资料库"), systemImage: "exclamationmark.folder")
                } description: {
                    Text(message)
                } actions: {
                    Button(L10n.text("Try again", "重试")) {
                        Task { await model.load() }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("libraryRetryButton")
                }
                .accessibilityIdentifier("libraryLoadErrorState")
            case .directory, .ready:
                if let load = model.onboarding {
                    OnboardingView(load: load, finish: model.finishOnboarding)
                } else {
                    tabs
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .musTagLocalFilesAdded)) { notification in
            guard let urls = notification.userInfo?["urls"] as? [URL] else { return }
            if let batchID = notification.userInfo?["batchID"] as? UUID {
                model.enqueueLocalImports(urls, downloadBatchID: batchID) { failures, cancelled in
                    connectionDownloads.finishImport(for: batchID, failures: failures, cancelled: cancelled)
                }
            } else {
                model.enqueueLocalImports(urls)
            }
        }
        .libraryNotice(isEnabled: !model.isShowingImportSources && !model.isShowingReview)
        .proOffers(for: model.isShowingImportSources ? [] : [.batchEdit, .batchShare])
        .localDeletionConfirmation(isEnabled: !model.isShowingImportSources)
        .audioExportPresenter()
        .audioExportFallbackAlert(isEnabled: !model.isShowingImportSources && !model.isShowingReview)
        .onChange(of: connectionDownloads.isRunning) { _, running in
            if running { model.dismissSaveSummary() }
        }
        .onChange(of: model.saveSummary?.id) { _, id in
            if id != nil { connectionDownloads.dismissSummary() }
        }
    }

    private var tabs: some View {
        let state = banner
        return Group {
            // Keep the navigation stacks alive when Dynamic Type changes the banner placement.
            if #available(iOS 26.1, *) {
                tabView.tabViewBottomAccessory(isEnabled: usesNativeAccessory && state != nil) {
                    if let state { ActiveTaskBanner(state: state, floating: false) }
                }
            } else {
                tabView
            }
        }
        .overlay {
            if !usesNativeAccessory, let state, let bottom = tabBottoms[model.selectedTab] {
                GeometryReader { geometry in
                    ActiveTaskBanner(state: state)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bannerHeight = $0 }
                        .padding(.horizontal, 16)
                        .padding(.bottom, max(0, geometry.frame(in: .global).maxY - bottom) + 8)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
        .environment(\.taskHidesBatchActions, model.isWorking || model.isImportingLocalFiles || connectionDownloads.isRunning)
        .environment(\.saveSummaryHidesLibraryBar, state?.canShareSaved == true)
        .environmentObject(connectionStore)
        .environmentObject(connectionDownloads)
    }

    // Measure from inside the selected tab so rotation, compact bars and the
    // home indicator use the actual safe area. Only the TabView draws the banner.
    @ViewBuilder private func bannerSpace(in tab: AppTab) -> some View {
        if !usesNativeAccessory {
            Color.clear.frame(height: banner == nil ? 0 : bannerHeight + 16)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { tabBottoms[tab] = $0 }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var tabView: some View {
        let tabs = TabView(selection: $model.selectedTab) {
            Tab(L10n.text("Home", "首页"), systemImage: "house", value: AppTab.home) {
                LibraryView()
                    .safeAreaInset(edge: .bottom, spacing: 0) { bannerSpace(in: .home) }
                    .environment(\.horizontalSizeClass, horizontalSizeClass)
            }

            if model.libraryLoadState == .ready {
                Tab(L10n.text("Connections", "连接"), systemImage: "link", value: AppTab.connections) {
                    ConnectionsView()
                        .safeAreaInset(edge: .bottom, spacing: 0) { bannerSpace(in: .connections) }
                        .environment(\.horizontalSizeClass, horizontalSizeClass)
                }

                Tab(L10n.text("Settings", "设置"), systemImage: "gearshape", value: AppTab.settings) {
                    SettingsView()
                        .safeAreaInset(edge: .bottom, spacing: 0) { bannerSpace(in: .settings) }
                        .environment(\.horizontalSizeClass, horizontalSizeClass)
                }

                Tab(L10n.text("Search", "搜索"), systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                    LibrarySearchView()
                        .safeAreaInset(edge: .bottom, spacing: 0) { bannerSpace(in: .search) }
                        .environment(\.horizontalSizeClass, horizontalSizeClass)
                }
            }
        }
        // Keep navigation at the bottom on iPad, while preserving each page's layout traits.
        .environment(\.horizontalSizeClass, .compact)

        if #available(iOS 26.0, *) {
            tabs.tabViewSearchActivation(.searchTabSelection)
        } else {
            tabs
        }
    }
}

extension View {
    func libraryNotice(isEnabled: Bool = true) -> some View {
        modifier(LibraryNotice(isEnabled: isEnabled))
    }
}

private struct LibraryNotice: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let isEnabled: Bool

    func body(content: Content) -> some View {
        let presentedNotice = model.notice
        content.alert(L10n.text("Notice", "提示"), isPresented: Binding(
            get: { isEnabled && presentedNotice != nil },
            set: { presented in
                guard !presented, isEnabled, let presentedNotice else { return }
                // SwiftUI can dismiss the alert while updating the presenting view.
                Task { @MainActor in
                    if model.notice == presentedNotice { model.notice = nil }
                }
            }
        )) {
            Button(L10n.text("OK", "好"), role: .cancel) {}
        } message: {
            Text(presentedNotice ?? "")
        }
    }
}
