import AdaptyUI
import SwiftUI

struct OnboardingView: View {
    let load: OnboardingLoader
    let finish: () -> Void

    @State private var configuration: AdaptyUI.FlowConfiguration?
    @StateObject private var permissions = OnboardingPermissions()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17

    var body: some View {
        GeometryReader { proxy in
            let area = guideArea(in: proxy)
            // Reflow Builder's fixed-size labels before scaling. Keep room
            // for both the scrollable guide and its pinned action.
            let scale = max(1, min(bodySize / 17, area.width / 280, area.height / 360, 1.6))
            ZStack {
                if let configuration {
                    flow(configuration)
                        .allowsHitTesting(permissions.phase == .idle)
                        .overlay(alignment: .bottom) { permissionFeedback }
                } else {
                    loading(height: area.height / scale)
                        // Fade only the cover. Animating Builder's insertion darkens its canvas.
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.systemGroupedBackground).ignoresSafeArea())
                        .zIndex(1)
                        .transition(.opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.16)))
                        .task { await loadGuide() }
                        .task {
                            // Bound the entire wait, including SDK activation and layout.
                            try? await Task.sleep(for: .seconds(7))
                            if !Task.isCancelled, configuration == nil { finish() }
                        }
                }
            }
            .frame(width: area.width / scale, height: area.height / scale)
            .scaleEffect(scale)
            .position(x: area.midX, y: area.midY)
        }
        // Window controls overlap Builder's leading Back button on narrow iPad windows.
        .padding(.top, UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .compact ? 32 : 0)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    // Keep the same flow instance and its pinned button on one flat surface.
    private func guideArea(in proxy: GeometryProxy) -> CGRect {
        let bounds = CGRect(origin: .zero, size: proxy.size)
        #if compiler(>=6.4)
        if #available(iOS 27.1, *),
           let region = proxy.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed)
            .first(where: { $0.isActive && $0.frame.intersects(bounds) }) {
            let fold = region.frame.intersection(bounds)
            if fold.height > fold.width {
                let left = bounds.divided(atDistance: fold.minX, from: .minXEdge).slice
                let right = bounds.divided(atDistance: fold.maxX, from: .minXEdge).remainder
                return left.width > right.width ? left : right
            }
            let top = bounds.divided(atDistance: fold.minY, from: .minYEdge).slice
            let bottom = bounds.divided(atDistance: fold.maxY, from: .minYEdge).remainder
            return top.height > bottom.height ? top : bottom
        }
        #endif
        return bounds
    }

    // Match the Builder footer's insets and width, inside the same scaled container.
    private var permissionFeedback: some View {
        ZStack {
            if permissions.phase == .granted {
                Image(systemName: "checkmark")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 36, height: 36)
                    .background(.white, in: Circle())
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.45).combined(with: .opacity))
                    .accessibilityLabel(L10n.text("Access granted", "已授权"))
                    .accessibilityIdentifier("onboardingPermissionGranted")
                    .onAppear { AccessibilityNotification.Announcement(L10n.text("Access granted", "已授权")).post() }
            } else if permissions.phase == .requesting {
                ProgressView().tint(.white)
            }
        }
        .frame(width: 56, height: 56)
        .frame(maxWidth: 460, alignment: .trailing)
        .padding(.horizontal, 22)
        .padding(.bottom, 14)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.42, bounce: 0.32),
                   value: permissions.phase == .granted)
        .allowsHitTesting(false)
    }

    private func loadGuide() async {
        do {
            let result = try await load(permissions)
            if !Task.isCancelled { configuration = result }
        } catch {
            if !Task.isCancelled { finish() }
        }
    }

    // Show the first page's heading locally. Only Builder provides the steps and actions.
    private func loading(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("MusTag").font(.system(size: 17, weight: .semibold))
                Spacer()
                StartupProgress(delay: .seconds(2)) {
                    ProgressView()
                        .accessibilityLabel(L10n.text("Loading guide", "正在加载引导"))
                        .accessibilityIdentifier("onboardingProgress")
                }
            }
            .frame(height: 44)
            .padding(.top, 8)
            .padding(.horizontal, 25)

            ScrollView {
                VStack(spacing: 20) {
                    WelcomeIllustration()
                        .scaleEffect(0.82)
                        .frame(height: 134)
                    VStack(spacing: 10) {
                        Text(L10n.text("Start with one song", "从一首歌开始"))
                            .font(.system(size: 29, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(L10n.text("Find the title, artist and cover art for free.", "免费识别歌名、艺术家和专辑封面。"))
                            .font(.system(size: 17))
                            .foregroundStyle(.primary.opacity(0.68))
                    }
                    .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 21)
                .padding(.vertical, 12)
                // Leave room for Builder's navigation row and three-step card.
                .frame(maxWidth: .infinity, minHeight: max(0, height - 52 - 300))
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: 504)
    }

    private func flow(_ configuration: AdaptyUI.FlowConfiguration) -> some View {
        AdaptyFlowView(
            flowConfiguration: configuration,
            didPerformAction: { action in
                if case .close = action { finish() }
            },
            didFinishPurchase: { _, _ in finish() },
            didFailPurchase: { _, _ in finish() },
            didFinishRestore: { _ in finish() },
            didFailRestore: { _ in finish() },
            didReceiveError: { _ in finish() },
            didFailLoadingProducts: { _ in finish(); return false }
        )
    }
}
