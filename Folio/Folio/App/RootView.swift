import StoreKit
import SwiftUI

struct RootView: View {
    private static var isDemo: Bool {
        #if DEBUG
        return DemoSeeder.isRequested
        #else
        return false
        #endif
    }

    @Environment(Router.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(StoreService.self) private var store
    @Environment(LibraryStore.self) private var library
    @Environment(MeProfileStore.self) private var me
    @Environment(SignatureStore.self) private var signatures
    @Environment(\.requestReview) private var requestReview

    var body: some View {
        @Bindable var router = router
        @Bindable var settings = settings

        NavigationStack(path: $router.path) {
            LibraryView()
                .navigationDestination(for: Router.Route.self) { route in
                    switch route {
                    case .editor(let id):
                        EditorScreen(documentID: id)
                    }
                }
        }
        .tint(.accentColor)
        #if DEBUG
        .task {
            await DemoSeeder.importIfRequested(library: library, router: router, me: me, signatures: signatures)
            await DemoSeeder.seedIfRequested(library: library, settings: settings, router: router, me: me, signatures: signatures, store: store)
        }
        #endif
        .sheet(isPresented: $router.showPaywall, onDismiss: { router.paywallClosed(store: store) }) {
            PaywallView(feature: router.paywallFeature)
        }
        .sheet(isPresented: $router.showSettings) {
            SettingsView()
        }
        .onChange(of: settings.reviewPromptDue) { _, due in
            guard due, !Self.isDemo else { return }
            Task {
                // After the share sheet has gone, never on top of it.
                try? await Task.sleep(for: .seconds(1.5))
                // Another window may have asked, or a paywall may have opened.
                guard settings.reviewPromptDue else { return }
                settings.noteReviewAsked()
                requestReview()
            }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { router.alertMessage != nil },
            set: { if !$0 { router.alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(router.alertMessage ?? "")
        }
    }
}
