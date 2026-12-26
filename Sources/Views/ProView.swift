import SwiftUI
import StoreKit
import Adapty
import AdaptyUI

extension ProStore {
    var settingsLabel: String {
        if isPro { return L10n.text("Lifetime", "永久版") }
        if awaitingConfirmation { return L10n.text("Pending", "等待确认") }
        return L10n.text("Unlock", "解锁")
    }
}

private extension ProFeature {
    var title: String {
        switch self {
        case .batchEdit: L10n.text("Edit multiple tracks", "一次整理多首歌曲")
        case .batchSave: L10n.text("Save selected tracks", "一次保存所选修改")
        case .batchShare: L10n.text("Share multiple files", "同时分享多个文件")
        case .rename: L10n.text("Name files from tags", "用标签整理文件名")
        case .restore: L10n.text("Undo a saved edit", "恢复保存前的版本")
        }
    }
}

extension View {
    // Present from the active sheet so a purchase never dismisses the user's work.
    func proOffers(for features: Set<ProFeature>) -> some View {
        modifier(ProOfferPresenter(features: features))
    }

    func proLock(_ locked: Bool) -> some View {
        overlay(alignment: .topTrailing) {
            if locked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 17, height: 17)
                    .background(.indigo, in: Circle())
                    .overlay { Circle().strokeBorder(Color(.systemBackground), lineWidth: 1) }
                    .offset(x: 2, y: -2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityValue(locked ? L10n.text("Requires Pro", "需解锁 Pro") : "")
    }
}

private struct ProOfferPresenter: ViewModifier {
    @EnvironmentObject private var pro: ProStore
    let features: Set<ProFeature>

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { pro.requestedFeature.flatMap { features.contains($0) ? $0 : nil } },
            set: { pro.requestedFeature = $0 }
        )) { feature in
            ProOfferSheet(feature: feature)
        }
    }
}

private struct ProOfferSheet: View {
    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss
    @State private var paywall: ProPaywall?
    let feature: ProFeature

    var body: some View {
        NavigationStack {
            ProView(paywall: $paywall, feature: feature)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.text("Close", "关闭"), systemImage: "xmark") { dismiss() }
                            .accessibilityIdentifier("closeProOffer")
                    }
                }
        }
        .tint(.indigo)
        .onChange(of: pro.isPro, initial: true) { _, active in
            if active { dismiss() }
        }
    }
}

struct ProView: View {
    @EnvironmentObject private var pro: ProStore
    @Binding var paywall: ProPaywall?
    var feature: ProFeature? = nil
    @State private var attempt = 0
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17

    var body: some View {
        Group {
            if pro.canShowPaywall, case let .builder(configuration, levelID, environment) = paywall {
                // Builder uses fixed point sizes. Reflow before scaling, keeping room for
                // the scrollable benefits and the fixed purchase bar in short windows.
                GeometryReader { proxy in
                    let scale = max(1, min(bodySize / 17, proxy.size.width / 260, proxy.size.height / 320, 1.6))
                    builder(configuration, levelID: levelID, environment: environment)
                        .frame(width: proxy.size.width / scale, height: proxy.size.height / scale)
                        .scaleEffect(scale)
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
            } else if pro.action == .loading {
                ProgressView(L10n.text("Loading lifetime offer…", "正在加载永久买断…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
            } else {
                status
            }
        }
        .navigationTitle("MusTag Pro")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .task(id: attempt) {
            // Settings preloads its offer before navigating. A locked action opens immediately.
            guard attempt > 0 || feature != nil else { return }
            let content = await pro.loadPaywall(for: feature)
            if !Task.isCancelled { paywall = content }
        }
        .onDisappear { paywall = nil }
        .onChange(of: pro.canShowPaywall) { _, canShow in
            if !canShow { paywall = nil }
        }
    }

    private func builder(_ configuration: AdaptyUI.FlowConfiguration, levelID: String, environment: AppStore.Environment) -> some View {
        AdaptyFlowView(
            flowConfiguration: configuration,
            didStartPurchase: { _ in pro.purchaseStarted() },
            didFinishPurchase: { _, result in
                switch result {
                case .userCancelled: pro.purchaseFinished(.cancelled)
                case .pending: pro.purchaseFinished(.pending)
                case .success(let profile, _):
                    pro.purchaseFinished(.completed(hasAccess: profile.hasLifetimeAccess(levelID, environment: environment)))
                @unknown default: pro.purchaseFinished(.failed)
                }
            },
            didFailPurchase: { _, _ in
                pro.purchaseFinished(.failed)
                paywall = nil
            },
            didStartRestore: { pro.restoreStarted() },
            didFinishRestore: { profile in
                pro.restoreFinished(hasAccess: profile.hasLifetimeAccess(levelID, environment: environment))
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

    private var status: some View {
        ScrollView {
            VStack(spacing: 16) {
                WelcomeIllustration().scaleEffect(0.64).frame(height: 106)
                VStack(spacing: 6) {
                    if pro.isPro {
                        Label(L10n.text("Lifetime access active", "已开通永久版"), systemImage: "checkmark.seal.fill")
                            .font(.title3.bold())
                            .foregroundStyle(.green)
                            .accessibilityIdentifier("proActive")
                    } else {
                        Text(feature?.title ?? L10n.text("Unlock MusTag Pro", "解锁 MusTag Pro"))
                            .font(.title.bold())
                            .accessibilityIdentifier("proFeatureTitle")
                        Text(L10n.text("One purchase. Lifetime access.", "一次买断，永久使用。"))
                            .foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 16) {
                    benefit("square.stack.3d.up.fill", L10n.text("Batch editing", "批量编辑"),
                            L10n.text("Match tags and lyrics, review the changes and save them together.",
                                      "批量匹配标签和歌词，核对后一起保存。"))
                    benefit("character.cursor.ibeam", L10n.text("Rename on save", "按规则重命名"),
                            L10n.text("Use titles, artists or track numbers.",
                                      "保存时用歌名、艺术家或曲序整理文件名。"))
                    benefit("square.and.arrow.up", L10n.text("Batch sharing", "批量分享"),
                            L10n.text("Share tracks or entire folders at once.",
                                      "一次分享多首歌曲或整个文件夹内的音乐。"))
                    benefit("clock.arrow.circlepath", L10n.text("Restore from backup", "从备份恢复"),
                            L10n.text("Recover previous tags, artwork and filenames.",
                                      "还原保存前的标签、封面和文件名。"))
                }
                .padding(18)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                Text(L10n.text("Identify, edit, save and share single tracks for free.",
                               "单曲识别、编辑、保存和分享均可免费使用。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 460)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { purchaseActions }
        .multilineTextAlignment(.center)
        .background(Color(.systemGroupedBackground))
    }

    private func benefit(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3.weight(.medium))
                .frame(width: 30)
                .foregroundStyle(.indigo)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
        }
        .accessibilityElement(children: .combine)
    }

    private var purchaseActions: some View {
        VStack(spacing: 8) {
            if !pro.isEnabled {
                Text(L10n.text("Purchases are unavailable in this build.", "当前版本暂不支持购买。"))
                    .foregroundStyle(.secondary)
            } else {
                if let notice = pro.notice {
                    Text(notice.message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("proNotice")
                }
                if !pro.isPro && !pro.awaitingConfirmation {
                    #if DEBUG
                    if pro.canShowPaywall, case .testOffer(let offer) = paywall {
                        Button {
                            Task { await pro.purchase(offer) }
                        } label: {
                            if pro.action == .purchasing {
                                ProgressView().tint(.white).frame(maxWidth: .infinity)
                            } else {
                                Text(L10n.text("Unlock Pro · \(offer.price)", "解锁 Pro · \(offer.price)"))
                                    .font(.headline).frame(maxWidth: .infinity)
                            }
                        }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                        .disabled(pro.action != nil)
                        .accessibilityIdentifier("proPurchase")
                    }
                    #endif
                    if paywall == nil && pro.action == nil {
                        Button(L10n.text("Try again", "重试")) { attempt += 1 }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("proRetry")
                    }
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
            }
        }
        .tint(.indigo)
        .frame(maxWidth: 460)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}

private extension ProStore.Notice {
    var message: String {
        switch self {
        case .configuration(.missingPlacement(let id)):
            #if DEBUG
            L10n.text("Adapty couldn’t find placement “\(id)”. Check the ID and publish the flow.",
                      "Adapty 未找到展示位置「\(id)」。请核对 Placement ID 并发布对应的付费墙。")
            #else
            L10n.text("Pro is temporarily unavailable. Try again later.", "Pro 暂时无法购买，请稍后再试。")
            #endif
        case .configuration(.invalidFlow):
            L10n.text("The lifetime offer is unavailable. Try again later.", "永久版暂时无法购买，请稍后再试。")
        case .configuration(.invalidProduct):
            L10n.text("Couldn’t verify the lifetime product. Try again later.", "无法验证永久版商品，请稍后再试。")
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
