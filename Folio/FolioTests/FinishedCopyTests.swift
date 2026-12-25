import PDFKit
import XCTest
@testable import Folio

/// Opens a finished, blacked-out copy the way a stranger could: by search,
/// by reading every object in the file, and by looking at the page.
@MainActor
final class FinishedCopyTests: XCTestCase {
    private var library: LibraryStore!
    private var created: [UUID] = []

    override func setUp() async throws { library = LibraryStore() }
    override func tearDown() async throws { created.forEach(library.delete) }

    /// Everything stored in a PDF: decoded streams, strings and names.
    private final class Inside {
        var streams: [Data] = []
        var strings: [String] = []
        var names: Set<String> = []
        private var seen: Set<UnsafeRawPointer> = []

        init(_ url: URL) throws {
            let document = try XCTUnwrap(CGPDFDocument(url as CFURL))
            if let catalog = document.catalog { read(catalog) }
            if let info = document.info { read(info) }
        }

        private func read(_ dictionary: CGPDFDictionaryRef) {
            guard seen.insert(unsafeBitCast(dictionary, to: UnsafeRawPointer.self)).inserted else { return }
            CGPDFDictionaryApplyBlock(dictionary, { key, object, _ in
                self.names.insert(String(cString: key))
                self.read(object)
                return true
            }, nil)
        }

        private func read(_ object: CGPDFObjectRef) {
            switch CGPDFObjectGetType(object) {
            case .dictionary:
                var value: CGPDFDictionaryRef?
                if CGPDFObjectGetValue(object, .dictionary, &value), let value { read(value) }
            case .array:
                var value: CGPDFArrayRef?
                guard CGPDFObjectGetValue(object, .array, &value), let value, seen.insert(unsafeBitCast(value, to: UnsafeRawPointer.self)).inserted else { return }
                for index in 0..<CGPDFArrayGetCount(value) {
                    var item: CGPDFObjectRef?
                    if CGPDFArrayGetObject(value, index, &item), let item { read(item) }
                }
            case .stream:
                var value: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &value), let value, seen.insert(unsafeBitCast(value, to: UnsafeRawPointer.self)).inserted else { return }
                var format = CGPDFDataFormat.raw
                if let data = CGPDFStreamCopyData(value, &format) { streams.append(data as Data) }
                if let dictionary = CGPDFStreamGetDictionary(value) { read(dictionary) }
            case .string:
                var value: CGPDFStringRef?
                if CGPDFObjectGetValue(object, .string, &value), let value, let text = CGPDFStringCopyTextString(value) { strings.append(text as String) }
            default: break
            }
        }

        func contains(_ text: String) -> Bool {
            let forms = [Data(text.utf8), text.data(using: .utf16BigEndian) ?? Data()]
            return strings.contains { $0.contains(text) } || streams.contains { stream in forms.contains { stream.range(of: $0) != nil } }
        }
    }

    private func occurrences(of text: String, in data: Data) -> Int {
        var count = 0, start = data.startIndex
        while let range = data.range(of: Data(text.utf8), in: start..<data.endIndex) { count += 1; start = range.upperBound }
        return count
    }

    /// Fills and signs the sample, then blacks out the account number.
    private func finishedCopy() async throws -> (copy: URL, source: PDFDocument, account: RedactionCandidate) {
        let document = SampleForm.english()
        document.documentAttributes = [PDFDocumentAttribute.authorAttribute: "Jane Appleseed", PDFDocumentAttribute.subjectAttribute: "Flat 4B"]
        let record = try await library.add(document: document, name: "Copy \(UUID().uuidString.prefix(5))", isScanned: false)
        created.append(record.id)
        let model = EditorViewModel(record: record, document: document, library: library)
        let spots = await model.detectFormFields()
        let signature = try XCTUnwrap(SignaturePadView.renderTyped("Jane Appleseed")).trimmedToOpaqueBounds()
        model.applyFill(EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english)), signature: signature, initials: signature)
        let account = try XCTUnwrap(SafetyScanner().scan(document).candidates.first { $0.text.contains("0042-7781-3309") })
        var plan = ProtectedExport.Plan(title: "Rental application")
        plan.blackouts[account.pageIndex] = [Blackout(rects: account.rects, text: account.text)]
        let file = try ProtectedExport().run(XCTUnwrap(document.dataRepresentation()), plan: plan)
        addTeardownBlock { ShareFolder.remove(file.url) }
        return (file.url, document, account)
    }

    func testNothingInsideTheFileHoldsWhatWasBlackedOut() async throws {
        let (url, source, account) = try await finishedCopy()
        XCTAssertTrue(source.page(at: 0)?.string?.contains("0042-7781-3309") ?? false, "The document in Folio keeps it")

        let reopened = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(reopened.pageCount, 3)
        for piece in ["0042-7781-3309", "0042", "7781", "3309"] {
            XCTAssertTrue(reopened.findString(piece, withOptions: []).isEmpty, "Searching finds \(piece)")
            XCTAssertFalse(reopened.string?.contains(piece) ?? false, "Copying all text gives \(piece)")
        }
        let inside = try Inside(url)
        XCTAssertFalse(inside.streams.isEmpty)
        for piece in ["0042-7781-3309", "7781", "Jane Appleseed Reyes", "Flat 4B"] { XCTAssertFalse(inside.contains(piece), piece) }

        // The page itself: one flat colour where the number was, and Apple's
        // own text reader finds nothing of it either.
        let page = try XCTUnwrap(reopened.page(at: 0))
        let picture = PDFService.render(page: page, scale: 3)
        let read = try OCRService.read(XCTUnwrap(picture.cgImage)).map(\.text).joined(separator: "\n")
        XCTAssertTrue(read.contains("Holding deposit"), "The rest of the page is there: \(read)")
        XCTAssertFalse(read.contains("7781"), read)
        let rect = try XCTUnwrap(account.rects.first)
        let bitmap = try XCTUnwrap(PageBitmap(XCTUnwrap(picture.cgImage), displaySize: PDFService.letterSize))
        XCTAssertTrue(bitmap.isFlat(rect.insetBy(dx: 2, dy: 2)), "A solid box")
    }

    func testTheFileHasNoLayersAttachmentsNotesOrOlderVersions() async throws {
        let (url, _, _) = try await finishedCopy()
        let inside = try Inside(url)
        for name in ["OCProperties", "OCG", "EmbeddedFiles", "EF", "AcroForm", "Annots", "JavaScript", "OpenAction", "PieceInfo", "XFA", "Author", "Subject", "Keywords"] {
            XCTAssertFalse(inside.names.contains(name), "\(name) is in the file")
        }
        XCTAssertFalse(inside.streams.contains { $0.range(of: Data("<x:xmpmeta".utf8)) != nil && $0.range(of: Data("Jane".utf8)) != nil })
        let raw = try Data(contentsOf: url)
        XCTAssertEqual(occurrences(of: "startxref", in: raw), 1, "One version of the file, no earlier one behind it")
        XCTAssertTrue(PDFDocument(url: url)?.allPages.allSatisfy { $0.annotations.isEmpty } ?? false)
    }

    /// The words read from a scan must come back as words, or nobody can
    /// search a scanned page for a name.
    func testAScannedPageKeepsItsWordsApart() throws {
        let picture = PDFService.render(page: try XCTUnwrap(SampleForm.english().page(at: 0)), scale: PagePicture.scale)
        let lines = try OCRService.read(XCTUnwrap(picture.cgImage)).map(\.recognized)
        let page = try XCTUnwrap(PDFService.imagePage(picture, size: PDFService.letterSize, lines: lines))
        let read = lines.flatMap { $0.text.split(whereSeparator: \.isWhitespace) }.map(String.init)
        var kept = (page.string ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        var found = 0
        for word in read { if let index = kept.firstIndex(of: word) { found += 1; kept.remove(at: index) } }
        XCTAssertGreaterThan(Double(found) / Double(read.count), 0.85, "\(found) of \(read.count):\n\(page.string ?? "")")

        // As tall as before, so a box over a found word covers the print.
        let document = PDFDocument()
        document.insert(page, at: 0)
        let word = try XCTUnwrap(document.findString("Apartments", withOptions: []).first).bounds(for: page)
        let line = try XCTUnwrap(lines.first { $0.text.contains("Apartments") }).rect(in: PDFService.letterSize)
        XCTAssertGreaterThan(word.height, line.height * 0.7)
    }

    func testTheRestOfTheCopyIsStillAUsefulDocument() async throws {
        let (url, _, _) = try await finishedCopy()
        let reopened = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertFalse(reopened.findString("Jane Appleseed", withOptions: []).isEmpty, "Answers can be searched: \(reopened.page(at: 0)?.string ?? "")")
        XCTAssertFalse(reopened.findString("Lease summary", withOptions: []).isEmpty, "Other pages keep their own text")
        XCTAssertEqual(reopened.page(at: 1)?.bounds(for: .mediaBox).size, PDFService.letterSize)
        XCTAssertLessThan(try Data(contentsOf: url).count, 3_000_000, "Small enough to email")
    }
}
