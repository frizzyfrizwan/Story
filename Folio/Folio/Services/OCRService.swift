import CoreText
import UIKit
import Vision

/// One line Vision read, with how sure it was and where each part sits.
struct OCRLine {
    let text: String
    /// Normalized to the image, origin at the bottom left.
    let box: CGRect
    let confidence: Float
    /// The box around part of the line. Falls back to the whole line, which
    /// covers more than needed and never less.
    let boxOfRange: (Range<String.Index>) -> CGRect

    var recognized: RecognizedLine { RecognizedLine(text: text, box: box) }
}

/// On-device text recognition and the invisible text layer that makes
/// image-only pages searchable.
enum OCRService {
    enum OCRError: LocalizedError {
        case noImage

        var errorDescription: String? {
            switch self {
            case .noImage: return String(localized: "The page couldn't be drawn for text recognition.")
            }
        }
    }

    /// English plus Simplified Chinese, the reader's own language first.
    static var languages: [String] {
        let preferred = Locale.preferredLanguages.first ?? "en-US"
        return preferred.hasPrefix("zh") ? ["zh-Hans", "en-US"] : ["en-US", "zh-Hans"]
    }

    /// Reads an image on the current thread. Throws when recognition itself
    /// failed, so "nothing written here" and "couldn't look" stay different.
    static func read(_ cgImage: CGImage, orientation: CGImagePropertyOrientation = .up) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:]).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string
            guard !text.trimmed.isEmpty else { return nil }
            return OCRLine(text: text, box: observation.boundingBox, confidence: candidate.confidence) { range in
                (try? candidate.boundingBox(for: range))?.boundingBox ?? observation.boundingBox
            }
        }
    }

    static func recognize(_ image: UIImage) async throws -> [RecognizedLine] {
        guard let cgImage = image.cgImage else { throw OCRError.noImage }
        let orientation = CGImagePropertyOrientation.from(uiOrientation: image.imageOrientation)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try read(cgImage, orientation: orientation).map(\.recognized) })
            }
        }
    }

    /// Draws each recognised line as invisible text (PDF text render mode 3)
    /// so the page can be searched and selected but looks unchanged.
    ///
    /// - Parameters:
    ///   - context: A UIKit-oriented context (origin top-left), e.g. from
    ///     `UIGraphicsPDFRenderer`.
    ///   - imageRect: Where the image the lines were recognised in was drawn.
    static func drawInvisibleText(_ lines: [RecognizedLine], in context: CGContext, imageRect: CGRect) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setTextDrawingMode(.invisible)

        for line in lines {
            var rect = line.rect(in: imageRect.size)
            rect.origin.x += imageRect.minX
            rect.origin.y += imageRect.minY
            guard rect.width > 0.5, rect.height > 0.5 else { continue }

            // PDFKit measures the gap between two words against the font
            // size. At the full size iOS 27 misses a third of the gaps, so
            // the font is smaller and stretched back to the same height;
            // blackout boxes are placed from that height.
            let stretch: CGFloat = 4 / 3
            let fontSize = max(rect.height * 0.8, 1.5) / stretch
            let font = UIFont(name: "Helvetica", size: fontSize) ?? UIFont.systemFont(ofSize: fontSize)
            let attributed = NSAttributedString(string: line.text, attributes: [.font: font])
            let ctLine = CTLineCreateWithAttributedString(attributed)
            let naturalWidth = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
            guard naturalWidth > 0 else { continue }

            // Stretch horizontally so the invisible glyphs sit on the printed ones.
            let horizontalScale = rect.width / naturalWidth
            context.textMatrix = CGAffineTransform(scaleX: horizontalScale, y: -stretch)
            let baseline = rect.maxY - fontSize * stretch * 0.22
            // Word by word, each at its own place, with its space: some
            // versions read only the gap and others only the space, and
            // "HelloFolio" can't be found by searching for "Hello Folio".
            let text = line.text as NSString
            var start = 0
            while start < text.length {
                let space = text.rangeOfCharacter(from: .whitespaces, options: [], range: NSRange(location: start, length: text.length - start))
                let end = space.location == NSNotFound ? text.length : space.location
                if end > start {
                    let word = NSAttributedString(string: text.substring(with: NSRange(location: start, length: min(end + 1, text.length) - start)), attributes: [.font: font])
                    let offset = CTLineGetOffsetForStringIndex(ctLine, start, nil)
                    context.textPosition = CGPoint(x: rect.minX + offset * horizontalScale, y: baseline)
                    CTLineDraw(CTLineCreateWithAttributedString(word), context)
                }
                start = end + 1
            }
        }
    }
}
