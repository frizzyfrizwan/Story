import SwiftUI

@main
struct FolioApp: App {
    @State private var library: LibraryStore
    @State private var offer: FirstFormOffer
    @State private var store: StoreService
    @State private var signatures: SignatureStore
    @State private var settings: AppSettings
    @State private var me: MeProfileStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Copies made for sharing last only until the share sheet closes.
        // Any left by a crash or a force quit go now.
        ShareFolder.removeAll()
        #if DEBUG
        DemoSeeder.resetIfRequested()
        #endif
        let library = LibraryStore()
        _library = State(initialValue: library)
        _offer = State(initialValue: FirstFormOffer(library: library))
        _store = State(initialValue: StoreService())
        _signatures = State(initialValue: SignatureStore())
        _settings = State(initialValue: AppSettings())
        _me = State(initialValue: MeProfileStore())
    }

    var body: some Scene {
        WindowGroup {
            FolioWindow()
                .environment(library)
                .environment(offer)
                .environment(store)
                .environment(signatures)
                .environment(settings)
                .environment(me)
                .task { await store.start() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await store.becameActive() } }
                }
        }
    }
}

/// One window. On iPad each has its own place in the app, so opening a
/// document in one doesn't move the others.
private struct FolioWindow: View {
    @Environment(LibraryStore.self) private var library
    @State private var router = Router()

    var body: some View {
        RootView()
            .environment(router)
            .onOpenURL { url in
                Task { await router.open(externalURL: url, library: library) }
            }
    }
}
