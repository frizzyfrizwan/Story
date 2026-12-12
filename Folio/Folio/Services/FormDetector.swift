import PDFKit
import UIKit

/// A blank on a page that "Fill it for me" can fill.
struct FormFieldSpot: Identifiable {
    let id = UUID()
    let pageIndex: Int
    let field: ProfileField
    /// The label as printed, e.g. "Tenant Signature".
    let label: String
    /// Where the value goes, in page space (PDF points, origin bottom-left).
    let rect: CGRect
    /// The interactive form field, when the PDF has one.
    let widget: PDFAnnotation?
    /// The whole printed line the label sits on.
    var context: String = ""

    /// Lines meant for someone else (landlord, witness, office use) start unselected.
    /// The words naming this field itself don't count: "Employer:" asks for
    /// your employer, while "Employer signature" is someone else's line.
    var isLikelyForSomeoneElse: Bool {
        FormDetector.isLikelyOtherParty(FormDetector.removingPhrases(of: field, from: label + " " + context))
    }
}

/// One line of text on a page, with a way to measure any part of it.
struct PageTextLine {
    let text: String
    let rect: CGRect
    let boundsOfRange: (NSRange) -> CGRect
}

/// Finds blanks to fill: real PDF form fields, printed "Name: ____" lines,
/// "____ / Signature" blocks with the label underneath, and the same on
/// scanned pages through OCR.
enum FormDetector {
    // MARK: - Labels

    /// Phrases forms use for each field. Matching prefers the longest phrase.
    static let labelPhrases: [(phrase: String, field: ProfileField)] = [
        ("full legal name", .fullName), ("full name", .fullName), ("legal name", .fullName),
        ("printed name", .fullName), ("print name", .fullName), ("your name", .fullName),
        ("applicant's name", .fullName), ("applicant name", .fullName), ("tenant name", .fullName),
        ("employee name", .fullName), ("customer name", .fullName), ("patient name", .fullName),
        ("client name", .fullName), ("name", .fullName),
        ("first name", .firstName), ("given name", .firstName),
        ("last name", .lastName), ("family name", .lastName), ("surname", .lastName),
        ("e-mail address", .email), ("email address", .email), ("e-mail", .email), ("email", .email),
        ("telephone number", .phone), ("phone number", .phone), ("mobile number", .phone),
        ("cell phone", .phone), ("telephone", .phone), ("mobile", .phone), ("phone", .phone),
        ("cell", .phone), ("tel", .phone),
        ("residential address", .address), ("current address", .address), ("mailing address", .address),
        ("home address", .address), ("address", .address),
        ("street address", .street), ("address line 1", .street), ("street", .street),
        ("city", .city), ("town", .city),
        ("state", .state), ("province", .state),
        ("postal code", .postalCode), ("zip code", .postalCode), ("postcode", .postalCode), ("zip", .postalCode),
        ("country", .country),
        ("date of birth", .dateOfBirth), ("birth date", .dateOfBirth), ("birthdate", .dateOfBirth),
        ("d.o.b.", .dateOfBirth), ("dob", .dateOfBirth),
        ("company name", .company), ("business name", .company), ("organization", .company),
        ("employer", .company), ("company", .company),
        ("job title", .jobTitle), ("occupation", .jobTitle), ("position", .jobTitle),
        ("signature date", .date), ("date signed", .date), ("today's date", .date), ("todays date", .date),
        ("date", .date),
        ("sign here", .signature), ("signature", .signature), ("signed", .signature),
        ("initial here", .initials), ("initials", .initials), ("initial", .initials),
    ]

    private static let labelRegex: NSRegularExpression = {
        let alternatives = labelPhrases
            .map(\.phrase)
            .sorted { $0.count > $1.count }
            .map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: " ", with: " +") }
            .joined(separator: "|")
        return try! NSRegularExpression(pattern: "(?i)(?<![A-Za-z])(\(alternatives))(?![A-Za-z])")
    }()

    private static let fieldByPhrase: [String: ProfileField] = {
        var map: [String: ProfileField] = [:]
        for entry in labelPhrases { map[entry.phrase] = entry.field }
        return map
    }()

    private static let underscoreRun = try! NSRegularExpression(pattern: "_{4,}")

    /// Words naming the people on a form who usually aren't the person filling it.
    private static let otherPartyWords = [
        "landlord", "lessor", "seller", "employer", "witness", "notary", "agent", "manager",
        "officer", "office use", "official", "co-signer", "cosigner", "guarantor", "spouse",
        "parent", "guardian", "representative", "authorized", "company rep",
    ]

    /// Role words that may sit next to a label on a line that is otherwise only labels.
    private static let roleWords: Set<String> = [
        "tenant", "landlord", "applicant", "co-applicant", "buyer", "seller", "owner", "employee",
        "employer", "customer", "client", "patient", "guardian", "parent", "witness", "spouse",
        "borrower", "lessee", "lessor", "member", "student", "signer", "party", "x",
    ]

    /// `text` with every label phrase for `field` blanked out.
    static func removingPhrases(of field: ProfileField, from text: String) -> String {
        var result = text as NSString
        for match in labelMatches(in: text).reversed() where match.field == field
            || (field == .street && match.field == .address) {
            result = result.replacingCharacters(in: match.range, with: " ") as NSString
        }
        return result as String
    }

    static func isLikelyOtherParty(_ label: String) -> Bool {
        let lower = label.lowercased()
        return otherPartyWords.contains { lower.contains($0) }
    }

    /// The field a label names, e.g. "Email address:" → `.email`.
    static func classify(_ label: String) -> ProfileField? {
        let normalized = normalize(label)
        let range = NSRange(location: 0, length: (normalized as NSString).length)
        var best: (length: Int, field: ProfileField)?
        for match in labelRegex.matches(in: normalized, range: range) {
            let phrase = (normalized as NSString).substring(with: match.range(at: 1))
            guard let field = field(forPhrase: phrase) else { continue }
            if best == nil || match.range.length > best!.length {
                best = (match.range.length, field)
            }
        }
        return best?.field
    }

    /// "applicant_EmailAddress" → "applicant email address".
    static func normalize(_ raw: String) -> String {
        var spaced = ""
        var previous: Character?
        for character in raw {
            if let previous, character.isUppercase, previous.isLowercase { spaced.append(" ") }
            spaced.append(character)
            previous = character
        }
        return spaced
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: ".", with: " ")
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func field(forPhrase phrase: String) -> ProfileField? {
        let key = phrase.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return fieldByPhrase[key]
    }

    struct LabelMatch {
        let range: NSRange
        let field: ProfileField
    }

    static func labelMatches(in text: String) -> [LabelMatch] {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return labelRegex.matches(in: text, range: range).compactMap { match in
            let phrase = (text as NSString).substring(with: match.range(at: 1))
            guard let field = field(forPhrase: phrase) else { return nil }
            return LabelMatch(range: match.range(at: 1), field: field)
        }
    }

    // MARK: - Detection

    /// Every blank in the document. `ocrLines` supplies text for pages that
    /// have none (scans without a text layer); it is only asked for those.
    static func detect(
        in document: PDFDocument,
        maxPages: Int = 40,
        ocrLines: (Int, PDFPage) -> [PageTextLine] = { _, _ in [] }
    ) -> [FormFieldSpot] {
        var spots: [FormFieldSpot] = []
        for index in 0..<min(document.pageCount, maxPages) {
            guard let page = document.page(at: index) else { continue }
            let lines = page.hasText ? textLines(on: page) : ocrLines(index, page)
            spots += detect(on: page, pageIndex: index, lines: lines)
        }
        return spots
    }

    static func detect(on page: PDFPage, pageIndex: Int, lines: [PageTextLine]) -> [FormFieldSpot] {
        let pageBounds = page.bounds(for: .cropBox)
        var spots = widgetSpots(on: page, pageIndex: pageIndex, lines: lines)
        let widgetRects = spots.map(\.rect)
        let existingText = page.annotations
            .filter { EditorViewModel.normalizedType(of: $0) == "FreeText" }
            .map(\.bounds)

        let flat = flatSpots(in: lines, pageIndex: pageIndex, pageBounds: pageBounds)
            .filter { spot in
                !widgetRects.contains { $0.intersects(spot.rect) }
                    && !existingText.contains { $0.intersects(spot.rect.insetBy(dx: 2, dy: 2)) }
            }
        spots += flat
        return refine(spots)
    }

    /// Separate city/ZIP fields mean "Address" is just the street line; drop
    /// near-duplicates found by two different layouts.
    private static func refine(_ spots: [FormFieldSpot]) -> [FormFieldSpot] {
        let hasSplitAddress = spots.contains { $0.field == .city || $0.field == .postalCode }
        var kept: [FormFieldSpot] = []
        for spot in spots {
            let field = (spot.field == .address && hasSplitAddress) ? .street : spot.field
            let duplicate = kept.contains { other in
                other.field == field && other.rect.insetBy(dx: -12, dy: -12).intersects(spot.rect)
            }
            guard !duplicate else { continue }
            kept.append(FormFieldSpot(pageIndex: spot.pageIndex, field: field, label: spot.label, rect: spot.rect, widget: spot.widget, context: spot.context))
        }
        return kept
    }

    // MARK: Interactive form fields

    private static func widgetSpots(on page: PDFPage, pageIndex: Int, lines: [PageTextLine]) -> [FormFieldSpot] {
        page.annotations.compactMap { annotation in
            guard EditorViewModel.normalizedType(of: annotation) == "Widget" else { return nil }
            let bounds = annotation.bounds
            switch annotation.widgetFieldType {
            case .signature:
                return FormFieldSpot(pageIndex: pageIndex, field: .signature, label: "Signature", rect: bounds, widget: annotation)
            case .text:
                guard (annotation.widgetStringValue ?? "").trimmed.isEmpty else { return nil }
                let name = annotation.fieldName ?? ""
                if let field = classify(name) {
                    return FormFieldSpot(pageIndex: pageIndex, field: field, label: field.title, rect: bounds, widget: annotation)
                }
                if let label = nearbyLabel(for: bounds, in: lines), let field = classify(label) {
                    return FormFieldSpot(pageIndex: pageIndex, field: field, label: label, rect: bounds, widget: annotation)
                }
                return nil
            default:
                return nil
            }
        }
    }

    /// The printed text just left of, or just above, a form field.
    private static func nearbyLabel(for bounds: CGRect, in lines: [PageTextLine]) -> String? {
        let left = lines
            .filter { $0.rect.maxX <= bounds.minX + 6 && abs($0.rect.midY - bounds.midY) < max(bounds.height, $0.rect.height) * 0.6 }
            .max { $0.rect.maxX < $1.rect.maxX }
        if let left { return String(left.text.trimmed.suffix(40)) }
        let above = lines
            .filter { $0.rect.minY >= bounds.maxY - 2 && $0.rect.minY - bounds.maxY < 16
                && $0.rect.maxX > bounds.minX && $0.rect.minX < bounds.maxX }
            .min { $0.rect.minY < $1.rect.minY }
        return above.map { String($0.text.trimmed.prefix(40)) }
    }

    // MARK: Printed forms

    static func flatSpots(in lines: [PageTextLine], pageIndex: Int, pageBounds: CGRect) -> [FormFieldSpot] {
        var spots: [FormFieldSpot] = []
        var consumedRuns = Set<String>()
        var consumedLabels = Set<String>()

        // 1. "Label: ____" and "Label:" with the blank to its right.
        for (lineIndex, line) in lines.enumerated() {
            let ns = line.text as NSString
            let matches = labelMatches(in: line.text)
            for (i, match) in matches.enumerated() {
                let tailStart = NSMaxRange(match.range)
                let tailEnd = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
                guard tailEnd >= tailStart else { continue }
                let tailRange = NSRange(location: tailStart, length: tailEnd - tailStart)
                let tail = ns.substring(with: tailRange)
                guard isBlankTail(tail) else { continue }

                let labelRect = line.boundsOfRange(match.range)
                guard !labelRect.isNull, labelRect.width > 0 else { continue }
                let labelStart = i > 0 ? NSMaxRange(matches[i - 1].range) : 0
                let label = displayLabel(ns.substring(with: NSRange(location: labelStart, length: NSMaxRange(match.range) - labelStart)))

                var rect: CGRect
                if let run = underscoreRun.firstMatch(in: tail, range: NSRange(location: 0, length: (tail as NSString).length)) {
                    let absolute = NSRange(location: tailStart + run.range.location, length: run.range.length)
                    rect = line.boundsOfRange(absolute)
                    consumedRuns.insert("\(lineIndex):\(absolute.location)")
                    if rect.isNull || rect.width < 10 {
                        rect = blankToRight(of: labelRect, nextLabel: nil, pageBounds: pageBounds)
                    }
                } else {
                    var startRect = labelRect
                    if let colon = tail.firstIndex(of: ":") {
                        let offset = tail.distance(from: tail.startIndex, to: colon)
                        let colonRect = line.boundsOfRange(NSRange(location: tailStart + offset, length: 1))
                        if !colonRect.isNull, colonRect.width > 0 { startRect = colonRect }
                    }
                    let nextRect = i + 1 < matches.count ? line.boundsOfRange(matches[i + 1].range) : nil
                    rect = blankToRight(of: startRect, nextLabel: nextRect, pageBounds: pageBounds)
                }
                rect.origin.y = min(rect.origin.y, labelRect.minY)
                rect.size.height = max(rect.height, labelRect.height)
                consumedLabels.insert("\(lineIndex):\(match.range.location)")
                // Each "Label:" on a line is its own question, so the label is the context.
                spots.append(FormFieldSpot(pageIndex: pageIndex, field: match.field, label: label, rect: rect, widget: nil, context: label))
            }
        }

        // Every label on the page with where it sits, for the two passes
        // below. They go by position, not by line, because PDFKit sometimes
        // merges a rule and the label under it into one line of text.
        struct PlacedLabel {
            let line: Int
            let index: Int
            let matches: [LabelMatch]
            let rect: CGRect
            var key: String { "\(line):\(matches[index].range.location)" }
            var match: LabelMatch { matches[index] }
        }
        var placed: [PlacedLabel] = []
        for (lineIndex, line) in lines.enumerated() {
            let matches = labelMatches(in: line.text)
            for i in matches.indices {
                let rect = line.boundsOfRange(matches[i].range)
                guard !rect.isNull, rect.width > 0 else { continue }
                placed.append(PlacedLabel(line: lineIndex, index: i, matches: matches, rect: rect))
            }
        }

        // 2. "________" with the label printed underneath it.
        for (lineIndex, line) in lines.enumerated() {
            let ns = line.text as NSString
            for run in underscoreRun.matches(in: line.text, range: NSRange(location: 0, length: ns.length)) {
                guard !consumedRuns.contains("\(lineIndex):\(run.range.location)") else { continue }
                let runRect = line.boundsOfRange(run.range)
                guard !runRect.isNull, runRect.width > 20 else { continue }
                let below = placed.filter { label in
                    !consumedLabels.contains(label.key)
                        && label.rect.maxY <= runRect.midY
                        && runRect.minY - label.rect.maxY < max(runRect.height, 10) * 2.5
                        && label.rect.midX > runRect.minX - 12 && label.rect.midX < runRect.maxX + 12
                }
                guard let top = below.map(\.rect.maxY).max(),
                      let chosen = below.filter({ $0.rect.maxY > top - 3 }).min(by: { $0.rect.minX < $1.rect.minX })
                else { continue }
                consumedRuns.insert("\(lineIndex):\(run.range.location)")
                consumedLabels.insert(chosen.key)
                let labelText = lines[chosen.line].text
                var rect = runRect
                rect.size.height = max(runRect.height, chosen.rect.height)
                spots.append(FormFieldSpot(
                    pageIndex: pageIndex,
                    field: chosen.match.field,
                    label: segmentLabel(labelText, matches: chosen.matches, index: chosen.index),
                    rect: rect,
                    widget: nil,
                    context: labelText
                ))
            }
        }

        // 3. A label on its own, like "Tenant Signature", under a drawn rule:
        //    the blank is just above the label.
        for label in placed where [.signature, .initials, .date, .fullName].contains(label.match.field) {
            guard !consumedLabels.contains(label.key) else { continue }
            let text = lines[label.line].text
            guard isOnlyLabels(piece(of: text, around: label.match.range)) else { continue }
            let rect = CGRect(
                x: label.rect.minX,
                y: label.rect.maxY + 2,
                width: min(max(label.rect.width, 170), pageBounds.maxX - 36 - label.rect.minX),
                height: max(label.rect.height, 12)
            )
            spots.append(FormFieldSpot(
                pageIndex: pageIndex,
                field: label.match.field,
                label: segmentLabel(text, matches: label.matches, index: label.index),
                rect: rect,
                widget: nil,
                context: text
            ))
        }
        return spots
    }

    /// The stretch of a line around `range`, cut at line breaks, tabs and
    /// underscore rules: "____ Tenant Signature   Date" → "Tenant Signature   Date".
    static func piece(of text: String, around range: NSRange) -> String {
        let ns = text as NSString
        var cuts = [0, ns.length]
        for run in underscoreRun.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            cuts += [run.range.location, NSMaxRange(run.range)]
        }
        for i in 0..<ns.length where [0x0A, 0x0D, 0x09, 0x2028].contains(Int(ns.character(at: i))) {
            cuts += [i, i + 1]
        }
        let lower = cuts.filter { $0 <= range.location }.max() ?? 0
        let upper = cuts.filter { $0 >= NSMaxRange(range) }.min() ?? ns.length
        return ns.substring(with: NSRange(location: lower, length: upper - lower)).trimmed
    }

    /// What follows a label must look like a blank: a colon and/or a rule,
    /// nothing written in yet.
    static func isBlankTail(_ tail: String) -> Bool {
        let trimmed = tail.trimmingCharacters(in: .whitespaces)
        let introduced = trimmed.hasPrefix(":") || trimmed.hasPrefix("_")
        guard introduced else { return false }
        let leftover = trimmed.filter { !":_.-–—/ \t\n\r".contains($0) }
        return leftover.isEmpty
    }

    private static func isOnlyLabels(_ text: String) -> Bool {
        guard !text.contains(":"), !text.contains("_") else { return false }
        let matches = labelMatches(in: text)
        guard !matches.isEmpty, (text as NSString).length < 60 else { return false }
        var remainder = text as NSString
        for match in matches.reversed() {
            remainder = remainder.replacingCharacters(in: match.range, with: " ") as NSString
        }
        let words = (remainder as String).lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted.subtracting(CharacterSet(charactersIn: "-")))
            .filter { !$0.isEmpty }
        return words.allSatisfy { roleWords.contains($0) || $0 == "of" || $0 == "and" }
    }

    private static func blankToRight(of start: CGRect, nextLabel: CGRect?, pageBounds: CGRect) -> CGRect {
        let x0 = start.maxX + 4
        var x1 = min(pageBounds.maxX - 36, x0 + 260)
        if let nextLabel, nextLabel.minX > x0 + 20 { x1 = min(x1, nextLabel.minX - 8) }
        if x1 - x0 < 40 { x1 = min(pageBounds.maxX - 12, x0 + 120) }
        return CGRect(x: x0, y: start.minY, width: max(20, x1 - x0), height: start.height)
    }

    /// The words belonging to one label on a line of several:
    /// "Tenant Signature   Date" → "Tenant Signature" and "Date".
    private static func segmentLabel(_ text: String, matches: [LabelMatch], index: Int) -> String {
        let start = index > 0 ? NSMaxRange(matches[index - 1].range) : 0
        let end = NSMaxRange(matches[index].range)
        return displayLabel((text as NSString).substring(with: NSRange(location: start, length: end - start)))
    }

    private static func displayLabel(_ raw: String) -> String {
        let cleaned = raw.filter { !"_:".contains($0) }
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard let first = cleaned.first else { return raw.trimmed }
        return first.uppercased() + cleaned.dropFirst()
    }

    // MARK: - Text lines

    /// The text lines PDFKit extracts from a page with a text layer.
    static func textLines(on page: PDFPage) -> [PageTextLine] {
        guard let pageText = page.string, !pageText.isEmpty,
              let all = page.selection(for: page.bounds(for: .cropBox)) else { return [] }
        let ns = pageText as NSString
        return all.selectionsByLine().compactMap { line in
            let count = line.numberOfTextRanges(on: page)
            guard count > 0 else { return nil }
            var start = Int.max
            var end = 0
            for i in 0..<count {
                let range = line.range(at: i, on: page)
                guard range.location != NSNotFound else { continue }
                start = min(start, range.location)
                end = max(end, NSMaxRange(range))
            }
            guard start < end, end <= ns.length else { return nil }
            let full = NSRange(location: start, length: end - start)
            let text = ns.substring(with: full)
            guard !text.trimmed.isEmpty else { return nil }
            let boundsOfRange: (NSRange) -> CGRect = { sub in
                let absolute = NSRange(location: full.location + sub.location, length: sub.length)
                guard NSMaxRange(absolute) <= ns.length else { return .null }
                return page.selection(for: absolute)?.bounds(for: page) ?? .null
            }
            return PageTextLine(text: separatingColumns(text, boundsOfRange: boundsOfRange), rect: line.bounds(for: page), boundsOfRange: boundsOfRange)
        }
    }

    /// PDFKit joins text across a wide gap with a single space, so
    /// "Tenant Signature" and a "Date" column far to its right read as
    /// "Tenant Signature Date", which is a label of its own. A space inside
    /// a label that spans such a gap becomes a tab, which labels never cross.
    /// The text keeps its length, so ranges still line up.
    static func separatingColumns(_ text: String, boundsOfRange: (NSRange) -> CGRect) -> String {
        let result = NSMutableString(string: text)
        for match in labelMatches(in: text) {
            for offset in 1..<max(1, match.range.length - 1) {
                let index = match.range.location + offset
                guard result.character(at: index) == 0x20,
                      result.character(at: index - 1) != 0x20 else { continue }
                var next = index + 1
                while next < NSMaxRange(match.range), result.character(at: next) == 0x20 { next += 1 }
                let before = boundsOfRange(NSRange(location: index - 1, length: 1))
                let after = boundsOfRange(NSRange(location: next, length: 1))
                guard !before.isNull, !after.isNull else { continue }
                if after.minX - before.maxX > max(before.height, 10) {
                    result.replaceCharacters(in: NSRange(location: index, length: 1), with: "\t")
                }
            }
        }
        return result as String
    }

    /// Text lines from OCR on a page that has no text layer.
    static func ocrLines(_ recognized: [RecognizedLine], pageBounds: CGRect) -> [PageTextLine] {
        recognized.map { line in
            let rect = CGRect(
                x: pageBounds.minX + line.box.minX * pageBounds.width,
                y: pageBounds.minY + line.box.minY * pageBounds.height,
                width: line.box.width * pageBounds.width,
                height: line.box.height * pageBounds.height
            )
            let count = CGFloat(max(1, (line.text as NSString).length))
            return PageTextLine(text: line.text, rect: rect) { sub in
                CGRect(
                    x: rect.minX + rect.width * CGFloat(sub.location) / count,
                    y: rect.minY,
                    width: rect.width * CGFloat(sub.length) / count,
                    height: rect.height
                )
            }
        }
    }
}

/// Geometry for putting values into blanks.
enum FormFiller {
    static let inkColor = UIColor(red: 0.07, green: 0.12, blue: 0.36, alpha: 1)

    /// A borderless, transparent text annotation sitting on the blank.
    static func textAnnotation(_ text: String, in rect: CGRect, page: PDFPage) -> PDFAnnotation {
        let size = min(max(rect.height * 0.82, 8), 13)
        let font = EditorViewModel.textFont(size: size, bold: false)
        let anchor = CGRect(x: rect.minX + 2, y: rect.minY, width: rect.width, height: max(rect.height, font.lineHeight))
        let bounds = EditorViewModel.textBounds(for: text, font: font, anchoredTo: anchor, cover: nil, page: page)
        let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        annotation.contents = text
        annotation.font = font
        annotation.fontColor = inkColor
        annotation.color = .clear
        annotation.alignment = .left
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        return annotation
    }

    /// Where a signature or initials image sits on a blank: on the line,
    /// as wide as fits, never taller than a line or two.
    static func markRect(for image: UIImage, in rect: CGRect, isInitials: Bool, pageBounds: CGRect) -> CGRect {
        let aspect = image.size.width > 0 ? image.size.height / image.size.width : 0.35
        let maxWidth: CGFloat = isInitials ? 64 : 190
        let maxHeight: CGFloat = isInitials ? 28 : 46
        var width = min(max(rect.width - 6, isInitials ? 28 : 110), maxWidth)
        var height = width * aspect
        if height > maxHeight {
            height = maxHeight
            width = height / max(aspect, 0.01)
        }
        var x = rect.minX + 3
        if x + width > pageBounds.maxX - 8 { x = pageBounds.maxX - 8 - width }
        let y = rect.minY - height * 0.18
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
