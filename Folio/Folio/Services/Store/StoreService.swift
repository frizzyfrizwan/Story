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
    /// A purchase is waiting for approval, such as Ask to Buy.
    private(set) var hasPendingPurchase = false

    private let backend: StoreBackend
    private let loadTimeout: Duration
    private var hasStarted = false

    init(backend: StoreBackend? = nil, loadTimeout: Duration = .seconds(12)) {
        self.backend = backend ?? Self.defaultBackend()
        self.loadTimeout = loadTimeout
    }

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
    }

    /// Entitlements can change while Folio is in the background: a renewal,
    /// a refund, an approved request. Plans that never loaded get another go.
    func becameActive() async {
        guard hasStarted else { return }
        await refreshEntitlements()
        if plans.isEmpty { await loadPlans() }
    }

    func refreshEntitlements() async {
        entitlement = await backend.entitlement()
        if entitlement.isActive { hasPendingPurchase = false }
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
        guard plan(id) != nil else { return .failed(.notForSale) }
        isPurchasing = true
        defer { isPurchasing = false }
        let outcome = await backend.purchase(id)
        switch outcome {
        case .success:
            await refreshEntitlements()
            // Paid, but this device can't confirm it yet. Never say "done".
            if !entitlement.isActive { return .unverified }
        case .pending:
            hasPendingPurchase = true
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
