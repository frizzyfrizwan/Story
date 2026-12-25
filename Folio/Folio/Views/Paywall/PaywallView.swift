import SwiftUI

/// The Folio Pro paywall: the thing the person asked for, what it costs, and
/// a way to carry on without paying. The price and the button are always on
/// screen. Someone with the yearly plan sees Lifetime, and what it doesn't do.
struct PaywallView: View {
    var feature: ProFeature?
    /// What is waiting to be done, such as "9 answers are ready to add".
    var waiting: String?

    @Environment(StoreService.self) private var store
    @Environment(AppSettings.self) private var settings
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
        if isSubscriber { return store.plan(.lifetime) }
        if let chosen, let plan = store.plan(chosen) { return plan }
        return store.plan(.yearly) ?? store.plans.first
    }

    private var isSubscriber: Bool {
        if case .yearly = store.entitlement { return true }
        return false
    }

    private var otherFeatures: [ProFeature] {
        ProFeature.allCases.filter { $0 != feature }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header
                    if store.hasPendingPurchase { pendingNote }
                    plans
                    if isSubscriber { overlapNote } else { includedList }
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
            // Prices, the storefront and whether the trial is still there can
            // all change while Folio stays open, so ask again every time.
            // Plans that are already loaded stay on screen meanwhile.
            .task {
                await store.loadPlans()
                #if DEBUG
                TaskLog.note(store.plans.isEmpty ? .failed(.prices) : .plansShown(store.plans.count))
                #endif
            }
            // Never a rating request on top of a price.
            .onAppear {
                settings.reviewPromptDue = false
                #if DEBUG
                TaskLog.note(.askedForPro(feature?.rawValue ?? "settings"))
                #endif
            }
            .onChange(of: store.entitlement) { old, new in
                if new == .lifetime || (!old.isActive && new.isActive) { dismiss() }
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
            Text(headline)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(pitch)
                .font(.subheadline)
                .foregroundStyle(FolioTheme.quietInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let waiting, !isSubscriber {
                Label(waiting, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(FolioTheme.proInk)
                    .padding(.top, 2)
            }
        }
        .padding(.top, 4)
    }

    private var headline: String {
        if isSubscriber { return String(localized: "Pay once instead") }
        return feature?.headline ?? String(localized: "Folio Pro")
    }

    private var pitch: String {
        if isSubscriber { return String(localized: "You already have Folio Pro through the yearly plan. Lifetime is a separate purchase with the same features.") }
        return feature?.pitch ?? String(localized: "Quick help with long forms, scans and private details.")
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
                        .foregroundStyle(FolioTheme.quietInk)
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
            if isSubscriber, store.plan(.lifetime) == nil {
                Text("Lifetime isn't on sale right now. Your yearly plan carries on as it is.")
                    .font(.subheadline)
                    .foregroundStyle(FolioTheme.quietInk)
                    .multilineTextAlignment(.center)
            }
            ForEach(isSubscriber ? store.plans.filter { $0.id == .lifetime } : store.plans) { plan in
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
                .foregroundStyle(FolioTheme.quietInk)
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
            ? plan.trial.map { String(localized: "\($0.text) free, then renews every year until you cancel.") }
                ?? String(localized: "Renews every year until you cancel.")
            : String(localized: "Pay once. No subscription.")
        let price = plan.id == .yearly ? String(localized: "\(plan.displayPrice) a year") : plan.displayPrice
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.semibold))
                Text(price).font(.body.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(FolioTheme.quietInk)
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
                    .foregroundStyle(FolioTheme.quietInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var pendingNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Your purchase is waiting for approval. Folio Pro turns on by itself once it's approved.", systemImage: "hourglass")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Button("It was turned down. Ask again") { store.forgetPendingPurchase() }
                .font(.footnote.weight(.semibold))
                .frame(minHeight: 32)
                .accessibilityIdentifier("paywallAskAgain")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(FolioTheme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var overlapNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Buying Lifetime doesn't cancel your yearly plan. Cancel it yourself, or you'll be charged for both.", systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Link("Manage subscription", destination: SupportConfig.manageSubscriptions)
                .font(.footnote.weight(.semibold))
                .frame(minHeight: 32)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(FolioTheme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("paywallOverlap")
    }

    // MARK: What's included

    private var includedList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(feature == nil ? "In Folio Pro" : "Also in Folio Pro")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(FolioTheme.quietInk)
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
            if store.plan(.yearly) != nil, !isSubscriber {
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
        .foregroundStyle(FolioTheme.quietInk)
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
                        Text(store.hasPendingPurchase ? String(localized: "Waiting for approval") : callToAction(plan))
                            .fontWeight(.semibold)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(store.isPurchasing || store.isRestoring || store.hasPendingPurchase)
                .accessibilityIdentifier("paywallBuy")
                Text(terms(plan))
                    .font(.caption)
                    .foregroundStyle(FolioTheme.quietInk)
                    .multilineTextAlignment(.center)
            }
            Button { dismiss() } label: {
                VStack(spacing: 1) {
                    Text(freeWay).font(.subheadline.weight(.medium))
                    if feature != nil, !isSubscriber {
                        Text("Your changes stay here.").font(.caption).foregroundStyle(FolioTheme.quietInk)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("paywallContinueFree")
        }
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .barSized()
        .background(.bar)
    }

    private var freeWay: String {
        if isSubscriber { return String(localized: "Keep the yearly plan") }
        return feature?.freeWay ?? String(localized: "Continue with free")
    }

    private func callToAction(_ plan: ProPlan) -> String {
        if let trial = plan.trial { return String(localized: "Start \(trial.text) free") }
        return plan.id == .yearly
            ? String(localized: "Subscribe for \(plan.displayPrice) a year")
            : String(localized: "Pay once · \(plan.displayPrice)")
    }

    private func terms(_ plan: ProPlan) -> String {
        if let trial = plan.trial {
            return String(localized: "Free for \(trial.text), then \(plan.displayPrice) a year. Cancel any time.")
        }
        if isSubscriber { return String(localized: "Your yearly plan stays on until you cancel it.") }
        return plan.id == .yearly
            ? String(localized: "Renews at \(plan.displayPrice) a year. Cancel any time.")
            : String(localized: "One charge. No subscription, no renewal.")
    }

    private func purchase(_ plan: ProPlan) async {
        let outcome = await store.purchase(plan.id)
        #if DEBUG
        TaskLog.note(.purchase(String(describing: outcome).components(separatedBy: "(")[0]))
        #endif
        switch outcome {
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
