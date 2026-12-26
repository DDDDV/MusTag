import SwiftUI
#if DEBUG
import Adapty
import AdaptyUI
#endif

extension ProStore {
    var settingsLabel: String {
        if isPro { return L10n.text("Lifetime · Test", "永久版 · 测试") }
        return L10n.text("Test purchase", "测试购买")
    }
}

struct ProView: View {
    @EnvironmentObject private var pro: ProStore
    @Binding var paywall: ProPaywall?
    @State private var attempt = 0

    var body: some View {
        ZStack {
            #if DEBUG
            if pro.canShowPaywall, case let .builder(configuration, levelID) = paywall {
                builder(configuration, levelID: levelID)
            } else {
                status
            }
            #else
            status
            #endif
        }
        .navigationTitle("MusTag Pro · Sandbox")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .task(id: attempt) {
            guard attempt > 0 else { return }
            let content = await pro.loadPaywall()
            if !Task.isCancelled { paywall = content }
        }
        .onDisappear { paywall = nil }
        .onChange(of: pro.canShowPaywall) { _, canShow in
            if !canShow { paywall = nil }
        }
    }

    #if DEBUG
    private func builder(_ configuration: AdaptyUI.FlowConfiguration, levelID: String) -> some View {
        AdaptyFlowView(
            flowConfiguration: configuration,
            didStartPurchase: { _ in pro.purchaseStarted() },
            didFinishPurchase: { _, result in
                switch result {
                case .userCancelled: pro.purchaseFinished(.cancelled)
                case .pending: pro.purchaseFinished(.pending)
                case .success(let profile, _):
                    pro.purchaseFinished(.completed(hasAccess: profile.hasLifetimeAccess(levelID)))
                @unknown default: pro.purchaseFinished(.failed)
                }
            },
            didFailPurchase: { _, _ in
                pro.purchaseFinished(.failed)
                paywall = nil
            },
            didStartRestore: { pro.restoreStarted() },
            didFinishRestore: { profile in
                pro.restoreFinished(hasAccess: profile.hasLifetimeAccess(levelID))
                paywall = nil
            },
            didFailRestore: { _ in
                pro.restoreFinished(hasAccess: nil)
                paywall = nil
            },
            didReceiveError: { _ in showLoadError() },
            didFailLoadingProducts: { _ in
                showLoadError()
                return false
            },
            didPartiallyLoadProducts: { _ in showLoadError() }
        )
    }

    private func showLoadError() {
        pro.paywallFailed()
        paywall = nil
    }
    #endif

    private var status: some View {
        ScrollView {
            VStack(spacing: 20) {
                WelcomeIllustration()
                if pro.isPro {
                    Label(L10n.text("Lifetime access active", "已开通永久版"), systemImage: "checkmark.seal.fill")
                        .font(.title3.bold())
                        .foregroundStyle(.green)
                        .accessibilityIdentifier("proActive")
                } else if pro.action == .loading {
                    ProgressView(L10n.text("Loading lifetime offer…", "正在加载永久买断…"))
                }
                if let notice = pro.notice {
                    Text(notice.message)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("proNotice")
                }
                if !pro.isPro && !pro.awaitingConfirmation && pro.action == nil {
                    #if DEBUG
                    if case .fixture(let purchase) = paywall {
                        Button(L10n.text("Test purchase · $4.99", "测试买断 · $4.99")) {
                            pro.purchaseStarted()
                            purchase()
                            pro.purchaseFinished(.completed(hasAccess: true))
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("proPurchase")
                    } else {
                        Button(L10n.text("Try again", "重试")) { attempt += 1 }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("proRetry")
                    }
                    #endif
                }
                Button {
                    Task { await pro.restore() }
                } label: {
                    if pro.action == .restoring {
                        ProgressView()
                    } else {
                        Text(L10n.text("Restore purchases", "恢复购买"))
                    }
                }
                .frame(minHeight: 44)
                .disabled(pro.action != nil)
                .accessibilityIdentifier("proRestore")
                Text(L10n.text("Test purchases don’t unlock extra features. All current tools remain free.",
                               "测试购买不会解锁额外功能。所有现有工具均可免费使用。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 460)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
    }
}

private extension ProStore.Notice {
    var message: String {
        switch self {
        case .configuration(.missingPlacement(let id)):
            L10n.text("Adapty couldn’t find placement “\(id)”. Check the ID and publish the flow.",
                      "Adapty 未找到展示位置「\(id)」。请核对 Placement ID 并发布对应的付费墙。")
        case .configuration(.invalidFlow):
            L10n.text("Use Paywall Builder and include only the MusTag Pro lifetime product.",
                      "请在 Paywall Builder 中配置付费墙，并只关联 MusTag Pro 永久买断商品。")
        case .configuration(.invalidProduct):
            L10n.text("Check the lifetime product, its price and access level in Adapty and App Store Connect.",
                      "请在 Adapty 和 App Store Connect 核对买断商品、价格和访问级别。")
        case .unavailable:
            L10n.text("Couldn’t load the lifetime offer or purchase status. Check your connection and try again.",
                      "未能获取买断商品或购买状态，请检查网络后重试。")
        case .purchaseFailed:
            L10n.text("Purchase failed. Try again or restore purchases.", "购买失败，请重试或恢复购买。")
        case .pending:
            L10n.text("Awaiting approval. Your status will update after confirmation.", "正在等待批准，确认后会自动更新状态。")
        case .unconfirmed:
            L10n.text("Purchase received. Restore purchases to check your Pro status.", "已收到购买记录，尚未确认 Pro 权益。请尝试恢复购买。")
        case .nothingToRestore:
            L10n.text("No lifetime purchase found.", "未找到永久买断记录。")
        case .restored:
            L10n.text("Lifetime purchase restored.", "已恢复永久买断。")
        case .restoreFailed:
            L10n.text("Couldn’t restore purchases. Please try again.", "未能恢复购买，请稍后重试。")
        }
    }
}
