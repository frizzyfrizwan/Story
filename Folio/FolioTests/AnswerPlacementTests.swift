import PDFKit
import XCTest
@testable import Folio

/// Answers stand just above the line, at the height of the printed label,
/// whatever size the form is printed in.
@MainActor
final class AnswerPlacementTests: XCTestCase {
    func testAnswersStandOnTheLine() throws {
        for size in [8, 9, 10, 11, 12, 14] as [CGFloat] {
            for label in [UIFont.systemFont(ofSize: size), try XCTUnwrap(UIFont(name: "Helvetica", size: size)), try XCTUnwrap(UIFont(name: "TimesNewRomanPSMT", size: size))] {
                let baseline: CGFloat = 200
                let page = try XCTUnwrap(PDFDocument(data: UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 400)).pdfData { context in
                    context.beginPage()
                    // Placed by its baseline: how far below a point `draw(at:)`
                    // puts the system font depends on the phone's language.
                    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Full name: ______________________", attributes: [.font: label, .foregroundColor: UIColor.black]))
                    context.cgContext.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                    context.cgContext.textPosition = CGPoint(x: 60, y: baseline)
                    CTLineDraw(line, context.cgContext)
                })?.page(at: 0))
                let spot = try XCTUnwrap(FormDetector.detect(on: page, pageIndex: 0, lines: FormDetector.textLines(on: page)).first)
                for text in ["HEHEH", "王田工"] {
                    let answer = FormFiller.textAnnotation(text, in: spot.rect, visible: page.bounds(for: .cropBox))
                    page.addAnnotation(answer)
                    let gap = baseline - (try XCTUnwrap(lowestInk(on: page)))
                    page.removeAnnotation(answer)
                    XCTAssertEqual(gap, 2.1, accuracy: 1.1, "\(text) \(label.fontName) \(size)")
                }
            }
        }
    }

    func testALongAnswerShrinksBeforeItRunsIntoTheNextLabel() {
        let blank = CGRect(x: 100, y: 200, width: 110, height: 14)
        let short = FormFiller.font(for: "jane@example.com", in: blank)
        let long = FormFiller.font(for: "jane.appleseed@example.com", in: blank)
        XCTAssertEqual(short.pointSize, 14 * 0.82, accuracy: 0.01)
        XCTAssertLessThan(long.pointSize, short.pointSize)
        XCTAssertLessThanOrEqual(("jane.appleseed@example.com" as NSString).size(withAttributes: [.font: long]).width, 110)
        XCTAssertEqual(FormFiller.font(for: String(repeating: "word ", count: 40), in: blank).pointSize, 7, accuracy: 0.01, "Never too small to read")
    }

    /// Someone who gets the copy can search it, and so can the check before
    /// sharing. iOS 17 weaves text on the same line together.
    func testAnswersStaySearchableOverTheLine() throws {
        for size in [8, 9, 10, 11, 12, 14] as [CGFloat] {
            for label in [UIFont.systemFont(ofSize: size), try XCTUnwrap(UIFont(name: "Helvetica", size: size)), try XCTUnwrap(UIFont(name: "TimesNewRomanPSMT", size: size))] {
                for answer in ["Jane Appleseed", "415-55-0182"] {
                    let page = try XCTUnwrap(PDFDocument(data: UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 400)).pdfData { context in
                        context.beginPage()
                        for row in 0..<3 {
                            NSAttributedString(string: "Full name: ______________________", attributes: [.font: label])
                                .draw(at: CGPoint(x: 60, y: 120 + CGFloat(row) * 24))
                        }
                    })?.page(at: 0))
                    let spots = FormDetector.detect(on: page, pageIndex: 0, lines: FormDetector.textLines(on: page))
                    for spot in spots { page.addAnnotation(FormFiller.textAnnotation(answer, in: spot.rect, visible: page.bounds(for: .cropBox))) }
                    let copy = PDFDocument()
                    copy.insert(try XCTUnwrap(PDFService.flatten(page: page)), at: 0)
                    let reopened = try XCTUnwrap(copy.dataRepresentation().flatMap(PDFDocument.init(data:)))
                    XCTAssertEqual(reopened.findString(answer, withOptions: []).count, spots.count, "\(answer) \(label.fontName) \(size)")
                }
            }
        }
    }

    /// The lowest row with the ink colour, in points from the top.
    private func lowestInk(on page: PDFPage) -> CGFloat? {
        let scale = 8, width = 612 * scale, height = 400 * scale
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        page.draw(with: .mediaBox, to: context)
        for row in stride(from: height - 1, through: 0, by: -1) {
            for column in stride(from: 0, to: width, by: 2) {
                let i = (row * width + column) * 4
                if pixels[i] < 80, pixels[i + 2] > 70, Int(pixels[i + 2]) - Int(pixels[i]) > 40 { return CGFloat(row + 1) / CGFloat(scale) }
            }
        }
        return nil
    }
}
