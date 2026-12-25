import PDFKit
import XCTest
@testable import Folio

/// The awkward forms people really get: several applicants, witnesses,
/// photos of paper, faint print, and files Folio can't open.
@MainActor
final class FormKindsTests: XCTestCase {
    private var library: LibraryStore!
    private var created: [UUID] = []

    override func setUp() async throws { library = LibraryStore() }
    override func tearDown() async throws { created.forEach(library.delete) }

    private func model(_ document: PDFDocument) async throws -> EditorViewModel {
        let record = try await library.add(document: document, name: "Kinds \(UUID().uuidString.prefix(5))", isScanned: false)
        created.append(record.id)
        return EditorViewModel(record: record, document: document, library: library)
    }

    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 12) -> Fixture.Line {
        Fixture.Line(text: text, at: CGPoint(x: x, y: y), size: size)
    }

    private func words(_ spots: [FormFieldSpot], _ roles: FormRoles) -> String {
        spots.map { "\($0.label) | \(String(describing: $0.party)) | \(roles.owner(of: $0))" }.joined(separator: "\n")
    }

    func testTheSecondApplicantTheWitnessAndTheAgentAreNeverSignedFor() {
        let blank = "______________________________"
        let document = Fixture.document([[
            line("Applicant signature: \(blank)", 64, 120),
            line("Co-applicant signature: \(blank)", 64, 170),
            line("Guarantor signature: \(blank)", 64, 220),
            line("Witness signature: \(blank)", 64, 270),
            line("Notary signature: \(blank)", 64, 320),
            line("Landlord signature: \(blank)", 64, 370),
        ]])
        let spots = FormDetector.detect(in: document).sorted { $0.rect.minY > $1.rect.minY }
        let roles = FormRoles(spots: spots)
        XCTAssertEqual(spots.count, 6, words(spots, roles))
        XCTAssertEqual(roles.owner(of: spots[0]), .mine)
        XCTAssertEqual(roles.choices.count, 6, "“Filling in as” can be changed to any of them")
        for spot in spots.dropFirst() {
            XCTAssertNotEqual(roles.owner(of: spot), .mine, "\(spot.label) starts switched off")
        }
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        XCTAssertLessThanOrEqual(items.filter { $0.isOn && $0.spot.field.isMark }.count, 1, "Never two signatures on by default")
    }

    func testNumberedApplicantsAreTwoPeople() {
        let document = Fixture.document([[
            line("Applicant 1", 64, 100, size: 15),
            line("Full name: ______________________", 64, 130),
            line("Signature: ______________________", 64, 160),
            line("Applicant 2", 64, 230, size: 15),
            line("Full name: ______________________", 64, 260),
            line("Signature: ______________________", 64, 290),
        ]])
        let spots = FormDetector.detect(in: document).sorted { $0.rect.minY > $1.rect.minY }
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        let signing = items.filter { $0.isOn && $0.spot.field.isMark }
        XCTAssertEqual(signing.count, 1, "The second applicant signs for themselves: \(signing.map(\.spot.label))")
        let names = items.filter { $0.isOn && $0.spot.field == .fullName }
        XCTAssertEqual(names.count, 1, "The second applicant isn't you")

        // Someone filling in as the second applicant gets the other half.
        let second = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english), me: .coApplicant).filter(\.isOn)
        XCTAssertEqual(second.map(\.spot.id), spots.suffix(2).map(\.id))
    }

    func testTheWaysFormsNumberPeople() {
        for text in ["Applicant 2", "Applicant #2", "Applicant No. 2 signature", "Tenant 2", "TENANT TWO", "Second tenant", "Borrower II", "申请人2", "申请人二", "第二申请人"] {
            XCTAssertEqual(FormParty.named(in: text), .coApplicant, text)
        }
        for text in ["Applicant", "Applicant 1", "Applicant information", "Section 2: Applicant", "Applicant 2 years at this address", "申请人", "申请人1"] {
            XCTAssertEqual(FormParty.named(in: text), .applicant, text)
        }
        XCTAssertEqual(FormParty.named(in: "Tenant 1"), .tenant)
    }

    func testTheSameSignatureLineTwiceIsSignedOnce() {
        let document = Fixture.document([[
            line("Applicant signature: ______________________   Date: ____________", 64, 120),
            line("Applicant signature: ______________________   Date: ____________", 64, 170),
        ]])
        let spots = FormDetector.detect(in: document).sorted { ($0.rect.midY, -$0.rect.minX) > ($1.rect.midY, -$1.rect.minX) }
        XCTAssertEqual(spots.map(\.field), [.signature, .date, .signature, .date])
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        XCTAssertEqual(items.map(\.isOn), [true, true, false, false], "The second row waits for the reader to switch it on")
        XCTAssertEqual(items.last?.owner, .unsure)
    }

    func testABlankWithoutAUsableLabelIsNotGuessed() {
        let document = Fixture.document([[
            line("________________________", 64, 120),
            line("See note 3: ____________", 64, 160),
            line("Reference: ______________", 64, 200),
        ]])
        let spots = FormDetector.detect(in: document)
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        XCTAssertEqual(items.filter { $0.isOn && !$0.value.isEmpty }.map(\.spot.label), [], "Folio has no answer for these and offers none")
    }

    func testAPhotoOfPaperOffersTheSameBlanksAndKeepsTheOfficeOut() async throws {
        let paper = try XCTUnwrap(DemoSeeder.paperCopy(of: SampleForm.english()))
        XCTAssertEqual((paper.page(at: 0)?.string ?? "").trimmed, "", "A picture only")
        let model = try await model(paper)
        let spots = await model.detectFormFields()
        let roles = FormRoles(spots: spots)
        let fields = Set(spots.filter { roles.owner(of: $0) == .mine || roles.owner(of: $0) == .unsure }.map(\.field))
        for field in [ProfileField.fullName, .email, .phone] {
            XCTAssertTrue(fields.contains(field), "\(field) is read from the photo:\n\(words(spots, roles))")
        }
        let received = spots.filter { $0.label.lowercased().contains("received") }
        XCTAssertTrue(received.allSatisfy { roles.owner(of: $0) == .someoneElse }, words(received, roles))
    }

    func testFaintPrintNeverPutsAnAnswerOffThePage() async throws {
        let faint = try XCTUnwrap(DemoSeeder.paperCopy(of: SampleForm.english(), contrast: 0.22))
        let model = try await model(faint)
        let spots = await model.detectFormFields()
        let page = CGRect(origin: .zero, size: PDFService.letterSize)
        for spot in spots { XCTAssertTrue(page.contains(spot.rect), "\(spot.label) \(spot.rect)") }
        let items = EditorViewModel.fillItems(for: spots, profile: SampleForm.profile(.english))
        model.applyFill(items, signature: nil, initials: nil)
        for note in model.document.page(at: 0)?.annotations ?? [] { XCTAssertTrue(page.contains(note.bounds), "\(note.bounds)") }
    }

    // MARK: Files

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name) \(UUID().uuidString).pdf")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testFilesThatArentPDFsSaySoAndAddNothing() async throws {
        let whole = try XCTUnwrap(SampleForm.english().dataRepresentation())
        let count = library.documents.count
        for (name, data) in [("Words", Data("Not a PDF".utf8)), ("Empty", Data()), ("Header only", Data(whole.prefix(64)))] {
            let url = try file(name, data)
            let router = Router()
            await router.open(externalURL: url, library: library)
            XCTAssertNotNil(router.alertMessage, name)
            XCTAssertNil(router.lockedURL, name)
            XCTAssertTrue(router.path.isEmpty, name)
        }
        XCTAssertEqual(library.documents.count, count)
    }

    func testAPDFThatOnlyRestrictsEditingStillOpensAndExports() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Owner \(UUID().uuidString).pdf")
        XCTAssertTrue(SampleForm.english().write(to: url, withOptions: [.ownerPasswordOption: "folio"]))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let record = try await library.importFile(at: url)
        created.append(record.id)
        let document = try XCTUnwrap(PDFDocument(url: library.fileURL(for: record.id)))
        XCTAssertFalse(document.isLocked)
        let copy = try ProtectedExport().run(XCTUnwrap(document.dataRepresentation()), plan: .init(title: "Copy"))
        defer { ShareFolder.remove(copy.url) }
        XCTAssertEqual(PDFDocument(url: copy.url)?.isEncrypted, false, "The copy opens for whoever gets it")
        XCTAssertEqual(PDFDocument(url: copy.url)?.pageCount, 3)
    }
}
