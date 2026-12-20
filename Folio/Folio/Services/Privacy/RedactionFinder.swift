import Foundation
import PDFKit

/// Finds text that looks private. It works on patterns, so it can miss
/// things; nothing in the app may present its silence as proof of safety.
enum RedactionFinder {
    struct Match {
        let kind: RedactionCandidate.Kind
        let range: NSRange
    }

    /// Scans a whole document without stopping. Safe off the main thread.
    static func find(in document: PDFDocument, customTerms: [String]) -> [RedactionCandidate] {
        SafetyScanner().scan(document, customTerms: customTerms).candidates
    }

    /// Everything in `raw` that looks private, most specific kind first.
    static func matches(in raw: String, customTerms: [String] = []) -> [Match] {
        let text = raw.foldingWidth
        let ns = text as NSString
        var found: [Match] = []
        func add(_ kind: RedactionCandidate.Kind, _ range: NSRange) {
            let trimmed = trimming(range, in: ns)
            guard trimmed.length > 0 else { return }
            let clash = found.contains { $0.kind != .custom && NSIntersectionRange($0.range, trimmed).length > 0 }
            if kind == .custom || !clash { found.append(Match(kind: kind, range: trimmed)) }
        }

        for range in ranges(Patterns.labelledID, in: text, group: 1) where digits(in: ns.substring(with: range)) >= 4 {
            add(.idNumber, range)
        }
        for range in ranges(Patterns.ssn, in: text) { add(.idNumber, range) }
        for range in ranges(Patterns.chineseID, in: text) where isChineseID(ns.substring(with: range)) { add(.idNumber, range) }
        for range in ranges(Patterns.iban, in: text) where isIBAN(ns.substring(with: range)) { add(.accountNumber, range) }
        for range in ranges(Patterns.cardNumber, in: text) where Luhn.isValid(ns.substring(with: range)) { add(.cardNumber, range) }
        for range in ranges(Patterns.labelledAccount, in: text, group: 1) where digits(in: ns.substring(with: range)) >= 4 {
            add(.accountNumber, range)
        }
        for range in ranges(Patterns.chineseMobile, in: text) { add(.phone, range) }

        detector?.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { result, _, _ in
            guard let result, ns.substring(with: result.range).trimmed.count >= 5 else { return }
            switch result.resultType {
            case .link: add(result.url?.scheme?.lowercased() == "mailto" ? .email : .url, result.range)
            case .phoneNumber: add(.phone, result.range)
            case .address: add(.address, result.range)
            default: break
            }
        }
        for range in ranges(Patterns.chineseAddress, in: text) { add(.address, range) }

        for term in customTerms {
            guard let regex = regex(forTerm: term) else { continue }
            for range in ranges(regex, in: text) { add(.custom, range) }
        }
        return found
    }

    /// Long number-like words with no label beside them in the text. Their
    /// label may still be printed to the left or above, so the scanner looks
    /// there before letting them go.
    static func unlabelledNumbers(in raw: String, excluding matches: [Match]) -> [NSRange] {
        let text = raw.foldingWidth
        let ns = text as NSString
        return ranges(Patterns.numberToken, in: text).filter { range in
            digits(in: ns.substring(with: range)) >= 5
                && !matches.contains { NSIntersectionRange($0.range, range).length > 0 }
        }
    }

    /// The kind a printed label names, if it ends with one: "…SSN:" → ID.
    static func kind(forLabel raw: String) -> RedactionCandidate.Kind? {
        let text = raw.foldingWidth
        func last(_ regex: NSRegularExpression) -> Int { ranges(regex, in: text).last.map(NSMaxRange) ?? -1 }
        let id = last(Patterns.idLabel)
        let account = last(Patterns.accountLabel)
        guard max(id, account) >= 0 else { return nil }
        // Another question printed after the label means it isn't this one's.
        let rest = (text as NSString).substring(from: max(id, account))
        guard rest.filter(\.isLetter).count <= 12 else { return nil }
        return id >= account ? .idNumber : .accountNumber
    }

    // MARK: - Patterns

    private static let detector = try? NSDataDetector(types:
        NSTextCheckingResult.CheckingType([.link, .phoneNumber, .address]).rawValue)

    private enum Patterns {
        static func make(_ pattern: String) -> NSRegularExpression {
            // Patterns are constants covered by tests.
            try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }

        /// What may stand between a label and its value, one line break included.
        static let gap = #"[ \t_:#.]*(?:\r?\n)?[ \t_:#.]*"#
        static let idWords = #"(?:ssn|social[ \t]+security|passport|driver'?’?s?[ \t]+licen[cs]e|licen[cs]e|national[ \t]+id|national[ \t]+insurance|nino|tax(?:payer)?[ \t]+id|tin|itin|ein|sin|id[ \t]*(?=number|no\b|no\.|#|:))"#
        static let accountWords = #"(?:account|acct|a/c|routing|aba|iban|sort[ \t]+code)"#
        static let numberWord = #"(?:[ \t]*(?:number|num|no|#)\b\.?)?"#
        static let cjkID = #"(?:身份证(?:件)?(?:号码|号)?|证件(?:号码|号)|护照(?:号码|号)?|驾驶证(?:号码|号)?|社保(?:卡)?号)"#
        static let cjkAccount = #"(?:银行卡号?|银行账号|银行帐号|账号|帐号|账户|帐户|卡号)"#

        static let cardNumber = make(#"(?<![\d-])(?:\d[ -]?){12,18}\d(?![\d-])"#)
        static let ssn = make(#"(?<![\d-])(?:\d{3}-\d{2}-\d{4}|\d{3} \d{2} \d{4})(?![\d-])"#)
        static let labelledID = make(
            #"(?:\b"# + idWords + numberWord + "|" + cjkID + ")" + gap
                + #"((?:\d{3}[ -]\d{2}[ -]\d{4})|[A-Z0-9][A-Z0-9-]{4,}[A-Z0-9])(?![A-Z0-9])"#)
        static let labelledAccount = make(
            #"(?:\b"# + accountWords + numberWord + "|" + cjkAccount + ")" + gap
                + #"([A-Z0-9](?:[A-Z0-9]|-(?=[A-Z0-9])| (?=\d)){3,}[A-Z0-9])(?![A-Z0-9])"#)
        static let idLabel = make(#"\b"# + idWords + numberWord + "|" + cjkID)
        static let accountLabel = make(#"\b"# + accountWords + numberWord + "|" + cjkAccount)
        static let iban = make(#"(?<![A-Z0-9])[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,3})?(?![A-Z0-9])"#)
        static let chineseID = make(#"(?<!\d)\d{17}[\dX](?![\dA-Z])"#)
        static let chineseMobile = make(#"(?<![\d-])(?:\+?86[ -]?)?1[3-9]\d[ -]?\d{4}[ -]?\d{4}(?![\d-])"#)
        static let chineseAddress = make(
            #"[\u4e00-\u9fa5]{2,12}(?:省|市|区|县|镇)[\u4e00-\u9fa5A-Z0-9]{1,24}(?:路|街|道|巷|弄|村)[\u4e00-\u9fa5A-Z0-9-]{0,12}\d+[\u4e00-\u9fa5]?(?:[\u4e00-\u9fa5A-Z0-9-]{0,16}(?:室|楼|单元|号))?"#)
        static let numberToken = make(#"(?<![A-Z0-9-])[A-Z0-9][A-Z0-9-]{4,}[A-Z0-9](?![A-Z0-9-])"#)
    }

    /// Finds a term however its words are spaced or wrapped.
    private static func regex(forTerm term: String) -> NSRegularExpression? {
        let words = term.foldingWidth.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        let pattern = words.map { word -> String in
            let pieces = word.map { NSRegularExpression.escapedPattern(for: String($0)) }
            return word.description.containsChinese ? pieces.joined(separator: #"\s*"#) : pieces.joined()
        }.joined(separator: #"\s+"#)
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func ranges(_ regex: NSRegularExpression, in text: String, group: Int = 0) -> [NSRange] {
        regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            .map { $0.range(at: group) }
            .filter { $0.location != NSNotFound }
    }

    private static func trimming(_ range: NSRange, in text: NSString) -> NSRange {
        var start = range.location
        var end = NSMaxRange(range)
        let isSpace = { (unit: unichar) in unit <= 0x20 || unit == 0x2028 }
        while start < end, isSpace(text.character(at: start)) { start += 1 }
        while end > start, isSpace(text.character(at: end - 1)) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    private static func digits(in text: String) -> Int {
        text.reduce(0) { $0 + ($1.isNumber ? 1 : 0) }
    }

    // MARK: - Check digits

    enum Luhn {
        static func isValid(_ raw: String) -> Bool {
            let digits = raw.compactMap { $0.wholeNumberValue }
            guard digits.count >= 13, digits.count <= 19 else { return false }
            var sum = 0
            for (offset, digit) in digits.reversed().enumerated() {
                if offset % 2 == 1 {
                    let doubled = digit * 2
                    sum += doubled > 9 ? doubled - 9 : doubled
                } else {
                    sum += digit
                }
            }
            return sum % 10 == 0
        }
    }

    /// The last character of a mainland resident ID checks the other 17.
    static func isChineseID(_ raw: String) -> Bool {
        let characters = Array(raw.uppercased())
        guard characters.count == 18 else { return false }
        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        var sum = 0
        for (index, weight) in weights.enumerated() {
            guard let digit = characters[index].wholeNumberValue else { return false }
            sum += digit * weight
        }
        return characters[17] == Array("10X98765432")[sum % 11]
    }

    static func isIBAN(_ raw: String) -> Bool {
        let compact = raw.uppercased().filter { !$0.isWhitespace }
        guard (15...34).contains(compact.count) else { return false }
        var remainder = 0
        for character in compact.dropFirst(4) + compact.prefix(4) {
            guard let value = Int(String(character), radix: 36) else { return false }
            remainder = (remainder * (value > 9 ? 100 : 10) + value) % 97
        }
        return remainder == 1
    }
}
