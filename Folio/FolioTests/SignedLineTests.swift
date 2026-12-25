import PDFKit
import XCTest
@testable import Folio

/// A line that is already signed isn't offered again, and nothing printed on
/// a form is mistaken for a signature.
@MainActor
final class SignedLineTests: XCTestCase {
    private var library: LibraryStore!
    private var created: [UUID] = []

    override func setUp() async throws { library = LibraryStore() }
    override func tearDown() async throws { created.forEach(library.delete) }

    private func model(_ document: PDFDocument) async throws -> EditorViewModel {
        let record = try await library.add(document: document, name: "Signed \(UUID().uuidString.prefix(5))", isScanned: false)
        created.append(record.id)
        return EditorViewModel(record: record, document: document, library: library)
    }

    /// Pages stored sideways and turned back, as a scanner app may leave them.
    private func turnedToRead(_ source: PDFDocument) throws -> PDFDocument {
        let result = PDFDocument()
        for page in source.allPages {
            page.rotation = 90
            result.insert(try XCTUnwrap(PDFService.flatten(page: page)), at: result.pageCount)
        }
        let document = try XCTUnwrap(result.dataRepresentation().flatMap(PDFDocument.init(data:)))
        for page in document.allPages { page.rotation = 270 }
        return document
    }

    private func page(_ draw: @escaping (CGContext) -> Void) throws -> PDFPage {
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: PDFService.letterSize)).pdfData { context in
            context.beginPage()
            draw(context.cgContext)
        }
        return try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
    }

    private func marks(on page: PDFPage) -> [FormFieldSpot] {
        FormDetector.detect(on: page, pageIndex: 0, lines: FormDetector.textLines(on: page)).filter(\.field.isMark)
    }

    private func write(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 11) {
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: size)])
    }

    func testAFormThatWasSignedIsNotOfferedForSigningAgain() async throws {
        for rotation in [0, 270] {
            let document = rotation == 0 ? SampleForm.english() : try turnedToRead(SampleForm.english())
            let model = try await model(document)
            let signature = try XCTUnwrap(SignaturePadView.renderTyped("Jane Appleseed")).trimmedToOpaqueBounds()
            let initials = try XCTUnwrap(SignaturePadView.renderTyped("JA")).trimmedToOpaqueBounds()
            let before = await model.detectFormFields()
            let roles = FormRoles(spots: before)
            let mine = before.filter { $0.field.isMark && roles.owner(of: $0) == .mine }
            XCTAssertEqual(mine.count, 3, "turned \(rotation)")
            let items = EditorViewModel.fillItems(for: before, profile: SampleForm.profile(.english))
            model.applyFill(items, signature: signature, initials: initials)

            let after = await model.detectFormFields()
            XCTAssertEqual(after.filter { roles.owner(of: $0) == .mine }.map(\.label), [], "turned \(rotation): everything of theirs is done")
            XCTAssertEqual(after.count, before.count - items.filter(\.isOn).count, "Other people's lines are still open")
            XCTAssertTrue(after.contains { $0.field.isMark && roles.owner(of: $0) == .someoneElse })
            await model.refreshBriefCounts()
            model.undo()
            let undone = await model.detectFormFields()
            XCTAssertEqual(undone.count, before.count, "Undo opens the lines again")
        }
    }

    func testAScanThatArrivesSignedIsRecognized() throws {
        let signature = try XCTUnwrap(SignaturePadView.renderTyped("Li Wei")).trimmedToOpaqueBounds()
        let line = RecognizedLine(text: "Signature: ____________________", box: CGRect(x: 0.1, y: 0.8, width: 0.6, height: 0.02))
        for signed in [false, true] {
            let page = try page { _ in
                UIColor(white: 0.93, alpha: 1).setFill()
                UIRectFill(CGRect(origin: .zero, size: PDFService.letterSize))
                UIColor.black.setFill()
                UIRectFill(CGRect(x: 180, y: 158, width: 240, height: 1))
                if signed { signature.draw(in: CGRect(x: 200, y: 130, width: 110, height: 32)) }
            }
            let spots = FormDetector.detect(on: page, pageIndex: 0, lines: FormDetector.ocrLines([line], pageBounds: page.bounds(for: .cropBox)))
            XCTAssertEqual(spots.count, signed ? 0 : 1)
        }
    }

    /// Hiding a line someone still has to sign would be worse than offering
    /// one twice, so everything a form prints around a line is left alone.
    func testPrintedPartsOfAFormAreNotSignatures() throws {
        let pages: [(String, (CGContext) -> Void)] = [
            ("underscores", { _ in self.write("Signature: ______________________", 60, 200) }),
            ("small print", { _ in self.write("Signature: ______________________", 60, 200, size: 7) }),
            ("an x to sign at", { _ in self.write("Signature: x_____________________", 60, 200) }),
            ("a box", { cg in
                self.write("Signature:", 66, 203)
                cg.stroke(CGRect(x: 60, y: 196, width: 300, height: 26))
                cg.stroke(CGRect(x: 130, y: 196, width: 230, height: 26))
            }),
            ("a shaded box", { cg in
                cg.setFillColor(gray: 0.86, alpha: 1)
                cg.fill(CGRect(x: 120, y: 190, width: 300, height: 34))
                self.write("Signature: ______________________", 60, 200)
            }),
            ("a ruled line", { cg in
                self.write("Signature", 60, 200)
                cg.setLineWidth(1)
                cg.strokeLineSegments(between: [CGPoint(x: 115, y: 212), CGPoint(x: 360, y: 212)])
            }),
            ("a note under the line", { _ in
                self.write("Signature: ______________________", 60, 200)
                self.write("Sign with your full legal name in black ink", 120, 214, size: 7)
            }),
        ]
        for (name, draw) in pages {
            XCTAssertEqual(marks(on: try page(draw)).count, 1, name)
        }
    }
}
