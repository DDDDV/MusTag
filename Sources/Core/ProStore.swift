import Combine
import Foundation

enum ProPaywallError: Error, Equatable {
    case missingPlacement(String), invalidFlow, invalidProduct
}

@MainActor
struct ProClient {
    let access: () async throws -> Bool
    let observe: (@escaping @MainActor (Bool) -> Void) async -> Void
    let paywall: () async throws -> ProPaywall
    let restore: () async throws -> Bool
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

    init(client: ProClient?) { self.client = client }

    var isEnabled: Bool { client != nil }
    var isPro: Bool { access == true }
    var canShowPaywall: Bool { access == false && !awaitingConfirmation }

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
        if current {
            discardPreparedPaywall()
            awaitingConfirmation = false
        }
        if current != access { notice = nil }
        access = current
    }

    // Prepare a fresh Builder session for the next presentation only. The SDK
    // records the impression when AdaptyFlowView actually appears.
    func preparePaywall() {
        guard let client, canShowPaywall, action == nil, preparedPaywall == nil else { return }
        preparedPaywall = Task { [weak self] in
            do {
                try Task.checkCancellation()
                return try await client.paywall()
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

    func loadPaywall() async -> ProPaywall? {
        guard let client, action == nil, !isPro, !awaitingConfirmation else { return nil }
        action = .loading
        notice = nil
        defer { action = nil }
        if access == nil { await refresh() }
        guard !isPro, !Task.isCancelled else { return nil }
        guard canShowPaywall else {
            notice = .unavailable
            return nil
        }
        do {
            let paywall: ProPaywall
            if let preparedPaywall {
                self.preparedPaywall = nil
                paywall = try await withTaskCancellationHandler {
                    try await preparedPaywall.value
                } onCancel: {
                    preparedPaywall.cancel()
                }
            } else {
                paywall = try await client.paywall()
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

    // AdaptyUI owns the transaction. These callbacks only update MusTag's state.
    func purchaseStarted() {
        action = .purchasing
        notice = nil
    }

    func purchaseFinished(_ result: PurchaseResult) {
        action = nil
        switch result {
        case .completed(let hasAccess):
            if hasAccess { apply(true) }
            if !isPro {
                awaitingConfirmation = true
                notice = .unconfirmed
            }
        case .pending:
            if !isPro {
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
        notice = isPro ? .restored : .nothingToRestore
    }

    func restore() async {
        guard let client, action == nil else { return }
        restoreStarted()
        restoreFinished(hasAccess: try? await client.restore())
    }
}
