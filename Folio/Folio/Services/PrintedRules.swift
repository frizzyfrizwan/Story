import PDFKit

/// The lines printed on a page to write on, found by looking at the page.
/// A photo of a form has no text saying where its lines are, and the paper is
/// rarely quite straight, so each one is followed as it slopes.
struct PrintedRule {
    /// Left and right end, in display space.
    let start: CGPoint
    let end: CGPoint

    var length: CGFloat { end.x - start.x }

    func y(at x: CGFloat) -> CGFloat {
        guard length > 0 else { return start.y }
        return start.y + (end.y - start.y) * min(max((x - start.x) / length, 0), 1)
    }

    /// Small boxes along the line, for telling it apart from handwriting.
    var pieces: [CGRect] {
        stride(from: start.x, to: end.x, by: 6).map { x in
            CGRect(x: x - 1, y: y(at: x + 3) - 1.8, width: 8, height: 3.6)
        }
    }
}

enum PrintedRules {
    private struct Run {
        var row: Int
        var from: Int
        var to: Int
    }

    static func find(on page: PDFPage) -> [PrintedRule] {
        let size = PageGeometry(page: page).displaySize
        let longest = max(size.width, size.height, 1)
        let scale = min(2, 2400 / longest)
        let width = Int(size.width * scale), height = Int(size.height * scale)
        guard width > 40, height > 40 else { return [] }

        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: context)
            return true
        }
        guard drawn else { return [] }

        // Part of a line is darker than the paper just above and just below
        // it. Comparing with the paper beside it copes with shadows.
        let reach = max(3, Int((2.6 * scale).rounded()))
        var runs: [Run] = []
        var rowStart: [Int] = Array(repeating: 0, count: height + 1)
        pixels.withUnsafeBufferPointer { p in
            for row in 0..<height {
                rowStart[row] = runs.count
                guard row >= reach, row < height - reach else { continue }
                let here = row * width, above = here - reach * width, below = here + reach * width
                var from = -1, last = -1
                for x in 0..<width {
                    let paper = min(p[above + x], p[below + x])
                    guard paper > 40, Int(paper) - Int(p[here + x]) > 26 else { continue }
                    if from < 0 { from = x } else if x - last > 3 {
                        if last - from >= 5 { runs.append(Run(row: row, from: from, to: last)) }
                        from = x
                    }
                    last = x
                }
                if from >= 0, last - from >= 5 { runs.append(Run(row: row, from: from, to: last)) }
            }
            rowStart[height] = runs.count
        }

        // Runs that touch in neighbouring rows belong to one sloping line.
        var parent = Array(runs.indices)
        func root(_ index: Int) -> Int {
            var i = index
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for row in 1..<height {
            var j = rowStart[row - 1]
            for i in rowStart[row]..<rowStart[row + 1] {
                while j < rowStart[row], runs[j].to + 4 < runs[i].from { j += 1 }
                var k = j
                while k < rowStart[row], runs[k].from <= runs[i].to + 4 {
                    parent[root(k)] = root(i)
                    k += 1
                }
            }
        }

        return Dictionary(grouping: runs.indices, by: root).values.compactMap { members in
            let pieces = members.map { runs[$0] }
            guard let left = pieces.map(\.from).min(), let right = pieces.map(\.to).max() else { return nil }
            let long = right - left
            guard CGFloat(long) >= 20 * scale else { return nil }
            // A straight line through the runs, longer ones counting more.
            var weight = 0.0, sumX = 0.0, sumY = 0.0, sumXX = 0.0, sumXY = 0.0, ink = 0
            for run in pieces {
                let n = Double(run.to - run.from + 1), x = Double(run.from + run.to) / 2, y = Double(run.row)
                weight += n; sumX += n * x; sumY += n * y; sumXX += n * (x * x + n * n / 12); sumXY += n * x * y
                ink += run.to - run.from + 1
            }
            let spread = weight * sumXX - sumX * sumX
            let slope = spread > 0 ? (weight * sumXY - sumX * sumY) / spread : 0
            let offset = (sumY - slope * sumX) / weight
            // Thin, unbroken and near enough level: not a word or a drawing.
            guard abs(slope) < 0.09, Double(ink) < Double(long) * 3.2 * Double(scale), Double(ink) > Double(long) * 0.7 else { return nil }
            let off = pieces.contains { run in abs(Double(run.row) - offset - slope * Double(run.from + run.to) / 2) > Double(2.4 * scale) }
            guard !off else { return nil }
            func point(_ x: Int) -> CGPoint {
                CGPoint(x: CGFloat(x) / scale, y: size.height - (CGFloat(offset + slope * Double(x)) + 0.5) / scale)
            }
            return PrintedRule(start: point(left), end: point(right))
        }
        .sorted { $0.start.y == $1.start.y ? $0.start.x < $1.start.x : $0.start.y > $1.start.y }
    }
}
