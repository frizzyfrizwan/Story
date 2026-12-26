import Foundation

/// One way to buy Folio Pro, as the App Store describes it right now.
struct ProPlan: Identifiable, Equatable, Sendable {
    let id: StoreService.ProductID
    /// The localized price string Apple returned. Never hard-coded.
    let displayPrice: String
    /// The free trial this person can actually start. Nil when the plan has
    /// no trial or they have already used it.
    let trial: TrialPeriod?
}

struct TrialPeriod: Equatable, Sendable {
    enum Unit: Sendable { case day, week, month, year }
    let count: Int
    let unit: Unit

    /// StoreKit versions describe the same offer as "1 week" or "7 days", so
    /// weeks are counted in days and every device words it the same way.
    init(count: Int, unit: Unit) {
        if unit == .week {
            self.count = count * 7
            self.unit = .day
        } else {
            self.count = count
            self.unit = unit
        }
    }

    /// "7 days", "1 month".
    var text: String {
        switch unit {
        case .day: return count == 1 ? String(localized: "1 day") : String(localized: "\(count) days")
        case .week: return count == 1 ? String(localized: "1 week") : String(localized: "\(count) weeks")
        case .month: return count == 1 ? String(localized: "1 month") : String(localized: "\(count) months")
        case .year: return count == 1 ? String(localized: "1 year") : String(localized: "\(count) years")
        }
    }
}

/// What the App Store says this person owns.
enum ProEntitlement: Equatable, Sendable {
    case none
    case yearly(renewsOrEnds: Date?)
    case lifetime
    /// The subscription ended and wasn't renewed.
    case expired
    /// Apple refunded the purchase or took it back.
    case refunded

    var isActive: Bool {
        switch self {
        case .yearly, .lifetime: return true
        case .none, .expired, .refunded: return false
        }
    }
}

enum PurchaseOutcome: Equatable, Sendable {
    case success
    case cancelled
    /// Waiting for someone else, such as a parent with Ask to Buy.
    case pending
    /// The App Store's receipt could not be checked on this device.
    case unverified
    case failed(StoreProblem)
}

enum RestoreOutcome: Equatable, Sendable {
    case restored
    case nothingFound
    case cancelled
    case failed(StoreProblem)
}

enum StoreProblem: Error, Equatable, Sendable {
    case offline
    case timedOut
    /// The App Store answered, but is not selling this here right now.
    case notForSale
    /// Purchases are turned off on this device, usually by Screen Time.
    case notAllowed
    case other(String)

    var message: String {
        switch self {
        case .offline:
            return String(localized: "Folio couldn't reach the App Store. Check your connection, then try again.")
        case .timedOut:
            return String(localized: "The App Store is taking too long to answer. Try again in a moment.")
        case .notForSale:
            return String(localized: "The App Store isn't offering this plan right now. You haven't been charged.")
        case .notAllowed:
            return String(localized: "Purchases are turned off on this device. Check Screen Time in Settings.")
        case .other(let text):
            return text
        }
    }
}

/// The App Store as Folio sees it. The live version talks to StoreKit; debug
/// builds can swap in a scripted one so every answer can be tested.
@MainActor
protocol StoreBackend: AnyObject {
    /// The plans on sale. An empty list is a real answer and not an error.
    func loadPlans() async throws -> [ProPlan]
    func entitlement() async -> ProEntitlement
    /// Whether the yearly plan is on and set to charge again.
    func yearlyWillRenew() async -> Bool
    func purchase(_ id: StoreService.ProductID) async -> PurchaseOutcome
    /// Asks the App Store to send this account's purchases again.
    func syncPurchases() async throws
    /// Calls back whenever a purchase changes outside `purchase(_:)`.
    func observeChanges(_ onChange: @escaping @MainActor () async -> Void)
}
