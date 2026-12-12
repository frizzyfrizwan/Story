import PDFKit
import XCTest
@testable import Folio

// MARK: - Me card

final class MeProfileTests: XCTestCase {
    func testDerivedValues() {
        let profile = DemoSeeder.sampleProfile
        XCTAssertEqual(profile.firstName, "Jane")
        XCTAssertEqual(profile.lastName, "Appleseed")
        XCTAssertEqual(profile.initials, "JA")
        XCTAssertEqual(profile.cityStateZip, "San Francisco, CA 94110")
        XCTAssertEqual(profile.fullAddress, "48 Ocean View Ave, San Francisco, CA 94110")
        XCTAssertEqual(profile.value(for: .address), profile.fullAddress)
        XCTAssertFalse(profile.value(for: .date).isEmpty)
        XCTAssertEqual(profile.value(for: .signature), "")
        XCTAssertTrue(MeProfile().isEmpty)
        XCTAssertFalse(profile.isEmpty)
    }

    @MainActor
    func testStoreRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let store = MeProfileStore(directory: directory, defaults: defaults)
        XCTAssertTrue(store.profile.isEmpty)
        store.save(DemoSeeder.sampleProfile)
        let signatureID = UUID()
        store.defaultSignatureID = signatureID

        let reloaded = MeProfileStore(directory: directory, defaults: defaults)
        XCTAssertEqual(reloaded.profile, DemoSeeder.sampleProfile)
        XCTAssertEqual(reloaded.defaultSignatureID, signatureID)

        reloaded.clear()
        XCTAssertTrue(MeProfileStore(directory: directory, defaults: defaults).profile.isEmpty)
    }
}

// MARK: - Form detection

final class FormDetectorTests: XCTestCase {
    func testClassifiesLabels() {
        XCTAssertEqual(FormDetector.classify("Email address:"), .email)
        XCTAssertEqual(FormDetector.classify("applicant_EmailAddress"), .email)
        XCTAssertEqual(FormDetector.classify("Date of birth"), .dateOfBirth)
        XCTAssertEqual(FormDetector.classify("Date signed"), .date)
        XCTAssertEqual(FormDetector.classify("ZIP"), .postalCode)
        XCTAssertEqual(FormDetector.classify("Tenant Signature"), .signature)
        XCTAssertEqual(FormDetector.classify("Company name"), .company)
        XCTAssertEqual(FormDetector.classify("firstName"), .firstName)
        XCTAssertNil(FormDetector.classify("Monthly rent"))
    }

    func testBlankTails() {
        XCTAssertTrue(FormDetector.isBlankTail(": ________"))
        XCTAssertTrue(FormDetector.isBlankTail(":"))
        XCTAssertTrue(FormDetector.isBlankTail(" ______"))
        XCTAssertFalse(FormDetector.isBlankTail(": Jane Appleseed"))
        XCTAssertFalse(FormDetector.isBlankTail(" will appear on the lease"))
    }

    func testFindsTheBlanksOnTheSampleForm() {
        let document = DemoSeeder.makeSampleForm()
        let spots = FormDetector.detect(in: document)
        let firstPage = Set(spots.filter { $0.pageIndex == 0 }.map(\.field))
        for field in [ProfileField.fullName, .email, .phone, .city, .state, .postalCode, .dateOfBirth, .company, .signature, .date] {
            XCTAssertTrue(firstPage.contains(field), "Missing \(field) on page 1. Found \(firstPage.map(\.rawValue).sorted())")
        }
        XCTAssertTrue(firstPage.contains(.street), "Address should be the street line when City and ZIP are separate")
        XCTAssertFalse(firstPage.contains(.address))

        XCTAssertTrue(spots.contains { $0.pageIndex == 1 && $0.field == .initials })

        let lastPageSignatures = spots.filter { $0.pageIndex == 2 && $0.field == .signature }
        let lastPageLines = FormDetector.textLines(on: document.page(at: 2)!).map { "\($0.text.debugDescription) \($0.rect)" }
        XCTAssertTrue(lastPageSignatures.contains { !$0.isLikelyForSomeoneElse }, "The tenant's signature line should be found. Lines: \(lastPageLines)")
        XCTAssertTrue(lastPageSignatures.contains { $0.isLikelyForSomeoneElse }, "The landlord's line should be recognised as someone else's")

        for spot in spots {
            let bounds = document.page(at: spot.pageIndex)!.bounds(for: .cropBox)
            XCTAssertTrue(bounds.insetBy(dx: -1, dy: -1).contains(spot.rect), "\(spot.label) is off the page: \(spot.rect)")
            XCTAssertGreaterThan(spot.rect.width, 10)
        }
    }

    func testIgnoresBlanksThatAreAlreadyFilledIn() {
        let bounds = CGRect(origin: .zero, size: PDFService.letterSize)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12)]
            ("Name: Jane Appleseed" as NSString).draw(at: CGPoint(x: 64, y: 100), withAttributes: attributes)
            ("Your name will appear on the lease." as NSString).draw(at: CGPoint(x: 64, y: 140), withAttributes: attributes)
            ("Email: ______________" as NSString).draw(at: CGPoint(x: 64, y: 180), withAttributes: attributes)
        }
        let document = PDFDocument(data: data)!
        let spots = FormDetector.detect(in: document)
        XCTAssertEqual(spots.map(\.field), [.email])
    }

    func testFindsBlanksOnAScannedPageThroughOCRLines() {
        let page = PDFService.blankPage(size: PDFService.letterSize)!
        let lines = [
            RecognizedLine(text: "Full name:", box: CGRect(x: 0.1, y: 0.8, width: 0.15, height: 0.02)),
            RecognizedLine(text: "Phone: ____", box: CGRect(x: 0.1, y: 0.75, width: 0.2, height: 0.02)),
        ]
        let ocr = FormDetector.ocrLines(lines, pageBounds: page.bounds(for: .mediaBox))
        let spots = FormDetector.detect(on: page, pageIndex: 0, lines: ocr)
        XCTAssertEqual(Set(spots.map(\.field)), [.fullName, .phone])
    }

    func testMarkRectSitsOnTheLineAndStaysOnThePage() {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 100)).image { _ in }
        let page = CGRect(origin: .zero, size: PDFService.letterSize)
        let rect = FormFiller.markRect(for: image, in: CGRect(x: 500, y: 100, width: 200, height: 14), isInitials: false, pageBounds: page)
        XCTAssertLessThanOrEqual(rect.maxX, page.maxX)
        XCTAssertLessThanOrEqual(rect.height, 46)
        XCTAssertEqual(rect.width / rect.height, 3, accuracy: 0.05)
        let initials = FormFiller.markRect(for: image, in: CGRect(x: 100, y: 100, width: 200, height: 14), isInitials: true, pageBounds: page)
        XCTAssertLessThanOrEqual(initials.width, 64)
    }
}

// MARK: - Filling

@MainActor
final class FillFormTests: XCTestCase {
    private var library: LibraryStore!
    private var created: [UUID] = []

    override func setUp() async throws {
        library = LibraryStore()
    }

    override func tearDown() async throws {
        created.forEach(library.delete)
        created = []
    }

    private func makeModel() async throws -> EditorViewModel {
        let record = try await library.add(document: DemoSeeder.makeSampleForm(), name: "Fill \(UUID().uuidString.prefix(6))", isScanned: false)
        created.append(record.id)
        let loaded = try XCTUnwrap(PDFDocument(url: library.fileURL(for: record.id)))
        return EditorViewModel(record: record, document: loaded, library: library)
    }

    private func freeTexts(_ model: EditorViewModel, page: Int) -> [String] {
        (model.document.page(at: page)?.annotations ?? [])
            .filter { EditorViewModel.normalizedType(of: $0) == "FreeText" }
            .compactMap(\.contents)
    }

    func testFillsTypesSignsAndUndoesInOneStep() async throws {
        let model = try await makeModel()
        let spots = await model.detectFormFields()
        let items = EditorViewModel.fillItems(for: spots, profile: DemoSeeder.sampleProfile)
        XCTAssertTrue(items.contains { $0.spot.isLikelyForSomeoneElse && !$0.isOn }, "Someone else's lines start switched off")

        let originalFirstPage = model.document.page(at: 0)
        let mark = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 90)).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 10, y: 40, width: 280, height: 4))
        }
        let filled = model.applyFill(items, signature: mark, initials: mark)
        XCTAssertGreaterThanOrEqual(filled, 10)

        let page1 = freeTexts(model, page: 0)
        XCTAssertTrue(page1.contains("Jane Appleseed"), "\(page1)")
        XCTAssertTrue(page1.contains("jane@appleseed.me"))
        XCTAssertTrue(page1.contains("94110"))
        XCTAssertTrue(page1.contains("48 Ocean View Ave"))
        XCTAssertFalse(model.document.page(at: 0) === originalFirstPage, "Signing burns the signature into a new page")
        XCTAssertEqual(model.pageCount, 3)

        model.undo()
        XCTAssertTrue(freeTexts(model, page: 0).isEmpty)
        XCTAssertTrue(model.document.page(at: 0) === originalFirstPage)
        XCTAssertFalse(model.canUndo)

        model.redo()
        XCTAssertTrue(freeTexts(model, page: 0).contains("Jane Appleseed"))
    }

    func testAlreadyFilledBlanksAreNotOfferedAgain() async throws {
        let model = try await makeModel()
        let items = EditorViewModel.fillItems(for: await model.detectFormFields(), profile: DemoSeeder.sampleProfile)
            .filter { !$0.spot.field.isMark }
        model.applyFill(items, signature: nil, initials: nil)
        let again = await model.detectFormFields().filter { !$0.field.isMark && $0.pageIndex == 0 }
        XCTAssertTrue(again.isEmpty, "Still offered: \(again.map(\.label))")
    }

    func testAskFolioSignsAPageWithNoSignatureLine() async throws {
        let model = try await makeModel()
        let mark = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 90)).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 10, y: 40, width: 280, height: 4))
        }
        let before = model.document.page(at: 1)
        let log = await model.run([.sign(pages: [1])], context: .init(profile: DemoSeeder.sampleProfile, signature: mark, initials: nil))
        XCTAssertEqual(log, ["Signed 1 place"])
        XCTAssertFalse(model.document.page(at: 1) === before)
    }

    func testAskFolioRedactsAccountNumbers() async throws {
        let model = try await makeModel()
        let candidates = await model.redactionCandidates(matching: "account number", profile: DemoSeeder.sampleProfile)
        XCTAssertEqual(candidates.map(\.text), ["0042-7781-3309", "121000358"], "The routing number goes with the account number")
        let named = await model.redactionCandidates(matching: "my name", profile: DemoSeeder.sampleProfile)
        XCTAssertTrue(named.isEmpty, "The sample form doesn't contain Jane's name yet")
    }
}

// MARK: - Brief

final class DocumentBrieferTests: XCTestCase {
    func testBriefOfTheSampleForm() {
        let now = Date()
        let document = DemoSeeder.makeSampleForm(today: now)
        let spots = FormDetector.detect(in: document)
        let brief = DocumentBriefer.heuristic(for: document, spots: spots, now: now)

        XCTAssertEqual(brief.kind, "Rental application")
        XCTAssertEqual(brief.title, "Sunset Apartments")
        XCTAssertEqual(brief.pageCount, 3)
        XCTAssertGreaterThanOrEqual(brief.blankCount, 9)
        XCTAssertTrue(brief.signPages.contains(0))
        XCTAssertTrue(brief.signPages.contains(2))
        XCTAssertEqual(brief.headline, "Rental application · 3 pages")

        XCTAssertEqual(
            brief.dueItems.map(\.title),
            ["Return this application", "First month's rent is due", "The lease ends"],
            "Text read: \(DocumentBriefer.documentText(document).debugDescription)"
        )
        let calendar = Calendar.current
        if let first = brief.dueItems.first {
            XCTAssertTrue(calendar.isDate(first.date, inSameDayAs: calendar.date(byAdding: .day, value: 10, to: now)!))
        }
    }

    /// Prints what PDFKit extracts from the sample form, so a failure in
    /// the detectors above can be read straight from the test log.
    func testDumpSampleFormText() {
        let document = DemoSeeder.makeSampleForm()
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            print("FOLIO-DUMP page \(index) string: \((page.string ?? "").debugDescription)")
            for line in FormDetector.textLines(on: page) {
                print("FOLIO-DUMP page \(index) line \(line.text.debugDescription) rect \(line.rect)")
            }
            for spot in FormDetector.detect(on: page, pageIndex: index, lines: FormDetector.textLines(on: page)) {
                print("FOLIO-DUMP page \(index) spot \(spot.field.rawValue) \(spot.label.debugDescription) rect \(spot.rect) other \(spot.isLikelyForSomeoneElse)")
            }
        }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) {
            let text = DocumentBriefer.documentText(document)
            for match in detector.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                print("FOLIO-DUMP date \((text as NSString).substring(with: match.range).debugDescription) -> \(String(describing: match.date))")
            }
        }
    }

    func testSignLineWording() {
        var brief = DocumentBrief(kind: "Form", title: "", summary: "", dueItems: [], signPages: [2], blankCount: 0, pageCount: 3, usedOnDeviceModel: false)
        XCTAssertEqual(brief.signLine, "Sign on page 3")
        brief.signPages = [0, 2, 4]
        XCTAssertEqual(brief.signLine, "Sign on pages 1, 3 and 5")
        brief.signPages = []
        XCTAssertNil(brief.signLine)
    }

    func testIgnoresPastDatesAndDatesWithoutADeadline() {
        let now = Date()
        let text = """
        This letter was written on January 3, 2001. Payment is due by March 1, 2001.
        We met at the café on \(Calendar.current.date(byAdding: .day, value: 5, to: now)!.formatted(date: .long, time: .omitted)).
        """
        XCTAssertTrue(DocumentBriefer.dueItems(in: text, now: now).isEmpty)
    }

    func testMergesTheOnDeviceModelsReading() {
        let now = Date()
        let base = DocumentBrief(kind: "Form", title: "", summary: "", dueItems: [], signPages: [], blankCount: 2, pageCount: 1, usedOnDeviceModel: false)
        let future = Calendar.current.date(byAdding: .day, value: 40, to: now)!
        let draft = OnDeviceAI.BriefDraft(
            kind: "rental application",
            summary: "Return it with a $500 deposit.",
            keyDates: [(what: "Deposit due", when: future.formatted(date: .long, time: .omitted)), (what: "Old", when: "May 1, 1999")]
        )
        let merged = DocumentBriefer.merge(base, with: draft, now: now)
        XCTAssertEqual(merged.kind, "Rental application")
        XCTAssertEqual(merged.summary, "Return it with a $500 deposit.")
        XCTAssertTrue(merged.usedOnDeviceModel)
        XCTAssertEqual(merged.dueItems.map(\.title), ["Deposit due"])
    }
}

// MARK: - Ask Folio

final class CommandInterpreterTests: XCTestCase {
    func testParsesCompoundRequests() {
        XCTAssertEqual(
            CommandInterpreter.parse("sign page 3 and black out my account number", pageCount: 3),
            [.sign(pages: [2]), .redact("account number")]
        )
        XCTAssertEqual(CommandInterpreter.parse("Fill it in, then share it", pageCount: 3), [.fillForm, .shareSafely])
        XCTAssertEqual(CommandInterpreter.parse("delete the last page", pageCount: 4), [.deletePages([3])])
        XCTAssertEqual(CommandInterpreter.parse("rotate pages 1-2 left", pageCount: 4), [.rotatePages([0, 1], degrees: -90)])
        XCTAssertEqual(CommandInterpreter.parse("turn it upside down", pageCount: 4, currentPage: 2), [.rotatePages([2], degrees: 180)])
        XCTAssertEqual(CommandInterpreter.parse("go to page 2", pageCount: 3), [.goToPage(1)])
        XCTAssertEqual(CommandInterpreter.parse("find rent", pageCount: 3), [.find("rent")])
        XCTAssertEqual(CommandInterpreter.parse("make it searchable", pageCount: 3), [.recognizeText])
        XCTAssertEqual(CommandInterpreter.parse("initial every page", pageCount: 2), [.initial(pages: [0, 1])])
        XCTAssertEqual(CommandInterpreter.parse("add a blank page", pageCount: 2), [.addBlankPage])
        XCTAssertEqual(CommandInterpreter.parse("Sign wherever it asks", pageCount: 2), [.sign(pages: [])])
        XCTAssertTrue(CommandInterpreter.parse("what's the weather", pageCount: 2).isEmpty)
    }

    func testPagesAreClampedAndDeduplicated() {
        XCTAssertEqual(CommandInterpreter.pages(in: "pages 2 and 3", pageCount: 5), [1, 2])
        XCTAssertEqual(CommandInterpreter.pages(in: "pages 4, 9 and 4", pageCount: 5), [3])
        XCTAssertEqual(CommandInterpreter.pages(in: "the last two pages", pageCount: 5), [3, 4])
        XCTAssertEqual(CommandInterpreter.pages(in: "all pages", pageCount: 3), [0, 1, 2])
        XCTAssertEqual(CommandInterpreter.pages(in: "no pages here", pageCount: 3), [])
    }

    func testMapsTheModelsPlan() {
        let step = OnDeviceAI.PlanStep(action: "redact", pages: [], text: "my email")
        XCTAssertEqual(CommandInterpreter.command(from: step, pageCount: 2), .redact("email"))
        XCTAssertEqual(CommandInterpreter.command(from: .init(action: "sign", pages: [2, 9], text: ""), pageCount: 3), .sign(pages: [1]))
        XCTAssertNil(CommandInterpreter.command(from: .init(action: "launch_rockets", pages: [], text: ""), pageCount: 3))
        XCTAssertEqual(FolioCommand.sign(pages: [0, 2]).title, "Sign pages 1 and 3")
    }
}

// MARK: - Share safely

final class ShareSafetyTests: XCTestCase {
    func testFindsWhatShouldNotBeSent() {
        let report = ShareSafety.scan(DemoSeeder.makeSampleForm())
        let kinds = Set(report.sensitive.map(\.kind))
        XCTAssertTrue(kinds.contains(.accountNumber), "\(report.sensitive.map(\.text))")
        XCTAssertTrue(kinds.contains(.email))
        XCTAssertTrue(kinds.contains(.phone))
        XCTAssertFalse(kinds.contains(.url))
        XCTAssertTrue(report.patchedPages.isEmpty)
        XCTAssertFalse(report.isClean)
        XCTAssertEqual(report.sensitiveGroups.first?.kind, .accountNumber)
        XCTAssertFalse(report.sensitive.contains { $0.kind == .phone && $0.text == "121000358" }, "A routing number isn't a phone number")
    }

    func testFindsTextHiddenUnderARetypePatch() throws {
        let document = DemoSeeder.makeSampleDocument()
        let page = try XCTUnwrap(document.page(at: 0))
        let target = try XCTUnwrap(document.findString("Welcome to Folio", withOptions: []).first)
        let patch = PDFAnnotation(bounds: target.bounds(for: page), forType: .freeText, withProperties: nil)
        patch.contents = "Hello"
        patch.color = .white
        page.addAnnotation(patch)
        XCTAssertEqual(ShareSafety.patchedPages(in: document), [0])

        patch.color = .clear
        XCTAssertTrue(ShareSafety.patchedPages(in: document).isEmpty, "A transparent text box hides nothing")
    }

    func testCleanCopyFlattensAndDropsHiddenDetails() throws {
        let document = DemoSeeder.makeSampleDocument()
        document.documentAttributes = [PDFDocumentAttribute.authorAttribute: "Jane Appleseed", PDFDocumentAttribute.creatorAttribute: "Folio"]
        let page = try XCTUnwrap(document.page(at: 0))
        page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 50, height: 20), forType: .square, withProperties: nil))
        XCTAssertEqual(ShareSafety.presentMetadata(in: document).count, 2)

        let copy = ShareSafety.cleanCopy(of: document, title: "Lease")
        XCTAssertEqual(copy.pageCount, document.pageCount)
        XCTAssertTrue(copy.page(at: 0)?.annotations.isEmpty ?? false)
        XCTAssertTrue(ShareSafety.presentMetadata(in: copy).isEmpty)
        XCTAssertEqual(copy.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Lease")
    }
}
