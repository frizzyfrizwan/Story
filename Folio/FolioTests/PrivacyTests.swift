import PDFKit
import XCTest
@testable import Folio

/// Synthetic documents for the privacy tests. Every value in them is made up.
enum Fixture {
    struct Line {
        var text: String
        var at: CGPoint
        var size: CGFloat = 14
    }

    static func document(_ pages: [[Line]], size: CGSize = PDFService.letterSize) -> PDFDocument {
        let bounds = CGRect(origin: .zero, size: size)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for lines in pages {
                context.beginPage()
                for line in lines {
                    (line.text as NSString).draw(at: line.at, withAttributes: [.font: UIFont.systemFont(ofSize: line.size), .foregroundColor: UIColor.black])
                }
            }
        }
        return PDFDocument(data: data)!
    }

    static func document(_ texts: [String]) -> PDFDocument {
        document(texts.map { [Line(text: $0, at: CGPoint(x: 64, y: 120))] })
    }

    /// Pages stored sideways and turned back, as a scanner app may leave them.
    static func turnedToRead(_ source: PDFDocument) throws -> PDFDocument {
        let result = PDFDocument()
        for page in source.allPages {
            page.rotation = 90
            result.insert(try XCTUnwrap(PDFService.flatten(page: page)), at: result.pageCount)
        }
        let document = try XCTUnwrap(result.dataRepresentation().flatMap(PDFDocument.init(data:)))
        for page in document.allPages { page.rotation = 270 }
        return document
    }

    /// A page with a drawing and no text at all, like a photo of paper.
    static func picturePage() -> PDFDocument {
        let bounds = CGRect(origin: .zero, size: PDFService.letterSize)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { inner in
                UIColor.white.setFill()
                inner.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
                UIColor.darkGray.setFill()
                for row in 0..<8 { inner.fill(CGRect(x: 20, y: 20 + row * 32, width: 300 - row * 20, height: 10)) }
            }
            image.draw(in: CGRect(x: 100, y: 200, width: 400, height: 300))
        }
        return PDFDocument(data: data)!
    }

    static func mark() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 300, height: 90)).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 90))
        }
    }

    /// Reads pages normally, except the ones listed, which can't be drawn.
    static func reader(failingToDraw failing: Set<Int>) -> PageReader {
        var reader = PageReader.live
        reader.render = { page, scale in
            if let index = page.document?.index(for: page), failing.contains(index) { return nil }
            return PageReader.live.render(page, scale)
        }
        return reader
    }

    static func text(of url: URL) -> String {
        guard let document = PDFDocument(url: url) else { return "" }
        return (0..<document.pageCount).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
    }
}

// MARK: - Geometry

final class PageGeometryTests: XCTestCase {
    func testTurnedAndCroppedPagesMapBothWays() {
        let media = CGRect(origin: .zero, size: PDFService.letterSize)
        let crop = CGRect(x: 20, y: 30, width: 500, height: 700)
        for rotation in [0, 90, 180, 270, -90, 450] {
            let geometry = PageGeometry(crop: crop, media: media, rotation: rotation)
            let turned = ((rotation % 360) + 360) % 360
            let expected = turned == 90 || turned == 270 ? CGSize(width: 700, height: 500) : CGSize(width: 500, height: 700)
            XCTAssertEqual(geometry.displaySize, expected, "rotation \(rotation)")
            XCTAssertEqual(geometry.displayRect(crop).integral, geometry.displayBounds, "rotation \(rotation)")
            let rect = CGRect(x: 100, y: 200, width: 60, height: 14)
            let back = geometry.pageRect(geometry.displayRect(rect))
            XCTAssertEqual(back.minX, rect.minX, accuracy: 0.01)
            XCTAssertEqual(back.minY, rect.minY, accuracy: 0.01)
            XCTAssertEqual(back.width, rect.width, accuracy: 0.01)
            XCTAssertEqual(back.height, rect.height, accuracy: 0.01)
        }
        XCTAssertTrue(PageGeometry(crop: media, media: media, rotation: 0).isPlain)
        XCTAssertFalse(PageGeometry(crop: crop, media: media, rotation: 0).isPlain)
        XCTAssertFalse(PageGeometry(crop: media, media: media, rotation: 90).isPlain)
    }
}

// MARK: - Checking

final class SafetyScannerTests: XCTestCase {
    private let scanner = SafetyScanner()

    func testRecentDatesReadTheSameInEnglish() {
        XCTAssertTrue(Date.now.relativeString.hasPrefix("Today, "))
        XCTAssertEqual(Date.now.addingTimeInterval(-86_400).relativeString, "Yesterday")
    }

    func testCountsReadNaturally() {
        XCTAssertEqual(RedactionCandidate.Kind.phone.count(1), "1 phone number")
        XCTAssertEqual(RedactionCandidate.Kind.email.count(2), "2 email addresses")
        XCTAssertEqual(RedactionCandidate.Kind.address.count(1), "1 street address")
    }

    func testFindsHighRiskNumbersAndListsContactDetailsSeparately() {
        let document = Fixture.document([
            "Card 4111 1111 1111 1111 · SSN 123-45-6789 · jane@example.com · (415) 555-0133",
        ])
        let report = scanner.scan(document)
        let risky = Set(report.highRisk.map(\.kind))
        XCTAssertTrue(risky.contains(.cardNumber), "\(report.candidates.map(\.text))")
        XCTAssertTrue(risky.contains(.idNumber))
        let contact = Set(report.contact.map(\.kind))
        XCTAssertTrue(contact.contains(.email))
        XCTAssertTrue(contact.contains(.phone))
        XCTAssertTrue(report.problemPages.isEmpty)
        XCTAssertTrue(report.hidden.isEmpty)
    }

    /// Other apps type right on the line, and then the underscores can end up
    /// between the digits.
    func testFindsNumbersWovenIntoTheLineTheyStandOn() throws {
        let font = UIFont.systemFont(ofSize: 11)
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: PDFService.letterSize)).pdfData { context in
            context.beginPage()
            ("Social Security number: ______________________" as NSString).draw(at: CGPoint(x: 64, y: 120), withAttributes: [.font: font])
            ("123-45-6789" as NSString).draw(at: CGPoint(x: 196, y: 120), withAttributes: [.font: font])
            ("Email: jane_doe@example.com" as NSString).draw(at: CGPoint(x: 64, y: 180), withAttributes: [.font: font])
        }
        let report = scanner.scan(try XCTUnwrap(PDFDocument(data: data)))
        let number = try XCTUnwrap(report.highRisk.first, "\(report.candidates.map(\.text))")
        XCTAssertTrue(number.text.contains("123-45-6789"), number.text)
        XCTAssertTrue(number.bounds.intersects(CGRect(x: 196, y: 792 - 134, width: 60, height: 14)), "\(number.bounds)")
        XCTAssertTrue(report.contact.contains { $0.text == "jane_doe@example.com" }, "An underscore that belongs there stays")
    }

    /// A drawn line right after a number, with more digits behind it.
    func testALineBetweenTwoNumbersKeepsThemApart() {
        let cases: [(text: String, found: [String])] = [
            ("4111 1111 1111 1111____12/27", ["4111 1111 1111 1111"]),
            ("123-45-6789____01/02/2026", ["123-45-6789"]),
            ("4111 1111 1111 1111________5500 0000 0000 0004", ["4111 1111 1111 1111", "5500 0000 0000 0004"]),
            ("4111 1111 1111 1111 ____ 12/27", ["4111 1111 1111 1111"]),
            ("4111 1111 1111 1111 ____12/27", ["4111 1111 1111 1111"]),
            ("4111 1111 1111 1111____ 12/27", ["4111 1111 1111 1111"]),
            ("4111 1111 1111 1111__12/27", ["4111 1111 1111 1111"]),
            ("123-45-6789__01/02/2026", ["123-45-6789"]),
            ("SSN: 123-45-6789__4111 1111 1111 1111", ["123-45-6789", "4111 1111 1111 1111"]),
            ("SSN: 123-45-6789____________", ["123-45-6789"]),
        ]
        // In these fonts nothing is put between the number and the line.
        for font in ["Helvetica", "Courier", "TimesNewRomanPSMT"] {
            for item in cases {
                let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: PDFService.letterSize)).pdfData { context in
                    context.beginPage()
                    (item.text as NSString).draw(at: CGPoint(x: 64, y: 120), withAttributes: [.font: UIFont(name: font, size: 11)!])
                }
                let report = scanner.scan(PDFDocument(data: data)!)
                let found = report.highRisk.filter { $0.kind == .cardNumber || $0.kind == .idNumber }.map(\.text)
                for number in item.found { XCTAssertTrue(found.contains { $0.contains(number) }, "\(item.text) in \(font): \(found)") }
            }
        }
    }

    func testFindsValuesTypedIntoNotes() throws {
        let document = Fixture.document(["Payment details"])
        let page = try XCTUnwrap(document.page(at: 0))
        let note = PDFAnnotation(bounds: CGRect(x: 64, y: 400, width: 360, height: 24), forType: .freeText, withProperties: nil)
        note.contents = "Account number 0042-7781-3309"
        note.font = UIFont.systemFont(ofSize: 12)
        note.color = .clear
        page.addAnnotation(note)
        XCTAssertFalse(page.string?.contains("0042") ?? false, "PDFKit leaves note text out of the page text")

        let report = scanner.scan(document)
        XCTAssertTrue(report.candidates.contains { $0.kind == .accountNumber && $0.text.contains("0042-7781-3309") }, "\(report.candidates.map(\.text))")
    }

    func testFindsTextCoveredByABox() throws {
        let document = Fixture.document(["SSN 123-45-6789 is on file"])
        let page = try XCTUnwrap(document.page(at: 0))
        let target = try XCTUnwrap(document.findString("123-45-6789", withOptions: []).first).bounds(for: page)
        let box = PDFAnnotation(bounds: target.insetBy(dx: -4, dy: -4), forType: .square, withProperties: nil)
        box.interiorColor = .white
        box.color = .white
        page.addAnnotation(box)

        let report = scanner.scan(document)
        XCTAssertEqual(report.pagesWithHiddenText, [0])
        XCTAssertTrue(report.hidden.contains { $0.reason == .covered })
    }

    func testFindsTextOutsideTheVisiblePage() throws {
        let document = Fixture.document([[
            Fixture.Line(text: "Visible heading", at: CGPoint(x: 64, y: 80)),
            Fixture.Line(text: "Tail 4111 1111 1111 1111", at: CGPoint(x: 64, y: 700)),
        ]])
        let page = try XCTUnwrap(document.page(at: 0))
        page.setBounds(CGRect(x: 0, y: 396, width: 612, height: 396), for: .cropBox)

        let report = scanner.scan(document)
        XCTAssertEqual(report.pagesWithHiddenText, [0])
        XCTAssertTrue(report.hidden.contains { $0.reason == .outsidePage })
    }

    func testNamesPagesItCouldNotRead() {
        var reader = PageReader.live
        reader.recognize = { _ in throw CocoaError(.featureUnsupported) }
        let report = SafetyScanner(reader: reader).scan(Fixture.picturePage())
        XCTAssertEqual(report.problemPages.map(\.pageIndex), [0])
        XCTAssertEqual(report.pages.first?.coverage, .unchecked(.recognitionFailed))
    }

    func testReadsChineseNumbers() {
        let document = Fixture.document(["身份证号：11010519491231002X  手机：13800000000  银行卡号：6222 0000 0000 0000"])
        let report = scanner.scan(document)
        XCTAssertTrue(report.highRisk.contains { $0.kind == .idNumber && $0.text.contains("11010519491231002X") }, "\(report.candidates.map(\.text))")
        XCTAssertTrue(report.contact.contains { $0.kind == .phone }, "\(report.candidates.map { "\($0.kind) \($0.text)" })")
    }

    func testOnlyTheChosenPagesAreChecked() {
        let document = Fixture.document(["SSN 123-45-6789", "Nothing here", "Card 4111 1111 1111 1111"])
        let report = scanner.scan(document, pages: [1, 2])
        XCTAssertEqual(report.pages.map(\.pageIndex), [1, 2])
        XCTAssertEqual(Set(report.candidates.map(\.pageIndex)), [2])
    }
}

// MARK: - Export

final class ProtectedExportTests: XCTestCase {
    private var before: Set<String> = []

    override func setUp() {
        before = Set((try? FileManager.default.contentsOfDirectory(atPath: ShareFolder.root.path)) ?? [])
    }

    private var leftovers: Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: ShareFolder.root.path)) ?? []).subtracting(before)
    }

    private func data(_ document: PDFDocument) -> Data { document.dataRepresentation()! }

    func testBlackedOutTextIsGoneAndTheRestCanStillBeSearched() throws {
        let document = Fixture.document(["Account number 0042-7781-3309 for the monthly rent"])
        let report = SafetyScanner().scan(document)
        let account = try XCTUnwrap(report.candidates.first { $0.kind == .accountNumber })
        var plan = ProtectedExport.Plan(title: "Lease")
        plan.blackouts[0] = [Blackout(rects: account.rects, text: account.text)]

        let file = try ProtectedExport().run(data(document), plan: plan)
        defer { ShareFolder.remove(file.url) }
        let text = Fixture.text(of: file.url)
        XCTAssertFalse(text.contains("0042"), text)
        XCTAssertFalse(text.contains("3309"), text)
        XCTAssertTrue(text.lowercased().contains("rent"), "The rest is read back in so it stays searchable: \(text)")
        XCTAssertEqual(file.picturePages, [0])
        XCTAssertEqual(file.url.lastPathComponent, "Lease.pdf")
    }

    func testTurnedPagesComeOutUpright() throws {
        let document = Fixture.document(["Upright words on a turned page"])
        document.page(at: 0)?.rotation = 90
        let file = try ProtectedExport().run(data(document), plan: .init(title: "Turned"))
        defer { ShareFolder.remove(file.url) }

        let result = try XCTUnwrap(PDFDocument(url: file.url))
        let page = try XCTUnwrap(result.page(at: 0))
        XCTAssertEqual(page.rotation, 0)
        XCTAssertEqual(page.bounds(for: .mediaBox).size, CGSize(width: 792, height: 612))
        let words = try XCTUnwrap(result.findString("Upright", withOptions: []).first).bounds(for: page)
        XCTAssertGreaterThan(words.height, words.width, "Turned with the page, the words now run up the sheet")
    }

    func testTextBeyondTheCropIsLeftOut() throws {
        let document = Fixture.document([[
            Fixture.Line(text: "Visible heading", at: CGPoint(x: 64, y: 80)),
            Fixture.Line(text: "Tail 4111 1111 1111 1111", at: CGPoint(x: 64, y: 700)),
        ]])
        document.page(at: 0)?.setBounds(CGRect(x: 0, y: 396, width: 612, height: 396), for: .cropBox)
        let report = SafetyScanner().scan(document)
        var plan = ProtectedExport.Plan(title: "Cropped")
        plan.picturePages = Set(report.pagesWithHiddenText)

        let file = try ProtectedExport().run(data(document), plan: plan)
        defer { ShareFolder.remove(file.url) }
        let text = Fixture.text(of: file.url)
        XCTAssertFalse(text.contains("4111"), text)
        XCTAssertTrue(text.contains("Visible"), text)
        XCTAssertEqual(PDFDocument(url: file.url)?.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 612, height: 396))
    }

    func testOnlyTheTitleIsWritten() throws {
        let document = Fixture.document(["Hello"])
        document.documentAttributes = [
            PDFDocumentAttribute.authorAttribute: "Jane Appleseed",
            PDFDocumentAttribute.creatorAttribute: "Some Editor",
            PDFDocumentAttribute.subjectAttribute: "Private",
            PDFDocumentAttribute.keywordsAttribute: ["tax"],
        ]
        let file = try ProtectedExport().run(data(document), plan: .init(title: "Clean"))
        defer { ShareFolder.remove(file.url) }
        let attributes = PDFDocument(url: file.url)?.documentAttributes ?? [:]
        XCTAssertEqual(attributes[PDFDocumentAttribute.titleAttribute] as? String, "Clean")
        XCTAssertNil(attributes[PDFDocumentAttribute.authorAttribute])
        XCTAssertNil(attributes[PDFDocumentAttribute.subjectAttribute])
        XCTAssertNil(attributes[PDFDocumentAttribute.keywordsAttribute])
        XCTAssertNotEqual(attributes[PDFDocumentAttribute.creatorAttribute] as? String, "Some Editor")
    }

    func testNotesAreLockedIntoThePage() throws {
        let document = Fixture.document(["Form"])
        let note = PDFAnnotation(bounds: CGRect(x: 64, y: 400, width: 300, height: 24), forType: .freeText, withProperties: nil)
        note.contents = "Typed answer"
        note.font = UIFont.systemFont(ofSize: 14)
        note.color = .clear
        document.page(at: 0)?.addAnnotation(note)

        let file = try ProtectedExport().run(data(document), plan: .init(title: "Notes"))
        defer { ShareFolder.remove(file.url) }
        let page = try XCTUnwrap(PDFDocument(url: file.url)?.page(at: 0))
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertTrue(page.string?.contains("Typed answer") ?? false, page.string ?? "")
    }

    func testSomePagesOnlyInTheirOrder() throws {
        let document = Fixture.document(["First", "Second", "Third"])
        let file = try ProtectedExport().run(data(document), plan: .init(title: "Two", pages: [2, 0]))
        defer { ShareFolder.remove(file.url) }
        let result = try XCTUnwrap(PDFDocument(url: file.url))
        XCTAssertEqual(result.pageCount, 2)
        XCTAssertTrue(result.page(at: 0)?.string?.contains("Third") ?? false)
        XCTAssertTrue(result.page(at: 1)?.string?.contains("First") ?? false)
    }

    func testAPageThatCantBeDrawnStopsTheExport() {
        let document = Fixture.document(["One 4111 1111 1111 1111", "Two 4111 1111 1111 1111"])
        var plan = ProtectedExport.Plan(title: "Fails")
        plan.blackouts[1] = [Blackout(rects: [CGRect(x: 60, y: 600, width: 200, height: 30)])]
        let export = ProtectedExport(reader: Fixture.reader(failingToDraw: [1]))
        XCTAssertThrowsError(try export.run(data(document), plan: plan)) { error in
            XCTAssertEqual(error as? ExportProblem, .page(1))
        }
        XCTAssertTrue(leftovers.isEmpty, "Nothing half-made is left behind: \(leftovers)")
    }

    func testACopyWhoseBlackoutDidNotHoldIsRefused() throws {
        let document = Fixture.document(["Account number 0042-7781-3309"])
        let original = data(document)
        let account = try XCTUnwrap(SafetyScanner().scan(document).candidates.first { $0.kind == .accountNumber })
        var plan = ProtectedExport.Plan(title: "Damaged")
        plan.blackouts[0] = [Blackout(rects: account.rects, text: account.text)]
        var export = ProtectedExport()
        export.beforeCheck = { url in try? original.write(to: url) }
        XCTAssertThrowsError(try export.run(original, plan: plan)) { error in
            XCTAssertEqual(error as? ExportProblem, .failedCheck)
        }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testRefusesWhenThePhoneIsFull() {
        var export = ProtectedExport()
        export.freeSpace = { 1_000 }
        XCTAssertThrowsError(try export.run(data(Fixture.document(["Hi"])), plan: .init(title: "Full"))) { error in
            XCTAssertEqual(error as? ExportProblem, .notEnoughSpace)
        }
    }

    func testFileNamesAreSafe() {
        XCTAssertEqual(ShareFolder.fileName(for: "Lease/2027: final"), "Lease-2027- final.pdf")
        XCTAssertEqual(ShareFolder.fileName(for: "  "), "Document.pdf")
        XCTAssertEqual(ShareFolder.fileName(for: "..hidden"), "hidden.pdf")
        XCTAssertEqual(ShareFolder.fileName(for: "租房申请"), "租房申请.pdf")
    }
}

// MARK: - Editor

@MainActor
final class EditorPrivacyTests: XCTestCase {
    private var library: LibraryStore!
    private var created: [UUID] = []

    override func setUp() async throws {
        library = LibraryStore()
    }

    override func tearDown() async throws {
        created.forEach(library.delete)
        created = []
    }

    private func model(_ document: PDFDocument) async throws -> EditorViewModel {
        let record = try await library.add(document: document, name: "Privacy \(UUID().uuidString.prefix(6))", isScanned: false)
        created.append(record.id)
        let loaded = try XCTUnwrap(PDFDocument(url: library.fileURL(for: record.id)))
        return EditorViewModel(record: record, document: loaded, library: library)
    }

    func testRedactionChangesNothingWhenAPageFails() async throws {
        let model = try await model(Fixture.document(["Account number 0042-7781-3309", "Account number 0099-1234-5678"]))
        let found = await model.findPrivateText(terms: [])
        let report = try XCTUnwrap(found)
        var chosen = report.candidates.filter { $0.kind == .accountNumber }
        XCTAssertEqual(Set(chosen.map(\.pageIndex)), [0, 1])
        for index in chosen.indices { chosen[index].isSelected = true }
        let pages = model.document.allPages

        model.reader = Fixture.reader(failingToDraw: [1])
        let applied = await model.applyRedactions(chosen)
        XCTAssertFalse(applied)
        XCTAssertTrue(zip(model.document.allPages, pages).allSatisfy { $0 === $1 }, "No page may change")
        XCTAssertFalse(model.canUndo)

        model.reader = .live
        let second = await model.applyRedactions(chosen)
        XCTAssertTrue(second)
        XCTAssertTrue(model.canUndo)
        for page in model.document.allPages {
            XCTAssertFalse(page.string?.contains("7781") ?? false)
            XCTAssertFalse(page.string?.contains("1234-5678") ?? false)
        }
        model.undo()
        XCTAssertTrue(zip(model.document.allPages, pages).allSatisfy { $0 === $1 })
    }

    func testSigningATurnedPageKeepsItUpright() async throws {
        let document = Fixture.document(["Please sign below"])
        document.page(at: 0)?.rotation = 90
        let model = try await model(document)
        let spot = FormFieldSpot(
            pageIndex: 0, field: .signature, label: "Signature",
            rect: CGRect(x: 100, y: 100, width: 220, height: 16), widget: nil, isOnUprightCopy: true
        )
        let count = model.applyFill([.init(spot: spot, value: "", isOn: true)], signature: Fixture.mark(), initials: nil)
        XCTAssertEqual(count, 1)

        let page = try XCTUnwrap(model.document.page(at: 0))
        XCTAssertEqual(page.rotation, 0)
        XCTAssertEqual(page.bounds(for: .mediaBox).size, CGSize(width: 792, height: 612), "Same shape as it looked")
        XCTAssertTrue(page.string?.contains("Please sign below") ?? false)
        let image = try XCTUnwrap(PDFService.render(page: page, scale: 1).cgImage)
        let bitmap = try XCTUnwrap(PageBitmap(image, displaySize: CGSize(width: 792, height: 612)))
        let signed = try XCTUnwrap(bitmap.greys(in: CGRect(x: 130, y: 104, width: 60, height: 10)))
        XCTAssertLessThan(signed.lowerBound, 60, "The mark is where it was put on the upright page")
    }

    func testAskFolioNeverPicksASpotByItself() async throws {
        let model = try await model(DemoSeeder.makeSampleForm())
        let before = model.document.page(at: 1)
        let log = await model.run([.sign(pages: [1]), .rotatePages([0], degrees: 90)], context: .init(profile: SampleForm.profile(.english), signature: Fixture.mark(), initials: nil))
        XCTAssertTrue(log.isEmpty, "\(log)")
        XCTAssertNotNil(model.pendingSignature, "The person places it")
        XCTAssertTrue(model.document.page(at: 1) === before)
        XCTAssertTrue(model.hasHeldSteps, "The rotation waits until the signature is placed")
        model.cancelSignature()
        XCTAssertFalse(model.hasHeldSteps, "Backing out stops the rest")
        XCTAssertEqual(model.document.page(at: 0)?.rotation, 0)
    }

    func testAskFolioShowsSeveralSignaturesBeforeSigning() async throws {
        let model = try await model(DemoSeeder.makeSampleForm())
        let pages = model.document.allPages
        let log = await model.run([.sign(pages: [])], context: .init(profile: SampleForm.profile(.english), signature: Fixture.mark(), initials: nil))
        XCTAssertTrue(log.isEmpty, "\(log)")
        XCTAssertEqual(model.activeSheet, .fillForm)
        XCTAssertEqual(model.fillFocus, .marks(.signature, pages: []))
        XCTAssertTrue(zip(model.document.allPages, pages).allSatisfy { $0 === $1 }, "Nothing is signed yet")
    }

    func testAskFolioSignsTheOneLineThatIsYours() async throws {
        let model = try await model(DemoSeeder.makeSampleForm())
        let log = await model.run([.sign(pages: [2])], context: .init(profile: SampleForm.profile(.english), signature: Fixture.mark(), initials: nil))
        XCTAssertEqual(log, ["Signed “Tenant Signature” on page 3"])
        XCTAssertNil(model.activeSheet)
    }

    func testAFailedRedactionStopsAskFolioBeforeSharing() async throws {
        let model = try await model(Fixture.document(["Account number 0042-7781-3309"]))
        model.reader = Fixture.reader(failingToDraw: [0])
        let log = await model.run([.redact("account number"), .shareSafely], context: .init(profile: MeProfile()))
        XCTAssertTrue(log.isEmpty, "\(log)")
        XCTAssertNil(model.shareSource, "Nothing is shared after a step that failed")
    }

    func testSharingGoesThroughTheReview() async throws {
        let model = try await model(Fixture.document(["Hello"]))
        _ = await model.run([.shareSafely], context: .init(profile: MeProfile()))
        let source = try XCTUnwrap(model.shareSource)
        let data = try await source.load()
        XCTAssertEqual(PDFDocument(data: data)?.pageCount, 1)
        XCTAssertNil(source.pages)
        XCTAssertEqual(model.shareSource(pages: [0]).pages, [0])
    }
}
