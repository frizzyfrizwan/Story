import PDFKit
import UIKit

/// The three things that can fail while looking at a page. Tests replace
/// them to check that a failure is reported and never passed off as "clean".
struct PageReader {
    var flatten: (PDFPage) -> PDFPage?
    var render: (PDFPage, CGFloat) -> CGImage?
    var recognize: (CGImage) throws -> [OCRLine]

    static let live = PageReader(
        flatten: PDFService.flatten(page:),
        render: { page, scale in autoreleasepool { PDFService.render(page: page, scale: scale).cgImage } },
        recognize: { try OCRService.read($0) }
    )
}

/// A page's text together with where every part of it is, in display space.
struct PageText {
    let string: String
    let rects: (NSRange) -> [CGRect]
    /// The text printed inside a rectangle.
    let within: (CGRect) -> String

    /// The text in the file itself, typed-in values and notes included when
    /// `page` has been flattened.
    init(page: PDFPage) {
        string = page.string ?? ""
        rects = { range in
            guard let selection = page.selection(for: range) else { return [] }
            let lines = selection.selectionsByLine().map { $0.bounds(for: page) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
            if !lines.isEmpty { return lines }
            let whole = selection.bounds(for: page)
            return whole.isNull || whole.isEmpty ? [] : [whole]
        }
        within = { page.selection(for: $0)?.string ?? "" }
    }

    /// Text Vision read from a picture of the page.
    init(lines: [OCRLine], size: CGSize) {
        func display(_ box: CGRect) -> CGRect {
            CGRect(x: box.minX * size.width, y: box.minY * size.height, width: box.width * size.width, height: box.height * size.height)
        }
        // Top to bottom, then left to right, so a value follows its label.
        let sorted = lines.sorted {
            abs($0.box.midY - $1.box.midY) > min($0.box.height, $1.box.height) * 0.5 ? $0.box.midY > $1.box.midY : $0.box.minX < $1.box.minX
        }
        var joined = ""
        var starts: [Int] = []
        for line in sorted {
            starts.append((joined as NSString).length)
            joined += line.text + "\n"
        }
        string = joined
        rects = { range in
            var result: [CGRect] = []
            for (index, line) in sorted.enumerated() {
                let length = (line.text as NSString).length
                let overlap = NSIntersectionRange(range, NSRange(location: starts[index], length: length))
                guard overlap.length > 0 else { continue }
                let local = NSRange(location: overlap.location - starts[index], length: overlap.length)
                let box = Range(local, in: line.text).map(line.boxOfRange) ?? line.box
                // Vision's boxes hug the ink, so leave a little room.
                result.append(display(box).insetBy(dx: -2, dy: -2))
            }
            return result
        }
        within = { area in
            sorted.filter { area.contains(display($0.box).center) }.map(\.text).joined(separator: " ")
        }
    }
}

/// A small grey copy of a page, for asking whether anything shows in an area.
struct PageBitmap {
    private let pixels: [UInt8]
    private let width: Int
    private let height: Int
    private let scale: CGFloat

    init?(_ image: CGImage, displaySize: CGSize) {
        let longest = max(displaySize.width, displaySize.height, 1)
        let scale = min(1.5, 1800 / longest)
        let width = max(1, Int(displaySize.width * scale))
        let height = max(1, Int(displaySize.height * scale))
        var buffer = [UInt8](repeating: 255, count: width * height)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        pixels = buffer
        self.width = width
        self.height = height
        self.scale = scale
    }

    /// The darkest and lightest grey inside a display-space rectangle.
    func greys(in rect: CGRect) -> ClosedRange<UInt8>? {
        let x0 = max(0, Int((rect.minX * scale).rounded(.down)))
        let x1 = min(width - 1, Int((rect.maxX * scale).rounded(.up)))
        // Rows run from the top; display space from the bottom.
        let y0 = max(0, height - 1 - Int((rect.maxY * scale).rounded(.up)))
        let y1 = min(height - 1, height - 1 - Int((rect.minY * scale).rounded(.down)))
        guard x0 <= x1, y0 <= y1 else { return nil }
        var low = UInt8.max
        var high = UInt8.min
        for y in y0...y1 {
            for x in x0...x1 {
                let value = pixels[y * width + x]
                if value < low { low = value }
                if value > high { high = value }
            }
        }
        return low...high
    }

    /// Nothing but one flat colour, so any text here can't be seen.
    func isFlat(_ rect: CGRect) -> Bool {
        guard let greys = greys(in: rect) else { return false }
        return Int(greys.upperBound) - Int(greys.lowerBound) < 10
    }

    var isBlank: Bool {
        guard let low = pixels.min(), let high = pixels.max() else { return true }
        return Int(high) - Int(low) < 10
    }
}
