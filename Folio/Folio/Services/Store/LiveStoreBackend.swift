import Foundation
import StoreKit
import UIKit

/// Talks to the real App Store through StoreKit 2.
@MainActor
final class LiveStoreBackend: StoreBackend {
    private var products: [StoreService.ProductID: Product] = [:]
    private var updatesTask: Task<Void, Never>?

    deinit { updatesTask?.cancel() }

    func loadPlans() async throws -> [ProPlan] {
        let loaded: [Product]
        do {
            loaded = try await Product.products(for: StoreService.ProductID.allCases.map(\.rawValue))
        } catch {
            throw Self.problem(for: error)
        }
        var plans: [ProPlan] = []
        for id in StoreService.ProductID.allCases {
            guard let product = loaded.first(where: { $0.id == id.rawValue }) else { continue }
            products[id] = product
            plans.append(ProPlan(id: id, displayPrice: product.displayPrice, trial: await Self.usableTrial(for: product)))
        }
        return plans
    }

    /// The trial, only if this Apple Account can still start it.
    private static func usableTrial(for product: Product) async -> TrialPeriod? {
        guard let subscription = product.subscription,
              let offer = subscription.introductoryOffer,
              offer.paymentMode == .freeTrial,
              await subscription.isEligibleForIntroOffer else { return nil }
        let unit: TrialPeriod.Unit
        switch offer.period.unit {
        case .day: unit = .day
        case .week: unit = .week
        case .month: unit = .month
        case .year: unit = .year
        @unknown default: return nil
        }
        return TrialPeriod(count: offer.period.value * offer.periodCount, unit: unit)
    }

    func entitlement() async -> ProEntitlement {
        var found: ProEntitlement = .none
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  let id = StoreService.ProductID(rawValue: transaction.productID),
                  transaction.revocationDate == nil else { continue }
            switch id {
            case .lifetime:
                return .lifetime
            case .yearly:
                found = .yearly(renewsOrEnds: transaction.expirationDate)
            }
        }
        if case .yearly = found, let lapsed = await lapsedSubscription() { found = lapsed }
        if found.isActive { return found }
        // Nothing active: say why, if there was something once.
        for id in StoreService.ProductID.allCases {
            guard case .verified(let transaction)? = await Transaction.latest(for: id.rawValue) else { continue }
            if transaction.revocationDate != nil { found = .refunded }
            else if let expiry = transaction.expirationDate, expiry < .now, found == .none { found = .expired }
        }
        return found
    }

    /// The subscription's own status has the final word. A billing grace
    /// period keeps Pro; expired, revoked or stuck in billing retry ends it.
    /// When the status can't be read, the entitlement list stands.
    private func lapsedSubscription() async -> ProEntitlement? {
        guard let subscription = products[.yearly]?.subscription,
              let statuses = try? await subscription.status, !statuses.isEmpty else { return nil }
        var lapsed: ProEntitlement?
        for status in statuses {
            switch status.state {
            case .subscribed, .inGracePeriod: return nil
            case .revoked: lapsed = .refunded
            case .expired, .inBillingRetryPeriod: if lapsed == nil { lapsed = .expired }
            default: return nil
            }
        }
        return lapsed
    }

    /// Read from the subscription itself. When that can't be read, a yearly
    /// plan in the list of what this account owns counts as still on.
    func yearlyWillRenew() async -> Bool {
        if let statuses = try? await products[.yearly]?.subscription?.status, !statuses.isEmpty {
            return statuses.contains { status in
                guard [.subscribed, .inGracePeriod].contains(status.state), case .verified(let renewal) = status.renewalInfo else { return false }
                return renewal.willAutoRenew
            }
        }
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == StoreService.ProductID.yearly.rawValue { return true }
        }
        return false
    }

    /// The window the person is looking at, or any of Folio's windows.
    static func purchaseScene() -> UIScene? {
        let scenes = UIApplication.shared.connectedScenes.filter { $0 is UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
            ?? scenes.first
    }

    func purchase(_ id: StoreService.ProductID) async -> PurchaseOutcome {
        guard let product = products[id] else { return .failed(.notForSale) }
        do {
            // StoreKit is told which window shows the confirmation. Without
            // it, iPadOS 26 can wait forever with no sheet on screen.
            let result = if let scene = Self.purchaseScene() {
                try await product.purchase(confirmIn: scene)
            } else {
                try await product.purchase()
            }
            switch result {
            case .success(.verified(let transaction)):
                await transaction.finish()
                return .success
            case .success(.unverified):
                return .unverified
            case .pending:
                return .pending
            case .userCancelled:
                return .cancelled
            @unknown default:
                return .failed(.other(String(localized: "The App Store gave an answer Folio doesn't understand. Check your purchase history before trying again.")))
            }
        } catch StoreKitError.userCancelled {
            return .cancelled
        } catch {
            return .failed(Self.problem(for: error))
        }
    }

    func syncPurchases() async throws {
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            throw CancellationError()
        } catch {
            throw Self.problem(for: error)
        }
    }

    func observeChanges(_ onChange: @escaping @MainActor () async -> Void) {
        guard updatesTask == nil else { return }
        updatesTask = Task.detached {
            for await result in Transaction.updates {
                if case .verified(let transaction) = result {
                    await transaction.finish()
                }
                await onChange()
            }
        }
    }

    static func problem(for error: Error) -> StoreProblem {
        if let problem = error as? StoreProblem { return problem }
        if let storeError = error as? StoreKitError {
            switch storeError {
            case .networkError: return .offline
            case .notAvailableInStorefront: return .notForSale
            default: return .other(storeError.localizedDescription)
            }
        }
        if let purchaseError = error as? Product.PurchaseError {
            switch purchaseError {
            case .productUnavailable: return .notForSale
            case .purchaseNotAllowed: return .notAllowed
            default: return .other(purchaseError.localizedDescription)
            }
        }
        if error is URLError { return .offline }
        return .other(error.localizedDescription)
    }
}
