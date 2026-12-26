import AdaptyUI
import Foundation
#if DEBUG
import Adapty
import StoreKit
#endif

enum ProPaywall {
    case builder(AdaptyUI.FlowConfiguration, accessLevelID: String)
    #if DEBUG
    case fixture(purchase: @MainActor () -> Void)
    #endif
}

extension ProClient {
    static func configured() -> ProClient? {
        #if DEBUG
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--ui-testing") { return .fixture }
        guard process.environment["XCTestConfigurationFilePath"] == nil else { return nil }
        return live
        #else
        return nil
        #endif
    }

    #if DEBUG
    // All windows and foreground tasks share these activation tasks for the process.
    private static let live: ProClient? = {
        guard let settings = ProSettings(info: Bundle.main.infoDictionary ?? [:]) else { return nil }
        let core = Task {
            let configuration = AdaptyConfiguration.builder(withAPIKey: settings.key)
                .with(logLevel: .verbose)
                .with(idfaCollectionDisabled: true)
                .with(ipAddressCollectionDisabled: true)
                .with(adaptyAttributionEnabled: false)
                .build()
            try await Adapty.activate(with: configuration)
        }
        let ui = Task {
            do {
                try await core.value
                try await AdaptyUI.activate()
            } catch {
                print("MusTag Pro activation failed", error)
                throw error
            }
        }

        return ProClient(
            access: {
                try await core.value
                return try await Adapty.getProfile().hasLifetimeAccess(settings.accessLevelID)
            },
            observe: { update in
                do { try await core.value } catch { return }
                for await profile in Adapty.profileUpdates {
                    update(profile.hasLifetimeAccess(settings.accessLevelID))
                }
            },
            paywall: {
                try await ui.value
                let flow: AdaptyFlow
                do {
                    flow = try await Adapty.getFlow(placementId: settings.placementID)
                } catch let error as AdaptyError
                    where error.errorUserInfo[AdaptyError.UserInfoKey.statusCode] as? Int == 404 {
                    throw ProPaywallError.missingPlacement(settings.placementID)
                }
                // Builder can initiate purchases itself. Validate the entire flow before rendering it.
                let ids = flow.paywalls.flatMap(\.vendorProductIds)
                guard flow.hasViewConfiguration, Set(ids) == [ProSettings.productID] else {
                    throw ProPaywallError.invalidFlow
                }
                let products = try await Adapty.getPaywallProducts(flow: flow)
                guard !products.isEmpty, products.allSatisfy({
                    $0.vendorProductId == ProSettings.productID && $0.skProduct.type == .nonConsumable
                        && $0.accessLevelId == settings.accessLevelID && $0.adaptyProductType == "lifetime"
                        && !$0.localizedPrice.isEmpty
                }) else { throw ProPaywallError.invalidProduct }
                let configuration = try await AdaptyUI.getFlowConfiguration(
                    forFlow: flow, preferredLocales: Locale.preferredLanguages, products: products
                )
                return .builder(configuration, accessLevelID: settings.accessLevelID)
            },
            restore: {
                try await core.value
                return try await Adapty.restorePurchases().hasLifetimeAccess(settings.accessLevelID)
            }
        )
    }()

    // UI tests never activate the SDK or open StoreKit.
    private static var fixture: ProClient {
        var purchased = false
        return ProClient(
            access: { purchased }, observe: { _ in },
            paywall: {
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-delay-paywall") {
                    try await Task.sleep(for: .seconds(6))
                }
                return .fixture { purchased = true }
            },
            restore: { purchased }
        )
    }
    #endif
}

#if DEBUG
struct ProSettings {
    static let productID = "app.mustag.pro.lifetime"
    let key: String
    let placementID: String
    let accessLevelID: String

    init?(info: [String: Any]) {
        func value(_ name: String) -> String? {
            guard let value = info[name] as? String, !value.isEmpty,
                  !value.contains("$("), !value.contains(where: \.isWhitespace) else { return nil }
            return value
        }
        // The SDK asserts on malformed keys in Debug builds.
        guard let key = value("AdaptyPublicSDKKey"), key.hasPrefix("public_live_"), key.count >= 41,
              let placementID = value("AdaptyPlacementID"),
              let accessLevelID = value("AdaptyAccessLevelID") else { return nil }
        self.key = key
        self.placementID = placementID
        self.accessLevelID = accessLevelID
    }
}

extension AdaptyProfile {
    func hasLifetimeAccess(_ levelID: String) -> Bool {
        let productID = ProSettings.productID
        guard let level = accessLevels[levelID], level.isActive, level.isLifetime,
              !level.isRefund, level.expiresAt == nil, level.store == "app_store",
              level.vendorProductId == productID else { return false }
        // Adapty records Lifetime under subscriptions, even for StoreKit non-consumables.
        // AccessLevel itself has no sandbox flag.
        guard let purchase = subscriptions[productID] else { return false }
        return purchase.vendorProductId == productID && purchase.store == "app_store"
            && purchase.isSandbox && purchase.isActive && purchase.isLifetime
            && !purchase.isRefund && purchase.expiresAt == nil
    }
}
#endif
