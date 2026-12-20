import SwiftUI

/// The Folio Pro paywall: what the feature does, what it costs, and a way to
/// carry on without paying. The price and the button are always on screen.
struct PaywallView: View {
    var feature: ProFeature?

    @Environment(StoreService.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var chosen: StoreService.ProductID?
    @State private var notice: Notice?

    private struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// The plan the button buys. Only ever a plan that is really on sale.
    private var selectedPlan: ProPlan? {
        if let chosen, let plan = store.plan(chosen) { return plan }
        return store.plan(.yearly) ?? store.plans.first
    }

    private var otherFeatures: [ProFeature] {
        ProFeature.allCases.filter { $0 != feature }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header
                    plans
                    if store.hasPendingPurchase { pendingNote }
                    includedList
                    legal
                }
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .background(FolioTheme.canvas)
            .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Restore purchases") { Task { await restore() } }
                        .font(.footnote)
                        .disabled(store.isRestoring)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .task {
                if store.plans.isEmpty { await store.loadPlans() }
            }
            .onChange(of: store.isPro) { _, isPro in
                if isPro { dismiss() }
            }
            .alert(item: $notice) { notice in
                Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .cancel(Text("OK")))
            }
        }
        .accessibilityIdentifier("paywall")
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 8) {
            Image(systemName: feature?.symbol ?? "sparkles.rectangle.stack.fill")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(FolioTheme.proInk)
                .frame(width: 60, height: 60)
                .background(FolioTheme.pro.opacity(0.16), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityHidden(true)
            Text(feature?.title ?? String(localized: "Folio Pro"))
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(feature?.detail ?? String(localized: "Quick help with long forms, scans and private details."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 4)
    }

    // MARK: Plans

    @ViewBuilder
    private var plans: some View {
        switch store.loadState {
        case .idle, .loading:
            if store.plans.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Getting prices from the App Store…")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                planCards
            }
        case .loaded:
            planCards
        case .empty:
            unavailable(
                title: String(localized: "Folio Pro isn't on sale right now"),
                message: String(localized: "The App Store has no plans to offer at the moment. You haven't been charged, and everything free keeps working.")
            )
        case .failed(let problem):
            unavailable(title: String(localized: "Prices couldn't be loaded"), message: problem.message)
        }
    }

    private var planCards: some View {
        VStack(spacing: 10) {
            ForEach(store.plans) { plan in
                planRow(plan)
            }
        }
    }

    private func unavailable(title: String, message: String) -> some View {
        VStack(spacing: 10) {
            Label(title, systemImage: "wifi.exclamationmark")
                .labelStyle(.titleOnly)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("Try again") {
                Task { await store.loadPlans() }
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("paywallRetry")
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(16)
        .background(FolioTheme.paper, in: RoundedRectangle(cornerRadius: FolioTheme.cardRadius, style: .continuous))
    }

    private func planRow(_ plan: ProPlan) -> some View {
        let isSelected = selectedPlan?.id == plan.id
        return Button {
            Haptics.selection()
            chosen = plan.id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                planText(plan)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(FolioTheme.paper, in: RoundedRectangle(cornerRadius: FolioTheme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: FolioTheme.cardRadius, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("plan.\(plan.id == .yearly ? "yearly" : "lifetime")")
    }

    @ViewBuilder
    private func planText(_ plan: ProPlan) -> some View {
        let title = plan.id == .yearly ? String(localized: "Yearly") : String(localized: "Lifetime")
        let detail = plan.id == .yearly
            ? plan.trial.map { String(localized: "First \($0.text) free. Renews every year until you cancel.") }
                ?? String(localized: "Renews every year until you cancel.")
            : String(localized: "One payment. No subscription.")
        let price = plan.id == .yearly ? String(localized: "\(plan.displayPrice) a year") : plan.displayPrice
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.semibold))
                Text(price).font(.body.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.body.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(price).font(.body.weight(.semibold))
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var pendingNote: some View {
        Label("Your purchase is waiting for approval. Folio Pro turns on by itself once it's approved.", systemImage: "hourglass")
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(FolioTheme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: What's included

    private var includedList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(feature == nil ? "In Folio Pro" : "Also in Folio Pro")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(otherFeatures) { item in
                Label {
                    Text(item.title).font(.subheadline)
                } icon: {
                    Image(systemName: item.symbol)
                        .foregroundStyle(FolioTheme.proInk)
                        .frame(width: 24)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(FolioTheme.paper, in: RoundedRectangle(cornerRadius: FolioTheme.cardRadius, style: .continuous))
    }

    private var legal: some View {
        VStack(spacing: 10) {
            if store.plan(.yearly) != nil {
                Text("Payment is charged to your Apple Account. The yearly plan renews automatically unless you cancel at least 24 hours before the period ends. Manage or cancel in Settings › Apple Account › Subscriptions.")
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 16) {
                Link("Terms of Use", destination: FolioLinks.terms)
                Link("Privacy Policy", destination: FolioLinks.privacy)
            }
            .font(.caption.weight(.medium))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    // MARK: Buying

    private var actionBar: some View {
        VStack(spacing: 6) {
            if let plan = selectedPlan {
                Button {
                    Task { await purchase(plan) }
                } label: {
                    HStack(spacing: 8) {
                        if store.isPurchasing { ProgressView().tint(.white) }
                        Text(callToAction(plan)).fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(store.isPurchasing || store.isRestoring)
                .accessibilityIdentifier("paywallBuy")
                Text(terms(plan))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("Continue with free") { dismiss() }
                .font(.subheadline)
                .frame(minHeight: 36)
                .accessibilityIdentifier("paywallContinueFree")
        }
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .background(.bar)
    }

    private func callToAction(_ plan: ProPlan) -> String {
        if let trial = plan.trial { return String(localized: "Start \(trial.text) free") }
        return plan.id == .yearly
            ? String(localized: "Subscribe for \(plan.displayPrice) a year")
            : String(localized: "Buy once for \(plan.displayPrice)")
    }

    private func terms(_ plan: ProPlan) -> String {
        if let trial = plan.trial {
            return String(localized: "Free for \(trial.text), then \(plan.displayPrice) a year. Cancel any time.")
        }
        return plan.id == .yearly ? String(localized: "Cancel any time.") : String(localized: "One payment. No subscription.")
    }

    private func purchase(_ plan: ProPlan) async {
        switch await store.purchase(plan.id) {
        case .success:
            Haptics.success()
            dismiss()
        case .cancelled:
            break
        case .pending:
            notice = Notice(
                title: String(localized: "Waiting for approval"),
                message: String(localized: "Your request was sent. Folio Pro turns on by itself once it's approved, and you can keep using Folio until then.")
            )
        case .unverified:
            notice = Notice(
                title: String(localized: "Purchase not confirmed yet"),
                message: String(localized: "The App Store's receipt couldn't be checked on this device. Don't buy again. Tap Restore purchases in a minute.")
            )
        case .failed(let problem):
            notice = Notice(title: String(localized: "Purchase didn't go through"), message: problem.message)
        }
    }

    private func restore() async {
        switch await store.restore() {
        case .restored:
            Haptics.success()
            dismiss()
        case .cancelled:
            break
        case .nothingFound:
            notice = Notice(title: String(localized: "Nothing to restore"), message: RestoreOutcome.nothingFoundMessage(store.entitlement))
        case .failed(let problem):
            notice = Notice(title: String(localized: "Couldn't restore"), message: problem.message)
        }
    }
}

extension RestoreOutcome {
    static func nothingFoundMessage(_ entitlement: ProEntitlement) -> String {
        switch entitlement {
        case .expired:
            return String(localized: "Your Folio Pro subscription has ended. You can start it again any time.")
        case .refunded:
            return String(localized: "Your Folio Pro purchase was refunded, so it's no longer active.")
        case .none, .yearly, .lifetime:
            return String(localized: "This Apple Account has no Folio Pro purchase. Check that you're signed in to the account you bought it with.")
        }
    }
}
