import CoreGraphics
import Foundation

/// A piece of text that may need to be removed before sharing.
struct RedactionCandidate: Identifiable, Hashable {
    enum Kind: String, CaseIterable, Identifiable {
        case idNumber, cardNumber, accountNumber, phone, email, address, url, custom

        var id: String { rawValue }

        var title: String {
            switch self {
            case .email: return String(localized: "Email addresses")
            case .phone: return String(localized: "Phone numbers")
            case .url: return String(localized: "Links")
            case .address: return String(localized: "Street addresses")
            case .cardNumber: return String(localized: "Card numbers")
            case .idNumber: return String(localized: "ID numbers")
            case .accountNumber: return String(localized: "Account numbers")
            case .custom: return String(localized: "Your words")
            }
        }

        /// "1 phone number", "3 phone numbers".
        func count(_ n: Int) -> String {
            switch self {
            case .email: return n == 1 ? String(localized: "1 email address") : String(localized: "\(n) email addresses")
            case .phone: return n == 1 ? String(localized: "1 phone number") : String(localized: "\(n) phone numbers")
            case .url: return n == 1 ? String(localized: "1 link") : String(localized: "\(n) links")
            case .address: return n == 1 ? String(localized: "1 street address") : String(localized: "\(n) street addresses")
            case .cardNumber: return n == 1 ? String(localized: "1 card number") : String(localized: "\(n) card numbers")
            case .idNumber: return n == 1 ? String(localized: "1 ID number") : String(localized: "\(n) ID numbers")
            case .accountNumber: return n == 1 ? String(localized: "1 account number") : String(localized: "\(n) account numbers")
            case .custom: return n == 1 ? String(localized: "1 of your words") : String(localized: "\(n) of your words")
            }
        }

        var symbol: String {
            switch self {
            case .email: return "envelope"
            case .phone: return "phone"
            case .url: return "link"
            case .address: return "mappin.and.ellipse"
            case .cardNumber: return "creditcard"
            case .idNumber: return "person.text.rectangle"
            case .accountNumber: return "building.columns"
            case .custom: return "textformat.abc"
            }
        }

        /// Numbers that let someone act as you or take your money. Contact
        /// details are usually on a form because the reader needs them.
        var isHighRisk: Bool {
            switch self {
            case .idNumber, .cardNumber, .accountNumber: return true
            case .email, .phone, .url, .address, .custom: return false
            }
        }
    }

    let id: UUID
    let kind: Kind
    let text: String
    let pageIndex: Int
    /// Where the text is, in page space. Text that wraps has one per line.
    let rects: [CGRect]
    var isSelected: Bool

    /// One rectangle around all of it.
    var bounds: CGRect { rects.reduce(CGRect.null) { $0.union($1) } }

    init(kind: Kind, text: String, pageIndex: Int, rects: [CGRect], isSelected: Bool? = nil) {
        id = UUID()
        self.kind = kind
        self.text = text
        self.pageIndex = pageIndex
        self.rects = rects
        self.isSelected = isSelected ?? (kind.isHighRisk || kind == .custom)
    }

    init(kind: Kind, text: String, pageIndex: Int, bounds: CGRect, isSelected: Bool? = nil) {
        self.init(kind: kind, text: text, pageIndex: pageIndex, rects: [bounds], isSelected: isSelected)
    }
}
