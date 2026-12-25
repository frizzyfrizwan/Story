import XCTest
@testable import Folio

/// Every answer the App Store can give, played back by a scripted store.
@MainActor
final class StoreServiceTests: XCTestCase {
    private func service(
        _ scenario: ScriptedStoreBackend.Scenario, timeout: Duration = .seconds(5), defaults: UserDefaults? = nil
    ) -> (StoreService, ScriptedStoreBackend) {
        let backend = ScriptedStoreBackend(scenario)
        let store = StoreService(
            backend: backend, loadTimeout: timeout, receiptWaits: [.milliseconds(5), .milliseconds(5)],
            defaults: defaults ?? .fresh()
        )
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
        XCTAssertEqual(TrialPeriod(count: 1, unit: .week).text, "7 days")
        XCTAssertEqual(TrialPeriod(count: 3, unit: .day).text, "3 days")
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

    func testAWaitingRequestIsRememberedAndNeverAskedTwice() async {
        let defaults = UserDefaults.fresh()
        let (store, backend) = service(.pending, defaults: defaults)
        await store.start()
        _ = await store.purchase(.yearly)
        let again = await store.purchase(.lifetime)
        XCTAssertEqual(again, .pending)
        XCTAssertEqual(backend.purchaseRequests, [.yearly], "Tapping again sends nothing")

        // Folio is closed and opened again.
        let (reopened, reopenedBackend) = service(.pending, defaults: defaults)
        await reopened.start()
        XCTAssertTrue(reopened.hasPendingPurchase)
        XCTAssertFalse(reopened.isPro)
        await reopenedBackend.deliver(.yearly(renewsOrEnds: nil))
        XCTAssertTrue(reopened.isPro)
        XCTAssertFalse(reopened.hasPendingPurchase)
        let (third, _) = service(.both, defaults: defaults)
        XCTAssertFalse(third.hasPendingPurchase, "An approved request leaves nothing behind")
    }

    func testARequestThatWasTurnedDownCanBeMadeAgain() async throws {
        let defaults = UserDefaults.fresh()
        let (store, backend) = service(.pending, defaults: defaults)
        await store.start()
        _ = await store.purchase(.lifetime)
        store.forgetPendingPurchase()
        XCTAssertFalse(store.hasPendingPurchase)
        _ = await store.purchase(.lifetime)
        XCTAssertEqual(backend.purchaseRequests, [.lifetime, .lifetime])

        let old = StoreService.PendingPurchase(product: StoreService.ProductID.yearly.rawValue, since: .now.addingTimeInterval(-25 * 3600))
        defaults.set(try JSONEncoder().encode(old), forKey: "store.pendingPurchase")
        let (later, _) = service(.both, defaults: defaults)
        XCTAssertFalse(later.hasPendingPurchase, "After a day an unanswered request stops blocking the button")
    }

    func testTappingBuyManyTimesAsksOnce() async {
        let (store, backend) = service(.both)
        await store.start()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { _ = await store.purchase(.yearly) } }
        }
        XCTAssertEqual(backend.purchaseRequests, [.yearly])
        XCTAssertTrue(store.isPro)
        let owned = await store.purchase(.yearly)
        XCTAssertEqual(owned, .success)
        XCTAssertEqual(backend.purchaseRequests, [.yearly], "A plan someone already has is never bought again")
    }

    func testAReceiptThatArrivesLateStillUnlocks() async {
        let (store, _) = service(.lateReceipt)
        await store.start()
        let outcome = await store.purchase(.yearly)
        XCTAssertEqual(outcome, .success, "Someone who paid isn't told it failed because the list trailed behind")
        XCTAssertTrue(store.isPro)
    }

    /// Coming back from the payment sheet starts a check of its own. When that
    /// one began before the payment and ends after it, it must not win.
    func testAnOldCheckNeverReplacesANewerOne() async {
        let backend = OverlappingBackend()
        let store = StoreService(backend: backend, defaults: .fresh())
        await store.start()
        backend.holdsNextCheck = true
        let old = Task { await store.becameActive() }
        while !backend.isHolding { await Task.yield() }
        let outcome = await store.purchase(.lifetime)
        XCTAssertEqual(outcome, .success)
        XCTAssertTrue(store.isPro)
        backend.letGo()
        await old.value
        XCTAssertEqual(store.entitlement, .lifetime, "The check from before the payment said: nothing owned")
    }

    /// Whether the yearly plan renews is only known once it has loaded.
    func testACancelledYearlyPlanIsNotCalledStillOn() async {
        let backend = OverlappingBackend()
        backend.owned = .lifetime
        backend.renewsOnceLoaded = false
        let store = StoreService(backend: backend, defaults: .fresh())
        await store.start()
        XCTAssertEqual(store.entitlement, .lifetime)
        XCTAssertFalse(store.yearlyWillRenew)
    }

    func testLifetimeOnTopOfYearlySaysTheYearlyPlanIsStillOn() async {
        let (store, backend) = service(.pro)
        await store.start()
        XCTAssertTrue(store.yearlyWillRenew)
        let outcome = await store.purchase(.lifetime)
        XCTAssertEqual(outcome, .success)
        XCTAssertEqual(store.entitlement, .lifetime)
        XCTAssertTrue(store.yearlyWillRenew, "Lifetime never cancels the subscription, so Folio has to say so")
        XCTAssertEqual(backend.purchaseRequests, [.lifetime])
    }

    func testAUsedTrialIsNotPromisedAgainWhenPricesAreAskedForAgain() async {
        let (store, backend) = service(.both)
        await store.start()
        XCTAssertNotNil(store.plan(.yearly)?.trial)
        _ = await store.purchase(.yearly)
        await backend.deliver(.expired)
        await store.loadPlans()
        XCTAssertNil(store.plan(.yearly)?.trial)
        XCTAssertEqual(store.plans.count, 2)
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

/// A store whose checks can be held back, to let them overlap.
@MainActor
private final class OverlappingBackend: StoreBackend {
    var owned: ProEntitlement = .none
    var renewsOnceLoaded = true
    var holdsNextCheck = false
    var isHolding: Bool { held != nil }
    private var held: CheckedContinuation<Void, Never>?
    private var hasLoaded = false

    func letGo() {
        held?.resume()
        held = nil
    }

    func loadPlans() async throws -> [ProPlan] {
        hasLoaded = true
        return [ProPlan(id: .lifetime, displayPrice: "$29.99", trial: nil)]
    }

    func entitlement() async -> ProEntitlement {
        let answer = owned
        if holdsNextCheck {
            holdsNextCheck = false
            await withCheckedContinuation { held = $0 }
        }
        return answer
    }

    func yearlyWillRenew() async -> Bool { hasLoaded ? renewsOnceLoaded : true }

    func purchase(_ id: StoreService.ProductID) async -> PurchaseOutcome {
        owned = .lifetime
        return .success
    }

    func syncPurchases() async throws {}
    func observeChanges(_ onChange: @escaping @MainActor () async -> Void) {}
}
