import Combine
import Foundation

enum ProFeature: String, Identifiable {
    case batchEdit, batchSave, batchShare, rename, restore
    var id: String { rawValue }
}

#if DEBUG
// Only the offline UI tests simulate a purchase. Live purchases are handled by AdaptyUI.
struct LifetimeOffer {
    let price: String
    let purchase: @MainActor () async throws -> ProStore.PurchaseResult
}
#endif

enum ProPaywallError: Error, Equatable {
    case missingPlacement(String), invalidFlow, invalidProduct
}

@MainActor
struct ProClient {
    let access: () async throws -> Bool
    let observe: (@escaping @MainActor (Bool) -> Void) async -> Void
    let paywall: (ProFeature?) async throws -> ProPaywall
    let restore: () async throws -> Bool
    var onboarding: OnboardingLoader? = nil
}

@MainActor
final class ProStore: ObservableObject {
    enum Action { case loading, purchasing, restoring }
    enum PurchaseResult { case completed(hasAccess: Bool), cancelled, pending, failed }
    enum Notice: Equatable {
        case unavailable, configuration(ProPaywallError), purchaseFailed, pending, unconfirmed
        case restoreFailed, nothingToRestore, restored
    }

    private let client: ProClient?
    private var revision = 0
    private var preparedPaywall: Task<ProPaywall, Error>?
    @Published private(set) var access: Bool?
    @Published private(set) var action: Action?
    @Published private(set) var notice: Notice?
    @Published private(set) var awaitingConfirmation = false
    @Published var requestedFeature: ProFeature?

    init(client: ProClient?) { self.client = client }

    #if DEBUG
    enum DebugMode: String, CaseIterable { case adapty, free, pro }

    private static let debugModeKey = "debugProMode"
    private var debugPreferences: UserDefaults?
    @Published var debugMode: DebugMode = .adapty {
        didSet {
            guard debugMode != oldValue else { return }
            debugPreferences?.set(debugMode.rawValue, forKey: Self.debugModeKey)
            if !canShowPaywall { discardPreparedPaywall() }
            if !awaitingConfirmation { notice = nil }
        }
    }

    func loadDebugMode(from preferences: UserDefaults) {
        debugPreferences = preferences
        debugMode = preferences.string(forKey: Self.debugModeKey).flatMap(DebugMode.init(rawValue:)) ?? .adapty
    }
    #endif

    // Keep receiving store updates while overriding local feature gates and paywall visibility.
    private var effectiveAccess: Bool? {
        #if DEBUG
        switch debugMode {
        case .adapty: break
        case .free: return false
        case .pro: return true
        }
        #endif
        return access
    }

    var isEnabled: Bool { client != nil }
    var onboarding: OnboardingLoader? { client?.onboarding }
    var isPro: Bool { effectiveAccess == true }
    var canShowPaywall: Bool { effectiveAccess == false && !awaitingConfirmation }

    // Never queue a file operation across a purchase. The user must confirm it
    // again with the current selection, filenames and backup preview.
    func require(_ feature: ProFeature) -> Bool {
        if isPro { return true }
        requestedFeature = feature
        return false
    }

    func observe() async {
        await client?.observe { [weak self] in self?.apply($0) }
    }

    func refresh() async {
        // A read started before a purchase, restore or profile update must not supersede it.
        let start = revision
        guard let client, let current = try? await client.access(), start == revision else { return }
        apply(current)
    }

    private func apply(_ current: Bool) {
        revision += 1
        if current { awaitingConfirmation = false }
        if current != access { notice = nil }
        access = current
        if !canShowPaywall { discardPreparedPaywall() }
    }

    // Prepare a fresh offer for the next presentation only. Don't count a view yet.
    func preparePaywall() {
        guard let client, canShowPaywall, action == nil, preparedPaywall == nil else { return }
        preparedPaywall = Task { [weak self] in
            do {
                try Task.checkCancellation()
                return try await client.paywall(nil)
            } catch {
                // A background failure shouldn't replace the user's next attempt.
                if !Task.isCancelled { self?.preparedPaywall = nil }
                throw error
            }
        }
    }

    func discardPreparedPaywall() {
        preparedPaywall?.cancel()
        preparedPaywall = nil
    }

    func loadPaywall(for feature: ProFeature? = nil) async -> ProPaywall? {
        guard let client, action == nil, !isPro, !awaitingConfirmation else { return nil }
        action = .loading
        notice = nil
        defer { action = nil }
        if effectiveAccess == nil { await refresh() }
        guard !isPro, !Task.isCancelled else { return nil }
        guard canShowPaywall else {
            notice = .unavailable
            return nil
        }
        do {
            let paywall: ProPaywall
            // Settings preloads a flow with its own entry title. Other entries need a fresh one.
            if feature == nil, let preparedPaywall {
                self.preparedPaywall = nil
                paywall = try await withTaskCancellationHandler {
                    try await preparedPaywall.value
                } onCancel: {
                    preparedPaywall.cancel()
                }
            } else {
                paywall = try await client.paywall(feature)
            }
            return canShowPaywall && !Task.isCancelled ? paywall : nil
        } catch {
            if !isPro && !Task.isCancelled {
                notice = (error as? ProPaywallError).map(Notice.configuration) ?? .unavailable
            }
            return nil
        }
    }

    func paywallFailed() {
        if !isPro { notice = .unavailable }
    }

    #if DEBUG
    func purchase(_ offer: LifetimeOffer) async {
        guard canShowPaywall, action == nil else { return }
        purchaseStarted()
        do { purchaseFinished(try await offer.purchase()) }
        catch { purchaseFinished(.failed) }
    }
    #endif

    func purchaseStarted() {
        action = .purchasing
        notice = nil
    }

    func purchaseFinished(_ result: PurchaseResult) {
        action = nil
        switch result {
        case .completed(let hasAccess):
            if hasAccess { apply(true) }
            if access != true {
                awaitingConfirmation = true
                notice = .unconfirmed
            }
        case .pending:
            if access != true {
                awaitingConfirmation = true
                notice = .pending
            }
        case .cancelled: break
        case .failed:
            if !isPro { notice = .purchaseFailed }
        }
    }

    func restoreStarted() {
        action = .restoring
        notice = nil
    }

    func restoreFinished(hasAccess: Bool?) {
        action = nil
        guard let hasAccess else {
            notice = .restoreFailed
            return
        }
        apply(hasAccess)
        notice = hasAccess ? .restored : .nothingToRestore
    }

    func restore() async {
        guard let client, action == nil else { return }
        restoreStarted()
        restoreFinished(hasAccess: try? await client.restore())
    }
}
