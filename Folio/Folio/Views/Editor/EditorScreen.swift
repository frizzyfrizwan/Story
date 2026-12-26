import PDFKit
import SwiftUI

/// Loads a document from the library and hands it to the editor.
struct EditorScreen: View {
    let documentID: UUID

    @Environment(LibraryStore.self) private var library
    @State private var model: EditorViewModel?
    @State private var loadError: String?
    @State private var isTakingOver = false
    @State private var couldNotTakeOver = false

    /// Two windows writing the same file would overwrite each other's edits,
    /// so only one of them edits it at a time.
    private var isOpenElsewhere: Bool {
        guard let editor = library.editors[documentID], !editor.isClosing else { return false }
        return editor !== model
    }

    var body: some View {
        Group {
            if isOpenElsewhere {
                ContentUnavailableView {
                    Label("Open in another window", systemImage: "macwindow.on.rectangle")
                } description: {
                    Text(couldNotTakeOver
                         ? "The changes there couldn't be saved, so it stays open there. Check that this device has free space, then try again."
                         : "Your changes there are saved before it opens here.")
                } actions: {
                    if isTakingOver {
                        ProgressView()
                    } else {
                        Button("Edit it here") { Task { await takeOver() } }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else if let model, !model.isRetired {
                EditorView(model: model)
                    .id(ObjectIdentifier(model))
            } else if let loadError {
                ContentUnavailableView(
                    "Couldn't open document",
                    systemImage: "doc.questionmark",
                    description: Text(loadError)
                )
            } else {
                ProgressView("Opening…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(FolioTheme.canvas)
            }
        }
        .task(id: documentID) { await load() }
        .onChange(of: library.editors[documentID] == nil) { _, isFree in
            if isFree, model?.isRetired ?? true { Task { await load() } }
        }
        .onDisappear {
            guard let model else { return }
            model.isClosing = true
            Task {
                // Pages may still be on their way in. Until they are written,
                // opening the document again waits.
                _ = await model.handOver()
                if model.isClosing { library.closeEditor(model) }
            }
        }
    }

    private func takeOver() async {
        if let other = library.editors[documentID] {
            isTakingOver = true
            defer { isTakingOver = false }
            couldNotTakeOver = !(await other.handOver())
            guard !couldNotTakeOver else { return }
            // It keeps its place until this window has the document, or the
            // other one would open it again in between.
            other.retire()
            model = nil
            await load()
            library.closeEditor(other)
        } else {
            model = nil
            await load()
        }
    }

    private var isFree: Bool { library.editors[documentID]?.isRetired ?? true }

    private func load() async {
        if let model, !model.isRetired {
            guard model.record.id != documentID else {
                // Back on screen, for example after another view covered it.
                model.isClosing = false
                if library.editors[documentID] == nil { library.openEditor(model) }
                return
            }
            _ = await model.handOver()
            library.closeEditor(model)
        }
        model = nil
        guard isFree else { return }
        loadError = nil
        guard let record = library.document(id: documentID) else {
            loadError = String(localized: "That document is no longer in your library.")
            return
        }
        let url = library.fileURL(for: record.id)
        let document = await Task.detached(priority: .userInitiated) {
            PDFDocument(url: url)
        }.value
        guard let document else {
            loadError = String(localized: "The file could not be read.")
            return
        }
        // Another window may have been quicker, or this one closed already.
        guard isFree, !Task.isCancelled else { return }
        let opened = EditorViewModel(record: record, document: document, library: library)
        library.openEditor(opened)
        model = opened
        #if DEBUG
        TaskLog.note(.opened(practice: record.isSampleDocument))
        #endif
    }
}
