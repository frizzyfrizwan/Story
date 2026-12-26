import Foundation

/// Folio Pro: what is on sale, what this person owns, and the buying itself.
@MainActor @Observable
final class StoreService {
    enum ProductID: String, CaseIterable, Sendable {
        case yearly = "com.faisalrizwan.folio.pro.yearly"
        case lifetime = "com.faisalrizwan.folio.pro.lifetime"
    }

    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        /// The App Store answered, but is selling nothing.
        case empty
        case failed(StoreProblem)
    }

    private(set) var plans: [ProPlan] = []
    private(set) var loadState: LoadState = .idle
    private(set) var entitlement: ProEntitlement = .none
    private(set) var isPurchasing = false
    private(set) var isRestoring = false
    /// The yearly plan is still set to renew. Someone who then buys Lifetime
    /// has to cancel it themselves, and Folio says so.
    private(set) var yearlyWillRenew = false
    private var pending: PendingPurchase? {
        didSet { savePending() }
    }

    /// A purchase waiting for someone else, such as a parent with Ask to Buy.
    /// It is kept across launches, so nobody asks or pays twice.
    struct PendingPurchase: Codable, Equatable {
        let product: String
        let since: Date
        /// The App Store never says that a request was turned down, so an old
        /// one stops blocking the button.
        static let lifetime: TimeInterval = 24 * 3600
    }

    var hasPendingPurchase: Bool {
        pending.map { Date.now.timeIntervalSince($0.since) < PendingPurchase.lifetime } ?? false
    }

    private let backend: StoreBackend
    private let loadTimeout: Duration
    private let receiptWaits: [Duration]
    private let defaults: UserDefaults
    private static let pendingKey = "store.pendingPurchase"
    private var hasStarted = false
    /// Checks of what is owned can overlap. They are numbered as they start.
    private var checksStarted = 0
    private var checkShown = 0

    init(
        backend: StoreBackend? = nil,
        loadTimeout: Duration = .seconds(12),
        receiptWaits: [Duration] = [.milliseconds(400), .seconds(1), .seconds(2)],
        defaults: UserDefaults? = nil
    ) {
        self.backend = backend ?? Self.defaultBackend()
        self.loadTimeout = loadTimeout
        self.receiptWaits = receiptWaits
        self.defaults = defaults ?? Self.defaultDefaults()
        pending = self.defaults.data(forKey: Self.pendingKey).flatMap { try? JSONDecoder().decode(PendingPurchase.self, from: $0) }
    }

    private static func defaultDefaults() -> UserDefaults {
        #if DEBUG
        // A scripted store keeps its own notes, away from the real one's.
        if let scenario = ScriptedStoreBackend.requested, let own = UserDefaults(suiteName: "store.scripted.\(scenario.rawValue)") { return own }
        #endif
        return .standard
    }

    private func savePending() {
        if let pending, let data = try? JSONEncoder().encode(pending) {
            defaults.set(data, forKey: Self.pendingKey)
        } else {
            defaults.removeObject(forKey: Self.pendingKey)
        }
    }

    /// The person says the request was turned down, or wants to start over.
    func forgetPendingPurchase() { pending = nil }

    private static func defaultBackend() -> StoreBackend {
        #if DEBUG
        if let scenario = ScriptedStoreBackend.requested { return ScriptedStoreBackend(scenario) }
        #endif
        return LiveStoreBackend()
    }

    var isPro: Bool {
        #if DEBUG
        if debugUnlock { return true }
        #endif
        return entitlement.isActive
    }

    #if DEBUG
    /// Lets you exercise Pro features in Debug builds without a purchase.
    /// Scripted stores ignore it, so their tests see the real gates.
    var debugUnlock: Bool = UserDefaults.standard.bool(forKey: "debug.proUnlocked") && ScriptedStoreBackend.requested == nil {
        didSet { UserDefaults.standard.set(debugUnlock, forKey: "debug.proUnlocked") }
    }
    #endif

    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        backend.observeChanges { [weak self] in await self?.refreshEntitlements() }
        await refreshEntitlements()
        await loadPlans()
        // Whether the yearly plan renews can only be read once it has loaded.
        if entitlement.isActive { await refreshEntitlements() }
    }

    /// Entitlements can change while Folio is in the background: a renewal,
    /// a refund, an approved request. Plans that never loaded get another go.
    func becameActive() async {
        guard hasStarted else { return }
        await refreshEntitlements()
        if plans.isEmpty { await loadPlans() }
    }

    func refreshEntitlements() async {
        checksStarted += 1
        let check = checksStarted
        let found = await backend.entitlement()
        // A check from before a purchase can finish after the one that saw
        // it. An old answer never replaces a newer one.
        guard check > checkShown else { return }
        checkShown = check
        entitlement = found
        if let pending, let id = ProductID(rawValue: pending.product), owns(id) { self.pending = nil }
        let renews = found.isActive ? await backend.yearlyWillRenew() : false
        if check == checkShown { yearlyWillRenew = renews }
    }

    /// Lifetime also covers what the yearly plan gives.
    private func owns(_ id: ProductID) -> Bool {
        id == .lifetime ? entitlement == .lifetime : entitlement.isActive
    }

    // MARK: Plans

    func plan(_ id: ProductID) -> ProPlan? {
        plans.first { $0.id == id }
    }

    func loadPlans() async {
        guard loadState != .loading else { return }
        loadState = .loading
        switch await firstAnswer() {
        case .success(let loaded):
            plans = loaded
            loadState = loaded.isEmpty ? .empty : .loaded
        case .failure(let problem):
            // Plans loaded earlier are still good enough to show.
            loadState = plans.isEmpty ? .failed(problem) : .loaded
        }
    }

    /// The App Store's answer, or a timeout, whichever comes first.
    private func firstAnswer() async -> Result<[ProPlan], StoreProblem> {
        let backend = backend
        let limit = loadTimeout
        return await withCheckedContinuation { continuation in
            let answer = SingleAnswer(continuation)
            let request = Task { @MainActor in
                do {
                    answer.give(.success(try await backend.loadPlans()))
                } catch {
                    answer.give(.failure((error as? StoreProblem) ?? .other(error.localizedDescription)))
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                answer.give(.failure(.timedOut))
                request.cancel()
            }
        }
    }

    // MARK: Buying

    func purchase(_ id: ProductID) async -> PurchaseOutcome {
        guard !isPurchasing else { return .cancelled }
        // One request at a time: asking again could end in paying twice.
        guard !hasPendingPurchase else { return .pending }
        guard plan(id) != nil else { return .failed(.notForSale) }
        // Already theirs, perhaps bought in another window a moment ago.
        guard !owns(id) else { return .success }
        isPurchasing = true
        defer { isPurchasing = false }
        let outcome = await backend.purchase(id)
        switch outcome {
        case .success:
            await refreshEntitlements()
            // The list of what this account owns can trail the payment by a
            // moment. Look again before telling someone who paid that it
            // isn't confirmed.
            for wait in receiptWaits where !owns(id) {
                try? await Task.sleep(for: wait)
                await refreshEntitlements()
            }
            // Paid, but this device can't confirm it yet. Never say "done".
            if !owns(id) { return .unverified }
        case .pending:
            pending = PendingPurchase(product: id.rawValue, since: .now)
        case .cancelled, .unverified, .failed:
            break
        }
        return outcome
    }

    func restore() async -> RestoreOutcome {
        guard !isRestoring else { return .cancelled }
        isRestoring = true
        defer { isRestoring = false }
        do {
            try await backend.syncPurchases()
        } catch is CancellationError {
            await refreshEntitlements()
            return entitlement.isActive ? .restored : .cancelled
        } catch {
            await refreshEntitlements()
            if entitlement.isActive { return .restored }
            return .failed((error as? StoreProblem) ?? .other(error.localizedDescription))
        }
        await refreshEntitlements()
        return entitlement.isActive ? .restored : .nothingFound
    }
}

@MainActor
private final class SingleAnswer {
    private var continuation: CheckedContinuation<Result<[ProPlan], StoreProblem>, Never>?

    init(_ continuation: CheckedContinuation<Result<[ProPlan], StoreProblem>, Never>) {
        self.continuation = continuation
    }

    func give(_ result: Result<[ProPlan], StoreProblem>) {
        continuation?.resume(returning: result)
        continuation = nil
    }
}
