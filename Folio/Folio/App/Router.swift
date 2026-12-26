import SwiftUI

/// App-wide navigation and modal state.
@MainActor @Observable
final class Router {
    enum Route: Hashable {
        case editor(UUID)
    }

    var path: [Route] = []
    var showPaywall = false
    var paywallFeature: ProFeature?
    var showSettings = false
    var alertMessage: String?
    /// A protected PDF opened from another app, waiting for its password.
    var lockedURL: URL?
    /// What to go back to once Pro is bought. It only ever opens the screen
    /// the person was heading for; nothing is filled, signed or removed.
    private var resumeAfterPurchase: (() -> Void)?
    #if DEBUG
    /// A screen the editor should open on appear (demo/screenshot mode only).
    var pendingDemoScreen: String?
    #endif

    /// What to open straight away once a document is up.
    enum EditorIntent: Equatable {
        case fill
        case share
    }

    /// Read once by the editor for that document.
    var pendingIntent: (id: UUID, intent: EditorIntent)?

    func openEditor(_ id: UUID, intent: EditorIntent? = nil) {
        pendingIntent = intent.map { (id, $0) }
        path = [.editor(id)]
    }

    func takeIntent(for id: UUID) -> EditorIntent? {
        guard let pending = pendingIntent, pending.id == id else { return nil }
        pendingIntent = nil
        return pending.intent
    }

    func popToLibrary() {
        path.removeAll()
    }

    /// Returns true when the feature can be used right now. Otherwise the
    /// paywall is presented and false is returned; `resume` runs after the
    /// paywall has closed, if Pro was bought or restored there.
    @discardableResult
    func requirePro(_ feature: ProFeature, store: StoreService, resume: (() -> Void)? = nil) -> Bool {
        if store.isPro { return true }
        paywallFeature = feature
        resumeAfterPurchase = resume
        showPaywall = true
        return false
    }

    /// Call when the paywall has finished closing.
    func paywallClosed(store: StoreService) {
        let resume = resumeAfterPurchase
        resumeAfterPurchase = nil
        if store.isPro { resume?() }
    }

    func open(externalURL url: URL, library: LibraryStore) async {
        do {
            let record = try await library.importFile(at: url)
            openEditor(record.id)
        } catch LibraryStore.LibraryError.encrypted {
            // The password is asked for on the home screen.
            showSettings = false
            popToLibrary()
            lockedURL = url
        } catch {
            alertMessage = error.localizedDescription
        }
    }
}
