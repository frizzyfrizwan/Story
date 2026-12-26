#if DEBUG
import Foundation

/// A pretend App Store for tests and screenshots, chosen with the launch
/// argument `-store-scenario <name>`. It is compiled out of release builds.
@MainActor
final class ScriptedStoreBackend: StoreBackend {
    enum Scenario: String, CaseIterable {
        /// The App Store answers with no plans, as when none is approved.
        case none
        case yearly, lifetime, both
        /// Both plans, for someone who already used the trial.
        case noTrial
        case offline
        /// Never answers.
        case slow
        case pending, cancel, fail, unverified
        /// Nothing the first time, both plans after Try again.
        case recovers
        /// Already subscribed.
        case pro
        case expired, refunded
        /// Restore finds a lifetime purchase.
        case restorable
        /// Paid, but the list of what's owned catches up two looks later.
        case lateReceipt
    }

    static var requested: Scenario? {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "-store-scenario"), index + 1 < arguments.count {
            return Scenario(rawValue: arguments[index + 1])
        }
        return nil
    }

    let scenario: Scenario
    private(set) var loadCount = 0
    private(set) var purchaseRequests: [StoreService.ProductID] = []
    private var owned: ProEntitlement
    private var renews = false
    private var usedTrial = false
    private var looksUntilOwned = 0
    private var onChange: (@MainActor () async -> Void)?

    init(_ scenario: Scenario) {
        self.scenario = scenario
        switch scenario {
        case .pro:
            owned = .yearly(renewsOrEnds: Date.now.addingTimeInterval(86_400 * 200))
            renews = true
        case .expired: owned = .expired
        case .refunded: owned = .refunded
        default: owned = .none
        }
    }

    private static let yearly = ProPlan(id: .yearly, displayPrice: "$19.99", trial: TrialPeriod(count: 1, unit: .week))
    private static let yearlyNoTrial = ProPlan(id: .yearly, displayPrice: "$19.99", trial: nil)
    private static let lifetime = ProPlan(id: .lifetime, displayPrice: "$29.99", trial: nil)

    func loadPlans() async throws -> [ProPlan] {
        loadCount += 1
        if usedTrial { return [Self.yearlyNoTrial, Self.lifetime] }
        switch scenario {
        case .none: return []
        case .yearly: return [Self.yearly]
        case .lifetime: return [Self.lifetime]
        case .noTrial, .expired, .refunded: return [Self.yearlyNoTrial, Self.lifetime]
        case .offline: throw StoreProblem.offline
        case .slow:
            try await Task.sleep(for: .seconds(600))
            return []
        case .recovers: return loadCount == 1 ? [] : [Self.yearly, Self.lifetime]
        case .both, .pending, .cancel, .fail, .unverified, .pro, .restorable, .lateReceipt: return [Self.yearly, Self.lifetime]
        }
    }

    func entitlement() async -> ProEntitlement {
        guard looksUntilOwned > 0 else { return owned }
        looksUntilOwned -= 1
        return .none
    }

    func yearlyWillRenew() async -> Bool { renews }

    func purchase(_ id: StoreService.ProductID) async -> PurchaseOutcome {
        purchaseRequests.append(id)
        // Long enough for a second tap to land while this one is open.
        try? await Task.sleep(for: .milliseconds(30))
        switch scenario {
        case .pending: return .pending
        case .cancel: return .cancelled
        case .fail: return .failed(.other("The App Store refused this purchase (test)."))
        case .unverified: return .unverified
        default:
            owned = id == .lifetime ? .lifetime : .yearly(renewsOrEnds: Date.now.addingTimeInterval(86_400 * 365))
            // Buying Lifetime leaves a yearly plan running, as Apple does.
            if id == .yearly {
                renews = true
                usedTrial = true
            }
            if scenario == .lateReceipt { looksUntilOwned = 2 }
            return .success
        }
    }

    func syncPurchases() async throws {
        switch scenario {
        case .offline: throw StoreProblem.offline
        case .cancel: throw CancellationError()
        case .restorable: owned = .lifetime
        default: break
        }
    }

    func observeChanges(_ onChange: @escaping @MainActor () async -> Void) {
        self.onChange = onChange
    }

    /// A purchase that arrives, ends or is refunded outside the paywall.
    func deliver(_ entitlement: ProEntitlement) async {
        owned = entitlement
        if !entitlement.isActive { renews = false }
        await onChange?()
    }
}
#endif
