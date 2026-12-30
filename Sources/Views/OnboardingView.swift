import SwiftUI

struct OnboardingView: View {
    let finish: () -> Void

    @StateObject private var permissions = OnboardingPermissions()
    @State private var step = GuideStep.identify
    @State private var previous: GuideStep?
    @State private var request: OnboardingPermissions.Permission?
    @Environment(\.layoutDirection) private var direction
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17

    var body: some View {
        GeometryReader { proxy in
            let area = proxy.presentationArea
            let scale = max(1, min(bodySize / 17, area.width / 280, area.height / 360, 1.6))
            let layout = GuideLayout(height: area.height / scale)
            VStack(spacing: 0) {
                header.frame(height: layout.header)
                ScrollView {
                    OnboardingGuide(card: GuideCard(step: step), previous: previous.map(GuideCard.init))
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                        .frame(minHeight: max(0, layout.height - layout.header - layout.bottomGap - layout.footer))
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(step)
                .padding(.bottom, layout.bottomGap)
                footer
            }
            .frame(maxWidth: 504)
            .environment(\.guideLayout, layout)
            .frame(width: area.width / scale, height: layout.height)
            .contentShape(Rectangle())
            .gesture(OnboardingSwipe { translation in
                let forward = direction == .rightToLeft ? translation > 0 : translation < 0
                if forward { advance() } else { back() }
            })
            .allowsHitTesting(request == nil)
            .scaleEffect(scale)
            .position(x: area.midX, y: area.midY)
        }
        .padding(.top, UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .compact ? 32 : 0)
        .background(Color(.systemBackground).ignoresSafeArea())
        .task(id: request) {
            guard let permission = request else { return }
            await permissions.request(permission)
            guard !Task.isCancelled else { return }
            request = nil
            switch permission {
            case .music: move(to: .transfer)
            case .localNetwork: finish()
            }
        }
    }

    private var header: some View {
        HStack {
            if step != .identify {
                Button(action: back) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.backward").frame(width: 16)
                        Text(L10n.text("Back", "返回"))
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.guideAccent)
                    .padding(.leading, 11)
                    .padding(.trailing, 13)
                    .frame(height: 44)
                    .background(Color(white: colorScheme == .dark ? 0.13 : 0.965), in: Capsule())
                }
                .accessibilityIdentifier("onboardingBack")
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
    }

    private var footer: some View {
        VStack(spacing: 24) {
            GuideIndicator(step: step, previous: previous).id(step)
            Button(action: advance) {
                Text(step == .transfer ? L10n.text("Get started", "开始使用") : L10n.text("Continue", "继续"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(Color(red: 230/255, green: 25/255, blue: 71/255), in: Capsule())
            }
            .accessibilityIdentifier("onboardingNext")
            .overlay(alignment: .trailing) { permissionFeedback }
        }
        .frame(maxWidth: 220)
        .padding(.horizontal, 22)
        .padding(.top, 12)
        .padding(.bottom, 14)
    }

    private func move(to destination: GuideStep) {
        previous = step
        step = destination
    }

    private func advance() {
        guard request == nil else { return }
        switch step {
        case .identify: move(to: .album)
        case .album: request = .music
        case .transfer: request = .localNetwork
        }
    }

    private func back() {
        guard request == nil else { return }
        switch step {
        case .identify: break
        case .album: move(to: .identify)
        case .transfer: move(to: .album)
        }
    }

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
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.42, bounce: 0.32),
                   value: permissions.phase == .granted)
        .allowsHitTesting(false)
    }
}

// Keep a single page and its controls together on one side of an active fold.
extension GeometryProxy {
    var presentationArea: CGRect {
        let bounds = CGRect(origin: .zero, size: size)
        #if compiler(>=6.4)
        if #available(iOS 27.1, *),
           let region = reservedRegions(kind: .division, layoutDirectionBehavior: .fixed)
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
}

// Claim horizontal drags before the underlying button can also register a tap.
// Reject vertical movement early so the guide still scrolls.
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
