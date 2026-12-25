import PDFKit
import UIKit

/// How much of one page Folio could really read.
struct PageCheck: Identifiable, Equatable {
    enum Coverage: Equatable {
        case full
        /// Folio read some of it and knows it missed some.
        case partial(Problem)
        case unchecked(Problem)
    }

    enum Problem: Equatable {
        /// There are marks on the page, and none of them could be read.
        case noReadableText
        case hardToRead
        case recognitionFailed
        case couldNotDraw

        var message: String {
            switch self {
            case .noReadableText: return String(localized: "Folio couldn't find readable text in this picture or drawing.")
            case .hardToRead: return String(localized: "Some of the writing is too faint, small or messy to read.")
            case .recognitionFailed: return String(localized: "Text recognition stopped before it finished.")
            case .couldNotDraw: return String(localized: "Folio couldn't open this page.")
            }
        }
    }

    let pageIndex: Int
    let coverage: Coverage
    var id: Int { pageIndex }

    var problem: Problem? {
        switch coverage {
        case .full: return nil
        case .partial(let problem), .unchecked(let problem): return problem
        }
    }
}

/// Text that is in the file but can't be seen on the page.
struct HiddenText: Equatable {
    enum Reason: Equatable {
        /// Under a retyped line, a box or a sticker that could be lifted off.
        case covered
        /// Outside the visible part of the page.
        case outsidePage
    }

    let pageIndex: Int
    let reason: Reason
    let sample: String
}

struct SafetyReport {
    var pages: [PageCheck] = []
    var candidates: [RedactionCandidate] = []
    var hidden: [HiddenText] = []
    var detailKeys: [String] = []

    var highRisk: [RedactionCandidate] { candidates.filter(\.kind.isHighRisk) }
    var contact: [RedactionCandidate] { candidates.filter { !$0.kind.isHighRisk && $0.kind != .custom } }
    var problemPages: [PageCheck] { pages.filter { $0.problem != nil } }
    var pagesWithHiddenText: [Int] { Array(Set(hidden.map(\.pageIndex))).sorted() }
}

/// Reads every page the way the person receiving it could: the text in the
/// file, what was typed or drawn on top, words inside pictures, and text that
/// is hidden under something or outside the visible page.
struct SafetyScanner {
    var reader: PageReader = .live
    /// Pages below this are read again with Vision only when they need it.
    var ocrScale: CGFloat = 2.5

    func scan(
        _ document: PDFDocument,
        pages: [Int]? = nil,
        customTerms: [String] = [],
        progress: (Double) -> Void = { _ in }
    ) -> SafetyReport {
        var report = SafetyReport()
        report.detailKeys = Self.documentDetails(in: document)
        let indices = pages ?? Array(document.pageIndices)
        for (step, index) in indices.enumerated() {
            if Task.isCancelled { break }
            autoreleasepool { scanPage(index, of: document, terms: customTerms, into: &report) }
            progress(Double(step + 1) / Double(max(1, indices.count)))
        }
        return report
    }

    private func scanPage(_ index: Int, of document: PDFDocument, terms: [String], into report: inout SafetyReport) {
        guard let page = document.page(at: index) else {
            report.pages.append(PageCheck(pageIndex: index, coverage: .unchecked(.couldNotDraw)))
            return
        }
        let geometry = PageGeometry(page: page)
        report.hidden += Self.textOutside(page, index: index)
        report.hidden += Self.textUnderAnnotations(on: page, index: index)

        // Flattened, the page's text includes typed-in values and notes.
        let flat = reader.flatten(page)
        let fileText = flat.map { PageText(page: $0) }
        let hasFileText = !(fileText?.string.trimmed.isEmpty ?? true)
        var found: [RedactionCandidate] = []
        if let fileText {
            found += candidates(in: fileText, geometry: geometry, index: index, terms: terms)
            // Without the drawn lines, two numbers can run together. As it is
            // printed, the text still has them apart.
            if let flat, flat.string?.contains("__") == true {
                let printed = candidates(in: PageText(page: flat, keepsLines: true), geometry: geometry, index: index, terms: terms)
                found = Self.adding(printed, to: found)
            }
        }

        let image = reader.render(page, ocrScale)
        let bitmap = image.flatMap { PageBitmap($0, displaySize: geometry.displaySize) }
        if let fileText, let bitmap {
            report.hidden += Self.invisibleText(fileText, bitmap: bitmap, index: index, known: report.hidden)
        }

        var coverage: PageCheck.Coverage = .full
        let mayHoldMore = !hasFileText || Self.needsPictureReading(page: page, flat: flat, text: fileText?.string ?? "")
        if flat == nil, image == nil {
            coverage = .unchecked(.couldNotDraw)
        } else if flat == nil || image == nil {
            coverage = .partial(.couldNotDraw)
        }
        if mayHoldMore, let image {
            do {
                let lines = try reader.recognize(image)
                let ocrText = PageText(lines: lines, size: geometry.displaySize)
                found = Self.merging(found, with: candidates(in: ocrText, geometry: geometry, index: index, terms: terms))
                if lines.isEmpty {
                    if !(bitmap?.isBlank ?? false) { coverage = hasFileText ? .partial(.noReadableText) : .unchecked(.noReadableText) }
                } else if Self.isHardToRead(lines) {
                    coverage = .partial(.hardToRead)
                }
            } catch {
                coverage = hasFileText ? .partial(.recognitionFailed) : .unchecked(.recognitionFailed)
            }
        }
        report.pages.append(PageCheck(pageIndex: index, coverage: coverage))
        report.candidates += found.sorted { $0.bounds.maxY > $1.bounds.maxY }
    }

    // MARK: - Finding values

    private func candidates(in text: PageText, geometry: PageGeometry, index: Int, terms: [String]) -> [RedactionCandidate] {
        let ns = text.string as NSString
        guard ns.length > 0 else { return [] }
        let matches = RedactionFinder.matches(in: text.string, customTerms: terms)
        var result: [RedactionCandidate] = []
        func add(_ kind: RedactionCandidate.Kind, _ range: NSRange) {
            let rects = text.rects(range).map(geometry.pageRect)
            guard !rects.isEmpty else { return }
            let value = ns.substring(with: range).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let candidate = RedactionCandidate(kind: kind, text: value, pageIndex: index, rects: rects)
            // A word the person asked for may sit inside something found already.
            let repeated = result.contains { $0.kind != kind && $0.bounds.insetBy(dx: -2, dy: -2).contains(candidate.bounds) }
            if !repeated { result.append(candidate) }
        }
        for match in matches { add(match.kind, match.range) }
        // A value typed onto a blank is far from its label in the text, but
        // right beside it on the page.
        for range in RedactionFinder.unlabelledNumbers(in: text.string, excluding: matches) {
            guard let rect = text.rects(range).first else { continue }
            let left = CGRect(x: 0, y: rect.minY, width: max(0, rect.minX - 1), height: rect.height)
            let above = CGRect(x: rect.minX - 12, y: rect.maxY, width: rect.width + 24, height: rect.height * 1.6)
            if let kind = RedactionFinder.kind(forLabel: text.within(left)) ?? RedactionFinder.kind(forLabel: text.within(above)) {
                add(kind, range)
            }
        }
        return result
    }

    /// `printed` finds what `found` missed. What was read across a line into
    /// the next number gives way to it.
    private static func adding(_ printed: [RedactionCandidate], to found: [RedactionCandidate]) -> [RedactionCandidate] {
        var result = found
        for candidate in printed {
            // Whole boxes only: what covers just a part of another finding
            // must never replace it.
            func covers(_ a: RedactionCandidate, _ b: RedactionCandidate) -> Bool {
                b.rects.allSatisfy { part in a.rects.contains { $0.insetBy(dx: -2, dy: -2).contains(part) } }
            }
            if result.contains(where: { $0.kind == candidate.kind && covers($0, candidate) }) { continue }
            if candidate.kind == .cardNumber || candidate.kind == .idNumber || candidate.kind == .accountNumber {
                result.removeAll { $0.kind != .custom && covers(candidate, $0) }
            }
            result.append(candidate)
        }
        return result
    }

    /// The same value read from the file and from the picture becomes one
    /// entry that covers both places.
    private static func merging(_ first: [RedactionCandidate], with second: [RedactionCandidate]) -> [RedactionCandidate] {
        var result = first
        for candidate in second {
            let match = result.firstIndex { other in
                other.kind == candidate.kind && other.bounds.insetBy(dx: -4, dy: -4).intersects(candidate.bounds)
            }
            if let match {
                let other = result[match]
                result[match] = RedactionCandidate(
                    kind: other.kind, text: other.text, pageIndex: other.pageIndex, rects: other.rects + candidate.rects, isSelected: other.isSelected)
            } else {
                result.append(candidate)
            }
        }
        return result
    }

    private static func isHardToRead(_ lines: [OCRLine]) -> Bool {
        let unsure = lines.filter { $0.confidence < 0.4 }.count
        return Double(unsure) > Double(lines.count) * 0.15
    }

    // MARK: - Pictures

    /// Words can hide from the file's text inside photos, scans, drawings and
    /// fonts that don't say which letters they show.
    static func needsPictureReading(page: PDFPage, flat: PDFPage?, text: String) -> Bool {
        let drawn = page.annotations.contains { ["Ink", "Stamp"].contains(EditorViewModel.normalizedType(of: $0)) }
        if drawn || looksGarbled(text) { return true }
        return [flat, page].contains { page in
            guard let resources = page?.pageRef?.dictionary.flatMap({ dictionary(in: $0, key: "Resources") }) else { return false }
            return hasImage(resources, depth: 0)
        }
    }

    static func looksGarbled(_ text: String) -> Bool {
        let scalars = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
        guard scalars.count >= 8 else { return false }
        let odd = scalars.filter { scalar in
            scalar == "\u{FFFD}" || (0xE000...0xF8FF).contains(scalar.value) || CharacterSet.controlCharacters.contains(scalar)
        }.count
        return Double(odd) / Double(scalars.count) > 0.08
    }

    private static func dictionary(in parent: CGPDFDictionaryRef, key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(parent, key, &value) ? value : nil
    }

    private static func hasImage(_ resources: CGPDFDictionaryRef, depth: Int) -> Bool {
        guard depth < 6, let objects = dictionary(in: resources, key: "XObject") else { return false }
        var found = false
        CGPDFDictionaryApplyBlock(objects, { _, object, _ in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let info = CGPDFStreamGetDictionary(stream) else { return true }
            var name: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(info, "Subtype", &name), let name else { return true }
            switch String(cString: name) {
            case "Image": found = true
            case "Form":
                if let inner = dictionary(in: info, key: "Resources"), hasImage(inner, depth: depth + 1) { found = true }
            default: break
            }
            return !found
        }, nil)
        return found
    }

    // MARK: - Hidden text

    /// Text beyond the crop: gone from view, still in the file.
    static func textOutside(_ page: PDFPage, index: Int) -> [HiddenText] {
        let crop = page.bounds(for: .cropBox)
        // A page of its own, made from the page's bytes. Changing the edges of
        // `page.copy()` would also change the original page when its document
        // is saved, and PDFKit keeps the copy's old text anyway.
        guard let data = page.dataRepresentation,
              let shown = PDFDocument(data: data)?.page(at: 0),
              let holder = PDFDocument(data: data), let edited = holder.page(at: 0) else { return [] }
        let sheet = edited.bounds(for: .mediaBox).union(crop).insetBy(dx: -4000, dy: -4000)
        edited.setBounds(sheet, for: .mediaBox)
        edited.setBounds(sheet, for: .cropBox)
        for annotation in edited.annotations { edited.removeAnnotation(annotation) }
        // Saved and opened again, the page is read afresh with its new
        // edges. Without that, some iOS versions keep the cropped text.
        guard let enlarged = holder.dataRepresentation(),
              let copy = PDFDocument(data: enlarged)?.page(at: 0) else { return [] }
        // What the page shows against what the file holds, both read afresh.
        // Text is compared, not positions: PDFKit versions measure positions
        // on a page with moved edges from different corners.
        let visible = shown.string ?? ""
        let all = copy.string ?? ""
        let count: (String) -> Int = { $0.filter { !$0.isWhitespace }.count }
        guard count(all) > count(visible) else { return [] }
        let seen = Set(visible.components(separatedBy: .newlines).map(\.trimmed))
        let extra = all.components(separatedBy: .newlines).map(\.trimmed).filter { !$0.isEmpty && !seen.contains($0) }
        let sample = (extra.isEmpty ? all : extra.joined(separator: " ")).trimmed
        return [HiddenText(pageIndex: index, reason: .outsidePage, sample: String(sample.prefix(60)))]
    }

    /// Text beneath a solid note, box or sticker that anyone could move.
    static func textUnderAnnotations(on page: PDFPage, index: Int) -> [HiddenText] {
        for annotation in page.annotations {
            let solid: Bool
            switch EditorViewModel.normalizedType(of: annotation) {
            case "FreeText": solid = annotation.color.cgColor.alpha > 0.5
            case "Square", "Circle", "Polygon": solid = (annotation.interiorColor?.cgColor.alpha ?? 0) > 0.5
            case "Stamp", "Redact": solid = true
            default: solid = false
            }
            guard solid else { continue }
            let covered = page.selection(for: annotation.bounds.insetBy(dx: 1, dy: 1))?.string?.trimmed ?? ""
            if !covered.isEmpty { return [HiddenText(pageIndex: index, reason: .covered, sample: String(covered.prefix(60)))] }
        }
        return []
    }

    /// Words the file contains where the page shows one flat colour: white on
    /// white, or under a black box drawn into the page.
    private static func invisibleText(_ text: PageText, bitmap: PageBitmap, index: Int, known: [HiddenText]) -> [HiddenText] {
        guard !known.contains(where: { $0.pageIndex == index && $0.reason == .covered }) else { return [] }
        let ns = text.string as NSString
        var hidden: [String] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byWords) { word, range, _, _ in
            guard let word, word.contains(where: { $0.isLetter || $0.isNumber }) else { return }
            let rects = text.rects(range)
            guard !rects.isEmpty, rects.allSatisfy({ $0.height > 2 && bitmap.isFlat($0.insetBy(dx: -1, dy: -1)) }) else { return }
            hidden.append(word)
        }
        guard hidden.joined().count >= 3 else { return [] }
        return [HiddenText(pageIndex: index, reason: .covered, sample: String(hidden.prefix(8).joined(separator: " ").prefix(60)))]
    }

    // MARK: - Document details

    /// Author, creating app and similar details stored beside the pages.
    static func documentDetails(in document: PDFDocument) -> [String] {
        let keys: [PDFDocumentAttribute] = [.authorAttribute, .creatorAttribute, .keywordsAttribute, .subjectAttribute]
        let attributes = document.documentAttributes ?? [:]
        return keys.compactMap { key in
            switch attributes[key] {
            case nil: return nil
            case let text as String where text.trimmed.isEmpty: return nil
            case let list as [Any] where list.isEmpty: return nil
            default: return key.rawValue
            }
        }
    }
}
