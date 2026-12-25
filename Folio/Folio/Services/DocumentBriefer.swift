import Foundation
import PDFKit

/// What a document wants from its reader, in three lines.
struct DocumentBrief: Equatable {
    struct DueItem: Identifiable, Equatable {
        let id = UUID()
        var title: String
        var date: Date

        static func == (lhs: DueItem, rhs: DueItem) -> Bool {
            lhs.title == rhs.title && lhs.date == rhs.date
        }
    }

    var kind: String
    var title: String
    var summary: String
    var dueItems: [DueItem]
    /// 0-based pages with a signature or initials line.
    var signPages: [Int]
    /// Places "Fill it for me" can fill for you, signatures included.
    var blankCount: Int
    var pageCount: Int
    var usedOnDeviceModel: Bool

    var hasSomethingToShow: Bool {
        !dueItems.isEmpty || !signPages.isEmpty || blankCount > 0 || !summary.isEmpty
    }

    /// "Lease agreement · 3 pages"
    var headline: String {
        let pages = pageCount == 1 ? String(localized: "1 page") : String(localized: "\(pageCount) pages")
        return "\(kind) · \(pages)"
    }

    /// "Sign on page 3" / "Sign on pages 2 and 5"
    var signLine: String? {
        guard !signPages.isEmpty else { return nil }
        let numbers = signPages.map { String($0 + 1) }
        if numbers.count == 1 { return String(localized: "Sign on page \(numbers[0])") }
        let head = numbers.dropLast().joined(separator: String(localized: "list.separator", defaultValue: ", ", comment: "Between page numbers in a list: 1, 2 and 3"))
        return String(localized: "Sign on pages \(head) and \(numbers.last!)")
    }
}

enum DocumentBriefer {
    /// Heuristic brief from the text alone, then the on-device model's
    /// reading on top when the phone has one.
    static func brief(
        for document: PDFDocument,
        spots: [FormFieldSpot],
        readText: [Int: String] = [:],
        now: Date = .now,
        useModel: Bool = true
    ) async -> DocumentBrief {
        var result = heuristic(for: document, spots: spots, readText: readText, now: now)
        let text = documentText(document, readText: readText)
        // Asked about a page without words, the model makes something up.
        if useModel, text.filter(\.isLetter).count >= 40, let draft = await OnDeviceAI.draftBrief(from: text, today: now) {
            result = merge(result, with: draft, now: now)
            if let known = knownKind(for: text) { result.kind = known }
        }
        return result
    }

    /// The words on each page, from the file or as read from its picture.
    static func documentText(_ document: PDFDocument, readText: [Int: String] = [:], maxPages: Int = 15) -> String {
        (0..<min(document.pageCount, maxPages))
            .compactMap { index -> String? in
                let text = document.page(at: index)?.string ?? ""
                return text.trimmed.isEmpty ? readText[index] : text
            }
            .joined(separator: "\n")
    }

    static func heuristic(for document: PDFDocument, spots: [FormFieldSpot], readText: [Int: String] = [:], now: Date = .now) -> DocumentBrief {
        let text = documentText(document, readText: readText)
        let firstPage = documentText(document, readText: readText, maxPages: 1)
        // Everything "Fill it for me" offers you, signatures included.
        let roles = FormRoles(spots: spots)
        let blanks = spots.filter { roles.owner(of: $0) != .someoneElse }.count
        var signPages = Set(spots.filter { $0.field.isMark && roles.owner(of: $0) != .someoneElse }.map(\.pageIndex))
        for index in 0..<min(document.pageCount, 40) {
            if let pageText = document.page(at: index)?.string?.lowercased(), pageText.contains("sign here") || pageText.contains("请签字") || pageText.contains("请签名") {
                signPages.insert(index)
            }
        }
        return DocumentBrief(
            kind: kind(for: text, hasBlanks: blanks > 0),
            title: title(from: firstPage),
            summary: "",
            dueItems: dueItems(in: text, now: now),
            signPages: signPages.sorted(),
            blankCount: blanks,
            pageCount: document.pageCount,
            usedOnDeviceModel: false
        )
    }

    // MARK: - Kind

    private static let kindRules: [(kind: LocalizedStringResource, keywords: [String])] = [
        ("Rental application", ["rental application", "租赁申请", "租房申请"]),
        ("Lease agreement", ["lease agreement", "residential lease", "rental agreement", "landlord", "tenant", "租赁合同", "租房合同", "出租人", "承租人"]),
        ("Invoice", ["invoice", "bill to", "amount due", "发票"]),
        ("Statement", ["account statement", "statement period", "statement date", "closing balance", "对账单"]),
        ("Receipt", ["receipt", "thank you for your purchase", "order total", "收据"]),
        ("Tax form", ["form w-9", "form w-4", "form 1040", "internal revenue service", "纳税申报"]),
        ("Insurance document", ["policyholder", "insurance policy", "deductible", "投保人", "保险单"]),
        ("Medical form", ["patient information", "medical history", "physician", "病史", "患者信息"]),
        ("Job application", ["employment application", "job application", "position applied", "求职申请", "应聘"]),
        ("Application form", ["application form", "application", "申请表"]),
        ("Contract", ["agreement", "contract", "terms and conditions", "hereinafter", "合同", "协议"]),
        ("Letter", ["dear ", "sincerely", "kind regards", "此致"]),
    ]

    static func kind(for text: String, hasBlanks: Bool) -> String {
        knownKind(for: text) ?? (hasBlanks ? String(localized: "Form") : String(localized: "Document"))
    }

    /// The kind the document names itself, in the reader's language.
    static func knownKind(for text: String) -> String? {
        let lower = text.prefix(6000).lowercased()
        return kindRules.first { $0.keywords.contains { lower.contains($0) } }.map { String(localized: $0.kind) }
    }

    static func title(from firstPageText: String) -> String {
        for raw in firstPageText.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard (3...80).contains(line.count), line.contains(where: \.isLetter) else { continue }
            guard !line.allSatisfy({ $0.isNumber || $0.isPunctuation || $0.isWhitespace }) else { continue }
            return line
        }
        return ""
    }

    // MARK: - Dates

    private static let triggers = try! NSRegularExpression(
        pattern: #"(?i)\b(due|deadline|expires?|expired|expiration|by|before|no later than|payable|renew|renewal|starts?|begins?|effective|move-?in|appointment|ends?|closing|hearing|interview|until)\b"#
    )

    private static let trailingFiller: Set<String> = [
        "on", "by", "before", "is", "are", "be", "will", "at", "of", "the", "until", "no", "later",
        "than", "from", "to", "for", "and", "date", "dated",
    ]

    static func dueItems(in text: String, now: Date = .now, limit: Int = 3) -> [DocumentBrief.DueItem] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return [] }
        // Lines wrap mid-sentence in PDFs; sentences end at punctuation.
        let text = text.components(separatedBy: .newlines).joined(separator: " ")
        let ns = text as NSString
        let calendar = Calendar.current
        let earliest = calendar.startOfDay(for: now)
        let latest = calendar.date(byAdding: .year, value: 5, to: now) ?? now
        var items: [DocumentBrief.DueItem] = []
        var days = Set<Date>()

        for match in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard var date = match.date else { continue }
            // "ends on January 11, 2028" reads as a span from today; the date
            // that matters is where it ends.
            if match.duration != 0 { date = date.addingTimeInterval(match.duration) }
            guard date >= earliest, date <= latest else { continue }
            let start = max(0, match.range.location - 90)
            var context = ns.substring(with: NSRange(location: start, length: match.range.location - start))
            // The detector folds "due on" / "ends on" into the date itself.
            context += leadingWords(of: ns.substring(with: match.range))
            if let cut = context.lastIndex(where: { ".!?;".contains($0) }) {
                context = String(context[context.index(after: cut)...])
            }
            let contextRange = NSRange(location: 0, length: (context as NSString).length)
            guard triggers.firstMatch(in: context, range: contextRange) != nil else { continue }
            let day = calendar.startOfDay(for: date)
            guard days.insert(day).inserted else { continue }
            items.append(DocumentBrief.DueItem(title: dueTitle(from: context), date: date))
        }
        return Array(items.sorted { $0.date < $1.date }.prefix(limit))
    }

    private static let dateLeadIns: Set<String> = [
        "due", "on", "by", "before", "until", "till", "ends", "end", "ending", "starts", "start", "begins",
        "expires", "expire", "from", "at", "no", "later", "than", "effective", "the", "of", "is", "renews",
    ]

    /// "ends on January 11, 2028" → " ends on"
    static func leadingWords(of matched: String) -> String {
        var words: [String] = []
        for word in matched.split(whereSeparator: \.isWhitespace) {
            guard dateLeadIns.contains(word.lowercased()) else { break }
            words.append(String(word))
        }
        return words.isEmpty ? "" : " " + words.joined(separator: " ")
    }

    private static let actionVerbs = try! NSRegularExpression(
        pattern: #"(?i)\b(return|submit|send|pay|sign|complete|file|apply|renew|respond|register|cancel|confirm|move out|move in)\b"#
    )

    /// "…and return this application to the leasing office by " → "Return this application"
    /// "First month's rent is due on " → "First month's rent is due"
    static func dueTitle(from context: String) -> String {
        let ns = context as NSString
        var phrase = context
        if let verb = actionVerbs.matches(in: context, range: NSRange(location: 0, length: ns.length)).last {
            let fromVerb = ns.substring(from: verb.range.location)
            let words = fromVerb.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            phrase = words.prefix(3).joined(separator: " ")
        }
        var words = phrase
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",:()")))
            .filter { !$0.isEmpty }
        while let last = words.last, trailingFiller.contains(last.lowercased()), words.count > 1 {
            words.removeLast()
        }
        let tail = words.suffix(6).joined(separator: " ")
        guard let first = tail.first else { return "Key date" }
        return first.uppercased() + tail.dropFirst()
    }

    static func parseDate(_ text: String) -> Date? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return detector.firstMatch(in: text, range: range)?.date
    }

    // MARK: - Model

    static func merge(_ base: DocumentBrief, with draft: OnDeviceAI.BriefDraft, now: Date = .now) -> DocumentBrief {
        var merged = base
        if !draft.kind.isEmpty {
            merged.kind = draft.kind.prefix(1).uppercased() + draft.kind.dropFirst()
        }
        merged.summary = draft.summary
        merged.usedOnDeviceModel = true
        let calendar = Calendar.current
        let earliest = calendar.startOfDay(for: now)
        var days = Set(merged.dueItems.map { calendar.startOfDay(for: $0.date) })
        for keyDate in draft.keyDates {
            guard let date = parseDate(keyDate.when), date >= earliest else { continue }
            guard days.insert(calendar.startOfDay(for: date)).inserted else { continue }
            let title = keyDate.what.isEmpty ? String(localized: "Key date") : keyDate.what
            merged.dueItems.append(DocumentBrief.DueItem(title: title, date: date))
        }
        merged.dueItems = Array(merged.dueItems.sorted { $0.date < $1.date }.prefix(3))
        return merged
    }
}
