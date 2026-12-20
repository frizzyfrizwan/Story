import SwiftUI

@main
struct FolioApp: App {
    @State private var library = LibraryStore()
    @State private var store = StoreService()
    @State private var signatures = SignatureStore()
    @State private var router = Router()
    @State private var settings = AppSettings()
    @State private var me = MeProfileStore()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Copies made for sharing last only until the share sheet closes.
        // Any left by a crash or a force quit go now.
        ShareFolder.removeAll()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(store)
                .environment(signatures)
                .environment(router)
                .environment(settings)
                .environment(me)
                .task { await store.start() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await store.becameActive() } }
                }
                .onOpenURL { url in
                    Task { await router.open(externalURL: url, library: library) }
                }
        }
    }
}
