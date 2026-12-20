import PDFKit
import UIKit

/// Something to cover on a page before it is shared.
struct Blackout: Equatable {
    /// Areas in page space.
    let rects: [CGRect]
    /// The words being removed, when Folio knows them.
    var text: String?
}

enum ExportProblem: LocalizedError, Equatable {
    case cannotOpen
    case page(Int)
    case notEnoughSpace
    case cannotSave
    case failedCheck

    var errorDescription: String? {
        switch self {
        case .cannotOpen:
            return String(localized: "Folio couldn't open this document to copy it. No file was made.")
        case .page(let index):
            return String(localized: "Page \(index + 1) couldn't be prepared, so Folio stopped. No file was made, and your document hasn't changed.")
        case .notEnoughSpace:
            return String(localized: "There isn't enough free space on this device to make the copy. Free up some space, then try again.")
        case .cannotSave:
            return String(localized: "The copy couldn't be saved. No file was made, and your document hasn't changed.")
        case .failedCheck:
            return String(localized: "Folio checked the finished copy and something you asked to remove could still be there. The copy was deleted.")
        }
    }
}

/// A finished copy that passed its checks.
struct ExportedFile: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let title: String
    let pageCount: Int
    let byteCount: Int64
    /// Pages that became pictures, so nothing under them is left.
    let picturePages: [Int]
    /// Picture pages whose words couldn't be read back in.
    let unsearchablePages: [Int]
}

/// Turns a page into a picture with areas covered. The words underneath are
/// not carried over; only what can still be read in the picture is put back
/// as searchable text.
struct PagePicture {
    let image: UIImage
    let lines: [RecognizedLine]?
    let displaySize: CGSize

    static let scale: CGFloat = 200.0 / 72.0
    /// How far a cover reaches past the text, in points.
    static let margin: CGFloat = 2

    init?(page: PDFPage, covering rects: [CGRect], reader: PageReader) {
        let geometry = PageGeometry(page: page)
        guard geometry.displaySize.width > 0, geometry.displaySize.height > 0,
              let base = reader.render(page, Self.scale) else { return nil }
        let pixels = CGSize(width: base.width, height: base.height)
        let ratio = pixels.width / geometry.displaySize.width
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let covered = UIGraphicsImageRenderer(size: pixels, format: format).image { context in
            UIImage(cgImage: base).draw(in: CGRect(origin: .zero, size: pixels))
            UIColor.black.setFill()
            for rect in rects {
                let shown = geometry.displayRect(rect).insetBy(dx: -Self.margin, dy: -Self.margin)
                context.cgContext.fill(CGRect(
                    x: shown.minX * ratio, y: (geometry.displaySize.height - shown.maxY) * ratio,
                    width: shown.width * ratio, height: shown.height * ratio
                ).integral)
            }
        }
        guard let data = covered.jpegData(compressionQuality: 0.85), let image = UIImage(data: data), let cgImage = covered.cgImage else { return nil }
        self.image = image
        displaySize = geometry.displaySize
        lines = (try? reader.recognize(cgImage))?.map(\.recognized)
    }

    func makePage() -> PDFPage? {
        PDFService.imagePage(image, size: displaySize, lines: lines)
    }

    func draw(in context: CGContext) {
        let bounds = CGRect(origin: .zero, size: displaySize)
        image.draw(in: bounds)
        if let lines, !lines.isEmpty { OCRService.drawInvisibleText(lines, in: context, imageRect: bounds) }
    }
}

/// Makes the copy that leaves the device. It works on its own snapshot of the
/// document, writes everything or nothing, then opens the finished file and
/// checks it before anyone can share it.
struct ProtectedExport {
    struct Plan {
        var title: String
        /// Pages to include, in order. Nil means all of them.
        var pages: [Int]?
        /// What to cover, by page in the source document.
        var blackouts: [Int: [Blackout]] = [:]
        /// Pages to turn into pictures because text is hidden in them.
        var picturePages: Set<Int> = []
    }

    var reader: PageReader = .live
    var freeSpace: () -> Int64? = {
        try? FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }
    /// For tests: a chance to damage the file before it is checked.
    var beforeCheck: (URL) -> Void = { _ in }

    /// Runs on the calling thread; call it off the main one. Throws
    /// `ExportProblem`, or `CancellationError` when the task was cancelled.
    func run(_ data: Data, plan: Plan, progress: (Double) -> Void = { _ in }) throws -> ExportedFile {
        guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else { throw ExportProblem.cannotOpen }
        let indices = plan.pages ?? Array(document.pageIndices)
        guard !indices.isEmpty, indices.allSatisfy(document.pageIndices.contains) else { throw ExportProblem.cannotOpen }
        let pictures = Set(plan.blackouts.filter { !$0.value.isEmpty }.keys).union(plan.picturePages)
        let needed = Int64(data.count) * 2 + Int64(pictures.count) * 4_000_000 + 10_000_000
        if let free = freeSpace(), free < needed { throw ExportProblem.notEnoughSpace }

        let folder: URL
        do { folder = try ShareFolder.make() } catch { throw ExportProblem.cannotSave }
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: folder) } }
        let draft = folder.appendingPathComponent("draft.pdf")

        var problem: Error?
        var unsearchable: [Int] = []
        let format = UIGraphicsPDFRendererFormat()
        // Only the title is written. The author, the app that made the
        // original and its keywords stay behind.
        format.documentInfo = [kCGPDFContextTitle as String: plan.title]
        do {
            try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: PDFService.letterSize), format: format).writePDF(to: draft) { context in
                for (step, index) in indices.enumerated() {
                    if Task.isCancelled { problem = CancellationError(); return }
                    let drawn = autoreleasepool {
                        draw(index, of: document, plan: plan, asPicture: pictures.contains(index), in: context, unsearchable: &unsearchable)
                    }
                    guard drawn else { problem = ExportProblem.page(index); return }
                    progress(Double(step + 1) / Double(indices.count) * 0.9)
                }
            }
        } catch {
            throw ExportProblem.cannotSave
        }
        if let problem { throw problem }

        beforeCheck(draft)
        try check(draft, against: document, indices: indices, plan: plan)
        if Task.isCancelled { throw CancellationError() }
        let url = folder.appendingPathComponent(ShareFolder.fileName(for: plan.title))
        do { try FileManager.default.moveItem(at: draft, to: url) } catch { throw ExportProblem.cannotSave }
        finished = true
        progress(1)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ExportedFile(
            url: url, title: plan.title, pageCount: indices.count, byteCount: Int64(size),
            picturePages: indices.filter(pictures.contains), unsearchablePages: unsearchable
        )
    }

    private func draw(
        _ index: Int, of document: PDFDocument, plan: Plan, asPicture: Bool,
        in context: UIGraphicsPDFRendererContext, unsearchable: inout [Int]
    ) -> Bool {
        guard let page = document.page(at: index) else { return false }
        let size = PageGeometry(page: page).displaySize
        guard size.width > 0, size.height > 0 else { return false }
        let bounds = CGRect(origin: .zero, size: size)
        if asPicture {
            let rects = (plan.blackouts[index] ?? []).flatMap(\.rects)
            guard let picture = PagePicture(page: page, covering: rects, reader: reader) else { return false }
            if picture.lines == nil { unsearchable.append(index) }
            context.beginPage(withBounds: bounds, pageInfo: [:])
            picture.draw(in: context.cgContext)
        } else {
            // Flatten first: a page PDFKit can't redraw must stop the export,
            // not become a blank sheet.
            guard let flat = reader.flatten(page) else { return false }
            context.beginPage(withBounds: bounds, pageInfo: [:])
            PDFService.draw(flat, size: size, in: context.cgContext)
        }
        return true
    }

    /// Opens the written file as the person receiving it would.
    private func check(_ url: URL, against source: PDFDocument, indices: [Int], plan: Plan) throws {
        guard let result = PDFDocument(url: url), result.pageCount == indices.count else { throw ExportProblem.cannotSave }
        for (position, index) in indices.enumerated() {
            guard let page = result.page(at: position), let original = source.page(at: index) else { throw ExportProblem.cannotSave }
            let geometry = PageGeometry(page: original)
            let size = page.bounds(for: .mediaBox).size
            guard abs(size.width - geometry.displaySize.width) < 1.5, abs(size.height - geometry.displaySize.height) < 1.5,
                  page.annotations.isEmpty else { throw ExportProblem.failedCheck }
            guard let covers = plan.blackouts[index], !covers.isEmpty else { continue }
            guard let image = PDFService.render(page: page, scale: 1.5).cgImage,
                  let bitmap = PageBitmap(image, displaySize: geometry.displaySize) else { throw ExportProblem.failedCheck }
            let text = PageText(page: page)
            for cover in covers {
                for rect in cover.rects.map(geometry.displayRect) {
                    let inside = rect.insetBy(dx: min(1, rect.width / 4), dy: min(1, rect.height / 4)).intersection(geometry.displayBounds)
                    guard !inside.isEmpty else { continue }
                    guard let greys = bitmap.greys(in: inside), greys.upperBound < 90 else { throw ExportProblem.failedCheck }
                    if let removed = cover.text.map(Self.essence), removed.count >= 4,
                       Self.essence(text.within(rect)).contains(removed) { throw ExportProblem.failedCheck }
                }
            }
        }
    }

    private static func essence(_ text: String) -> String {
        text.foldingWidth.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

/// Files waiting to be handed to another app. Each gets its own folder, and
/// they are deleted when sharing ends and again when Folio next starts.
enum ShareFolder {
    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Share", isDirectory: true) }

    static func make() throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return folder
    }

    static func remove(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }

    static func fileName(for title: String) -> String {
        let cleaned = title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:\0").union(.newlines)).joined(separator: "-")
            .trimmed
        let base = cleaned.drop { $0 == "." }
        return (base.isEmpty ? String(localized: "Document") : String(base.prefix(100))) + ".pdf"
    }
}
