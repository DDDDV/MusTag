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
            let layout = GuideLayout(height: area.height / scale)
            ZStack {
                if let configuration {
                    flow(configuration)
                        .contentShape(Rectangle())
                        .gesture(OnboardingSwipe { translation in
                            guard permissions.phase == .idle else { return }
                            // Builder handles forward swipes like Continue, including permission requests.
                            let forward = configuration.isRightToLeft ? translation > 0 : translation < 0
                            let variable = forward ? "swipeNext" : "swipeBack"
                            configuration.sendAppMessage(["type": "set_variables", "values": [variable: true]])
                        })
                        .allowsHitTesting(permissions.phase == .idle)
                        .overlay(alignment: .bottom) { permissionFeedback }
                } else {
                    loading(layout: layout)
                        // Fade only the cover. Animating Builder's insertion darkens its canvas.
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.systemBackground).ignoresSafeArea())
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
            .environment(\.guideLayout, layout)
            .frame(width: area.width / scale, height: layout.height)
            .scaleEffect(scale)
            .position(x: area.midX, y: area.midY)
        }
        // Window controls overlap Builder's leading Back button on narrow iPad windows.
        .padding(.top, UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .compact ? 32 : 0)
        .background(Color(.systemBackground).ignoresSafeArea())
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
        .frame(maxWidth: 220, alignment: .trailing)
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

    // Reserve the Builder header, bottom spacing and pinned footer so the first page
    // can replace this non-interactive cover without shifting the symbol or caption.
    private func loading(layout: GuideLayout) -> some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(height: layout.header)
                .overlay(alignment: .trailing) {
                    StartupProgress(delay: .seconds(2)) {
                        ProgressView()
                            .accessibilityLabel(L10n.text("Loading guide", "正在加载引导"))
                            .accessibilityIdentifier("onboardingProgress")
                    }
                    .padding(.trailing, 24)
                }
            ScrollView {
                OnboardingGuide(card: .first)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                    .frame(minHeight: max(0, layout.height - layout.header - layout.bottomGap))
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

// Claim horizontal drags before the underlying button can also register a tap.
// Reject vertical movement early so Builder's content still scrolls.
private struct OnboardingSwipe: UIGestureRecognizerRepresentable {
    let onSwipe: (CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard pan.state == .ended else { return }
        let drag = pan.translation(in: nil)
        guard abs(drag.x) >= 44, abs(drag.x) > 1.5 * abs(drag.y) else { return }
        onSwipe(drag.x)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            return abs(velocity.x) > abs(velocity.y)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView && other is UIPanGestureRecognizer
        }
    }
}
