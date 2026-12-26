#if DEBUG
import Adapty
import XCTest
@testable import MusTag

@MainActor
final class ProStoreTests: XCTestCase {
    private enum Failure: Error { case offline }

    private func store(
        read: @escaping () async throws -> Bool = { false },
        observe: @escaping (@escaping @MainActor (Bool) -> Void) async -> Void = { _ in },
        paywall: @escaping () async throws -> ProPaywall = { .fixture {} },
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
    }

    func testLifetimeRequiresActiveAccessAndMatchingSandboxNonConsumable() throws {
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
        func hasAccess(_ levelID: String = "pro") throws -> Bool {
            let data = try JSONSerialization.data(withJSONObject: [
                "profile_id": "profile", "segment_hash": "test",
                "paid_access_levels": ["pro": level], "subscriptions": [id: purchase]
            ])
            return try JSONDecoder().decode(AdaptyProfile.self, from: data).hasLifetimeAccess(levelID)
        }
        XCTAssertTrue(try hasAccess())
        XCTAssertFalse(try hasAccess("other"))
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
        let model = store(paywall: {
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

    func testFailedPreparationDoesNotPoisonTheNextOpen() async {
        let started = expectation(description: "Background load")
        var count = 0
        let model = store(paywall: {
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
        let model = store(read: { hasAccess }, paywall: {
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
        let model = store(paywall: {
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
        }, paywall: { throw Failure.offline }, restore: { true })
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
        let model = store(paywall: { throw ProPaywallError.missingPlacement("settings") }, restore: { true })
        _ = await model.loadPaywall()
        XCTAssertEqual(model.notice, .configuration(.missingPlacement("settings")))
        XCTAssertNil(model.action)
        await model.restore()
        XCTAssertTrue(model.isPro)
        XCTAssertEqual(model.notice, .restored)
    }

    func testProfileChangeDuringLoadSuppressesPaywall() async {
        var notify: (@MainActor (Bool) -> Void)?
        let model = store(observe: { notify = $0 }, paywall: {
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
        }, paywall: {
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
