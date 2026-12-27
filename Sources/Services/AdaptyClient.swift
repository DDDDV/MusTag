import AdaptyUI
import Foundation
import Adapty
import StoreKit

typealias OnboardingLoader = @MainActor (OnboardingPermissions) async throws -> AdaptyUI.FlowConfiguration

enum ProPaywall {
    case builder(AdaptyUI.FlowConfiguration, accessLevelID: String, environment: AppStore.Environment)

    #if DEBUG
    case testOffer(LifetimeOffer)

    static func fixture(purchase: @escaping @MainActor () -> Void) -> Self {
        .testOffer(LifetimeOffer(price: "$4.99", purchase: {
            purchase()
            return .completed(hasAccess: true)
        }))
    }
    #endif
}

extension ProClient {
    static func configured() -> ProClient? {
        let process = ProcessInfo.processInfo
        #if DEBUG
        if process.arguments.contains("--ui-testing") { return .fixture }
        #endif
        guard process.environment["XCTestConfigurationFilePath"] == nil else { return nil }
        return live
    }

    // All windows and foreground tasks share the same activation and store environment.
    private static let live: ProClient? = {
        guard let settings = ProSettings(info: Bundle.main.infoDictionary ?? [:]) else { return nil }
        let activation = Task {
            let builder = AdaptyConfiguration.builder(withAPIKey: settings.key)
                .with(idfaCollectionDisabled: true)
                .with(ipAddressCollectionDisabled: true)
                .with(adaptyAttributionEnabled: false)
            #if DEBUG
            try await Adapty.activate(with: builder.with(logLevel: .verbose).build())
            #else
            try await Adapty.activate(with: builder.build())
            #endif
        }
        // Only purchase and entitlement checks need the StoreKit environment.
        let storeEnvironment = Task { () -> AppStore.Environment in
            try await activation.value
            #if DEBUG
            return .sandbox
            #else
            // TestFlight and App Review can run a Release build in the sandbox.
            if case .verified(let app) = try? await AppTransaction.shared, app.environment == .sandbox {
                return .sandbox
            }
            return .production
            #endif
        }
        var ui: Task<Void, Error>?
        @MainActor func activateUI() async throws {
            if ui == nil { ui = Task { try await AdaptyUI.activate() } }
            try await ui?.value
        }

        return ProClient(
            access: {
                let environment = try await storeEnvironment.value
                return try await Adapty.getProfile().hasLifetimeAccess(settings.accessLevelID, environment: environment)
            },
            observe: { update in
                guard let environment = try? await storeEnvironment.value else { return }
                for await profile in Adapty.profileUpdates {
                    update(profile.hasLifetimeAccess(settings.accessLevelID, environment: environment))
                }
            },
            paywall: { feature in
                let environment = try await storeEnvironment.value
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
                try await activateUI()
                let configuration = try await AdaptyUI.getFlowConfiguration(
                    forFlow: flow, preferredLocales: Locale.preferredLanguages, products: products,
                    startPayload: ["variables": ["entry": feature?.rawValue ?? "settings"]]
                )
                return .builder(configuration, accessLevelID: settings.accessLevelID, environment: environment)
            },
            restore: {
                let environment = try await storeEnvironment.value
                return try await Adapty.restorePurchases().hasLifetimeAccess(settings.accessLevelID, environment: environment)
            },
            onboarding: { permissions in
                try await activation.value
                try Task.checkCancellation()
                // The guide has one audience. Avoid waiting for profile segmentation.
                async let request = Adapty.getFlowForDefaultAudience(
                    placementId: "onboarding", fetchPolicy: .returnCacheDataElseLoad
                )
                try await activateUI()
                let flow = try await request
                try Task.checkCancellation()
                // A misrouted purchase flow must never become the app's first screen.
                guard flow.hasViewConfiguration, flow.paywalls.isEmpty else { throw ProPaywallError.invalidFlow }
                return try await AdaptyUI.getFlowConfiguration(
                    forFlow: flow, preferredLocales: Locale.preferredLanguages, loadTimeout: 5, products: [],
                    customElementsResolver: OnboardingElements(),
                    systemRequestsHandler: permissions
                )
            }
        )
    }()

    #if DEBUG
    // UI tests never activate the SDK or open StoreKit.
    private static var fixture: ProClient {
        var purchased = ProcessInfo.processInfo.environment["MUSTAG_UI_TEST_PRO"] == "1"
        var client = ProClient(
            access: { purchased }, observe: { _ in },
            paywall: { _ in
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-delay-paywall") {
                    try await Task.sleep(for: .seconds(6))
                }
                return .fixture { purchased = true }
            },
            restore: { purchased }
        )
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-delay-onboarding") {
            client.onboarding = { _ in
                try await Task.sleep(for: .seconds(30))
                throw URLError(.timedOut)
            }
        }
        return client
    }
    #endif
}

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
    func hasLifetimeAccess(_ levelID: String, environment: AppStore.Environment) -> Bool {
        let productID = ProSettings.productID
        guard let level = accessLevels[levelID], level.isActive, level.isLifetime,
              !level.isRefund, level.expiresAt == nil, level.store == "app_store",
              level.vendorProductId == productID else { return false }
        // Adapty records Lifetime under subscriptions, even for StoreKit non-consumables.
        // AccessLevel itself has no sandbox flag.
        guard let purchase = subscriptions[productID] else { return false }
        return purchase.vendorProductId == productID && purchase.store == "app_store"
            && (purchase.isSandbox ? environment == .sandbox : environment == .production)
            && purchase.isActive && purchase.isLifetime
            && !purchase.isRefund && purchase.expiresAt == nil
    }
}
