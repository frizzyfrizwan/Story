import PDFKit
import SwiftUI

/// A document, or some of its pages, on its way out of Folio.
struct ShareSource: Identifiable {
    let id = UUID()
    let title: String
    /// Pages to send, in order. Nil means all of them.
    let pages: [Int]?
    /// Folio's practice form: every step is free on it.
    let isSample: Bool
    /// The document this comes from, and whether these pages hold answers
    /// added with the free first form.
    var documentID: UUID?
    var hasFreeAnswers = false
    /// The document as it is now. Called once, off the main thread is fine.
    let load: () async throws -> Data
}

/// Check, choose, build, look, send. The document itself is never changed:
/// everything happens to a copy.
@MainActor @Observable
final class ShareReviewModel {
    enum Stage: Equatable {
        case checking
        case review
        case building
        case ready(ExportedFile)
        case failed(String)
    }

    let source: ShareSource
    private(set) var stage: Stage = .checking
    private(set) var progress: Double = 0
    private(set) var report = SafetyReport()
    /// Found items to black out. Nothing starts chosen: the person decides.
    var chosen: Set<UUID> = []
    /// Boxes drawn by hand, in page space, by page.
    var drawn: [Int: [CGRect]] = [:]
    /// A copy to show pages from. Never written.
    private(set) var preview: PDFDocument?

    var scanner = SafetyScanner()
    var exporter = ProtectedExport()
    private var data: Data?
    private var work: Task<Void, Never>?
    private var isHandedOver = false

    init(source: ShareSource) {
        self.source = source
    }

    var pageIndices: [Int] { source.pages ?? Array(0..<(preview?.pageCount ?? 0)) }
    var drawnCount: Int { drawn.values.reduce(0) { $0 + $1.count } }

    /// Finding and removing things automatically is Folio Pro. Drawing boxes
    /// by hand is always free.
    var usesAutomaticRemoval: Bool { !chosen.isEmpty }

    func start() {
        guard work == nil, stage == .checking else { return }
        work = Task {
            do {
                let data = try await source.load()
                self.data = data
                preview = PDFDocument(data: data)
                let scanner = scanner
                let pages = source.pages
                let report = await Task.detached(priority: .userInitiated) { () -> SafetyReport? in
                    guard let document = PDFDocument(data: data) else { return nil }
                    return scanner.scan(document, pages: pages) { value in
                        Task { @MainActor in self.progress = value }
                    }
                }.value
                guard !Task.isCancelled else { return }
                guard let report else { throw ExportProblem.cannotOpen }
                self.report = report
                stage = .review
            } catch {
                guard !Task.isCancelled else { return }
                stage = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            work = nil
        }
    }

    func plan() -> ProtectedExport.Plan {
        var plan = ProtectedExport.Plan(title: source.title, pages: source.pages)
        for candidate in report.candidates where chosen.contains(candidate.id) {
            plan.blackouts[candidate.pageIndex, default: []].append(Blackout(rects: candidate.rects, text: candidate.text))
        }
        for (page, boxes) in drawn where !boxes.isEmpty {
            plan.blackouts[page, default: []].append(contentsOf: boxes.map { Blackout(rects: [$0]) })
        }
        plan.picturePages = Set(report.pagesWithHiddenText)
        return plan
    }

    func build() {
        guard let data, work == nil else { return }
        stage = .building
        progress = 0
        let plan = plan()
        let exporter = exporter
        work = Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<ExportedFile, Error> in
                Result {
                    try exporter.run(data, plan: plan) { value in
                        Task { @MainActor in self.progress = value }
                    }
                }
            }.value
            work = nil
            guard !Task.isCancelled else {
                stage = .review
                return
            }
            switch result {
            case .success(let file):
                stage = .ready(file)
                #if DEBUG
                TaskLog.note(.copyMade)
                #endif
            case .failure(is CancellationError): stage = .review
            case .failure(let error):
                #if DEBUG
                TaskLog.note(.failed(.export))
                #endif
                stage = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    /// Stops checking or building. A half-made copy is deleted.
    func cancel() {
        work?.cancel()
    }

    /// Back to the choices; the finished copy is thrown away.
    func change() {
        discardFile()
        stage = data == nil ? .checking : .review
        if data == nil { start() }
    }

    func retry() {
        discardFile()
        if data == nil || report.pages.isEmpty {
            stage = .checking
            start()
        } else {
            build()
        }
    }

    /// Deletes the copy waiting to be shared, if any.
    func discardFile() {
        if case .ready(let file) = stage { ShareFolder.remove(file.url) }
    }

    /// Call with what the share sheet or the file picker reported. Only a
    /// copy that really went somewhere counts, and only once: a share sheet
    /// can report the same file twice. Returns true when it counted.
    func handOver(_ completed: Bool, settings: AppSettings, offer: FirstFormOffer, isPro: Bool) -> Bool {
        guard completed, case .ready = stage, !isHandedOver else { return false }
        isHandedOver = true
        if !source.isSample {
            settings.noteFinishedExport()
            offer.noteFinished(source.documentID, hasFreeAnswers: source.hasFreeAnswers, isPro: isPro)
        }
        return true
    }

    func boxes(on page: Int) -> [CGRect] { drawn[page] ?? [] }

    func setBoxes(_ boxes: [CGRect], on page: Int) {
        drawn[page] = boxes.isEmpty ? nil : boxes
    }
}
