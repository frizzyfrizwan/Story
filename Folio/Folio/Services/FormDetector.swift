import PDFKit
import UIKit

/// A blank on a page that "Fill it for me" can fill.
struct FormFieldSpot: Identifiable {
    enum DatePart: Equatable { case year, month, day }

    let id = UUID()
    let pageIndex: Int
    let field: ProfileField
    /// The label as printed, e.g. "Tenant Signature".
    let label: String
    /// Where the value goes: page space, or display space when `isOnUprightCopy`.
    var rect: CGRect
    /// The interactive form field, when the PDF has one.
    let widget: PDFAnnotation?
    /// The whole printed line the label sits on.
    var context: String = ""
    /// Who the section this blank sits in is for, from the heading above it.
    var section: FormParty?
    /// One blank of a date printed as "__年__月__日".
    var datePart: DatePart?
    /// The page is turned or cropped, so `rect` is on its upright copy.
    var isOnUprightCopy = false
    /// `rect` comes from the underscores in the file, so it is exact.
    var isMeasured = false
    /// Something is typed there already.
    var isAnswered = false
    /// The blanks of this form that are filled in or signed already. They
    /// aren't offered again, but they still say how it is laid out and how
    /// many people sign it.
    var settled: [FormFieldSpot] = []
    /// The label without what stands before another blank on the same line:
    /// "Signature" in "Title: ____ Signature: ____".
    var ownWords: String?

    /// Whose line this is, as far as the form says. The words naming the
    /// field itself don't count: "Employer:" asks for your employer, while
    /// "Employer signature" is someone else's line.
    var party: FormParty? { namedParty ?? section }

    /// The person its own words name, leaving out the heading above.
    var namedParty: FormParty? {
        FormParty.named(in: FormDetector.removingPhrases(of: field, from: label))
            ?? FormParty.named(in: FormDetector.removingPhrases(of: field, from: context))
    }

    func pointing(at widget: PDFAnnotation) -> FormFieldSpot {
        FormFieldSpot(
            pageIndex: pageIndex, field: field, label: label, rect: rect, widget: widget,
            context: context, section: section, datePart: datePart, isOnUprightCopy: isOnUprightCopy, isMeasured: isMeasured,
            isAnswered: isAnswered, settled: settled, ownWords: ownWords
        )
    }

    /// Lines meant for someone else start switched off.
    var isLikelyForSomeoneElse: Bool { party?.standing == .someoneElse }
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
        ("姓名", .fullName), ("名字", .fullName), ("申请人姓名", .fullName),
        ("联系电话", .phone), ("电话号码", .phone), ("手机号码", .phone), ("手机号", .phone), ("手机", .phone), ("电话", .phone), ("联系方式", .phone),
        ("电子邮箱", .email), ("电子邮件", .email), ("邮箱地址", .email), ("邮箱", .email),
        ("联系地址", .address), ("通讯地址", .address), ("通信地址", .address), ("家庭住址", .address), ("家庭地址", .address),
        ("现住址", .address), ("现居住地址", .address), ("居住地址", .address), ("住址", .address), ("地址", .address),
        ("所在城市", .city), ("城市", .city), ("省份", .state), ("邮政编码", .postalCode), ("邮编", .postalCode), ("国家", .country),
        ("出生日期", .dateOfBirth), ("出生年月日", .dateOfBirth), ("出生年月", .dateOfBirth), ("生日", .dateOfBirth),
        ("工作单位", .company), ("单位名称", .company), ("公司名称", .company), ("公司", .company),
        ("职务", .jobTitle), ("职位", .jobTitle), ("职业", .jobTitle),
        ("签名日期", .date), ("签字日期", .date), ("签署日期", .date), ("填表日期", .date), ("申请日期", .date), ("日期", .date),
        ("本人签名", .signature), ("签名", .signature), ("签字", .signature), ("签章", .signature), ("签署", .signature),
    ]

    private static let labelRegex: NSRegularExpression = {
        let phrases = labelPhrases.map(\.phrase).sorted { $0.count > $1.count }
        let latin = phrases.filter { !$0.containsChinese }
            .map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: " ", with: " +") }
            .joined(separator: "|")
        // Chinese labels are often spread out to line up: "姓    名".
        let chinese = phrases.filter(\.containsChinese)
            .map { $0.map(String.init).joined(separator: " *") }
            .joined(separator: "|")
        return try! NSRegularExpression(pattern: "(?i)((?<![A-Za-z])(?:\(latin))(?![A-Za-z])|\(chinese))")
    }()

    private static let fieldByPhrase: [String: ProfileField] = {
        var map: [String: ProfileField] = [:]
        for entry in labelPhrases { map[entry.phrase] = entry.field }
        return map
    }()

    private static let underscoreRun = try! NSRegularExpression(pattern: "_{4,}")

    /// Role words that may sit next to a label on a line that is otherwise only labels.
    private static let roleWords: Set<String> = [
        "tenant", "landlord", "applicant", "co-applicant", "buyer", "seller", "owner", "employee",
        "employer", "customer", "client", "patient", "guardian", "parent", "witness", "spouse",
        "borrower", "lessee", "lessor", "member", "student", "signer", "party", "x",
        "guarantor", "seller", "resident", "parent", "witness's", "tenant's", "landlord's", "applicant's", "employee's", "employer's",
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
        let words = phrase.lowercased().split(whereSeparator: \.isWhitespace)
        return fieldByPhrase[words.joined(separator: phrase.containsChinese ? "" : " ")]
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

    /// What is still open on a page, and what isn't.
    private struct Found {
        var open: [FormFieldSpot] = []
        var settled: [FormFieldSpot] = []

        var spots: [FormFieldSpot] {
            open.map { spot in
                var spot = spot
                spot.settled = settled
                return spot
            }
        }
    }

    /// Every blank in the document. `ocrLines` supplies text for pages that
    /// have none (scans without a text layer); it is only asked for those.
    static func detect(
        in document: PDFDocument,
        maxPages: Int = 40,
        ocrLines: (Int, PDFPage) -> [PageTextLine] = { _, _ in [] }
    ) -> [FormFieldSpot] {
        var all = Found()
        for index in 0..<min(document.pageCount, maxPages) {
            guard let page = document.page(at: index) else { continue }
            let geometry = PageGeometry(page: page)
            guard !geometry.isPlain else {
                let lines = page.hasText ? textLines(on: page) : ocrLines(index, page)
                let found = look(at: page, pageIndex: index, lines: readable(lines))
                all.open += found.open
                all.settled += found.settled
                continue
            }
            // Labels only make sense the way the page is read, so a turned or
            // cropped page is examined on an upright copy of itself.
            guard let upright = PDFService.flatten(page: page) else { continue }
            let lines = readable(upright.hasText ? textLines(on: upright) : ocrLines(index, page))
            let found = look(at: page, pageIndex: index, lines: lines, geometry: geometry)
            func moved(_ spot: FormFieldSpot) -> FormFieldSpot {
                var spot = spot
                spot.isOnUprightCopy = true
                return spot
            }
            all.open += found.open.map(moved)
            all.settled += found.settled.map(moved)
        }
        return all.spots
    }

    /// Lines that run across the page. Text running up or down it (a page
    /// shown sideways, a margin note) has no blank beside it to fill, and
    /// PDFKit versions disagree on how to split it.
    static func readable(_ lines: [PageTextLine]) -> [PageTextLine] {
        lines.filter { line in
            !(line.text.trimmed.count > 1 && line.rect.height > line.rect.width * 1.5)
        }
    }

    /// `lines` are in page space, or display space when `geometry` is given.
    static func detect(on page: PDFPage, pageIndex: Int, lines: [PageTextLine], geometry: PageGeometry? = nil) -> [FormFieldSpot] {
        look(at: page, pageIndex: pageIndex, lines: lines, geometry: geometry).spots
    }

    private static func look(at page: PDFPage, pageIndex: Int, lines: [PageTextLine], geometry: PageGeometry? = nil) -> Found {
        let place: (CGRect) -> CGRect = { geometry?.displayRect($0) ?? $0 }
        let pageBounds = geometry?.displayBounds ?? page.bounds(for: .cropBox)
        var spots = widgetSpots(on: page, pageIndex: pageIndex, lines: lines, place: place)
        let widgetRects = spots.map(\.rect)
        let existingText = page.annotations
            .filter { EditorViewModel.normalizedType(of: $0) == "FreeText" }
            .map { place($0.bounds) }

        let flat = flatSpots(in: lines, pageIndex: pageIndex, pageBounds: pageBounds)
            .filter { spot in !widgetRects.contains { $0.intersects(spot.rect) } }
            .map { spot in
                var spot = spot
                spot.isAnswered = existingText.contains { $0.intersects(spot.rect.insetBy(dx: 2, dy: 2)) }
                return spot
            }
        spots += flat
        let headings = sectionHeadings(in: lines)
        let printed = page.hasText ? lines.filter { !$0.text.contains("__") && labelMatches(in: $0.text).isEmpty }.map(\.rect) : []
        let display = PageGeometry(page: page)
        let shown: (CGRect) -> CGRect = { geometry == nil ? display.displayRect($0) : $0 }
        var found = refine(spots)
        var ruled: [CGRect] = []
        // Without underscores in the file, look for the lines on the page.
        if found.contains(where: { $0.widget == nil && !$0.isAnswered && !($0.isMeasured && page.hasText) }) {
            let rules = PrintedRules.find(on: page)
            ruled = rules.flatMap(\.pieces)
            let texts = lines.map { shown($0.rect) }
            var taken = Set<Int>()
            let heights = found.filter { $0.widget == nil }.map { shown($0.rect).height }.sorted()
            let usual = heights.isEmpty ? 0 : heights[heights.count / 2]
            found = found.map { spot in
                guard spot.widget == nil, !(spot.isMeasured && page.hasText) else { return spot }
                var placed = spot
                var estimate = shown(spot.rect)
                // Vision's box hugs the letters, and how tightly changes from
                // word to word. Give them one height, with the room above and
                // below that a line of text in a file has.
                if !page.hasText {
                    let height = abs(estimate.height - usual) < usual * 0.35 ? usual : estimate.height
                    estimate = estimate.insetBy(dx: 0, dy: (estimate.height - height * 1.24) / 2)
                }
                let rect = seat(estimate, on: rules, taken: &taken, texts: texts)
                placed.rect = geometry == nil ? display.pageRect(rect) : rect
                return placed
            }
        }
        // "Landlord signature: ____  Date: ____": the date is the landlord's,
        // even when that signature is already there.
        let signers = found.filter { $0.field.isMark && $0.namedParty != nil }
        let filledIn = answeredSpots(in: lines, pageIndex: pageIndex, pageBounds: pageBounds)
            .filter { spot in !found.contains { $0.field == spot.field && $0.rect.intersects(spot.rect) } }
        var result = Found()
        for spot in found + filledIn {
            var placed = spot
            placed.section = party(besides: spot, signers: signers) ?? party(at: spot.rect, headings: headings)
            if spot.isAnswered || spot.field.isMark && SignedLine.hasInk(on: page, in: shown(spot.rect), printed: printed.map(shown) + ruled) {
                result.settled.append(placed)
            } else {
                result.open.append(placed)
            }
        }
        return result
    }

    /// Puts an estimated blank on the line printed there: from its left end to
    /// its right end, with the answer standing on it. Without a line, the
    /// blank only stops where the next words on that row begin.
    static func seat(_ rect: CGRect, on rules: [PrintedRule], taken: inout Set<Int>, texts: [CGRect]) -> CGRect {
        let baseline = rect.minY + rect.height * 0.22
        let near = max(rect.height * 0.75, 7)
        let choice = rules.indices
            .filter { index in
                let rule = rules[index]
                return !taken.contains(index)
                    && rule.start.x > rect.minX - 14 && rule.start.x < rect.minX + 48
                    && abs(rule.y(at: rect.minX) - baseline) <= near
            }
            .min { a, b in
                func distance(_ i: Int) -> CGFloat { abs(rules[i].start.x - rect.minX) + 2 * abs(rules[i].y(at: rect.minX) - baseline) }
                return distance(a) < distance(b)
            }
        if let choice {
            taken.insert(choice)
            let rule = rules[choice]
            let height = min(max(rect.height, 11), 15)
            // Print stands about a point above the line it shares. Most
            // answers are short, so the left part of a sloping line counts.
            let level = rule.y(at: rule.start.x + min(rule.length / 2, 60)) + 1
            return CGRect(x: rule.start.x, y: level - height * 0.21, width: rule.length, height: height)
        }
        let next = texts
            .filter { $0.minX > rect.minX + 20 && $0.minX < rect.maxX && min($0.maxY, rect.maxY) - max($0.minY, rect.minY) > rect.height * 0.5 }
            .map(\.minX).min()
        guard let next, next - 6 - rect.minX >= 20 else { return rect }
        return CGRect(x: rect.minX, y: rect.minY, width: next - 6 - rect.minX, height: rect.height)
    }

    // MARK: Sections

    private struct Heading {
        let party: FormParty?
        let rect: CGRect
    }

    /// Short lines that stand on their own: "Landlord information", "Office
    /// use only", "Payment". Everything below one belongs to it.
    private static func sectionHeadings(in lines: [PageTextLine]) -> [Heading] {
        lines.compactMap { line in
            let text = line.text.trimmed
            guard text.count >= 2, text.count <= 48, !text.contains("_"), !text.hasSuffix("."), !text.hasSuffix("。") else { return nil }
            let core = text.hasSuffix(":") ? String(text.dropLast()) : text
            guard !core.contains(":"), core.split(whereSeparator: \.isWhitespace).count <= 6 else { return nil }
            // A lone label such as "Tenant Signature" isn't a heading.
            guard labelMatches(in: core).isEmpty || FormParty.named(in: core) == .office else { return nil }
            return Heading(party: FormParty.named(in: core), rect: line.rect)
        }
    }

    /// Whose signature shares the row: the closest one before the blank, or
    /// else the first one after it.
    private static func party(besides spot: FormFieldSpot, signers: [FormFieldSpot]) -> FormParty? {
        guard !spot.field.isMark, spot.namedParty == nil else { return nil }
        let row = signers.filter { min($0.rect.maxY, spot.rect.maxY) - max($0.rect.minY, spot.rect.minY) > min($0.rect.height, spot.rect.height) * 0.4 }
        let before = row.filter { $0.rect.minX < spot.rect.minX }.max { $0.rect.minX < $1.rect.minX }
        return (before ?? row.min { $0.rect.minX < $1.rect.minX })?.namedParty
    }

    private static func party(at rect: CGRect, headings: [Heading]) -> FormParty? {
        let above = headings
            .filter { $0.rect.minY >= rect.midY && $0.rect.minX <= rect.maxX }
            .sorted { $0.rect.minY < $1.rect.minY }
        // The closest heading that names someone, unless a later heading of
        // at least its size has started a new section in between.
        guard let index = above.firstIndex(where: { $0.party != nil }) else { return nil }
        let owner = above[index]
        let ended = above[..<index].contains { $0.rect.height >= owner.rect.height * 0.92 && $0.rect.minX <= owner.rect.minX + 24 }
        return ended ? nil : owner.party
    }

    /// Separate city/ZIP fields mean "Address" is just the street line; drop
    /// near-duplicates found by two different layouts.
    private static func refine(_ spots: [FormFieldSpot]) -> [FormFieldSpot] {
        let hasSplitAddress = spots.contains { $0.field == .city || $0.field == .postalCode }
        var kept: [FormFieldSpot] = []
        for spot in spots {
            let field = (spot.field == .address && hasSplitAddress) ? .street : spot.field
            let duplicate = kept.contains { other in
                other.field == field && other.datePart == spot.datePart && other.isAnswered == spot.isAnswered
                    && other.rect.insetBy(dx: -12, dy: -12).intersects(spot.rect)
            }
            guard !duplicate else { continue }
            kept.append(FormFieldSpot(
                pageIndex: spot.pageIndex, field: field, label: spot.label, rect: spot.rect,
                widget: spot.widget, context: spot.context, datePart: spot.datePart, isMeasured: spot.isMeasured, isAnswered: spot.isAnswered,
                ownWords: spot.ownWords
            ))
        }
        return kept
    }

    // MARK: Interactive form fields

    private static func widgetSpots(
        on page: PDFPage, pageIndex: Int, lines: [PageTextLine], place: (CGRect) -> CGRect
    ) -> [FormFieldSpot] {
        page.annotations.compactMap { annotation in
            guard EditorViewModel.normalizedType(of: annotation) == "Widget" else { return nil }
            let bounds = place(annotation.bounds)
            let printed = nearbyLabel(for: bounds, in: lines)
            switch annotation.widgetFieldType {
            case .signature:
                // Keep the printed label: it says whose signature this is.
                return FormFieldSpot(
                    pageIndex: pageIndex, field: .signature, label: printed ?? ProfileField.signature.title, rect: bounds,
                    widget: annotation, context: normalize(annotation.fieldName ?? "")
                )
            case .text:
                let isAnswered = !(annotation.widgetStringValue ?? "").trimmed.isEmpty
                let name = normalize(annotation.fieldName ?? "")
                if let field = classify(name) {
                    return FormFieldSpot(
                        pageIndex: pageIndex, field: field, label: printed ?? field.title, rect: bounds, widget: annotation, context: name, isAnswered: isAnswered
                    )
                }
                if let printed, let field = classify(printed) {
                    return FormFieldSpot(pageIndex: pageIndex, field: field, label: printed, rect: bounds, widget: annotation, context: name, isAnswered: isAnswered)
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

        // Every label on the page with where it sits, for the passes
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

        // 1. "Label: ____" and "Label:" with the blank to its right.
        for (lineIndex, line) in lines.enumerated() {
            let ns = line.text as NSString
            let matches = labelMatches(in: line.text)
            for (i, match) in matches.enumerated() {
                let tailStart = NSMaxRange(match.range)
                let tailEnd = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
                guard tailEnd >= tailStart else { continue }
                let tailRange = NSRange(location: tailStart, length: tailEnd - tailStart)
                var tail = ns.substring(with: tailRange)
                // "Date: ____ Witness signature: ____": what follows the
                // blank already belongs to the next label.
                if i + 1 < matches.count,
                   let run = underscoreRun.firstMatch(in: tail, range: NSRange(location: 0, length: (tail as NSString).length)) {
                    let end = NSMaxRange(run.range), rest = (tail as NSString).substring(from: end)
                    if !rest.contains("_") { tail = (tail as NSString).substring(to: end) }
                }
                if match.field == .date || match.field == .dateOfBirth {
                    let label = displayLabel(ns.substring(with: match.range))
                    var parts = datePartSpots(field: match.field, label: label, tail: tailRange, line: line, pageIndex: pageIndex)
                    // A photo is often read as two pieces: "日期:" and "年 月 日".
                    if parts.isEmpty, i == matches.count - 1, tail.trimmed.isEmpty || isBlankTail(tail) {
                        let rest = lines.first { other in
                            other.rect.minX >= line.rect.maxX - 2 && other.rect.minX - line.rect.maxX < 120
                                && abs(other.rect.midY - line.rect.midY) < line.rect.height * 0.6
                        }
                        if let rest {
                            let all = NSRange(location: 0, length: (rest.text as NSString).length)
                            parts = datePartSpots(field: match.field, label: label, tail: all, line: rest, start: line.rect.maxX, pageIndex: pageIndex)
                        }
                    }
                    if !parts.isEmpty {
                        spots += parts
                        consumedLabels.insert("\(lineIndex):\(match.range.location)")
                        continue
                    }
                }
                guard isBlankTail(tail) || (i == matches.count - 1 && isLoneChineseLabel(line.text, match: match)) else { continue }

                let labelRect = line.boundsOfRange(match.range)
                guard !labelRect.isNull, labelRect.width > 0 else { continue }
                let labelStart = i > 0 ? NSMaxRange(matches[i - 1].range) : 0
                let printed = ns.substring(with: NSRange(location: labelStart, length: NSMaxRange(match.range) - labelStart))
                let label = displayLabel(printed)

                var rect: CGRect
                var isMeasured = false
                if let run = underscoreRun.firstMatch(in: tail, range: NSRange(location: 0, length: (tail as NSString).length)) {
                    let absolute = NSRange(location: tailStart + run.range.location, length: run.range.length)
                    rect = line.boundsOfRange(absolute)
                    consumedRuns.insert("\(lineIndex):\(absolute.location)")
                    isMeasured = !rect.isNull && rect.width >= 10
                    if !isMeasured {
                        rect = blankToRight(of: labelRect, nextLabel: nil, pageBounds: pageBounds)
                    }
                } else {
                    var startRect = labelRect
                    if let colon = tail.firstIndex(of: ":") {
                        let offset = tail.distance(from: tail.startIndex, to: colon)
                        let colonRect = line.boundsOfRange(NSRange(location: tailStart + offset, length: 1))
                        if !colonRect.isNull, colonRect.width > 0 { startRect = colonRect }
                    }
                    // Two people side by side: the next label on the row may
                    // be in another line of the text.
                    let nextRect = placed.map(\.rect)
                        .filter { $0.minX > labelRect.maxX && min($0.maxY, labelRect.maxY) - max($0.minY, labelRect.minY) > labelRect.height * 0.5 }
                        .min { $0.minX < $1.minX }
                    rect = blankToRight(of: startRect, nextLabel: nextRect, pageBounds: pageBounds)
                    // A blank is empty space. If other text starts right there,
                    // this is a word in a title or sentence, such as 签署 in
                    // 签署页 when PDFKit splits the title in two.
                    let start = CGRect(x: rect.minX, y: labelRect.minY, width: min(rect.width, max(labelRect.height * 2, 18)), height: labelRect.height)
                        .insetBy(dx: 1, dy: labelRect.height * 0.2)
                    // Only letters or numbers inside that opening count: the
                    // underscores may be a line of their own, with the next
                    // label further along it.
                    let occupied = lines.indices.contains { other in
                        guard other != lineIndex, lines[other].rect.intersects(start) else { return false }
                        let text = lines[other].text as NSString
                        return (0..<text.length).contains { i in
                            guard let scalar = Unicode.Scalar(text.character(at: i)), CharacterSet.alphanumerics.contains(scalar) else { return false }
                            let box = lines[other].boundsOfRange(NSRange(location: i, length: 1))
                            return !box.isNull && box.intersects(start)
                        }
                    }
                    if occupied { continue }
                }
                rect.origin.y = min(rect.origin.y, labelRect.minY)
                rect.size.height = max(rect.height, labelRect.height)
                consumedLabels.insert("\(lineIndex):\(match.range.location)")
                // Each "Label:" on a line is its own question, so the label is the context.
                spots.append(FormFieldSpot(pageIndex: pageIndex, field: match.field, label: label, rect: rect, widget: nil, context: label, isMeasured: isMeasured, ownWords: ownWords(in: printed)))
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
                let labelText = segment(lines[chosen.line].text, matches: chosen.matches, index: chosen.index)
                var rect = runRect
                rect.size.height = max(runRect.height, chosen.rect.height)
                spots.append(FormFieldSpot(
                    pageIndex: pageIndex,
                    field: chosen.match.field,
                    label: displayLabel(labelText.label),
                    rect: rect,
                    widget: nil,
                    context: labelText.label + labelText.rest,
                    isMeasured: true,
                    ownWords: ownWords(in: labelText.label)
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

    /// "Name: Jane Appleseed": answers that are part of the page itself, as on
    /// a finished copy or a turned page. Only where they are matters.
    private static func answeredSpots(in lines: [PageTextLine], pageIndex: Int, pageBounds: CGRect) -> [FormFieldSpot] {
        lines.flatMap { line -> [FormFieldSpot] in
            let ns = line.text as NSString
            let matches = labelMatches(in: line.text)
            return matches.indices.compactMap { i in
                let start = NSMaxRange(matches[i].range), end = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
                guard end > start else { return nil }
                let tail = ns.substring(with: NSRange(location: start, length: end - start))
                guard tail.trimmed.hasPrefix(":") || tail.trimmed.hasPrefix("_"), !isBlankTail(tail) else { return nil }
                let labelRect = line.boundsOfRange(matches[i].range)
                guard !labelRect.isNull, labelRect.width > 0 else { return nil }
                let words = segment(line.text, matches: matches, index: i).label
                // "Name: Jane Appleseed Date: …": Jane isn't part of the label.
                let isBehindAnswer = i > 0 && words.trimmed.hasPrefix(":") && !words.contains("_")
                let label = isBehindAnswer ? displayLabel(ns.substring(with: matches[i].range)) : displayLabel(ownWords(in: words))
                return FormFieldSpot(
                    pageIndex: pageIndex, field: matches[i].field, label: label,
                    rect: blankToRight(of: labelRect, nextLabel: nil, pageBounds: pageBounds), widget: nil, context: words, isAnswered: true
                )
            }
        }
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

    /// "姓名" alone in a table cell: its blank is the cell to the right.
    private static func isLoneChineseLabel(_ text: String, match: LabelMatch) -> Bool {
        guard text.containsChinese else { return false }
        let rest = (text as NSString).replacingCharacters(in: match.range, with: "").trimmed
        return rest.isEmpty || FormParty.named(in: rest) != nil && rest.count <= 6
    }

    /// "日期：    年   月   日" has three blanks, each before its character.
    private static func datePartSpots(
        field: ProfileField, label: String, tail: NSRange, line: PageTextLine, start before: CGFloat? = nil, pageIndex: Int
    ) -> [FormFieldSpot] {
        let ns = line.text as NSString
        let text = ns.substring(with: tail)
        guard text.filter({ !"年月日:_./- \t\n\r".contains($0) }).isEmpty,
              text.contains("年"), text.contains("月"), text.contains("日") else { return [] }
        var start = (before ?? line.boundsOfRange(NSRange(location: tail.location - 1, length: 1)).maxX) + 1.5
        let boxes = characters(["年", "月", "日"].map { ns.range(of: $0, range: tail) }.map {
            $0.location == NSNotFound ? .null : line.boundsOfRange($0)
        })
        var spots: [FormFieldSpot] = []
        for ((mark, part), box) in zip([("年", FormFieldSpot.DatePart.year), ("月", .month), ("日", .day)], boxes) {
            guard !box.isNull, box.minX > start else { return [] }
            spots.append(FormFieldSpot(
                pageIndex: pageIndex, field: field, label: "\(label) (\(mark))",
                rect: CGRect(x: start, y: box.minY, width: box.minX - start - 0.5, height: box.height),
                widget: nil, context: label, datePart: part
            ))
            start = box.maxX + 1
        }
        // The month and the day have little room and are written small. Four
        // digits in twice that room come out the same size. They stand next
        // to 年, two points clear of it.
        let year = spots[0].rect, width = min(spots[1].rect.width, spots[2].rect.width) * 2 - 1
        if width < 40, year.width > width + 2 {
            spots[0].rect = CGRect(x: year.maxX - width - 2, y: year.minY, width: width, height: year.height)
        }
        return spots
    }

    /// Where 年, 月 and 日 are printed. In a file that is exact. Read from a
    /// photo, a box also takes in the gap after its character, or the three
    /// share one box cut in equal parts. The gaps on a form are equal, so the
    /// places that are known give the others.
    private static func characters(_ boxes: [CGRect]) -> [CGRect] {
        guard boxes.count == 3, !boxes.contains(where: \.isNull) else { return boxes }
        let width = boxes[2].height * 0.8
        let isLoose = boxes.map { $0.width > width * 1.6 }
        guard isLoose.contains(true) else { return boxes }
        var (year, month, day) = (boxes[0].minX, boxes[1].minX, boxes[2].minX)
        if isLoose[2] {
            day = boxes[2].maxX - width
            month = (year + day) / 2
        } else if isLoose[0] {
            year = max(year, month - (day - month))
        }
        return zip(boxes, [year, month, day]).map { CGRect(x: $1, y: $0.minY, width: width, height: $0.height) }
    }

    /// What follows a label must look like a blank: a colon and/or a rule,
    /// nothing written in yet. An "x" in front of the rule shows where to
    /// sign and isn't an answer.
    static func isBlankTail(_ tail: String) -> Bool {
        let trimmed = tail.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "^([: ]*)[xX×] ?(?=_{4})", with: "$1", options: .regularExpression)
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
        displayLabel(segment(text, matches: matches, index: index).label)
    }

    /// The same words as printed, and what still belongs to them behind:
    /// "Signature (Owner)   Signature (Contractor)", "Signature of tenant".
    private static func segment(_ text: String, matches: [LabelMatch], index: Int) -> (label: String, rest: String) {
        let ns = text as NSString
        func rest(of i: Int) -> NSRange {
            let start = NSMaxRange(matches[i].range), end = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
            let between = NSRange(location: start, length: max(0, end - start))
            // Behind the last label everything is its own.
            if i + 1 == matches.count { return between }
            let found = ns.range(of: #"^\s*(?:[(（][^)）]*[)）]|(?i:of|by|for)\s+(?i:the\s+)?[\p{L}'’\-]+)"#, options: .regularExpression, range: between)
            return found.location == NSNotFound ? NSRange(location: start, length: 0) : found
        }
        let start = index > 0 ? NSMaxRange(rest(of: index - 1)) : 0
        return (ns.substring(with: NSRange(location: start, length: NSMaxRange(matches[index].range) - start)), ns.substring(with: rest(of: index)))
    }

    /// What is left of a label after the last blank or colon in it.
    static func ownWords(in printed: String) -> String {
        let text = printed.trimmingCharacters(in: CharacterSet(charactersIn: ":：_").union(.whitespacesAndNewlines))
        return text.split(whereSeparator: { ":：_".contains($0) }).last.map { String($0).trimmed } ?? text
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
            let text = ns.substring(with: full).foldingWidth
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

    /// The same, with each part of a line where Vision saw it.
    static func ocrLines(_ lines: [OCRLine], pageBounds: CGRect) -> [PageTextLine] {
        zip(lines, ocrLines(lines.map(\.recognized), pageBounds: pageBounds)).map { line, estimate in
            PageTextLine(text: estimate.text, rect: estimate.rect) { sub in
                // Same length after folding, so the places still line up.
                guard (line.text as NSString).length == (estimate.text as NSString).length,
                      let range = Range(sub, in: line.text) else { return estimate.boundsOfRange(sub) }
                let box = line.boxOfRange(range)
                guard box != line.box || sub.length == (line.text as NSString).length, box.width > 0 else { return estimate.boundsOfRange(sub) }
                return CGRect(
                    x: pageBounds.minX + box.minX * pageBounds.width, y: estimate.rect.minY,
                    width: box.width * pageBounds.width, height: estimate.rect.height
                )
            }
        }
    }

    /// A printed line to write on is often read as a dash, or as 一, the
    /// Chinese one. Left in, the blank would look filled in. Spaces of the
    /// same length keep everything else in its place. 箱 at the end of the word
    /// for email is easily misread too, and nothing else starts with 电子邮.
    static func withoutReadLines(_ text: String) -> String {
        let marks = "[一ー—–-]+"
        let email = text.replacingOccurrences(of: "电子邮[^ :](?= *:)", with: "电子邮箱", options: .regularExpression)
        return ["(?<=:) *\(marks)(?= *$| +[^ :]*:)", "^\(marks) +(?=[^ ])", "^[ー—–-]+(?=\\p{Han})"].reduce(email) { text, pattern in
            var result = text
            while let range = result.range(of: pattern, options: .regularExpression) {
                result.replaceSubrange(range, with: String(repeating: " ", count: result[range].utf16.count))
            }
            return result
        }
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
            return PageTextLine(text: withoutReadLines(line.text.foldingWidth), rect: rect) { sub in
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

    /// The size of the print around it, or a little smaller when the answer
    /// would otherwise run into the next words on the row.
    static func font(for text: String, in rect: CGRect) -> UIFont {
        let font = EditorViewModel.textFont(size: min(max(rect.height * 0.82, 8), 13), bold: false, for: text)
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        let room = rect.width - inset(in: rect) * 2
        guard width > room, room > 0 else { return font }
        return font.withSize(max(font.pointSize * room / width, min(font.pointSize, 7)))
    }

    /// Space before the first letter. The gaps in "__年__月__日" have none to spare.
    static func inset(in rect: CGRect) -> CGFloat { rect.width < 40 ? 0.5 : 2 }

    /// Where the letters of an answer stand. The preview uses it too, so what
    /// is shown before adding is what gets added.
    static func baseline(in rect: CGRect) -> CGFloat { rect.minY + min(rect.height, 18) * 0.21 + 2.1 }

    /// A borderless, transparent text annotation sitting on the blank.
    static func textAnnotation(_ text: String, in rect: CGRect, visible: CGRect) -> PDFAnnotation {
        let font = font(for: text, in: rect)
        let anchor = CGRect(x: rect.minX + inset(in: rect), y: rect.minY, width: rect.width, height: max(rect.height, font.lineHeight))
        var bounds = EditorViewModel.textBounds(for: text, font: font, anchoredTo: anchor, cover: nil, visible: visible)
        // The letters stand just above the line, at about the height of the
        // printed label. Two points of air keep the line out of the tails of
        // "g" and "y". They also keep iOS 17 from reading the answer and the
        // underscores as one word, which nobody could search for or check.
        // PDFKit starts drawing a little below the top edge of a note, and
        // further down for a Chinese font.
        let inset = text.containsChinese ? font.pointSize * 0.1 + 2.8 : 2.2
        bounds.origin.y = baseline(in: rect) + font.ascender + inset - bounds.height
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
