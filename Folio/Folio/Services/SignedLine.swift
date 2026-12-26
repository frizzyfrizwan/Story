import PDFKit

/// Is there already a signature on a signature line? Signatures are drawn
/// into the page, so the only way to know is to look at the line. The same
/// look works for one drawn with the pen, and for a form that arrived signed.
enum SignedLine {
    /// `rect` is the blank, in display space (see `PageGeometry`).
    static func hasInk(on page: PDFPage, in rect: CGRect, printed: [CGRect] = []) -> Bool {
        // Above the line itself, and no wider than a signature.
        let area = CGRect(
            x: rect.minX + 1, y: rect.minY + rect.height * 0.32,
            width: min(rect.width - 2, 220), height: rect.height * 0.68
        )
        let scale: CGFloat = 3
        let width = Int(area.width * scale), height = Int(area.height * scale)
        guard width > 12, height > 6 else { return false }

        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -area.minX, y: -area.minY)
            page.draw(with: .cropBox, to: context)
            return true
        }
        guard drawn else { return false }

        // Whatever most of the area looks like is the paper, shaded or not.
        var histogram = [Int](repeating: 0, count: 256)
        for value in pixels { histogram[Int(value)] += 1 }
        let paper = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 255
        var ink = pixels.map { abs(Int($0) - paper) > 70 }

        // Printed words, such as a hint in the box, aren't a signature. Nor
        // is the line itself.
        for rect in printed.map({ $0.intersection(area) }) where !rect.isNull && !rect.isEmpty {
            let columns = max(0, Int((rect.minX - area.minX) * scale))..<min(width, Int(((rect.maxX - area.minX) * scale).rounded(.up)))
            let rows = max(0, height - Int(((rect.maxY - area.minY) * scale).rounded(.up)))..<min(height, height - Int((rect.minY - area.minY) * scale))
            for row in rows { for column in columns { ink[row * width + column] = false } }
        }

        // A rule across the box or down its side is part of the form.
        for row in 0..<height {
            let line = row * width..<(row + 1) * width
            if ink[line].lazy.filter({ $0 }).count * 10 > width * 6 { for i in line { ink[i] = false } }
        }
        for column in 0..<width {
            let line = stride(from: column, to: width * height, by: width)
            if line.lazy.filter({ ink[$0] }).count * 100 > height * 95 { for i in line { ink[i] = false } }
        }
        let columns = (0..<width).filter { column in stride(from: column, to: width * height, by: width).contains { ink[$0] } }.count
        let share = Double(ink.lazy.filter { $0 }.count) / Double(width * height)
        return CGFloat(columns) / scale >= 8 && share >= 0.008
    }
}
