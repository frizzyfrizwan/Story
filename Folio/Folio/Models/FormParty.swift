import Foundation

/// The people and offices a form has lines for. Folio uses this to keep one
/// person's details and signature off another person's lines.
enum FormParty: String, CaseIterable, Identifiable, Codable {
    case applicant, tenant, employee, patient, customer, borrower, student
    case buyer, seller, owner, parent, partyA, partyB
    case landlord, employer, coApplicant, spouse, witness, guarantor, notary, agent
    case contact, office

    var id: String { rawValue }

    enum Standing {
        /// Usually the person holding the phone.
        case you
        /// Could be either side, so the form has to be asked about.
        case either
        case someoneElse
    }

    var standing: Standing {
        switch self {
        case .applicant, .tenant, .employee, .patient, .customer, .borrower, .student: return .you
        case .buyer, .seller, .owner, .parent, .partyA, .partyB: return .either
        case .landlord, .employer, .coApplicant, .spouse, .witness, .guarantor, .notary, .agent, .contact, .office: return .someoneElse
        }
    }

    /// Offices and contact sections never have "you" as an answer.
    var canBeYou: Bool { self != .office && self != .contact }

    var title: String {
        switch self {
        case .applicant: return String(localized: "Applicant")
        case .tenant: return String(localized: "Tenant")
        case .employee: return String(localized: "Employee")
        case .patient: return String(localized: "Patient")
        case .customer: return String(localized: "Customer")
        case .borrower: return String(localized: "Borrower")
        case .student: return String(localized: "Student")
        case .buyer: return String(localized: "Buyer")
        case .seller: return String(localized: "Seller")
        case .owner: return String(localized: "Owner")
        case .parent: return String(localized: "Parent or guardian")
        case .partyA: return String(localized: "Party A")
        case .partyB: return String(localized: "Party B")
        case .landlord: return String(localized: "Landlord")
        case .employer: return String(localized: "Employer")
        case .coApplicant: return String(localized: "Co-applicant")
        case .spouse: return String(localized: "Spouse or partner")
        case .witness: return String(localized: "Witness")
        case .guarantor: return String(localized: "Guarantor")
        case .notary: return String(localized: "Notary")
        case .agent: return String(localized: "Agent or representative")
        case .contact: return String(localized: "Another contact")
        case .office: return String(localized: "Office use only")
        }
    }

    /// Longer and more specific phrases come first: "co-applicant" must not
    /// be read as "applicant", nor 共同申请人 as 申请人.
    private static let words: [(FormParty, [String])] = [
        (.office, ["office use", "official use", "for office", "staff use", "internal use", "staff only", "admin use",
                   "do not write", "approved by", "reviewed by", "received by", "processed by",
                   "工作人员填写", "仅供工作人员", "工作人员", "办公专用", "以下由", "经办人", "审核人", "审批人", "审核意见", "审批意见", "负责人"]),
        (.coApplicant, ["co-applicant", "co applicant", "coapplicant", "joint applicant", "second applicant", "additional applicant", "other applicant",
                        "co-tenant", "co tenant", "joint tenant", "second tenant", "additional tenant", "other tenant",
                        "joint borrower", "second borrower", "joint buyer", "second buyer", "第二申请人", "第二承租人", "第二借款人",
                        "co-borrower", "co borrower", "co-signer", "cosigner", "co signer", "co-buyer", "共同申请人", "共同借款人", "共同承租人"]),
        (.contact, ["emergency contact", "emergency", "next of kin", "reference", "references", "beneficiary", "physician", "doctor",
                    "紧急联系人", "紧急联络人", "受益人", "证明人"]),
        (.witness, ["witness", "witnessed by", "见证人", "见证方"]),
        (.guarantor, ["guarantor", "surety", "担保人", "保证人"]),
        (.notary, ["notary", "公证"]),
        (.landlord, ["landlord", "lessor", "property manager", "property owner", "房东", "出租人", "出租方"]),
        (.employer, ["employer", "company representative", "company rep", "hiring manager", "supervisor", "manager", "雇主", "用人单位", "主管"]),
        (.agent, ["agent", "authorized representative", "authorised representative", "authorized officer", "representative", "officer", "official", "broker",
                  "代理人", "委托人", "受托人"]),
        (.spouse, ["spouse", "partner", "husband", "wife", "配偶"]),
        (.parent, ["parent", "guardian", "监护人", "家长"]),
        (.tenant, ["tenant", "lessee", "resident", "renter", "承租人", "承租方", "租客", "租户"]),
        (.applicant, ["applicant", "申请人", "申请者", "填表人"]),
        (.employee, ["employee", "worker", "员工", "雇员", "职工"]),
        (.patient, ["patient", "患者", "病人"]),
        (.student, ["student", "学生"]),
        (.borrower, ["borrower", "借款人"]),
        (.customer, ["customer", "client", "member", "subscriber", "participant", "客户", "会员"]),
        (.buyer, ["buyer", "purchaser", "买方", "购买方"]),
        (.seller, ["seller", "vendor", "卖方", "销售方"]),
        (.owner, ["owner"]),
        (.partyA, ["party a", "甲方"]),
        (.partyB, ["party b", "乙方"]),
    ]

    /// "Applicant 2", "Tenant #2", "申请人二": the same kind of person as you,
    /// but not you. "Applicant 1" stays the applicant.
    private static let laterPerson = #"(?<![A-Za-z])(?:applicant|tenant|lessee|resident|renter|occupant|borrower|buyer|purchaser|signer|signatory|customer|client|member|participant|employee|student|patient|owner|parent|guardian)(?:['’]?s)?[ \-]*(?:#|no\.?|number)?[ \-]*(?:[2-9]|two|three|four|ii|iii|b)(?![A-Za-z0-9])(?![ \-]*(?:years?|months?|weeks?|days?|copies|pages?|forms?)\b)|(?:申请人|承租人|借款人|租客|租户|买方|客户|乙方)[ ]*(?:二|三|四|[2-9](?!\d))"#

    private static let patterns: [(FormParty, NSRegularExpression)] = words.map { party, list in
        let pieces = list.map { word -> String in
            let escaped = NSRegularExpression.escapedPattern(for: word).replacingOccurrences(of: " ", with: #"[ \-]+"#)
            let isLatin = word.unicodeScalars.allSatisfy { $0.isASCII }
            return isLatin ? "(?<![A-Za-z])\(escaped)(?:['’]?s)?(?![A-Za-z])" : escaped
        }
        let all = party == .coApplicant ? pieces + [laterPerson] : pieces
        return (party, try! NSRegularExpression(pattern: "(?i)" + all.joined(separator: "|")))
    }

    // MARK: Signers without a word above

    /// Words next to "signature" that don't name a person, or that mean you.
    private static let plainWords: Set<String> = [
        "your", "my", "own", "self", "x", "signer", "signatory", "undersigned", "person", "individual", "user", "first",
        "holder", "cardholder", "policyholder", "insured", "taxpayer", "claimant", "passenger", "driver", "donor", "volunteer",
        "attendee", "declarant", "registrant",
        "full", "legal", "electronic", "digital", "handwritten", "original", "valid", "personal", "wet",
        "please", "sign", "signed", "signature", "initial", "initials", "here", "add", "provide", "type", "typed", "draw", "required",
        "name", "print", "printed", "date", "and", "or", "the", "a", "an", "this", "with", "in", "ink", "by", "of", "to", "be", "for",
        "form", "page", "field", "text", "undefined", "main", "section", "block", "box",
        "agree", "agreed", "agreement", "consent", "authorization", "acknowledgement", "acknowledgment", "acknowledged",
        "application", "release", "waiver", "terms", "if", "optional", "seal", "not", "must", "do",
    ]

    private static let wordBefore = try! NSRegularExpression(
        pattern: #"(?i)([\p{Latin}][\p{Latin}'’\-]*)\s+(?:e-?)?(?:signature|signed|sign here|initials?)(?![A-Za-z])"#)
    private static let wordAfter = try! NSRegularExpression(
        pattern: #"(?i)(?:signature|signed|initials?)\s*(?:\(|\s(?:of|by|for|on behalf of)\s)\s*(?:(?:the|an?|your)\s+)?([\p{Latin}][\p{Latin}'’\-]*)"#)
    private static let chineseBefore = try! NSRegularExpression(
        pattern: #"([\p{Han}]{1,8}(?:人|方|者|员|师|长|单位|公司|代表))\s*[（(]?\s*(?:签名|签字|签章|签署|盖章)"#)
    private static let chineseForYou = ["本人", "签名人", "签字人", "签署人", "声明人", "承诺人", "填写人", "填报人"]

    /// "Contractor signature", "Signature of provider", "承包方签字": somebody
    /// is named, in a word that isn't in the list above.
    static func unknownSigner(in label: String, context: String, isFormField: Bool) -> String? {
        func words(_ regex: NSRegularExpression, _ raw: String) -> [String] {
            let text = raw.foldingWidth
            return regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
                .map { (text as NSString).substring(with: $0.range(at: 1)).lowercased() }
        }
        let latin = (words(wordBefore, label) + (isFormField ? words(wordBefore, context) : []) + words(wordAfter, label) + words(wordAfter, context))
            .map { $0.replacingOccurrences(of: "['’]s?$", with: "", options: .regularExpression) }
        if let word = latin.first(where: { !plainWords.contains($0) }) { return word }
        return words(chineseBefore, label).first { word in !chineseForYou.contains { word.hasSuffix($0) } }
    }

    /// The party a label or heading names, or nil when it names none.
    static func named(in raw: String) -> FormParty? {
        let text = raw.foldingWidth
        let range = NSRange(location: 0, length: (text as NSString).length)
        return patterns.first { $0.1.firstMatch(in: text, range: range) != nil }?.0
    }
}
