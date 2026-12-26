import StoreKit
import Adapty
import AdaptyUI
import MusicKit
import XCTest
@testable import MusTag

extension ProStore {
    static var unlockedForTests: ProStore {
        let store = ProStore(client: nil)
        store.purchaseFinished(.completed(hasAccess: true))
        return store
    }
}

#if DEBUG
@MainActor
final class ProStoreTests: XCTestCase {
    private enum Failure: Error { case offline }

    func testGuideOnlyRequestsTheSelectedPermissionAndConfirmsSuccessBeforeContinuing() async {
        var calls: [String] = []
        let handler = OnboardingPermissions(musicStatus: { .notDetermined }, requestMusic: {
            calls.append("music")
            return .authorized
        }, checkNetwork: {
            calls.append("network")
            return true
        })
        var phases: [OnboardingPermissions.Phase] = []
        let observation = handler.$phase.sink { phases.append($0) }
        defer { observation.cancel() }
        XCTAssertTrue(calls.isEmpty)
        guard case .granted = await handler.handlePermission(.music, withCustomArgs: nil) else {
            return XCTFail("Expected successful music authorization")
        }
        XCTAssertEqual(calls, ["music"])
        XCTAssertEqual(phases, [.idle, .requesting, .granted, .idle])
        phases.removeAll()
        guard case .granted = await handler.handlePermission(.localNetwork, withCustomArgs: nil) else {
            return XCTFail("Expected confirmed network access")
        }
        XCTAssertEqual(calls, ["music", "network"])
        XCTAssertEqual(phases, [.requesting, .granted, .idle])
    }

    func testGuideNeverShowsSuccessForRefusalRestrictionOrUnconfirmedAccess() async {
        var status = MusicAuthorization.Status.notDetermined
        var musicRequests = 0
        var networkChecks = 0
        let handler = OnboardingPermissions(musicStatus: { status }, requestMusic: {
            musicRequests += 1
            return .denied
        }, checkNetwork: {
            networkChecks += 1
            return false
        })
        let observation = handler.$phase.sink { XCTAssertNotEqual($0, .granted) }
        defer { observation.cancel() }
        for value in [MusicAuthorization.Status.notDetermined, .restricted, .denied] {
            status = value
            guard case .denied = await handler.handlePermission(.music, withCustomArgs: nil) else {
                return XCTFail("Unexpected music authorization")
            }
        }
        for permission in [AdaptyPermission.localNetwork, .microphone] {
            guard case .denied = await handler.handlePermission(permission, withCustomArgs: nil) else {
                return XCTFail("Unexpected permission grant")
            }
        }
        XCTAssertEqual(musicRequests, 1)
        XCTAssertEqual(networkChecks, 1)
        XCTAssertEqual(handler.phase, .idle)
    }

    private func store(
        read: @escaping () async throws -> Bool = { false },
        observe: @escaping (@escaping @MainActor (Bool) -> Void) async -> Void = { _ in },
        paywall: @escaping (ProFeature?) async throws -> ProPaywall = { _ in .fixture {} },
        restore: @escaping () async throws -> Bool = { false }
    ) -> ProStore {
        ProStore(client: ProClient(access: read, observe: observe, paywall: paywall, restore: restore))
    }

    func testInvalidSettingsAndTestsNeverStartTheSDK() async {
        let key = "public_live_" + String(repeating: "a", count: 29)
        var info = ["AdaptyPublicSDKKey": key, "AdaptyPlacementID": "default", "AdaptyAccessLevelID": "pro"]
        XCTAssertEqual(ProSettings(info: info)?.placementID, "default")
        XCTAssertEqual(ProSettings(info: info)?.accessLevelID, "pro")
        for invalid in ["", "sk_private", "test_sample", "public_live_short", key + " ", "$(UNSET)"] {
            info["AdaptyPublicSDKKey"] = invalid
            XCTAssertNil(ProSettings(info: info))
        }
        info["AdaptyPublicSDKKey"] = key
        info["AdaptyAccessLevelID"] = ""
        XCTAssertNil(ProSettings(info: info))
        let disabled = ProStore(client: .configured())
        _ = await disabled.loadPaywall()
        XCTAssertFalse(disabled.isEnabled)
        XCTAssertFalse(disabled.canShowPaywall)
        XCTAssertFalse(disabled.require(.batchEdit))
        XCTAssertEqual(disabled.requestedFeature, .batchEdit)
    }

    func testOfflineOfferRequiresConfirmedAccessAndCannotBePurchasedTwice() async {
        let pro = store()
        var calls = 0
        let offer = LifetimeOffer(price: "$1", purchase: {
            calls += 1
            return .completed(hasAccess: true)
        })
        await pro.purchase(offer)
        XCTAssertEqual(calls, 0, "Unknown access must not start a purchase")
        await pro.refresh()
        let pending = LifetimeOffer(price: "$1", purchase: { .pending })
        await pro.purchase(pending)
        await pro.purchase(offer)
        XCTAssertFalse(pro.require(.rename))
        XCTAssertEqual(calls, 0)
        let free = store()
        await free.refresh()
        await free.purchase(LifetimeOffer(price: "$1", purchase: { throw Failure.offline }))
        XCTAssertEqual(free.notice, .purchaseFailed)
        XCTAssertFalse(free.isPro)
        await free.purchase(offer)
        await free.purchase(offer)
        XCTAssertTrue(free.require(.batchShare))
        XCTAssertEqual(calls, 1)
    }

    func testDebugFreeUsesConfiguredPaywallAndKeepsConfirmedPurchase() async {
        var purchases = 0
        var restores = 0
        let pro = store(read: { true }, paywall: { _ in
            .testOffer(LifetimeOffer(price: "€6.99", purchase: {
                purchases += 1
                return .completed(hasAccess: true)
            }))
        }, restore: {
            restores += 1
            return true
        })
        await pro.refresh()
        XCTAssertTrue(pro.isPro)
        pro.debugMode = .free
        XCTAssertFalse(pro.require(.batchEdit))
        XCTAssertEqual(pro.requestedFeature, .batchEdit)
        XCTAssertTrue(pro.canShowPaywall)
        pro.preparePaywall()
        await pro.refresh()
        guard case let .testOffer(offer) = await pro.loadPaywall() else {
            return XCTFail("Forced free access must use the configured paywall")
        }
        XCTAssertEqual(offer.price, "€6.99")
        await pro.purchase(offer)
        XCTAssertEqual(purchases, 1)
        XCTAssertFalse(pro.awaitingConfirmation)
        XCTAssertTrue(pro.canShowPaywall)
        await pro.restore()
        XCTAssertEqual(restores, 1)
        XCTAssertEqual(pro.notice, .restored)
        XCTAssertFalse(pro.isPro)
        pro.debugMode = .adapty
        XCTAssertTrue(pro.isPro)
        XCTAssertFalse(pro.canShowPaywall)
    }

    func testDebugModesFollowLatestProfileWhenOverrideEnds() async {
        var notify: (@MainActor (Bool) -> Void)?
        let pro = store(observe: { notify = $0 })
        await pro.observe()
        XCTAssertEqual(pro.debugMode, .adapty)
        XCTAssertFalse(pro.canShowPaywall)
        pro.debugMode = .pro
        XCTAssertTrue(pro.require(.rename))
        XCTAssertFalse(pro.canShowPaywall)
        let paywall = await pro.loadPaywall()
        XCTAssertNil(paywall)
        notify?(true)
        notify?(false)
        XCTAssertTrue(pro.isPro)
        pro.debugMode = .adapty
        XCTAssertFalse(pro.isPro)
        XCTAssertTrue(pro.canShowPaywall)
        pro.debugMode = .free
        notify?(true)
        XCTAssertFalse(pro.isPro)
        pro.debugMode = .adapty
        XCTAssertTrue(pro.isPro)
    }

    func testDebugModePersistsOnlyInItsOwnPreferences() throws {
        let suite = "DebugPro-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let first = store()
        first.loadDebugMode(from: preferences)
        first.debugMode = .pro
        let second = store()
        XCTAssertFalse(second.isPro)
        second.loadDebugMode(from: preferences)
        XCTAssertTrue(second.isPro)
        XCTAssertNil(second.access)
        second.debugMode = .adapty
        first.loadDebugMode(from: preferences)
        XCTAssertEqual(first.debugMode, .adapty)
        XCTAssertFalse(first.isPro)
    }

    func testLifetimeRequiresActiveAccessAndMatchingStoreEnvironment() throws {
        let id = "app.mustag.pro.lifetime"
        var level: [String: Any] = [
            "id": "pro", "is_active": true, "vendor_product_id": id, "store": "app_store",
            "activated_at": 1, "is_lifetime": true, "will_renew": false,
            "is_in_grace_period": false, "is_refund": false
        ]
        var purchase = level
        purchase["vendor_transaction_id"] = "1"
        purchase["vendor_original_transaction_id"] = "1"
        purchase["is_sandbox"] = true
        func hasAccess(_ levelID: String = "pro", environment: AppStore.Environment = .sandbox) throws -> Bool {
            let data = try JSONSerialization.data(withJSONObject: [
                "profile_id": "profile", "segment_hash": "test",
                "paid_access_levels": ["pro": level], "subscriptions": [id: purchase]
            ])
            return try JSONDecoder().decode(AdaptyProfile.self, from: data).hasLifetimeAccess(levelID, environment: environment)
        }
        XCTAssertTrue(try hasAccess())
        XCTAssertFalse(try hasAccess("other"))
        XCTAssertFalse(try hasAccess(environment: .production))
        XCTAssertFalse(try hasAccess(environment: .xcode))
        purchase["is_sandbox"] = false
        XCTAssertTrue(try hasAccess(environment: .production))
        XCTAssertFalse(try hasAccess())
        purchase["is_sandbox"] = true
        let invalidLevel: [String: Any] = [
            "is_active": false, "is_lifetime": false, "is_refund": true,
            "store": "adapty", "expires_at": 100, "vendor_product_id": "other"
        ]
        for (key, value) in invalidLevel {
            let previous = level.updateValue(value, forKey: key)
            XCTAssertFalse(try hasAccess(), key)
            level[key] = previous
        }
        let invalidPurchase: [String: Any] = [
            "is_sandbox": false, "is_refund": true, "is_active": false, "is_lifetime": false,
            "store": "adapty", "vendor_product_id": "other"
        ]
        for (key, value) in invalidPurchase {
            let previous = purchase.updateValue(value, forKey: key)
            XCTAssertFalse(try hasAccess(), key)
            purchase[key] = previous
        }
    }

    func testPreparationIsSilentAndConsumedOnlyOnce() async {
        var count = 0
        let model = store(paywall: { _ in
            count += 1
            return .fixture {}
        })
        await model.refresh()
        model.preparePaywall()
        model.preparePaywall()
        XCTAssertNil(model.action)
        XCTAssertNil(model.notice)
        let first = await model.loadPaywall()
        XCTAssertNotNil(first)
        XCTAssertEqual(count, 1)
        let second = await model.loadPaywall()
        XCTAssertNotNil(second)
        XCTAssertEqual(count, 2)
    }

    func testFeatureEntryDoesNotConsumeSettingsFlow() async {
        var entries: [ProFeature?] = []
        let model = store(paywall: { feature in
            entries.append(feature)
            return .fixture {}
        })
        await model.refresh()
        model.preparePaywall()
        for feature in [ProFeature.batchEdit, .batchSave, .batchShare, .rename, .restore] {
            _ = await model.loadPaywall(for: feature)
        }
        _ = await model.loadPaywall()
        XCTAssertEqual(entries.compactMap { $0 }, [.batchEdit, .batchSave, .batchShare, .rename, .restore])
        XCTAssertEqual(entries.filter { $0 == nil }.count, 1)
    }

    func testFailedPreparationDoesNotPoisonTheNextOpen() async {
        let started = expectation(description: "Background load")
        var count = 0
        let model = store(paywall: { _ in
            count += 1
            if count == 1 {
                started.fulfill()
                throw Failure.offline
            }
            return .fixture {}
        })
        await model.refresh()
        model.preparePaywall()
        await fulfillment(of: [started], timeout: 2)
        XCTAssertNil(model.notice)
        let result = await model.loadPaywall()
        XCTAssertNotNil(result)
        XCTAssertEqual(count, 2)
    }

    func testAccessChangeDiscardsThePreparedSession() async {
        var hasAccess = false
        var count = 0
        let started = expectation(description: "Prepared for the first visit")
        let model = store(read: { hasAccess }, paywall: { _ in
            count += 1
            if count == 1 { started.fulfill() }
            return .fixture {}
        })
        await model.refresh()
        model.preparePaywall()
        await fulfillment(of: [started], timeout: 2)
        hasAccess = true
        await model.refresh()
        model.preparePaywall()
        let active = await model.loadPaywall()
        XCTAssertNil(active)
        hasAccess = false
        await model.refresh()
        let second = await model.loadPaywall()
        XCTAssertNotNil(second)
        XCTAssertEqual(count, 2)
    }

    func testOnlyOnePaywallLoadAndNoRepurchase() async {
        var count = 0
        let model = store(paywall: { _ in
            count += 1
            await Task.yield()
            return .fixture {}
        })
        async let first = model.loadPaywall()
        async let second = model.loadPaywall()
        _ = await (first, second)
        XCTAssertTrue(model.canShowPaywall)
        model.purchaseStarted()
        model.purchaseFinished(.completed(hasAccess: true))
        _ = await model.loadPaywall()
        XCTAssertTrue(model.isPro)
        XCTAssertFalse(model.canShowPaywall)
        XCTAssertEqual(count, 1)
    }

    func testCancellationFailurePendingAndMissingEntitlement() async {
        let model = store()
        _ = await model.loadPaywall()
        model.purchaseStarted()
        model.purchaseFinished(.cancelled)
        XCTAssertNil(model.notice)
        XCTAssertTrue(model.canShowPaywall)
        model.purchaseStarted()
        model.purchaseFinished(.failed)
        XCTAssertEqual(model.notice, .purchaseFailed)
        XCTAssertTrue(model.canShowPaywall)
        model.purchaseStarted()
        model.purchaseFinished(.pending)
        XCTAssertEqual(model.notice, .pending)
        XCTAssertFalse(model.canShowPaywall)
        await model.restore()
        XCTAssertFalse(model.canShowPaywall)
        let missing = store()
        _ = await missing.loadPaywall()
        missing.purchaseStarted()
        missing.purchaseFinished(.completed(hasAccess: false))
        XCTAssertFalse(missing.isPro)
        XCTAssertFalse(missing.canShowPaywall)
        XCTAssertEqual(missing.notice, .unconfirmed)
    }

    func testDeferredPurchaseUpdatesFromStreamAndCanBeRevoked() async {
        var notify: (@MainActor (Bool) -> Void)?
        let model = store(observe: { notify = $0 }, restore: { throw Failure.offline })
        await model.observe()
        _ = await model.loadPaywall()
        model.purchaseStarted()
        model.purchaseFinished(.pending)
        await model.restore()
        XCTAssertFalse(model.canShowPaywall)
        notify?(true)
        XCTAssertTrue(model.isPro)
        XCTAssertNil(model.notice)
        notify?(false)
        XCTAssertFalse(model.isPro)
        XCTAssertTrue(model.canShowPaywall)
    }

    func testRestoreWorksWithoutPaywallAndRejectsStaleRefresh() async {
        var whileReading: (() async -> Void)?
        let model = store(read: {
            await whileReading?()
            return false
        }, paywall: { _ in throw Failure.offline }, restore: { true })
        _ = await model.loadPaywall()
        XCTAssertEqual(model.notice, .unavailable)
        whileReading = { await model.restore() }
        await model.refresh()
        XCTAssertEqual(model.notice, .restored)
        XCTAssertTrue(model.isPro)
        whileReading = nil
        await model.refresh()
        XCTAssertFalse(model.isPro)
        XCTAssertNil(model.notice)
    }

    func testPlacementErrorKeepsRestoreAvailable() async {
        let model = store(paywall: { _ in throw ProPaywallError.missingPlacement("settings") }, restore: { true })
        _ = await model.loadPaywall()
        XCTAssertEqual(model.notice, .configuration(.missingPlacement("settings")))
        XCTAssertNil(model.action)
        await model.restore()
        XCTAssertTrue(model.isPro)
        XCTAssertEqual(model.notice, .restored)
    }

    func testProfileChangeDuringLoadSuppressesPaywall() async {
        var notify: (@MainActor (Bool) -> Void)?
        let model = store(observe: { notify = $0 }, paywall: { _ in
            notify?(true)
            return .fixture {}
        })
        await model.observe()
        let result = await model.loadPaywall()
        XCTAssertNil(result)
        XCTAssertTrue(model.isPro)
        XCTAssertNil(model.notice)
    }

    func testOfflineRefreshAndFailedRestoreDoNotEraseCachedPurchase() async {
        var offline = false
        let model = store(read: {
            if offline { throw Failure.offline }
            return true
        }, restore: { throw Failure.offline })
        await model.refresh()
        offline = true
        await model.refresh()
        await model.restore()
        XCTAssertTrue(model.isPro)
        XCTAssertEqual(model.notice, .restoreFailed)
    }

    func testUnknownStatusDoesNotLoadPaywallAndCanRetry() async {
        var calls = 0
        var offline = true
        let model = store(read: {
            if offline { throw Failure.offline }
            return false
        }, paywall: { _ in
            calls += 1
            return .fixture {}
        })
        _ = await model.loadPaywall()
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(model.notice, .unavailable)
        offline = false
        _ = await model.loadPaywall()
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(model.canShowPaywall)
        model.paywallFailed()
        XCTAssertEqual(model.notice, .unavailable)
        await model.restore()
        XCTAssertEqual(model.notice, .nothingToRestore)
    }
}
#endif
