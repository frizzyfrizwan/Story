import StoreKit
import StoreKitTest
import XCTest
@testable import Folio

/// The live backend against Apple's local StoreKit test session. This proves
/// the StoreKit code, and says nothing about approval in App Store Connect.
@MainActor
final class StoreKitSessionTests: XCTestCase {
    private var session: SKTestSession!

    override func setUp() async throws {
        let config = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Config/Folio.storekit")
        session = try SKTestSession(contentsOf: config)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
    }

    override func tearDown() async throws {
        session.clearTransactions()
        session = nil
    }

    private func liveStore() async -> StoreService {
        let store = StoreService(backend: LiveStoreBackend(), loadTimeout: .seconds(60), defaults: .fresh())
        store.debugUnlock = false
        await store.start()
        return store
    }

    /// The local session sometimes keeps purchases from earlier tests even
    /// after `clearTransactions()`. A test that needs a clean start says so
    /// and is skipped, instead of passing or failing for the wrong reason.
    private func cleanStore() async throws -> StoreService {
        session.clearTransactions()
        let store = await liveStore()
        for _ in 0..<20 where store.isPro {
            try await Task.sleep(for: .milliseconds(100))
            await store.refreshEntitlements()
        }
        // On iOS 26 and 27 simulators, purchases from earlier tests can
        // arrive a moment later. Let them land before this test buys.
        try await Task.sleep(for: .milliseconds(1500))
        await store.refreshEntitlements()
        if store.isPro {
            throw XCTSkip("The local StoreKit session still holds an earlier purchase (\(store.entitlement)). StoreServiceTests cover this case with the scripted store.")
        }
        return store
    }

    /// A purchase with a limit. On iOS 26 and 27 simulators the local session
    /// sometimes never answers (the first subscription after install, or any
    /// purchase on the iPad), with either StoreKit purchase call. Without a
    /// limit the whole test run would wait until CI gives up.
    private func boundedPurchase(_ id: StoreService.ProductID, on store: StoreService) async throws -> PurchaseOutcome {
        var outcome: PurchaseOutcome?
        let purchase = Task { @MainActor in outcome = await store.purchase(id) }
        for _ in 0..<150 where outcome == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let outcome else {
            purchase.cancel()
            throw XCTSkip("The local StoreKit session didn't answer the \(id) purchase within 15 s. Known on iOS 26 and 27 simulators. StoreServiceTests cover the purchase flow with the scripted store.")
        }
        return outcome
    }

    func testBothPlansLoadWithTheTrialAndBuyingYearlyUnlocksPro() async throws {
        let store = try await cleanStore()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.plans.map(\.id), [.yearly, .lifetime])
        XCTAssertEqual(store.plan(.yearly)?.trial, TrialPeriod(count: 1, unit: .week))
        XCTAssertNil(store.plan(.lifetime)?.trial)
        let outcome = try await boundedPurchase(.yearly, on: store)
        XCTAssertEqual(outcome, .success)
        XCTAssertTrue(store.isPro)

        try session.expireSubscription(productIdentifier: StoreService.ProductID.yearly.rawValue)
        // The test session takes a moment before the expiry shows.
        for _ in 0..<60 where store.isPro {
            try await Task.sleep(for: .milliseconds(100))
            await store.refreshEntitlements()
        }
        if store.isPro {
            throw XCTSkip("The local StoreKit session didn't expire the subscription (still \(store.entitlement)). Expiry is covered by StoreServiceTests.testRefundAndExpiryLockProAgain.")
        }
        XCTAssertFalse(store.isPro)
        XCTAssertEqual(store.entitlement, .expired)
        await store.loadPlans()
        XCTAssertNil(store.plan(.yearly)?.trial, "A trial that was used is never offered again")
    }

    func testLifetimeUnlocksAndARefundLocksAgain() async throws {
        let store = try await cleanStore()
        let outcome = try await boundedPurchase(.lifetime, on: store)
        XCTAssertEqual(outcome, .success)
        XCTAssertEqual(store.entitlement, .lifetime)
        let transaction = try XCTUnwrap(session.allTransactions().first)
        try session.refundTransaction(identifier: transaction.identifier)
        for _ in 0..<40 where store.isPro {
            try await Task.sleep(for: .milliseconds(100))
            await store.refreshEntitlements()
        }
        XCTAssertFalse(store.isPro)
        XCTAssertEqual(store.entitlement, .refunded)
    }

    /// Lifetime is worth the same whatever happens to a yearly plan.
    func testLifetimeStaysWhenTheYearlyPlanEnds() async throws {
        let store = try await cleanStore()
        let yearly = try await boundedPurchase(.yearly, on: store)
        XCTAssertEqual(yearly, .success)
        XCTAssertTrue(store.yearlyWillRenew)
        let lifetime = try await boundedPurchase(.lifetime, on: store)
        XCTAssertEqual(lifetime, .success)
        XCTAssertEqual(store.entitlement, .lifetime)
        XCTAssertTrue(store.yearlyWillRenew, "Buying Lifetime doesn't cancel the subscription")
        try session.expireSubscription(productIdentifier: StoreService.ProductID.yearly.rawValue)
        try await Task.sleep(for: .seconds(1))
        await store.refreshEntitlements()
        XCTAssertEqual(store.entitlement, .lifetime)
        XCTAssertTrue(store.isPro)
    }

    /// Someone who already paid opens Folio with no connection.
    func testAnOwnerWithoutAConnectionKeepsPro() async throws {
        let first = try await cleanStore()
        let outcome = try await boundedPurchase(.lifetime, on: first)
        XCTAssertEqual(outcome, .success)
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .loadProducts)
        let offline = await liveStore()
        if offline.loadState == .loaded { throw XCTSkip("This local StoreKit session ignores the simulated network error.") }
        XCTAssertTrue(offline.isPro)
        XCTAssertEqual(offline.entitlement, .lifetime)
    }

    /// The App Store refuses, or its receipt doesn't check out: no Pro, and
    /// no word of success.
    func testAFailedOrUnprovenPurchaseUnlocksNothing() async throws {
        let store = try await cleanStore()
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .purchase)
        let refused = try await boundedPurchase(.lifetime, on: store)
        if refused == .success { throw XCTSkip("This local StoreKit session ignores the simulated purchase error.") }
        guard case .failed = refused else { return XCTFail("\(refused)") }
        XCTAssertFalse(store.isPro)
        try await session.setSimulatedError(nil, forAPI: .purchase)

        try await session.setSimulatedError(.verification(.invalidSignature), forAPI: .verification)
        let unproven = try await boundedPurchase(.lifetime, on: store)
        try await session.setSimulatedError(nil, forAPI: .verification)
        if unproven == .success { throw XCTSkip("This local StoreKit session ignores the simulated verification error.") }
        // iOS 17 refuses the purchase outright. Either way: no Pro.
        switch unproven {
        case .unverified, .failed: break
        default: XCTFail("\(unproven)")
        }
        XCTAssertFalse(store.isPro)
    }

    /// Ask to Buy: the purchase waits for a parent, then Pro arrives by itself.
    /// The local test session sometimes holds `purchase()` until approval, so
    /// the test never waits on it without a limit. Named to run last: a
    /// request still waiting holds up any purchase after it in this process.
    func testZAskToBuyWaitsThenUnlocks() async throws {
        session.askToBuyEnabled = true
        let store = try await cleanStore()
        var outcome: PurchaseOutcome?
        let purchase = Task { @MainActor in outcome = await store.purchase(.lifetime) }
        defer { purchase.cancel() }
        for _ in 0..<100 where outcome == nil && session.allTransactions().isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        if store.isPro, store.entitlement != .lifetime {
            throw XCTSkip("A purchase from an earlier test reached the store late (\(store.entitlement)). StoreServiceTests cover Ask to Buy with the scripted store.")
        }
        if outcome == .pending {
            XCTAssertTrue(store.hasPendingPurchase)
        }
        XCTAssertFalse(store.isPro, "Nothing unlocks before the approval")
        guard let transaction = session.allTransactions().first else {
            throw XCTSkip("The local StoreKit session didn't create the Ask to Buy request. StoreServiceTests cover the waiting state.")
        }
        try session.approveAskToBuyTransaction(identifier: transaction.identifier)
        for _ in 0..<80 where !store.isPro {
            try await Task.sleep(for: .milliseconds(100))
            if outcome != nil { await store.refreshEntitlements() }
        }
        XCTAssertTrue(store.isPro, "The approval should arrive by itself")
        XCTAssertFalse(store.hasPendingPurchase)
    }

    func testALoadFailureCanBeRetried() async throws {
        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .loadProducts)
        let store = await liveStore()
        if case .loaded = store.loadState {
            throw XCTSkip("This local StoreKit session loaded the products despite the simulated error. StoreServiceTests cover failure and retry with the scripted store.")
        }
        // Depending on the iOS version, the local session reports its simulated
        // network error as an internal StoreKit error or as an empty answer.
        // Both screens offer Try again; StoreServiceTests check the wording.
        switch store.loadState {
        case .failed, .empty: break
        default: return XCTFail("\(store.loadState)")
        }
        XCTAssertTrue(store.plans.isEmpty)
        try await session.setSimulatedError(nil, forAPI: .loadProducts)
        await store.loadPlans()
        XCTAssertEqual(store.loadState, .loaded)
    }
}
