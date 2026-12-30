import Foundation
import StoreKit

extension ProClient {
    static let productID = "app.mustag.pro.lifetime"

    static func configured() -> ProClient? {
        let process = ProcessInfo.processInfo
        #if DEBUG
        if process.arguments.contains("--ui-testing") {
            return process.arguments.contains("--ui-testing-storekit") ? .storeKit : .fixture
        }
        #endif
        guard process.environment["XCTestConfigurationFilePath"] == nil else { return nil }
        return .storeKit
    }

    private static let storeKit = ProClient(
        access: currentAccess,
        observe: { update in
            // StoreKit also delivers unfinished transactions to this listener at launch.
            for await result in Transaction.updates {
                guard case .verified(let transaction) = result, transaction.isLifetimeProduct else { continue }
                update(transaction.revocationDate == nil)
                await transaction.finish()
            }
        },
        paywall: {
            let products = try await Product.products(for: [productID])
            guard let product = products.first(where: { $0.id == productID }),
                  product.type == .nonConsumable, !product.displayPrice.isEmpty else {
                throw ProPaywallError.invalidProduct
            }
            return LifetimeOffer(price: product.displayPrice) {
                switch try await product.purchase() {
                case .success(.verified(let transaction)):
                    guard transaction.isLifetimeProduct, transaction.revocationDate == nil else { return .failed }
                    return .completed { await transaction.finish() }
                case .success(.unverified): return .unconfirmed
                case .userCancelled: return .cancelled
                case .pending: return .pending
                @unknown default: return .failed
                }
            }
        },
        restore: {
            // Only an explicit restore may prompt for App Store authentication.
            try await AppStore.sync()
            return try await currentAccess()
        }
    )

    private static func currentAccess() async throws -> Bool {
        for await result in Transaction.currentEntitlements {
            switch result {
            case .verified(let transaction):
                if transaction.isLifetimeProduct, transaction.revocationDate == nil { return true }
            case .unverified(let transaction, let error):
                if transaction.productID == productID { throw error }
            }
        }
        try Task.checkCancellation()
        return false
    }

    #if DEBUG
    private static var fixture: ProClient {
        var purchased = ProcessInfo.processInfo.environment["MUSTAG_UI_TEST_PRO"] == "1"
        return ProClient(
            access: { purchased }, observe: { _ in },
            paywall: {
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-delay-paywall") {
                    try await Task.sleep(for: .seconds(6))
                }
                return LifetimeOffer(price: "$4.99") {
                    purchased = true
                    return .completed()
                }
            },
            restore: { purchased }
        )
    }
    #endif
}

private extension Transaction {
    @MainActor var isLifetimeProduct: Bool {
        productID == ProClient.productID && productType == .nonConsumable && expirationDate == nil
    }
}
