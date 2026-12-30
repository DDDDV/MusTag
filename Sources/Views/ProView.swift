import SwiftUI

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
    @State private var paywall: LifetimeOffer?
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
    @Environment(\.colorScheme) private var colorScheme
    @Binding var paywall: LifetimeOffer?
    var feature: ProFeature? = nil
    @State private var attempt = 0
    @ScaledMetric(relativeTo: .title3) private var iconHeight: CGFloat = 26

    var body: some View {
        GeometryReader { proxy in
            let area = proxy.presentationArea
            VStack(spacing: 0) {
                if pro.action == .loading {
                    ProgressView(L10n.text("Loading lifetime offer…", "正在加载永久买断…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    status
                        .dynamicTypeSize(.large ... .xxxLarge)
                }
                policyLinks
            }
            .frame(width: area.width, height: area.height)
            .position(x: area.midX, y: area.midY)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("MusTag Pro")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.bar, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .task(id: attempt) {
            // Settings preloads its offer before navigating. A locked action opens immediately.
            guard attempt > 0 || feature != nil else { return }
            let content = await pro.loadPaywall()
            if !Task.isCancelled { paywall = content }
        }
        .onDisappear { paywall = nil }
        .onChange(of: pro.canShowPaywall) { _, canShow in
            if !canShow { paywall = nil }
        }
        .onChange(of: pro.isPro) { wasPro, active in
            if wasPro && !active { attempt += 1 }
        }
    }

    private var accent: Color {
        colorScheme == .dark
            ? Color(red: 109/255, green: 124/255, blue: 1)
            : Color(red: 97/255, green: 85/255, blue: 245/255)
    }

    private var secondary: Color {
        colorScheme == .dark
            ? Color(red: 152/255, green: 152/255, blue: 159/255)
            : Color(red: 138/255, green: 138/255, blue: 142/255)
    }

    private var subtitleColor: Color {
        colorScheme == .dark ? secondary : Color(red: 133/255, green: 133/255, blue: 139/255)
    }

    private var purchaseBarColor: Color {
        colorScheme == .dark
            ? Color(red: 23/255, green: 23/255, blue: 25/255)
            : Color(red: 250/255, green: 250/255, blue: 252/255)
    }

    private var policyLinks: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                policyLink(.privacy)
                Text("·").foregroundStyle(.secondary).accessibilityHidden(true)
                policyLink(.terms)
            }
            VStack(spacing: 0) {
                policyLink(.privacy)
                policyLink(.terms)
            }
        }
        .font(.footnote)
        .tint(.indigo)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .background(purchaseBarColor)
    }

    private func policyLink(_ page: MusTagWebPage) -> some View {
        Link(destination: page.url()) {
            Text(page.title)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("pro-\(page.rawValue)Link")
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
                            .foregroundStyle(subtitleColor)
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
                    .foregroundStyle(subtitleColor)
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
                // Keep the original Latin “A” in the rename artwork across locales.
                .environment(\.locale, Locale(identifier: "en"))
                .font(.title3.weight(.medium))
                .frame(width: 30, height: iconHeight)
                .foregroundStyle(.indigo)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(secondary)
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
                    .foregroundStyle(secondary)
            } else {
                if let notice = pro.notice {
                    Text(notice.message)
                        .font(.callout)
                        .foregroundStyle(secondary)
                        .accessibilityIdentifier("proNotice")
                }
                if !pro.isPro && !pro.awaitingConfirmation {
                    if pro.canShowPaywall, let offer = paywall {
                        Button {
                            Task { await pro.purchase(offer) }
                        } label: {
                            Group {
                                if pro.action == .purchasing {
                                    ProgressView().tint(.white)
                                } else {
                                    Text(L10n.text("Unlock Pro · \(offer.price)", "解锁 Pro · \(offer.price)"))
                                        .font(.headline)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 15)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(accent, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(pro.action != nil)
                        .accessibilityIdentifier("proPurchase")
                    }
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
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                .frame(minHeight: 44)
                .disabled(pro.action != nil)
                .accessibilityIdentifier("proRestore")
            }
        }
        .tint(accent)
        .frame(maxWidth: 460)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .frame(maxWidth: .infinity)
        .background(purchaseBarColor)
    }
}

private extension ProStore.Notice {
    var message: String {
        switch self {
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
