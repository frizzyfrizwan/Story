import PDFKit
import SwiftUI

/// All editing state for one open document. Views stay thin; every mutation
/// goes through `perform` so it is undoable and autosaved.
@MainActor @Observable
final class EditorViewModel {
    private(set) var record: DocumentRecord
    private(set) var document: PDFDocument
    private let library: LibraryStore
    /// Tests swap this to check what happens when a page can't be read.
    var reader: PageReader = .live

    // MARK: Mode & tools

    var mode: EditorMode = .read {
        didSet {
            guard mode != oldValue else { return }
            if mode != .sign { pendingSignature = nil }
            Haptics.selection()
        }
    }
    var markupTool: MarkupTool = .pen
    var penColor: InkColor = InkColor.pens[0]
    var highlighterColor: InkColor = InkColor.highlighters[0]
    var penWidth: CGFloat = 2.5
    var highlighterWidth: CGFloat = 14

    // MARK: Document state

    var currentPageIndex = 0
    private(set) var pageCount: Int
    /// Bumped on every mutation so dependent views (pages board) refresh.
    private(set) var contentVersion = 0
    private let thumbnailCache = NSCache<NSString, UIImage>()

    // MARK: Presentation

    var textSession: TextEditSession?
    var pendingSignature: PlacedSignature?
    var activeSheet: EditorSheet?
    /// Opens the share review for a copy of this document.
    var shareSource: ShareSource?
    /// The editable working file, for "Export the editable file".
    var exportItem: ShareItem?
    var toast: Toast?
    var isRenaming = false
    var confirmRevert = false
    private(set) var isBusy = false
    private(set) var busyMessage = ""
    private(set) var busyProgress: Double?

    // MARK: Smart features

    /// What the document wants from the reader. Nil until it has been read.
    private(set) var brief: DocumentBrief?
    var isBriefDismissed = false
    private var briefTask: Task<Void, Never>?
    private var formCache: (version: Int, scan: FormScan)?
    /// What the fill screen should show: everything, or just signature lines.
    var fillFocus: FillFocus = .everything
    /// Who the person said they are on this form.
    var formParty: FormParty?
    /// Set after filling, until the next edit to the form.
    private(set) var fillSummary: FillSummary?
    /// Ask Folio steps waiting for the person to confirm the one before.
    private var heldSteps: HeldSteps?

    // MARK: Find

    var isFinding = false {
        didSet {
            guard isFinding != oldValue else { return }
            if isFinding {
                mode = .read
            } else {
                clearFind()
            }
        }
    }
    var findQuery = ""
    private(set) var findResults: [PDFSelection] = []
    private(set) var findIndex = 0
    private(set) var isSearching = false
    private var findTask: Task<Void, Never>?

    // MARK: Undo

    private(set) var undoStack: [EditAction] = []
    private(set) var redoStack: [EditAction] = []
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    // MARK: Persistence

    weak var pdfView: PDFView?
    private var saveTask: Task<Void, Never>?
    private(set) var hasUnsavedChanges = false
    /// Off screen and writing its last changes.
    var isClosing = false
    private(set) var isSaving = false
    /// Notes are lifted off a page for a moment while it is redrawn. Saving
    /// then would write the document without them.
    private var isRedrawing = false
    /// Another window has the document now, so nothing here is written again.
    private(set) var isRetired = false
    private var couldNotSave = false

    /// Pages holding answers from the free first form. The marks sit on the
    /// pages themselves, so moving, turning or redrawing one keeps its mark.
    private var freeFilled: Set<PDFPage> = []

    init(record: DocumentRecord, document: PDFDocument, library: LibraryStore) {
        self.record = record
        self.document = document
        self.library = library
        self.pageCount = document.pageCount
        freeFilled = Set((record.freeFillPages ?? []).compactMap(document.page))
    }

    private var freeFillPages: [Int] {
        guard !freeFilled.isEmpty else { return [] }
        return document.allPages.enumerated().filter { freeFilled.contains($0.element) }.map(\.offset)
    }

    /// The library hears about it straight away: the free form is whichever
    /// document holds these answers right now.
    private func noteFreeFillPages() {
        let pages = freeFillPages
        guard record.freeFillPages ?? [] != pages else { return }
        library.setFreeFillPages(pages, for: record.id)
        if let fresh = library.document(id: record.id) { record = fresh }
    }

    func attach(pdfView: PDFView) {
        self.pdfView = pdfView
    }

    var hasPagesWithoutText: Bool {
        document.allPages.contains { !$0.hasText }
    }

    // MARK: - Navigation

    func goTo(page index: Int) {
        guard let page = document.page(at: index) else { return }
        pdfView?.go(to: page)
    }

    // MARK: - Find in document

    func find(_ query: String) {
        findTask?.cancel()
        let trimmed = query.trimmed
        guard trimmed.count >= 2 else {
            findResults = []
            findIndex = 0
            isSearching = false
            pdfView?.highlightedSelections = nil
            return
        }
        isSearching = true
        let document = self.document
        findTask = Task { [weak self] in
            let results = await Task.detached(priority: .userInitiated) {
                document.findString(trimmed, withOptions: [.caseInsensitive])
            }.value
            guard !Task.isCancelled, let self else { return }
            self.findResults = results
            self.findIndex = 0
            self.isSearching = false
            self.applyFindHighlights()
            self.showCurrentFindResult()
        }
    }

    func nextFindResult() {
        guard !findResults.isEmpty else { return }
        findIndex = (findIndex + 1) % findResults.count
        showCurrentFindResult()
        Haptics.selection()
    }

    func previousFindResult() {
        guard !findResults.isEmpty else { return }
        findIndex = (findIndex - 1 + findResults.count) % findResults.count
        showCurrentFindResult()
        Haptics.selection()
    }

    private func applyFindHighlights() {
        for selection in findResults {
            selection.color = UIColor.systemYellow.withAlphaComponent(0.45)
        }
        pdfView?.highlightedSelections = findResults.isEmpty ? nil : findResults
    }

    private func showCurrentFindResult() {
        guard let pdfView, findResults.indices.contains(findIndex) else { return }
        let selection = findResults[findIndex]
        pdfView.setCurrentSelection(selection, animate: true)
        pdfView.go(to: selection)
    }

    private func clearFind() {
        findTask?.cancel()
        findTask = nil
        findResults = []
        findIndex = 0
        findQuery = ""
        isSearching = false
        pdfView?.highlightedSelections = nil
        pdfView?.clearSelection()
    }

    // MARK: - Undo plumbing

    /// Applies `redo` now and records the pair so it can be undone.
    func perform(
        _ name: String,
        structural: Bool = false,
        redo: @escaping () -> Void,
        undo: @escaping () -> Void
    ) {
        library.backupOriginalIfNeeded(for: record.id)
        if let fresh = library.document(id: record.id) { record = fresh }
        redo()
        undoStack.append(EditAction(name: name, undo: undo, redo: redo))
        if undoStack.count > 80 { undoStack.removeFirst() }
        redoStack.removeAll()
        didMutate(structural: structural)
    }

    func undo() {
        guard let action = undoStack.popLast() else { return }
        action.undo()
        redoStack.append(action)
        didMutate(structural: true)
        Haptics.tap()
    }

    func redo() {
        guard let action = redoStack.popLast() else { return }
        action.redo()
        undoStack.append(action)
        didMutate(structural: true)
        Haptics.tap()
    }

    private func didMutate(structural: Bool) {
        contentVersion += 1
        fillSummary = nil
        pageCount = document.pageCount
        thumbnailCache.removeAllObjects()
        hasUnsavedChanges = true
        noteFreeFillPages()
        if structural {
            pdfView?.layoutDocumentView()
        }
        scheduleSave()
    }

    private static func scrollView(in view: UIView) -> UIScrollView? {
        for child in view.subviews {
            if let scroll = child as? UIScrollView ?? scrollView(in: child) { return scroll }
        }
        return nil
    }

    /// Runs a structural change while keeping the reader where it was.
    private func withPreservedPosition(_ body: () -> Void) {
        guard let pdfView else {
            body()
            return
        }
        let pageIndex = pdfView.currentPage.map { document.index(for: $0) } ?? currentPageIndex
        let point = pdfView.currentDestination?.point
        let scroll = Self.scrollView(in: pdfView)
        let offset = scroll?.contentOffset, scale = pdfView.scaleFactor, count = document.pageCount
        body()
        pdfView.layoutDocumentView()
        // Pages redrawn in place: put the view back exactly. Asking PDFKit to
        // go to a point lands a little off, on iPad even on the next page.
        if document.pageCount == count, let scroll, let offset {
            if pdfView.scaleFactor != scale { pdfView.scaleFactor = scale }
            scroll.contentOffset = offset
            return
        }
        let clamped = min(max(0, pageIndex), max(0, document.pageCount - 1))
        guard let page = document.page(at: clamped) else { return }
        if let point {
            pdfView.go(to: PDFDestination(page: page, at: point))
        } else {
            pdfView.go(to: page)
        }
    }

    // MARK: - Thumbnails

    func thumbnail(forPage index: Int, size: CGSize) async -> UIImage? {
        guard let page = document.page(at: index) else { return nil }
        return await thumbnail(for: page, size: size)
    }

    func thumbnail(for page: PDFPage, size: CGSize) async -> UIImage? {
        let key = "\(ObjectIdentifier(page).hashValue)-\(page.rotation)-\(contentVersion)-\(Int(size.width))" as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        let image = await Task.detached(priority: .userInitiated) {
            page.thumbnail(of: size, for: .cropBox)
        }.value
        thumbnailCache.setObject(image, forKey: key)
        return image
    }

    // MARK: - Taps

    func handleTap(at viewPoint: CGPoint) {
        guard let pdfView, let page = pdfView.page(for: viewPoint, nearest: false) else { return }
        let pagePoint = pdfView.convert(viewPoint, to: page)
        switch mode {
        case .text:
            beginTextEdit(at: pagePoint, on: page)
        case .markup:
            if markupTool == .eraser, eraseAnnotation(at: pagePoint, on: page) {
                Haptics.tap()
            }
        case .read, .sign:
            break
        }
    }

    // MARK: - Annotations

    func addInkStroke(points: [CGPoint], on page: PDFPage) {
        guard !points.isEmpty else { return }
        let isHighlighter = markupTool == .highlighter
        let color = isHighlighter ? highlighterColor.uiColor : penColor.uiColor
        let width = isHighlighter ? highlighterWidth : penWidth

        let path = UIBezierPath.smoothPath(through: points)
        let bounds = path.bounds.expanded(by: width)
        path.apply(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))

        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        annotation.color = color
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        annotation.add(path)
        addAnnotation(annotation, to: page, name: isHighlighter ? String(localized: "Highlight") : String(localized: "Stroke"))
    }

    func addAnnotation(_ annotation: PDFAnnotation, to page: PDFPage, name: String) {
        perform(name, redo: { page.addAnnotation(annotation) }, undo: { page.removeAnnotation(annotation) })
    }

    func removeAnnotation(_ annotation: PDFAnnotation, from page: PDFPage, name: String = String(localized: "Erase")) {
        perform(name, redo: { page.removeAnnotation(annotation) }, undo: { page.addAnnotation(annotation) })
    }

    @discardableResult
    func eraseAnnotation(at point: CGPoint, on page: PDFPage) -> Bool {
        guard let hit = page.annotation(at: point), Self.isUserAnnotation(hit) else { return false }
        removeAnnotation(hit, from: page)
        return true
    }

    nonisolated static func normalizedType(of annotation: PDFAnnotation) -> String {
        (annotation.type ?? "").replacingOccurrences(of: "/", with: "")
    }

    /// Annotations Folio created and the user may erase or carry across a flatten.
    nonisolated static func isUserAnnotation(_ annotation: PDFAnnotation) -> Bool {
        ["Ink", "FreeText", "Highlight", "Square"].contains(normalizedType(of: annotation))
    }

    // MARK: - Text patch

    func beginTextEdit(at point: CGPoint, on page: PDFPage) {
        let pageIndex = document.index(for: page)

        if let hit = page.annotation(at: point), Self.normalizedType(of: hit) == "FreeText" {
            let fontName = hit.font?.fontName.lowercased() ?? ""
            textSession = TextEditSession(
                page: page,
                pageIndex: pageIndex,
                bounds: hit.bounds,
                text: hit.contents ?? "",
                fontSize: hit.font?.pointSize ?? 14,
                coversOriginal: hit.color.cgColor.alpha > 0.5,
                color: hit.fontColor ?? .black,
                isBold: fontName.contains("bold"),
                existing: hit
            )
            Haptics.tap()
            return
        }

        if let selection = page.selectionForLine(at: point),
           let lineText = selection.string?.trimmed,
           !lineText.isEmpty {
            let bounds = selection.bounds(for: page)
            let lineHeight = PageGeometry(page: page).displayRect(bounds).height
            let fontSize = max(6, (lineHeight / 1.2).rounded(.toNearestOrEven))
            textSession = TextEditSession(
                page: page,
                pageIndex: pageIndex,
                bounds: bounds,
                text: lineText,
                fontSize: fontSize,
                coversOriginal: true,
                color: .black,
                isBold: false,
                existing: nil
            )
            Haptics.tap()
            return
        }

        let geometry = PageGeometry(page: page)
        let shown = geometry.displayRect(CGRect(origin: point, size: .zero)).origin
        textSession = TextEditSession(
            page: page,
            pageIndex: pageIndex,
            bounds: geometry.pageRect(CGRect(x: shown.x, y: shown.y - 18, width: 220, height: 24)),
            text: "",
            fontSize: 14,
            coversOriginal: false,
            color: .black,
            isBold: false,
            existing: nil
        )
    }

    func commitTextEdit(_ session: TextEditSession) {
        textSession = nil
        let text = session.text.trimmed
        let font = Self.textFont(size: session.fontSize, bold: session.isBold, for: text)

        if let existing = session.existing {
            if text.isEmpty {
                removeAnnotation(existing, from: session.page, name: String(localized: "Delete text"))
                return
            }
            let old = (
                contents: existing.contents,
                font: existing.font,
                fontColor: existing.fontColor,
                color: existing.color,
                bounds: existing.bounds
            )
            let bounds = Self.textBounds(for: text, font: font, anchoredTo: existing.bounds, cover: nil, page: session.page)
            perform(String(localized: "Edit text"), redo: {
                existing.contents = text
                existing.font = font
                existing.fontColor = session.color
                existing.color = session.coversOriginal ? .white : .clear
                existing.bounds = bounds
            }, undo: {
                existing.contents = old.contents
                existing.font = old.font
                existing.fontColor = old.fontColor
                existing.color = old.color
                existing.bounds = old.bounds
            })
        } else {
            guard !text.isEmpty else { return }
            // PDFKit turns notes with the page, so on a turned page the text
            // would come out sideways. It goes on an upright copy instead.
            let geometry = PageGeometry(page: session.page)
            let upright = geometry.rotation == 0 ? nil : PDFService.flatten(page: session.page)
            let target = upright ?? session.page
            let anchor = upright == nil ? session.bounds : geometry.displayRect(session.bounds)
            let bounds = Self.textBounds(
                for: text,
                font: font,
                anchoredTo: anchor,
                cover: session.coversOriginal ? anchor : nil,
                page: target
            )
            let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            annotation.contents = text
            annotation.font = font
            annotation.fontColor = session.color
            annotation.color = session.coversOriginal ? .white : .clear
            annotation.alignment = .left
            let border = PDFBorder()
            border.lineWidth = 0
            annotation.border = border
            if let upright {
                upright.addAnnotation(annotation)
                performSwaps([PageSwap(index: document.index(for: session.page), old: session.page, new: upright, carried: [])], name: String(localized: "Text"))
            } else {
                addAnnotation(annotation, to: session.page, name: String(localized: "Text"))
            }
        }
        Haptics.success()
    }

    /// Helvetica has no Chinese characters, so text that needs them gets a
    /// font that does. Other apps would otherwise show empty boxes.
    nonisolated static func textFont(size: CGFloat, bold: Bool, for text: String = "") -> UIFont {
        if text.containsChinese, let font = UIFont(name: bold ? "PingFangSC-Semibold" : "PingFangSC-Regular", size: size) { return font }
        return UIFont(name: bold ? "Helvetica-Bold" : "Helvetica", size: size)
            ?? UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    /// Computes a free text annotation's bounds. The top-left corner stays
    /// anchored to `anchor`; when `cover` is given the box grows to hide it.
    nonisolated static func textBounds(
        for text: String,
        font: UIFont,
        anchoredTo anchor: CGRect,
        cover: CGRect?,
        page: PDFPage
    ) -> CGRect {
        textBounds(for: text, font: font, anchoredTo: anchor, cover: cover, visible: page.bounds(for: .cropBox))
    }

    nonisolated static func textBounds(
        for text: String,
        font: UIFont,
        anchoredTo anchor: CGRect,
        cover: CGRect?,
        visible pageBounds: CGRect
    ) -> CGRect {
        let padding: CGFloat = 3
        let originX = anchor.minX - (cover == nil ? 0 : 1.5)
        let top = anchor.maxY + (cover == nil ? 0 : 1.5)
        let maxWidth = max(40, pageBounds.maxX - originX - padding)

        let measured = (text as NSString).boundingRect(
            with: CGSize(width: maxWidth - padding * 2, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        var width = measured.width + padding * 2 + 4
        var height = max(font.lineHeight, measured.height) + padding * 2
        if let cover {
            width = max(width, cover.width + 3)
            height = max(height, cover.height + 3)
        }
        width = min(width, maxWidth)
        return CGRect(x: originX, y: top - height, width: width, height: height)
    }

    // MARK: - Signatures

    func startPlacingSignature(_ image: UIImage, onPage index: Int? = nil) {
        if let index { goTo(page: index) }
        let viewBounds = pdfView?.bounds ?? CGRect(x: 0, y: 0, width: 390, height: 700)
        let width = min(260, max(120, viewBounds.width * 0.45))
        mode = .sign
        pendingSignature = PlacedSignature(
            image: image,
            center: CGPoint(x: viewBounds.midX, y: viewBounds.midY - 40),
            width: width
        )
        activeSheet = nil
    }

    func cancelSignature() {
        pendingSignature = nil
        mode = .read
        dropHeldSteps()
    }

    /// Burns the pending signature into the page under `viewFrame`.
    func commitSignature(viewFrame: CGRect) {
        guard let pdfView, let signature = pendingSignature else { return }
        guard let page = pdfView.page(for: viewFrame.center, nearest: true) else {
            toast = .error(String(localized: "Move the signature over a page first."))
            return
        }
        let index = document.index(for: page)
        guard index >= 0, index < document.pageCount else { return }
        guard burn([(image: signature.image, rect: pdfView.convert(viewFrame, to: page))], into: page, at: index) else {
            toast = .error(String(localized: "The signature couldn't be placed. The page hasn't changed."))
            return
        }
        pendingSignature = nil
        mode = .read
        toast = .success(String(localized: "Signed"))
        Haptics.success()
        resumeHeldSteps()
    }

    /// Draws images into a page as one undoable step.
    private func burn(_ stamps: [(image: UIImage, rect: CGRect)], into page: PDFPage, at index: Int) -> Bool {
        let carried = Self.movableNotes(on: page)
        guard let replacement = withoutNotes(carried, on: page, { PDFService.page(page, stamping: stamps) }) else { return false }
        performSwaps([PageSwap(index: index, old: page, new: replacement, carried: carried)], name: String(localized: "Signature"))
        return true
    }

    /// Folio's own notes that can move to a redrawn page and stay editable.
    /// On a turned or cropped page they are drawn in instead, because the
    /// redrawn page is upright and their positions wouldn't match.
    private static func movableNotes(on page: PDFPage) -> [PDFAnnotation] {
        PageGeometry(page: page).isPlain ? page.annotations.filter(isUserAnnotation) : []
    }

    private func withoutNotes<T>(_ notes: [PDFAnnotation], on page: PDFPage, _ body: () -> T) -> T {
        notes.forEach(page.removeAnnotation)
        defer { notes.forEach(page.addAnnotation) }
        return body()
    }

    // MARK: - Page operations

    func rotate(pages indices: [Int], by degrees: Int) {
        let pages = indices.compactMap { document.page(at: $0) }
        guard !pages.isEmpty else { return }
        perform(String(localized: "Rotate"), structural: true, redo: {
            for page in pages { page.rotation = Self.normalizedRotation(page.rotation + degrees) }
        }, undo: {
            for page in pages { page.rotation = Self.normalizedRotation(page.rotation - degrees) }
        })
    }

    private static func normalizedRotation(_ value: Int) -> Int {
        ((value % 360) + 360) % 360
    }

    func delete(pages indices: [Int]) {
        let sorted = Array(Set(indices)).sorted()
        let pages = sorted.compactMap { document.page(at: $0) }
        guard !pages.isEmpty else { return }
        guard pages.count < document.pageCount else {
            toast = .info(String(localized: "A document needs at least one page."))
            return
        }
        perform(pages.count == 1 ? String(localized: "Delete page") : String(localized: "Delete pages"), structural: true, redo: { [self] in
            for index in sorted.reversed() { document.removePage(at: index) }
        }, undo: { [self] in
            for (index, page) in zip(sorted, pages) { document.insert(page, at: index) }
        })
    }

    func duplicate(page index: Int) {
        guard let page = document.page(at: index), let copy = page.copy() as? PDFPage else { return }
        if freeFilled.contains(page) { freeFilled.insert(copy) }
        insert(pages: [copy], at: index + 1, name: String(localized: "Duplicate page"))
    }

    func insertBlankPage(after index: Int) {
        let size = document.page(at: index)?.displaySize ?? PDFService.letterSize
        guard let page = PDFService.blankPage(size: size) else { return }
        insert(pages: [page], at: index + 1, name: String(localized: "Blank page"))
    }

    func insert(pages: [PDFPage], at index: Int, name: String) {
        guard !pages.isEmpty else { return }
        let position = min(max(0, index), document.pageCount)
        perform(name, structural: true, redo: { [self] in
            for (offset, page) in pages.enumerated() { document.insert(page, at: position + offset) }
        }, undo: { [self] in
            for _ in pages { document.removePage(at: position) }
        })
    }

    func insert(document other: PDFDocument, at index: Int, name: String) {
        let copies = other.allPages.compactMap { $0.copy() as? PDFPage }
        insert(pages: copies, at: index, name: name)
    }

    /// `newOrder[i]` is the current index of the page that should end up at `i`.
    func reorder(to newOrder: [Int]) {
        let pages = document.allPages
        let identity = Array(pages.indices)
        guard newOrder.count == pages.count, Set(newOrder) == Set(identity), newOrder != identity else { return }
        let apply: ([Int]) -> Void = { [self] order in
            for index in stride(from: document.pageCount - 1, through: 0, by: -1) {
                document.removePage(at: index)
            }
            for (position, original) in order.enumerated() {
                document.insert(pages[original], at: position)
            }
        }
        perform(String(localized: "Reorder pages"), structural: true, redo: { apply(newOrder) }, undo: { apply(identity) })
    }

    // MARK: - Sharing

    /// The whole document, or some of its pages, for the share review.
    func shareSource(pages: [Int]? = nil) -> ShareSource {
        let sorted = pages?.sorted()
        let title: String
        if let sorted {
            title = sorted.count == 1
                ? String(localized: "\(record.name), page \(sorted[0] + 1)")
                : String(localized: "\(record.name), \(sorted.count) pages")
        } else {
            title = record.name
        }
        let free = freeFillPages
        return ShareSource(
            title: title, pages: sorted, isSample: record.isSampleDocument, documentID: record.id,
            hasFreeAnswers: sorted.map { !Set($0).isDisjoint(with: free) } ?? !free.isEmpty
        ) { [weak self] in
            guard let self else { throw ExportProblem.cannotOpen }
            await self.saveNow()
            guard let data = self.snapshot() else { throw ExportProblem.cannotOpen }
            return data
        }
    }

    /// The document as it is now, for work that must not touch the open one.
    func snapshot() -> Data? { document.dataRepresentation() }

    /// The working file with its edits, notes and everything under them.
    func exportEditableOriginal() async {
        await saveEverything()
        do {
            exportItem = ShareItem(url: try library.shareableURL(for: record), title: record.name)
        } catch {
            toast = .error(String(localized: "The PDF couldn't be exported."))
        }
    }

    // MARK: - Adding pages from outside

    /// Inserts scanned or photographed pages. `index` defaults to right after
    /// the page being read.
    func appendPages(from images: [UIImage], recognizeText: Bool, pageSize: ScanPageSize, at index: Int? = nil) async {
        guard !images.isEmpty else { return }
        beginBusy(recognizeText ? String(localized: "Recognizing text…") : String(localized: "Adding pages…"), progress: 0)
        defer { endBusy() }
        do {
            let scanned = try await ScanPipeline.build(
                images: images,
                recognizeText: recognizeText,
                pageSize: pageSize
            ) { [weak self] value in
                self?.busyProgress = value
            }
            insert(document: scanned, at: index ?? (currentPageIndex + 1), name: String(localized: "Add pages"))
            endSample()
            toast = .success(scanned.pageCount == 1 ? String(localized: "1 page added") : String(localized: "\(scanned.pageCount) pages added"))
            Haptics.success()
        } catch {
            toast = .error(error.localizedDescription)
        }
    }

    func appendPages(fromPDFAt url: URL, at index: Int? = nil) {
        do {
            let other = try library.loadExternalPDF(at: url)
            insert(document: other, at: index ?? (currentPageIndex + 1), name: String(localized: "Merge"))
            endSample()
            toast = .success(other.pageCount == 1 ? String(localized: "1 page merged") : String(localized: "\(other.pageCount) pages merged"))
            Haptics.success()
        } catch {
            toast = .error(error.localizedDescription)
        }
    }

    /// The free sample stops being one when someone's own pages go in.
    private func endSample() {
        guard record.isSampleDocument else { return }
        library.endSample(record.id)
        if let fresh = library.document(id: record.id) { record = fresh }
    }

    // MARK: - Pro operations

    func recognizeText() async {
        let indices = document.pageIndices.filter { !(document.page(at: $0)?.hasText ?? true) }
        guard !indices.isEmpty else {
            toast = .info(String(localized: "Every page already has selectable text."))
            return
        }
        beginBusy(String(localized: "Recognizing text…"), progress: 0)
        defer { endBusy() }

        var swaps: [PageSwap] = []
        do {
            for (step, index) in indices.enumerated() {
                guard let page = document.page(at: index) else { continue }
                let carried = Self.movableNotes(on: page)
                isRedrawing = true
                carried.forEach(page.removeAnnotation)
                defer {
                    carried.forEach(page.addAnnotation)
                    isRedrawing = false
                }
                let image = await Task.detached(priority: .userInitiated) {
                    PDFService.render(page: page, scale: 2.5)
                }.value
                let lines = try await OCRService.recognize(image)
                let replacement = lines.isEmpty ? nil : PDFService.pageWithTextLayer(page: page, lines: lines)
                if let replacement {
                    swaps.append(PageSwap(index: index, old: page, new: replacement, carried: carried))
                }
                busyProgress = Double(step + 1) / Double(indices.count)
            }
        } catch {
            toast = .error(error.localizedDescription)
            return
        }

        guard !swaps.isEmpty else {
            toast = .info(String(localized: "No readable text was found."))
            return
        }
        performSwaps(swaps, name: String(localized: "Recognize text"))
        toast = .success(swaps.count == 1 ? String(localized: "Text recognized on 1 page") : String(localized: "Text recognized on \(swaps.count) pages"))
        Haptics.success()
    }

    /// Covers every chosen item, or changes nothing at all. Returns false when
    /// a page couldn't be redrawn.
    @discardableResult
    func applyRedactions(_ items: [RedactionCandidate]) async -> Bool {
        let selected = items.filter(\.isSelected)
        guard !selected.isEmpty else { return true }
        let grouped = Dictionary(grouping: selected, by: \.pageIndex).sorted { $0.key < $1.key }

        beginBusy(String(localized: "Blacking out…"), progress: 0)
        defer { endBusy() }

        var swaps: [PageSwap] = []
        var unsearchable = 0
        let reader = reader
        for (step, entry) in grouped.enumerated() {
            let index = entry.key
            let picture: PagePicture?
            var carried: [PDFAnnotation] = []
            let page = document.page(at: index)
            if let page {
                let rects = entry.value.flatMap(\.rects)
                // A note that touches a covered area is drawn in and covered
                // with it. Left on top, it would still show the words.
                carried = Self.movableNotes(on: page).filter { note in
                    !rects.contains { $0.insetBy(dx: -4, dy: -4).intersects(note.bounds) }
                }
                isRedrawing = true
                carried.forEach(page.removeAnnotation)
                picture = await Task.detached(priority: .userInitiated) {
                    PagePicture(page: page, covering: rects, reader: reader)
                }.value
                carried.forEach(page.addAnnotation)
                isRedrawing = false
            } else {
                picture = nil
            }
            guard let page, let picture, let replacement = picture.makePage() else {
                toast = .error(String(localized: "Page \(index + 1) couldn't be blacked out, so nothing was changed. Try again, or black it out by hand when you share."))
                return false
            }
            if picture.lines == nil { unsearchable += 1 }
            swaps.append(PageSwap(index: index, old: page, new: replacement, carried: carried))
            busyProgress = Double(step + 1) / Double(grouped.count)
        }

        performSwaps(swaps, name: String(localized: "Redact"))
        toast = .success(unsearchable == 0
            ? String(localized: "\(selected.count) blacked out")
            : String(localized: "\(selected.count) blacked out. Some pages can't be searched any more."))
        Haptics.success()
        return true
    }

    /// Looks for private text in a copy of the document.
    func findPrivateText(terms: [String]) async -> SafetyReport? {
        guard let data = snapshot() else { return nil }
        let reader = reader
        return await Task.detached(priority: .userInitiated) {
            PDFDocument(data: data).map { SafetyScanner(reader: reader).scan($0, customTerms: terms) }
        }.value
    }

    private struct PageSwap {
        let index: Int
        let old: PDFPage
        let new: PDFPage
        let carried: [PDFAnnotation]
    }

    private func performSwaps(_ swaps: [PageSwap], name: String) {
        for swap in swaps where freeFilled.contains(swap.old) { freeFilled.insert(swap.new) }
        perform(name, structural: true, redo: { [self] in
            withPreservedPosition {
                for swap in swaps {
                    for annotation in swap.carried {
                        swap.old.removeAnnotation(annotation)
                        swap.new.addAnnotation(annotation)
                    }
                    document.removePage(at: swap.index)
                    document.insert(swap.new, at: swap.index)
                }
            }
        }, undo: { [self] in
            withPreservedPosition {
                for swap in swaps {
                    for annotation in swap.carried {
                        swap.new.removeAnnotation(annotation)
                        swap.old.addAnnotation(annotation)
                    }
                    document.removePage(at: swap.index)
                    document.insert(swap.old, at: swap.index)
                }
            }
        })
    }

    // MARK: - Fill it for me

    struct FillItem: Identifiable {
        let spot: FormFieldSpot
        var value: String
        var isOn: Bool
        var owner: FormRoles.Owner = .mine
        var id: UUID { spot.id }
    }

    /// Every blank Folio recognised, and the pages it couldn't read.
    struct FormScan {
        var spots: [FormFieldSpot] = []
        var unreadPages: [Int] = []
        /// What was read from pages that are only a picture.
        var readText: [Int: String] = [:]
    }

    enum FillFocus: Equatable {
        case everything
        /// Only the signature or initials lines, from Ask Folio.
        case marks(ProfileField, pages: [Int])
    }

    /// What was added and what is still open, in plain numbers.
    struct FillSummary: Equatable {
        var added = 0
        var stillBlank: [String] = []
        var forOthers = 0
    }

    func detectFormFields() async -> [FormFieldSpot] {
        await scanForm().spots
    }

    /// Every blank in the document. Pages without a text layer are read with
    /// OCR on the fly. Cached until the document changes.
    func scanForm() async -> FormScan {
        if let cache = formCache, cache.version == contentVersion { return cache.scan }
        let version = contentVersion
        guard let data = snapshot() else { return FormScan() }
        let reader = reader
        var scan = await Task.detached(priority: .userInitiated) { () -> FormScan in
            guard let copy = PDFDocument(data: data) else { return FormScan() }
            var unread: [Int] = []
            var read: [Int: String] = [:]
            let spots = FormDetector.detect(in: copy) { index, page in
                guard let image = reader.render(page, 2), let lines = try? reader.recognize(image) else {
                    unread.append(index)
                    return []
                }
                let bounds = PageGeometry(page: page).displayBounds
                read[index] = PageText(lines: lines, size: bounds.size).string
                return FormDetector.ocrLines(lines, pageBounds: bounds)
            }
            return FormScan(spots: spots, unreadPages: unread, readText: read)
        }.value
        // The form fields found belong to the copy. Point at the same ones in
        // the open document.
        scan.spots = scan.spots.compactMap { spot in
            guard let widget = spot.widget else { return spot }
            guard let twin = document.page(at: spot.pageIndex)?.annotations.first(where: {
                Self.normalizedType(of: $0) == "Widget" && $0.fieldName == widget.fieldName && $0.bounds == widget.bounds
            }) else { return nil }
            return spot.pointing(at: twin)
        }
        if version == contentVersion { formCache = (version, scan) }
        return scan
    }

    /// Profile values for each blank. Other people's lines, unclear ones and
    /// blanks the profile can't answer start switched off.
    static func fillItems(for spots: [FormFieldSpot], profile: MeProfile, me: FormParty? = nil, today: Date = .now) -> [FillItem] {
        let roles = FormRoles(spots: spots, me: me)
        return spots.map { spot in
            let value = spot.datePart.map { profile.value(for: spot.field, part: $0, today: today) }
                ?? profile.value(for: spot.field, today: today)
            let owner = roles.owner(of: spot)
            return FillItem(spot: spot, value: value, isOn: owner == .mine && (spot.field.isMark || !value.isEmpty), owner: owner)
        }
    }

    private struct FillPagePlan {
        let index: Int
        let oldPage: PDFPage
        var newPage: PDFPage?
        var carried: [PDFAnnotation] = []
        var texts: [PDFAnnotation] = []
        var widgets: [(annotation: PDFAnnotation, old: String?, new: String)] = []
    }

    /// Types the values, places signature and initials, all as one undoable
    /// step. Returns how many blanks were filled. `asFreeForm` marks the pages
    /// as filled with the free first form.
    @discardableResult
    func applyFill(_ items: [FillItem], signature: UIImage?, initials: UIImage?, asFreeForm: Bool = false) -> Int {
        let chosen = items.filter { $0.isOn && ($0.spot.field.isMark || !$0.value.trimmed.isEmpty) }
        guard !chosen.isEmpty else { return 0 }

        var plans: [FillPagePlan] = []
        var filled = 0
        let grouped = Dictionary(grouping: chosen, by: \.spot.pageIndex).sorted { $0.key < $1.key }
        for (index, pageItems) in grouped {
            guard let page = document.page(at: index) else { continue }
            let geometry = PageGeometry(page: page)
            let visible = geometry.isPlain ? page.bounds(for: .cropBox) : geometry.displayBounds
            var plan = FillPagePlan(index: index, oldPage: page)
            var stamps: [(image: UIImage, rect: CGRect)] = []
            for item in pageItems {
                if item.spot.field.isMark {
                    let isInitials = item.spot.field == .initials
                    guard let image = isInitials ? initials : signature else { continue }
                    let rect = FormFiller.markRect(for: image, in: item.spot.rect, isInitials: isInitials, pageBounds: visible)
                    stamps.append((image, geometry.isPlain ? rect : geometry.pageRect(rect)))
                } else if let widget = item.spot.widget {
                    plan.widgets.append((widget, widget.widgetStringValue, item.value.trimmed))
                } else {
                    plan.texts.append(FormFiller.textAnnotation(item.value.trimmed, in: item.spot.rect, visible: visible))
                }
            }
            // Marks are drawn in, with any typed form-field values, so they
            // show in every viewer. A turned page is redrawn upright for text
            // too, or the answers would come out sideways.
            if !stamps.isEmpty || (!geometry.isPlain && !plan.texts.isEmpty) {
                plan.carried = Self.movableNotes(on: page)
                for change in plan.widgets { change.annotation.widgetStringValue = change.new }
                plan.newPage = withoutNotes(plan.carried, on: page) { PDFService.page(page, stamping: stamps) }
                for change in plan.widgets { change.annotation.widgetStringValue = change.old }
                guard plan.newPage != nil else {
                    toast = .error(String(localized: "Page \(index + 1) couldn't be filled in, so nothing was changed."))
                    return 0
                }
            }
            filled += stamps.count + plan.widgets.count + plan.texts.count
            plans.append(plan)
        }
        guard filled > 0 else { return 0 }

        let structural = plans.contains { $0.newPage != nil }
        // A redrawn page carries its own mark for good. A page that is typed
        // on in place gets one, and loses it again if this is undone.
        for plan in plans {
            if let newPage = plan.newPage, asFreeForm || freeFilled.contains(plan.oldPage) { freeFilled.insert(newPage) }
        }
        let marks = asFreeForm ? plans.filter { $0.newPage == nil && !freeFilled.contains($0.oldPage) }.map(\.oldPage) : []
        perform(String(localized: "Fill form"), structural: structural, redo: { [self] in
            freeFilled.formUnion(marks)
            let apply = {
                for plan in plans {
                    if let newPage = plan.newPage {
                        for annotation in plan.carried {
                            plan.oldPage.removeAnnotation(annotation)
                            newPage.addAnnotation(annotation)
                        }
                        self.document.removePage(at: plan.index)
                        self.document.insert(newPage, at: plan.index)
                    } else {
                        for change in plan.widgets { change.annotation.widgetStringValue = change.new }
                    }
                    let target = plan.newPage ?? plan.oldPage
                    plan.texts.forEach(target.addAnnotation)
                }
            }
            if structural { withPreservedPosition(apply) } else { apply() }
        }, undo: { [self] in
            freeFilled.subtract(marks)
            let revert = {
                for plan in plans.reversed() {
                    let target = plan.newPage ?? plan.oldPage
                    plan.texts.forEach(target.removeAnnotation)
                    if let newPage = plan.newPage {
                        for annotation in plan.carried {
                            newPage.removeAnnotation(annotation)
                            plan.oldPage.addAnnotation(annotation)
                        }
                        self.document.removePage(at: plan.index)
                        self.document.insert(plan.oldPage, at: plan.index)
                    } else {
                        for change in plan.widgets { change.annotation.widgetStringValue = change.old }
                    }
                }
            }
            if structural { withPreservedPosition(revert) } else { revert() }
        })
        let filledIDs = Set(chosen.map(\.id))
        fillSummary = FillSummary(
            added: filled,
            stillBlank: items.filter { !filledIDs.contains($0.id) && $0.owner == .mine }.map(\.spot.label),
            forOthers: items.filter { !filledIDs.contains($0.id) && $0.owner != .mine }.count
        )
        return filled
    }

    // MARK: - Brief

    func loadBrief() {
        guard brief == nil, briefTask == nil else { return }
        briefTask = Task { [weak self] in
            guard let self else { return }
            let scan = await self.scanForm()
            // Read away from the screen, so from a copy: the open document can
            // be edited meanwhile.
            let document = self.snapshot().flatMap(PDFDocument.init(data:)) ?? self.document
            let result = await DocumentBriefer.brief(for: document, spots: scan.spots, readText: scan.readText)
            guard !Task.isCancelled else { return }
            self.brief = result
            self.noteUnfinishedBlanks(result.blankCount)
            self.briefTask = nil
        }
    }

    /// Re-reads the blanks and sign lines after edits, keeping the summary.
    func refreshBriefCounts() async {
        guard var current = brief else { return }
        let spots = await detectFormFields()
        let roles = FormRoles(spots: spots, me: formParty)
        current.blankCount = spots.filter { roles.owner(of: $0) != .someoneElse }.count
        current.signPages = Array(Set(spots.filter { $0.field.isMark && roles.owner(of: $0) != .someoneElse }.map(\.pageIndex))).sorted()
        current.pageCount = pageCount
        brief = current
        noteUnfinishedBlanks(current.blankCount)
    }

    /// Lets the home screen show forms that were started and not finished.
    private func noteUnfinishedBlanks(_ count: Int) {
        guard record.hasOriginalBackup, record.pendingBlanks ?? 0 != count else { return }
        library.setPendingBlanks(count, for: record.id)
        if let fresh = library.document(id: record.id) { record = fresh }
    }

    // MARK: - Ask Folio

    struct CommandContext {
        var profile: MeProfile
        var signature: UIImage?
        var initials: UIImage?
    }

    private struct HeldSteps {
        var commands: [FolioCommand]
        var context: CommandContext
    }

    var hasHeldSteps: Bool { heldSteps != nil }

    /// Runs the steps in order and returns one short line per step. A step
    /// that needs the person to look first, such as several signatures, opens
    /// that screen and leaves the rest waiting until they confirm.
    func run(_ commands: [FolioCommand], context: CommandContext) async -> [String] {
        heldSteps = nil
        var log: [String] = []
        for (position, command) in commands.enumerated() {
            let rest = Array(commands[(position + 1)...])
            switch command {
            case .fillForm:
                guard await !detectFormFields().isEmpty else {
                    log.append(String(localized: "No blanks found"))
                    continue
                }
                hold(rest, context)
                openFill(.everything)
                return log

            case .sign(let pages), .initial(let pages):
                var isInitials = false
                if case .initial = command { isInitials = true }
                guard let image = isInitials ? context.initials : context.signature else {
                    log.append(isInitials
                        ? String(localized: "Add your initials in My details first")
                        : String(localized: "Create a signature first"))
                    return log
                }
                let field: ProfileField = isInitials ? .initials : .signature
                let all = await detectFormFields()
                let roles = FormRoles(spots: all, me: formParty)
                let lines = all.filter { $0.field == field && (pages.isEmpty || pages.contains($0.pageIndex)) && roles.owner(of: $0) != .someoneElse }
                // Pages that were named and have no line come after the others.
                let bare = pages.filter { page in !lines.contains { $0.pageIndex == page } }
                let later: [FolioCommand] = bare.isEmpty ? [] : [isInitials ? .initial(pages: bare) : .sign(pages: bare)]
                if lines.isEmpty {
                    // No line to sign on. Folio never picks a spot itself.
                    let page = bare.first ?? currentPageIndex
                    let others = Array(bare.dropFirst())
                    hold((others.isEmpty ? [] : [isInitials ? .initial(pages: others) : .sign(pages: others)]) + rest, context)
                    startPlacingSignature(image, onPage: page)
                    toast = .info(String(localized: "Folio found no line for this on page \(page + 1). Drag it where it belongs, then tap Place."))
                    return log
                }
                guard lines.count == 1, let line = lines.first, roles.owner(of: line) == .mine else {
                    hold(later + rest, context)
                    openFill(.marks(field, pages: pages))
                    return log
                }
                let count = applyFill([FillItem(spot: line, value: "", isOn: true)], signature: isInitials ? nil : image, initials: isInitials ? image : nil)
                guard count == 1 else { return log }
                log.append(isInitials
                    ? String(localized: "Initialed “\(line.label)” on page \(line.pageIndex + 1)")
                    : String(localized: "Signed “\(line.label)” on page \(line.pageIndex + 1)"))
                if !later.isEmpty {
                    return log + (await run(later + rest, context: context))
                }

            case .redact(let target):
                let found = await redactionCandidates(matching: target, profile: context.profile)
                guard !found.candidates.isEmpty else {
                    log.append(found.problemPages.isEmpty
                        ? String(localized: "“\(target)” wasn't found")
                        : String(localized: "“\(target)” wasn't found, and some pages couldn't be read"))
                    continue
                }
                // A half-done redaction must not flow on into sharing.
                guard await applyRedactions(found.candidates) else { return log }
                log.append(found.problemPages.isEmpty
                    ? String(localized: "Blacked out \(found.candidates.count)")
                    : String(localized: "Blacked out \(found.candidates.count). Some pages couldn't be read"))

            case .deletePages(let pages):
                let before = pageCount
                delete(pages: pages)
                let removed = before - pageCount
                log.append(removed == 0 ? String(localized: "Kept every page") : removed == 1 ? String(localized: "Deleted 1 page") : String(localized: "Deleted \(removed) pages"))

            case .rotatePages(let pages, let degrees):
                rotate(pages: pages, by: degrees)
                log.append(String(localized: "Rotated \(FolioCommand.describe(pages))"))

            case .goToPage(let page):
                goTo(page: page)
                log.append(String(localized: "Page \(page + 1)"))

            case .find(let text):
                isFinding = true
                findQuery = text
                find(text)
                log.append(String(localized: "Searching for “\(text)”"))

            case .shareSafely:
                // Sharing always ends with the person looking at the copy.
                shareSource = shareSource()
                return log

            case .recognizeText:
                await recognizeText()

            case .addBlankPage:
                insertBlankPage(after: currentPageIndex)
                log.append(String(localized: "Added a blank page"))
            }
        }
        await refreshBriefCounts()
        return log
    }

    func openFill(_ focus: FillFocus) {
        fillFocus = focus
        activeSheet = .fillForm
    }

    private func hold(_ commands: [FolioCommand], _ context: CommandContext) {
        heldSteps = commands.isEmpty ? nil : HeldSteps(commands: commands, context: context)
    }

    /// Carries on after the person confirmed the step that was waiting.
    func resumeHeldSteps() {
        guard let held = heldSteps else { return }
        heldSteps = nil
        Task {
            // Let the screen that was confirmed finish closing.
            try? await Task.sleep(for: .milliseconds(450))
            let log = await run(held.commands, context: held.context)
            if !log.isEmpty { toast = .success(log.joined(separator: " · ")) }
        }
    }

    /// The person backed out, so nothing after that step may run either.
    func dropHeldSteps() {
        guard heldSteps != nil else { return }
        heldSteps = nil
        toast = .info(String(localized: "Stopped there. The steps after it weren't done."))
    }

    /// "account number" → account numbers; "my name" → the profile name;
    /// anything else is searched as written.
    func redactionCandidates(matching target: String, profile: MeProfile) async -> SafetyReport {
        let lower = target.lowercased()
        let kindWords: [(String, RedactionCandidate.Kind)] = [
            ("social security", .idNumber), ("ssn", .idNumber), ("id number", .idNumber), ("passport", .idNumber), ("身份证", .idNumber), ("护照", .idNumber), ("卡号", .cardNumber), ("账号", .accountNumber), ("账户", .accountNumber), ("电话", .phone), ("手机", .phone), ("邮箱", .email), ("地址", .address),
            ("card", .cardNumber), ("account", .accountNumber), ("e-mail", .email), ("email", .email),
            ("phone", .phone), ("address", .address), ("link", .url), ("url", .url),
        ]
        let kinds = Set(kindWords.filter { lower.contains($0.0) }.map(\.1))
        var term = target
        if kinds.isEmpty, lower == "name" || lower == "my name", !profile.fullName.trimmed.isEmpty {
            term = profile.fullName.trimmed
        }
        guard var report = await findPrivateText(terms: kinds.isEmpty ? [term] : []) else { return SafetyReport() }
        report.candidates = report.candidates
            .filter { kinds.isEmpty ? $0.kind == .custom : kinds.contains($0.kind) }
            .map { candidate in
                var chosen = candidate
                chosen.isSelected = true
                return chosen
            }
        return report
    }

    // MARK: - Busy state

    private func beginBusy(_ message: String, progress: Double?) {
        busyMessage = message
        busyProgress = progress
        isBusy = true
    }

    private func endBusy() {
        isBusy = false
        busyProgress = nil
    }

    // MARK: - Persistence

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await self?.saveNow()
        }
    }

    func saveNow() async {
        saveTask?.cancel()
        saveTask = nil
        guard hasUnsavedChanges, !isSaving else { return }
        // Another window has this document now. Work that was still running
        // here must not be written over what was done there.
        guard !isRetired, library.editors[record.id].map({ $0 === self }) ?? true else {
            hasUnsavedChanges = false
            return
        }
        guard !isRedrawing else {
            scheduleSave()
            return
        }
        isSaving = true
        hasUnsavedChanges = false
        do {
            record = try await library.persist(document, for: record.id)
            couldNotSave = false
        } catch {
            isSaving = false
            couldNotSave = true
            hasUnsavedChanges = true
            toast = .error(String(localized: "Couldn't save: \(error.localizedDescription)"))
            return
        }
        isSaving = false
        // Something changed while the file was being written.
        if hasUnsavedChanges { scheduleSave() }
    }

    /// Waits until nothing is left to write.
    func saveEverything() async {
        var failures = 0
        while hasUnsavedChanges || isSaving, failures < 3, !Task.isCancelled {
            // A save under way always ends, however large the file.
            if !isSaving, !isRedrawing {
                await saveNow()
                if couldNotSave { failures += 1 }
            }
            if hasUnsavedChanges || isSaving { try? await Task.sleep(for: .milliseconds(50)) }
        }
    }

    /// Finishes what is under way here, then writes everything. False when it
    /// couldn't be saved.
    func handOver() async -> Bool {
        while isBusy, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        await saveEverything()
        return !isBusy && !hasUnsavedChanges && !isSaving
    }

    func retire() {
        saveTask?.cancel()
        isRetired = true
    }

    func rename(to newName: String) {
        library.rename(record.id, to: newName)
        if let fresh = library.document(id: record.id) { record = fresh }
    }

    func revertToOriginal() async {
        beginBusy(String(localized: "Restoring original…"), progress: nil)
        defer { endBusy() }
        // A save that is under way, or waiting, would put the edits back.
        while isSaving { try? await Task.sleep(for: .milliseconds(50)) }
        saveTask?.cancel()
        let hadChanges = hasUnsavedChanges
        hasUnsavedChanges = false
        do {
            let restored = try await library.revertToOriginal(record.id)
            document = restored
            pdfView?.document = restored
            undoStack.removeAll()
            redoStack.removeAll()
            freeFilled.removeAll()
            formCache = nil
            thumbnailCache.removeAllObjects()
            pageCount = restored.pageCount
            contentVersion += 1
            hasUnsavedChanges = false
            if let fresh = library.document(id: record.id) { record = fresh }
            toast = .success(String(localized: "Original restored"))
            Haptics.success()
        } catch {
            if hadChanges {
                hasUnsavedChanges = true
                scheduleSave()
            }
            toast = .error(error.localizedDescription)
        }
    }
}
