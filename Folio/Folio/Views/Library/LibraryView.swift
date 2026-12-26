import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The home screen: the four jobs people come with, forms left half done,
/// then every document, newest first.
struct LibraryView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(LibraryStore.self) private var library
    @Environment(Router.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(StoreService.self) private var store
    @Environment(FirstFormOffer.self) private var offer

    @State private var query = ""
    @State private var showImporter = false
    @State private var showScanner = false
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var scanDraft: ScanDraft?
    @State private var toast: Toast?
    @State private var renaming: DocumentRecord?
    @State private var renameText = ""
    @State private var deleting: DocumentRecord?
    @State private var shareSource: ShareSource?
    @State private var isImporting = false
    @State private var lockedFile: LockedFile?
    @State private var password = ""
    /// What the next picked file is for.
    @State private var importIntent: ImportIntent = .open

    enum ImportIntent { case open, fill, share }

    struct LockedFile: Identifiable {
        let id = UUID()
        let url: URL
        var intent: ImportIntent = .open
    }

    struct ScanDraft: Identifiable {
        let id = UUID()
        let images: [UIImage]
        let suggestedName: String
        let isScan: Bool
    }

    // One column for the largest text, where two would split words.
    private var columns: [GridItem] {
        typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 16)]
    }
    private var actionColumns: [GridItem] {
        typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 158), spacing: 12)]
    }

    private var unfinished: [DocumentRecord] {
        library.documents
            .filter { ($0.pendingBlanks ?? 0) > 0 && !$0.isSampleDocument }
            .sorted { $0.modifiedAt > $1.modifiedAt }
            .prefix(3)
            .map { $0 }
    }

    var body: some View {
        @Bindable var settings = settings
        let documents = library.sorted(by: settings.librarySort, query: query)

        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if query.isEmpty {
                    actions
                    if !library.documents.contains(where: \.isSampleDocument) {
                        sampleCard
                    }
                    if !unfinished.isEmpty {
                        unfinishedSection
                    }
                }
                if !library.documents.isEmpty {
                    if documents.isEmpty {
                        ContentUnavailableView.search(text: query)
                            .padding(.top, 40)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            if query.isEmpty {
                                Text("Your documents")
                                    .font(.title3.weight(.semibold))
                                    .accessibilityAddTraits(.isHeader)
                            }
                            LazyVGrid(columns: columns, spacing: 18) {
                                ForEach(documents) { record in
                                    DocumentCard(record: record)
                                        .onTapGesture { open(record) }
                                        .contextMenu { documentMenu(record) }
                                }
                            }
                        }
                    }
                } else if query.isEmpty {
                    Label("Everything you add stays on this device. No account, no uploads.", systemImage: "lock")
                        .font(.footnote)
                        .foregroundStyle(FolioTheme.quietInk)
                        // On a small phone the add button sits beside it.
                        .padding(.trailing, 72)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 110)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .background(FolioTheme.canvas)
        .navigationTitle("Folio")
        .searchable(text: $query, prompt: "Search names and first pages")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort by", selection: $settings.librarySort) {
                        ForEach(LibrarySort.allCases) { sort in
                            Text(sort.title).tag(sort)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                }
                .accessibilityLabel("Sort")

                Button {
                    router.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            addButton
        }
        .overlay {
            if isImporting {
                BusyOverlay(message: String(localized: "Importing…"), progress: nil)
            }
        }
        .toast($toast)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pdf], allowsMultipleSelection: importIntent == .open) { result in
            let intent = importIntent
            importIntent = .open
            if case .success(let urls) = result {
                Task { await importFiles(urls, intent: intent) }
            }
        }
        .fullScreenCover(isPresented: $showScanner) {
            DocumentScannerView(
                onFinish: { images in
                    showScanner = false
                    scanDraft = ScanDraft(images: images, suggestedName: ScanPipeline.suggestedName(), isScan: true)
                },
                onCancel: { showScanner = false }
            )
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 50, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await loadPhotos(items) }
        }
        .sheet(item: $scanDraft) { draft in
            ScanReviewView(images: draft.images, suggestedName: draft.suggestedName) { document, name in
                Task { await create(document, name: name, isScanned: draft.isScan) }
            }
        }
        .sheet(item: $shareSource) { source in
            ShareReviewSheet(source: source)
        }
        .alert("Password required", isPresented: Binding(
            get: { lockedFile != nil },
            set: { if !$0 { lockedFile = nil } }
        ), presenting: lockedFile) { file in
            SecureField("Password", text: $password)
            Button("Unlock") {
                let entered = password
                password = ""
                Task { await importLocked(file, password: entered) }
            }
            Button("Cancel", role: .cancel) { password = "" }
        } message: { file in
            Text("“\(file.url.lastPathComponent)” is protected. Enter its password to import it. Folio stores the unlocked copy.")
        }
        .onChange(of: router.lockedURL, initial: true) { _, url in
            guard let url else { return }
            router.lockedURL = nil
            Task {
                // Let whatever was open finish closing.
                try? await Task.sleep(for: .milliseconds(500))
                lockedFile = LockedFile(url: url)
            }
        }
        .alert("Rename document", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $renameText)
            Button("Save") {
                if let renaming { library.rename(renaming.id, to: renameText) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let deleting {
                    library.delete(deleting.id)
                    Haptics.success()
                }
            }
        } message: {
            Text("This removes the document from Folio. It can't be undone.")
        }
    }

    // MARK: - Pieces

    private var addButton: some View {
        Menu {
            Button("Import PDF", systemImage: "folder") { pick(.open) }
            if DocumentScannerView.isSupported {
                Button("Scan document", systemImage: "doc.viewfinder") { showScanner = true }
            }
            Button("From Photos", systemImage: "photo.on.rectangle") { showPhotos = true }
            Button("Blank document", systemImage: "doc") {
                Task { await create(PDFService.blankDocument(), name: String(localized: "Untitled"), isScanned: false) }
            }
        } label: {
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 60, height: 60)
                .background(Color.accentColor, in: Circle())
                .shadow(color: Color.accentColor.opacity(0.35), radius: 14, y: 6)
        }
        .accessibilityLabel("Add document")
        .padding(.trailing, 20)
        .padding(.bottom, 20)
    }

    // MARK: Home

    private var actions: some View {
        LazyVGrid(columns: actionColumns, spacing: 12) {
            tile(String(localized: "Fill & sign"), detail: offer.isUnused && !store.isPro ? String(localized: "Your first form is free") : String(localized: "Folio fills in your details"), symbol: "signature", id: "homeFill") {
                pick(.fill)
            }
            if DocumentScannerView.isSupported {
                tile(String(localized: "Scan paper"), detail: String(localized: "A clean PDF from your camera"), symbol: "doc.viewfinder", id: "homeScan") {
                    showScanner = true
                }
            } else {
                tile(String(localized: "Photos to PDF"), detail: String(localized: "Pick pictures of paper"), symbol: "photo.on.rectangle", id: "homeScan") {
                    showPhotos = true
                }
            }
            tile(String(localized: "Edit a PDF"), detail: String(localized: "Retype, mark up, sort pages"), symbol: "pencil.and.outline", id: "homeEdit") {
                pick(.open)
            }
            tile(String(localized: "Protect & share"), detail: String(localized: "Check it before you send it"), symbol: "lock.doc", id: "homeShare") {
                pick(.share)
            }
        }
    }

    private func tile(_ title: String, detail: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 22))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 40, height: 40)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(FolioTheme.quietInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // As tall as its neighbor, whichever text is longer.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(14)
            .background(FolioTheme.paper, in: RoundedRectangle(cornerRadius: FolioTheme.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private var sampleCard: some View {
        Button {
            Task { await createSample() }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "wand.and.stars")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Try it on a practice form")
                        .font(.body.weight(.semibold))
                    Text("Watch Folio fill, sign and check a form with made-up details. Everything is free on it.")
                        .font(.caption)
                        .foregroundStyle(FolioTheme.quietInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(FolioTheme.paper, in: RoundedRectangle(cornerRadius: FolioTheme.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("homeSample")
    }

    private var unfinishedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Not finished")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(unfinished) { record in
                Button {
                    Haptics.tap()
                    router.openEditor(record.id, intent: .fill)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "text.badge.checkmark")
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            let left = record.pendingBlanks ?? 0
                            Text(left == 1 ? String(localized: "1 blank left") : String(localized: "\(left) blanks left"))
                                .font(.caption)
                                .foregroundStyle(FolioTheme.quietInk)
                        }
                        Spacer()
                        Text("Continue")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(12)
                    .background(FolioTheme.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
            }
        }
    }

    private func pick(_ intent: ImportIntent) {
        importIntent = intent
        showImporter = true
    }

    @ViewBuilder
    private func documentMenu(_ record: DocumentRecord) -> some View {
        Button("Open", systemImage: "doc.text") { open(record) }
        Button("Rename", systemImage: "pencil") {
            renameText = record.name
            renaming = record
        }
        Button("Duplicate", systemImage: "plus.square.on.square") {
            Task {
                do {
                    _ = try await library.duplicate(record.id)
                    toast = .success(String(localized: "Duplicated"))
                } catch {
                    toast = .error(error.localizedDescription)
                }
            }
        }
        Button("Share or save a copy", systemImage: "square.and.arrow.up") {
            shareSource = library.shareSource(for: record)
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = record }
    }

    // MARK: - Actions

    private func open(_ record: DocumentRecord) {
        Haptics.tap()
        router.openEditor(record.id)
    }

    private func importFiles(_ urls: [URL], intent: ImportIntent = .open) async {
        isImporting = true
        defer { isImporting = false }
        var imported: [DocumentRecord] = []
        var failures: [String] = []
        for url in urls {
            do {
                imported.append(try await library.importFile(at: url))
            } catch LibraryStore.LibraryError.encrypted {
                lockedFile = LockedFile(url: url, intent: intent)
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        if let failure = failures.first {
            toast = .error(failure)
        }
        if imported.count == 1, failures.isEmpty, let record = imported.first {
            carryOn(with: record, intent: intent)
        } else if imported.count > 1 {
            toast = .success(String(localized: "\(imported.count) documents imported"))
        }
    }

    /// On to what the person picked the file for.
    private func carryOn(with record: DocumentRecord, intent: ImportIntent) {
        switch intent {
        case .open: open(record)
        case .fill: router.openEditor(record.id, intent: .fill)
        case .share: shareSource = library.shareSource(for: record)
        }
    }

    private func importLocked(_ file: LockedFile, password: String) async {
        isImporting = true
        defer { isImporting = false }
        do {
            let record = try await library.importFile(at: file.url, password: password)
            carryOn(with: record, intent: file.intent)
        } catch LibraryStore.LibraryError.wrongPassword {
            toast = .error(String(localized: "That password didn't work. Try again."))
            lockedFile = LockedFile(url: file.url, intent: file.intent)
        } catch {
            toast = .error(error.localizedDescription)
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        var images: [UIImage] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                images.append(image)
            }
        }
        photoItems = []
        guard !images.isEmpty else {
            toast = .error(String(localized: "Those photos couldn't be loaded."))
            return
        }
        scanDraft = ScanDraft(images: images, suggestedName: ScanPipeline.suggestedName(prefix: String(localized: "Photos")), isScan: false)
    }

    private func createSample() async {
        do {
            let record = try await library.add(document: SampleForm.make(), name: SampleForm.name(), isScanned: false, isSample: true)
            Haptics.success()
            open(record)
        } catch {
            toast = .error(error.localizedDescription)
        }
    }

    private func create(_ document: PDFDocument, name: String, isScanned: Bool) async {
        do {
            let record = try await library.add(document: document, name: name, isScanned: isScanned)
            Haptics.success()
            open(record)
        } catch {
            toast = .error(error.localizedDescription)
        }
    }
}
