import Foundation

/// One thing "Ask Folio" can do. Page numbers are 0-based.
enum FolioCommand: Equatable, Identifiable {
    case fillForm
    case sign(pages: [Int])
    case initial(pages: [Int])
    case redact(String)
    case deletePages([Int])
    case rotatePages([Int], degrees: Int)
    case goToPage(Int)
    case find(String)
    case shareSafely
    case recognizeText
    case addBlankPage

    var id: String { title }

    var title: String {
        switch self {
        case .fillForm: return "Fill in the form with your details"
        case .sign(let pages): return pages.isEmpty ? "Sign wherever it asks" : "Sign \(Self.describe(pages))"
        case .initial(let pages): return pages.isEmpty ? "Initial wherever it asks" : "Initial \(Self.describe(pages))"
        case .redact(let target): return "Black out \(target)"
        case .deletePages(let pages): return "Delete \(Self.describe(pages))"
        case .rotatePages(let pages, let degrees):
            let direction = degrees == 180 ? "upside down" : (degrees < 0 ? "left" : "right")
            return "Rotate \(Self.describe(pages)) \(direction)"
        case .goToPage(let page): return "Go to page \(page + 1)"
        case .find(let text): return "Find “\(text)”"
        case .shareSafely: return "Check the file and share it"
        case .recognizeText: return "Make scanned pages searchable"
        case .addBlankPage: return "Add a blank page"
        }
    }

    var symbol: String {
        switch self {
        case .fillForm: return "text.badge.checkmark"
        case .sign: return "signature"
        case .initial: return "textformat.abc"
        case .redact: return "eye.slash"
        case .deletePages: return "trash"
        case .rotatePages: return "rotate.right"
        case .goToPage: return "arrow.right.doc.on.clipboard"
        case .find: return "magnifyingglass"
        case .shareSafely: return "checkmark.shield"
        case .recognizeText: return "text.magnifyingglass"
        case .addBlankPage: return "doc.badge.plus"
        }
    }

    static func describe(_ pages: [Int]) -> String {
        let numbers = pages.map { String($0 + 1) }
        switch numbers.count {
        case 0: return "this page"
        case 1: return "page \(numbers[0])"
        default: return "pages \(numbers.dropLast().joined(separator: ", ")) and \(numbers.last!)"
        }
    }
}

/// Turns "sign page 3 and black out my account number" into commands.
enum CommandInterpreter {
    /// Uses the on-device model when the phone has one, the built-in rules
    /// otherwise, or when the model's plan comes back empty.
    static func plan(_ request: String, pageCount: Int, currentPage: Int = 0) async -> [FolioCommand] {
        if let steps = await OnDeviceAI.plan(request, pageCount: pageCount) {
            let commands = steps.compactMap { command(from: $0, pageCount: pageCount) }
            if !commands.isEmpty { return commands }
        }
        return parse(request, pageCount: pageCount, currentPage: currentPage)
    }

    static func command(from step: OnDeviceAI.PlanStep, pageCount: Int) -> FolioCommand? {
        let pages = step.pages.map { $0 - 1 }.filter { (0..<pageCount).contains($0) }
        switch step.action {
        case "fill": return .fillForm
        case "sign": return .sign(pages: pages)
        case "initial": return .initial(pages: pages)
        case "redact": return step.text.isEmpty ? nil : .redact(cleanTarget(step.text))
        case "delete_pages": return pages.isEmpty ? nil : .deletePages(pages)
        case "rotate_pages": return pages.isEmpty ? nil : .rotatePages(pages, degrees: 90)
        case "go_to_page": return pages.first.map(FolioCommand.goToPage)
        case "find": return step.text.isEmpty ? nil : .find(step.text)
        case "share_safely": return .shareSafely
        case "recognize_text": return .recognizeText
        case "add_blank_page": return .addBlankPage
        default: return nil
        }
    }

    // MARK: - Rules

    private static let splitter = try! NSRegularExpression(
        pattern: #"(?i)\s*(?:[,;]|\bthen\b|\band\b(?=\s+(?:then\s+)?(?:sign|initial|fill|redact|black|hide|blur|cover|remove|delete|rotate|turn|go|jump|open|show|find|search|look|share|send|recognize|ocr|make|add|insert)\b))\s*"#
    )

    static func parse(_ request: String, pageCount: Int, currentPage: Int = 0) -> [FolioCommand] {
        let ns = request as NSString
        var clauses: [String] = []
        var cursor = 0
        for match in splitter.matches(in: request, range: NSRange(location: 0, length: ns.length)) {
            clauses.append(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            cursor = NSMaxRange(match.range)
        }
        clauses.append(ns.substring(from: cursor))
        return clauses
            .map { $0.trimmed }
            .filter { !$0.isEmpty }
            .compactMap { clause(String($0), pageCount: pageCount, currentPage: currentPage) }
    }

    private static func clause(_ text: String, pageCount: Int, currentPage: Int) -> FolioCommand? {
        let lower = text.lowercased()
        let pages = self.pages(in: lower, pageCount: pageCount)
        func has(_ pattern: String) -> Bool {
            lower.range(of: pattern, options: .regularExpression) != nil
        }

        if has(#"\b(delete|remove|drop)\b.*\bpages?\b"#) || has(#"\b(delete|remove|drop)\b\s+(the\s+)?(first|last)\b"#) {
            return pages.isEmpty ? nil : .deletePages(pages)
        }
        if has(#"\b(rotate|turn)\b"#) {
            let degrees = has(#"upside|180"#) ? 180 : (has(#"\b(left|counter|anti)"#) ? -90 : 90)
            return .rotatePages(pages.isEmpty ? [currentPage] : pages, degrees: degrees)
        }
        if has(#"\bfill\b"#) { return .fillForm }
        if has(#"\binitial"#) { return .initial(pages: pages) }
        if has(#"\bsign\b|\bsignature\b"#) { return .sign(pages: pages) }
        if has(#"\b(redact|black\s*out|blackout|hide|blur|cover|censor|remove)\b"#) {
            let target = cleanTarget(text)
            return target.isEmpty ? nil : .redact(target)
        }
        if has(#"\b(go|jump|take me|open|show)\b.*\bpage\b"#) || has(#"^page\s+\d+$"#) {
            return pages.first.map(FolioCommand.goToPage)
        }
        if has(#"\b(find|search|look for|where is|where's)\b"#) {
            let term = stripLeading(text, words: ["find", "search for", "search", "look for", "where is", "where's", "the word", "the", "me"])
            return term.isEmpty ? nil : .find(term)
        }
        if has(#"\b(share|send|email it|text it)\b"#) { return .shareSafely }
        if has(#"\b(ocr|recogni[sz]e|searchable|readable|selectable)\b"#) { return .recognizeText }
        if has(#"\b(add|insert)\b.*\b(blank|empty|new)\b.*\bpage\b"#) { return .addBlankPage }
        return nil
    }

    /// "black out my account number" → "account number"
    static func cleanTarget(_ text: String) -> String {
        stripLeading(text, words: [
            "please", "redact", "black out", "blackout", "hide", "blur", "cover up", "cover", "censor",
            "remove", "all of", "all", "every", "any", "the", "my", "our", "his", "her", "their", "of",
        ])
        .replacingOccurrences(of: #"\s+(on|from|in)\s+(the\s+)?(page|document|file|pdf).*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        .replacingOccurrences(of: #"[\.\!\?]+$"#, with: "", options: .regularExpression)
        .trimmed
    }

    private static func stripLeading(_ text: String, words: [String]) -> String {
        var result = text.trimmed
        var changed = true
        while changed {
            changed = false
            for word in words.sorted(by: { $0.count > $1.count }) {
                let prefix = word + " "
                if result.lowercased().hasPrefix(prefix) {
                    result = String(result.dropFirst(prefix.count)).trimmed
                    changed = true
                }
            }
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'‘’ ")).trimmed
    }

    /// 0-based pages named in a clause: "page 3", "pages 2-4", "pages 2 and 5",
    /// "first page", "last two pages", "every page".
    static func pages(in lower: String, pageCount: Int) -> [Int] {
        guard pageCount > 0 else { return [] }
        var result: [Int] = []
        if lower.range(of: #"\b(every|all)\s+(the\s+)?pages?\b|\ball\s+of\s+them\b"#, options: .regularExpression) != nil {
            return Array(0..<pageCount)
        }
        if lower.range(of: #"\bfirst\s+page\b"#, options: .regularExpression) != nil { result.append(0) }
        if lower.range(of: #"\blast\s+page\b"#, options: .regularExpression) != nil { result.append(pageCount - 1) }
        if let match = lower.range(of: #"\blast\s+(two|three|2|3)\s+pages\b"#, options: .regularExpression) {
            let count = lower[match].contains("three") || lower[match].contains("3") ? 3 : 2
            result += Array(max(0, pageCount - count)..<pageCount)
        }
        if let match = lower.range(of: #"\bpages?\s+[0-9][0-9\s,\-–]*(?:(?:and|to|through)\s+[0-9]+)?"#, options: .regularExpression) {
            let spec = String(lower[match])
            let numbers = spec.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap(Int.init)
            let isRange = spec.range(of: #"\d\s*(-|–|to|through)\s*\d"#, options: .regularExpression) != nil
            if isRange, numbers.count >= 2, numbers[0] <= numbers[1] {
                result += Array(numbers[0]...min(numbers[1], numbers[0] + 200)).map { $0 - 1 }
            } else {
                result += numbers.map { $0 - 1 }
            }
        }
        var seen = Set<Int>()
        return result.filter { (0..<pageCount).contains($0) && seen.insert($0).inserted }
    }
}
