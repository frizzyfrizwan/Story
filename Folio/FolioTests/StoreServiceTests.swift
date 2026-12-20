import XCTest
@testable import Folio

/// Every answer the App Store can give, played back by a scripted store.
@MainActor
final class StoreServiceTests: XCTestCase {
    private func service(_ scenario: ScriptedStoreBackend.Scenario, timeout: Duration = .seconds(5)) -> (StoreService, ScriptedStoreBackend) {
        let backend = ScriptedStoreBackend(scenario)
        let store = StoreService(backend: backend, loadTimeout: timeout)
        store.debugUnlock = false
        return (store, backend)
    }

    func testNoProductsIsShownAsUnavailableAndCannotBeBought() async {
        let (store, backend) = service(.none)
        await store.start()
        XCTAssertEqual(store.loadState, .empty, "An empty answer must not look like a loading problem or a plan")
        XCTAssertTrue(store.plans.isEmpty)
        let outcome = await store.purchase(.yearly)
        XCTAssertEqual(outcome, .failed(.notForSale))
        XCTAssertTrue(backend.purchaseRequests.isEmpty)
        XCTAssertFalse(store.isPro)
    }

    func testOnlyYearlyAndOnlyLifetimeAreEachBuyable() async {
        for (scenario, id) in [(ScriptedStoreBackend.Scenario.yearly, StoreService.ProductID.yearly), (.lifetime, .lifetime)] {
            let (store, backend) = service(scenario)
            await store.start()
            XCTAssertEqual(store.plans.map(\.id), [id])
            let outcome = await store.purchase(id)
            XCTAssertEqual(outcome, .success)
            XCTAssertEqual(backend.purchaseRequests, [id])
            XCTAssertTrue(store.isPro)
        }
    }

    func testAWeekTrialReadsTheSameWhicheverWayStoreKitPutsIt() {
        XCTAssertEqual(TrialPeriod(count: 7, unit: .day), TrialPeriod(count: 1, unit: .week))
        XCTAssertEqual(TrialPeriod(count: 7, unit: .day).text, TrialPeriod(count: 1, unit: .week).text)
        XCTAssertEqual(TrialPeriod(count: 14, unit: .day), TrialPeriod(count: 2, unit: .week))
        XCTAssertEqual(TrialPeriod(count: 3, unit: .day).unit, .day)
    }

    func testTrialIsOnlyOfferedToThoseWhoCanStartIt() async {
        let (eligible, _) = service(.both)
        await eligible.start()
        XCTAssertEqual(eligible.plan(.yearly)?.trial, TrialPeriod(count: 1, unit: .week))
        let (used, _) = service(.noTrial)
        await used.start()
        XCTAssertNotNil(used.plan(.yearly))
        XCTAssertNil(used.plan(.yearly)?.trial)
    }

    func testTryAgainRecoversFromAnEmptyAnswer() async {
        let (store, _) = service(.recovers)
        await store.start()
        XCTAssertEqual(store.loadState, .empty)
        await store.loadPlans()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.plans.count, 2)
    }

    func testComingBackToTheAppReloadsMissingPlans() async {
        let (store, backend) = service(.recovers)
        await store.start()
        await store.becameActive()
        XCTAssertEqual(backend.loadCount, 2)
        XCTAssertEqual(store.plans.count, 2)
        await store.becameActive()
        XCTAssertEqual(backend.loadCount, 2, "Plans that are already loaded aren't fetched again")
    }

    func testOfflineAndSlowStoresEndInAnErrorAndNotASpinner() async {
        let (offline, _) = service(.offline)
        await offline.start()
        XCTAssertEqual(offline.loadState, .failed(.offline))
        let (slow, _) = service(.slow, timeout: .milliseconds(80))
        await slow.start()
        XCTAssertEqual(slow.loadState, .failed(.timedOut))
    }

    func testPurchasesThatDoNotFinishNeverUnlockPro() async {
        let cases: [(ScriptedStoreBackend.Scenario, PurchaseOutcome)] = [
            (.cancel, .cancelled), (.pending, .pending), (.unverified, .unverified),
            (.fail, .failed(.other("The App Store refused this purchase (test)."))),
        ]
        for (scenario, expected) in cases {
            let (store, _) = service(scenario)
            await store.start()
            let outcome = await store.purchase(.yearly)
            XCTAssertEqual(outcome, expected)
            XCTAssertFalse(store.isPro, "\(scenario)")
            XCTAssertEqual(store.hasPendingPurchase, scenario == .pending)
            XCTAssertFalse(store.isPurchasing)
        }
    }

    func testApprovedRequestUnlocksLater() async {
        let (store, backend) = service(.pending)
        await store.start()
        _ = await store.purchase(.yearly)
        await backend.deliver(.yearly(renewsOrEnds: .now.addingTimeInterval(1000)))
        XCTAssertTrue(store.isPro)
        XCTAssertFalse(store.hasPendingPurchase)
    }

    func testRefundAndExpiryLockProAgain() async {
        for ending in [ProEntitlement.refunded, .expired] {
            let (store, backend) = service(.pro)
            await store.start()
            XCTAssertTrue(store.isPro)
            await backend.deliver(ending)
            XCTAssertFalse(store.isPro)
            XCTAssertEqual(store.entitlement, ending)
        }
    }

    func testRestoreTellsItsFourEndingsApart() async {
        let cases: [(ScriptedStoreBackend.Scenario, RestoreOutcome)] = [
            (.restorable, .restored), (.both, .nothingFound), (.cancel, .cancelled), (.offline, .failed(.offline)),
        ]
        for (scenario, expected) in cases {
            let (store, _) = service(scenario)
            await store.start()
            let outcome = await store.restore()
            XCTAssertEqual(outcome, expected, "\(scenario)")
            XCTAssertEqual(store.isPro, expected == .restored)
        }
    }

    func testBuyingReturnsToTheInterruptedTaskOnlyWhenProIsActive() async {
        let router = Router()
        let (bought, _) = service(.both)
        await bought.start()
        var resumed = 0
        XCTAssertFalse(router.requirePro(.fillForMe, store: bought) { resumed += 1 })
        XCTAssertTrue(router.showPaywall)
        XCTAssertEqual(router.paywallFeature, .fillForMe)
        _ = await bought.purchase(.yearly)
        XCTAssertEqual(resumed, 0, "Nothing runs while the paywall is still closing")
        router.paywallClosed(store: bought)
        XCTAssertEqual(resumed, 1)
        router.paywallClosed(store: bought)
        XCTAssertEqual(resumed, 1, "It runs once")

        let (declined, _) = service(.cancel)
        await declined.start()
        router.requirePro(.askFolio, store: declined) { resumed += 1 }
        router.paywallClosed(store: declined)
        XCTAssertEqual(resumed, 1)
    }
}
