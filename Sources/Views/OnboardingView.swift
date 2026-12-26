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
        Group {
            if let configuration {
                GeometryReader { proxy in
                    let area = guideArea(in: proxy)
                    // Reflow Builder's fixed-size labels before scaling. Keep room
                    // for both the scrollable guide and its pinned action.
                    let scale = max(1, min(bodySize / 17, area.width / 280, area.height / 360, 1.6))
                    flow(configuration)
                        .allowsHitTesting(permissions.phase == .idle)
                        .overlay(alignment: .bottom) { permissionFeedback }
                        .frame(width: area.width / scale, height: area.height / scale)
                        .scaleEffect(scale)
                        .position(x: area.midX, y: area.midY)
                }
            } else {
                loading
                    .task {
                        do {
                            let result = try await load(permissions)
                            if !Task.isCancelled { configuration = result }
                        } catch {
                            if !Task.isCancelled { finish() }
                        }
                    }
                    .task {
                        // Bound the entire wait, including SDK activation and layout.
                        try? await Task.sleep(for: .seconds(7))
                        if !Task.isCancelled, configuration == nil { finish() }
                    }
            }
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

    private var loading: some View {
        VStack(spacing: 20) {
            WelcomeIllustration()
            ProgressView(L10n.text("Loading guide…", "正在加载引导…"))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            Button(L10n.text("Skip", "跳过"), action: finish)
                .frame(minWidth: 44, minHeight: 44)
                .padding(.horizontal, 16)
                .accessibilityIdentifier("skipLoadingOnboarding")
        }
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
