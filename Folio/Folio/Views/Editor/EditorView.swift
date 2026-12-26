import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The document editor. The page is the hero; a single floating dock holds
/// the four modes and the pages board. Everything else is reachable from
/// the title or the More menu.
struct EditorView: View {
    @Bindable var model: EditorViewModel

    @Environment(\.scenePhase) private var scenePhase
    @Environment(StoreService.self) private var store
    @Environment(Router.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(FirstFormOffer.self) private var offer

    @State private var renameText = ""
    @State private var showScanner = false
    @State private var showPhotos = false
    @State private var showImporter = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var confirmRecognize = false
    @State private var calendarItem: DocumentBrief.DueItem?
    @State private var confirmEditableExport = false

    private var showsBrief: Bool {
        !model.isFinding && !model.isBriefDismissed && model.mode == .read
            && model.pendingSignature == nil && (model.brief?.hasSomethingToShow ?? false)
    }

    var body: some View {
        ZStack {
            PDFKitView(model: model, drawWithFinger: settings.drawWithFinger)
            if let signature = model.pendingSignature {
                SignaturePlacementOverlay(model: model, signature: signature)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.isFinding {
                FindBar(model: model)
                    .transition(.panel(from: .top))
            } else if showsBrief, let brief = model.brief {
                BriefCard(
                    brief: brief,
                    onFill: openFill,
                    onGoToPage: { model.goTo(page: $0) },
                    onAddToCalendar: { calendarItem = $0 },
                    onDismiss: { withAnimation(.unlessReduced(.snappy)) { model.isBriefDismissed = true } }
                )
                .transition(.panel(from: .top))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomControls
        }
        .animation(.snappy(duration: 0.25), value: model.isFinding)
        .animation(.snappy(duration: 0.25), value: showsBrief)
        .overlay {
            if model.isBusy {
                BusyOverlay(message: model.busyMessage, progress: model.busyProgress)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.isBusy)
        .toast($model.toast)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar { toolbarContent }
        .sheet(item: $model.textSession) { session in
            TextPatchSheet(session: session, model: model)
        }
        .sheet(item: $model.activeSheet) { sheet in
            sheetContent(sheet)
        }
        .sheet(item: $model.shareSource) { source in
            ShareReviewSheet(source: source)
        }
        .sheet(item: $model.exportItem) { item in
            DocumentExporter(url: item.url) { saved in
                if saved { offer.noteFinished(model.record.id, hasFreeAnswers: model.record.holdsFreeAnswers, isPro: store.isPro) }
                model.exportItem = nil
            }
            .onDisappear { ShareFolder.remove(item.url) }
        }
        .confirmationDialog("Export the editable file?", isPresented: $confirmEditableExport, titleVisibility: .visible) {
            Button("Export editable file") {
                Task { await model.exportEditableOriginal() }
            }
        } message: {
            Text("This is Folio's working file. Notes stay editable, and anything you covered or replaced is still inside it for anyone who looks. To send it to someone, use Share or save a copy.")
        }
        .sheet(item: $calendarItem) { item in
            CalendarEventSheet(
                title: item.title,
                date: item.date,
                notes: String(localized: "From \(model.record.name) in Folio"),
                onDone: { calendarItem = nil }
            )
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showScanner) {
            DocumentScannerView(
                onFinish: { images in
                    showScanner = false
                    Task { await addPages(from: images) }
                },
                onCancel: { showScanner = false }
            )
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 30, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await importPhotos(items) }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result {
                model.appendPages(fromPDFAt: url)
            }
        }
        .alert("Rename document", isPresented: $model.isRenaming) {
            TextField("Name", text: $renameText)
            Button("Save") { model.rename(to: renameText) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Restore the original file?", isPresented: $model.confirmRevert, titleVisibility: .visible) {
            Button("Restore original", role: .destructive) {
                Task { await model.revertToOriginal() }
            }
        } message: {
            Text("Every edit made in Folio will be discarded. This can't be undone.")
        }
        .confirmationDialog("Recognize text on this document?", isPresented: $confirmRecognize, titleVisibility: .visible) {
            Button("Recognize text") {
                Task { await model.recognizeText() }
            }
        } message: {
            Text("Pages without selectable text are scanned on your device and given an invisible text layer. The page's look doesn't change.")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                Task { await model.saveNow() }
            }
        }
        .onDisappear {
            Task { await model.saveNow() }
        }
        .task { model.loadBrief() }
        .task { await applyIntent() }
        #if DEBUG
        .task { await applyDemoScreenIfNeeded() }
        #endif
    }

    /// The home screen's "Fill & sign" opens the fill screen once the page is up.
    private func applyIntent() async {
        guard let intent = router.takeIntent(for: model.record.id) else { return }
        try? await Task.sleep(for: .milliseconds(450))
        switch intent {
        case .fill: openFill()
        case .share: model.shareSource = model.shareSource()
        }
    }

    /// Anyone can see what Folio would fill. Pro is only asked for when the
    /// answers go onto a real form.
    private func openFill() {
        model.openFill(.everything)
    }

    /// The practice form is free from start to finish.
    private func allowed(_ feature: ProFeature, then open: @escaping () -> Void) {
        guard model.record.isSampleDocument || router.requirePro(feature, store: store, resume: open) else { return }
        open()
    }

    #if DEBUG
    /// Demo/screenshot mode: open a specific screen once the editor is up.
    private func applyDemoScreenIfNeeded() async {
        guard let screen = router.pendingDemoScreen else { return }
        router.pendingDemoScreen = nil
        try? await Task.sleep(for: .milliseconds(600))
        switch screen {
        case "mark":
            model.mode = .markup
        case "text":
            model.mode = .text
        case "pages":
            model.activeSheet = .pages
        case "sign":
            model.activeSheet = .signaturePicker
        case "find":
            model.isFinding = true
            model.findQuery = "Folio"
        case "redact":
            model.activeSheet = .smartRedact
        case "fill":
            model.activeSheet = .fillForm
        case "share":
            model.shareSource = model.shareSource()
        case "ask":
            model.activeSheet = .askFolio
        default:
            break
        }
    }
    #endif

    // MARK: - Chrome

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Button {
                renameText = model.record.name
                model.isRenaming = true
            } label: {
                VStack(spacing: 1) {
                    Text(model.record.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text("Page \(model.currentPageIndex + 1) of \(model.pageCount)")
                        .font(.caption2)
                        .foregroundStyle(FolioTheme.quietInk)
                        .contentTransition(.numericText())
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Rename \(model.record.name)")
        }

        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                model.isFinding.toggle()
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .accessibilityLabel("Find in document")
            .keyboardShortcut("f")

            Button {
                model.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(!model.canUndo)
            .accessibilityLabel("Undo")
            .keyboardShortcut("z")

            Button {
                model.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .disabled(!model.canRedo)
            .accessibilityLabel("Redo")
            .keyboardShortcut("z", modifiers: [.command, .shift])

            moreMenu
        }
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button("Rename", systemImage: "pencil") {
                    renameText = model.record.name
                    model.isRenaming = true
                }
                Button(fillNeedsPro ? proTitle("Fill it for me") : String(localized: "Fill it for me"), systemImage: "text.badge.checkmark") {
                    openFill()
                }
                Button(proTitle("Ask Folio"), systemImage: "sparkles") {
                    allowed(.askFolio) { model.activeSheet = .askFolio }
                }
                Button(proTitle("Recognize text"), systemImage: "text.magnifyingglass") {
                    allowed(.recognizeText) { confirmRecognize = true }
                }
                Button(proTitle("Black out private text"), systemImage: "eye.slash") {
                    allowed(.smartRedact) { model.activeSheet = .smartRedact }
                }
            }
            Section("Add pages") {
                if DocumentScannerView.isSupported {
                    Button("Scan", systemImage: "doc.viewfinder") { showScanner = true }
                }
                Button("From Photos", systemImage: "photo.on.rectangle") { showPhotos = true }
                Button("From another PDF", systemImage: "doc.badge.plus") { showImporter = true }
                Button("Blank page", systemImage: "doc") {
                    model.insertBlankPage(after: model.currentPageIndex)
                }
            }
            Section("Share") {
                Button("Share or save a copy", systemImage: "square.and.arrow.up") {
                    model.shareSource = model.shareSource()
                }
                Button("Export the editable file", systemImage: "doc.badge.gearshape") {
                    confirmEditableExport = true
                }
            }
            Section {
                if model.record.hasOriginalBackup {
                    Button("Restore original", systemImage: "arrow.uturn.backward.circle", role: .destructive) {
                        model.confirmRevert = true
                    }
                }
                Button("Document info", systemImage: "info.circle") {
                    model.activeSheet = .info
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("More")
    }

    private var fillNeedsPro: Bool { offer.access(to: model.record) == .usedUp }

    private func proTitle(_ title: LocalizedStringResource) -> String {
        let text = String(localized: title)
        return store.isPro || model.record.isSampleDocument ? text : String(localized: "\(text) · Pro")
    }

    private var bottomControls: some View {
        VStack(spacing: 10) {
            if model.mode == .markup {
                MarkupToolbar(model: model)
                    .transition(.panel(from: .bottom))
            }
            if let hint = modeHint {
                Text(hint)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(FolioTheme.quietInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.thinMaterial, in: Capsule())
                    .transition(.opacity)
            }
            if model.pendingSignature == nil {
                ToolDock(model: model)
            }
        }
        .padding(.bottom, 6)
        .animation(.snappy(duration: 0.25), value: model.mode)
        .animation(.snappy(duration: 0.25), value: model.pendingSignature?.id)
    }

    private var modeHint: String? {
        switch model.mode {
        case .text:
            return String(localized: "Tap a line to retype it · Tap empty space to add text")
        case .markup where model.markupTool == .eraser:
            return String(localized: "Tap or drag over a stroke to erase it")
        case .markup:
            return settings.drawWithFinger
                ? String(localized: "One finger draws · Two fingers scroll")
                : String(localized: "Apple Pencil draws · Finger scrolls")
        case .read, .sign:
            return nil
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: EditorSheet) -> some View {
        switch sheet {
        case .pages:
            PagesBoardView(model: model)
        case .signaturePicker:
            SignaturePickerSheet(model: model)
        case .smartRedact:
            SmartRedactSheet(model: model)
        case .info:
            DocumentInfoSheet(model: model)
        case .fillForm:
            FillFormSheet(model: model)
        case .askFolio:
            AskFolioSheet(model: model)
        }
    }

    // MARK: - Adding pages

    private func addPages(from images: [UIImage]) async {
        await model.appendPages(
            from: images,
            recognizeText: store.isPro && settings.recognizeTextOnScan,
            pageSize: settings.scanPageSize
        )
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        var images: [UIImage] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                images.append(image)
            }
        }
        photoItems = []
        guard !images.isEmpty else {
            model.toast = .error(String(localized: "Those photos couldn't be loaded."))
            return
        }
        await addPages(from: images)
    }
}
