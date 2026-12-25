import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(StoreService.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var restoreMessage: String?
    @State private var showPaywall = false

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        @Bindable var settings = settings
        @Bindable var store = store

        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: store.isPro ? "checkmark.seal.fill" : "sparkles.rectangle.stack.fill")
                            .font(.title2)
                            .foregroundStyle(FolioTheme.pro)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.isPro ? "Folio Pro is active" : "Folio Pro")
                                .font(.body.weight(.semibold))
                            Text(store.isPro
                                 ? "Fill it for me, Ask Folio, OCR and Smart Redact are unlocked."
                                 : "Fill it for me, Ask Folio, Smart Redact and more.")
                                .font(.caption)
                                .foregroundStyle(FolioTheme.quietInk)
                        }
                    }
                    .padding(.vertical, 4)
                    if !store.isPro {
                        Button("See what's in Pro") {
                            showPaywall = true
                        }
                    }
                    Button {
                        Task {
                            switch await store.restore() {
                            case .restored: restoreMessage = String(localized: "Folio Pro is back on.")
                            case .nothingFound: restoreMessage = RestoreOutcome.nothingFoundMessage(store.entitlement)
                            case .cancelled: break
                            case .failed(let problem): restoreMessage = problem.message
                            }
                        }
                    } label: {
                        if store.isRestoring {
                            HStack { Text("Restoring…"); Spacer(); ProgressView() }
                        } else {
                            Text("Restore purchases")
                        }
                    }
                    .disabled(store.isRestoring)
                    if store.isPro, case .yearly = store.entitlement {
                        Link("Manage subscription", destination: SupportConfig.manageSubscriptions)
                        Button("Pay once instead") { showPaywall = true }
                            .accessibilityIdentifier("settingsLifetime")
                    }
                    if store.entitlement == .lifetime, store.yearlyWillRenew {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Your yearly plan is still on and will charge again. You own Lifetime, so you can cancel it.", systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                            Link("Manage subscription", destination: SupportConfig.manageSubscriptions)
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("settingsOverlap")
                    }
                }

                Section {
                    NavigationLink {
                        MeProfileView()
                    } label: {
                        Label("My details", systemImage: "person.crop.circle")
                    }
                } footer: {
                    Text("What Fill it for me types into forms. Stays on this device.")
                }

                Section {
                    Toggle(isOn: $settings.drawWithFinger) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Draw with finger")
                            Text(settings.drawWithFinger
                                 ? "One finger draws, two fingers scroll."
                                 : "Only Apple Pencil draws. Fingers scroll.")
                                .font(.caption)
                                .foregroundStyle(FolioTheme.quietInk)
                        }
                    }
                } header: {
                    Text("Marking up")
                }

                Section {
                    Picker("Page size", selection: $settings.scanPageSize) {
                        ForEach(ScanPageSize.allCases) { size in
                            Text(size.title).tag(size)
                        }
                    }
                    Toggle(isOn: $settings.recognizeTextOnScan) {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Recognize text by default")
                                Text("Pre-selects OCR when reviewing a scan.")
                                    .font(.caption)
                                    .foregroundStyle(FolioTheme.quietInk)
                            }
                            if !store.isPro { ProBadge() }
                        }
                    }
                    .disabled(!store.isPro)
                } header: {
                    Text("Scanning")
                } footer: {
                    Text(settings.scanPageSize.subtitle)
                }

                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Everything stays on this device")
                            Text("Folio has no servers. Documents, signatures and text recognition never leave your iPhone or iPad.")
                                .font(.caption)
                                .foregroundStyle(FolioTheme.quietInk)
                        }
                    } icon: {
                        Image(systemName: "lock.shield")
                            .foregroundStyle(.green)
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("Privacy")
                }

                Section {
                    NavigationLink {
                        FeedbackView()
                    } label: {
                        Label("Send feedback", systemImage: "envelope")
                    }
                    Link(destination: SupportConfig.writeReview) {
                        Label("Rate Folio on the App Store", systemImage: "star")
                    }
                    Link(destination: SupportConfig.website) {
                        Label("Help", systemImage: "questionmark.circle")
                    }
                    Link(destination: SupportConfig.privacyPolicy) {
                        Label("Privacy policy", systemImage: "hand.raised")
                    }
                } header: {
                    Text("Help and feedback")
                }

                Section {
                    LabeledContent("Version", value: version)
                } header: {
                    Text("About")
                }

                #if DEBUG
                Section {
                    Toggle("Unlock Pro (debug only)", isOn: $store.debugUnlock)
                } header: {
                    Text("Debug")
                }
                #endif
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showPaywall) {
                PaywallView(feature: nil)
            }
            .alert("Restore purchases", isPresented: Binding(
                get: { restoreMessage != nil },
                set: { if !$0 { restoreMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(restoreMessage ?? "")
            }
        }
    }
}
