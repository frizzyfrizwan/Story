import Foundation

/// Features reserved for Folio Pro. Used to contextualise the paywall.
enum ProFeature: String, CaseIterable, Identifiable {
    case fillForMe
    case askFolio
    case ocrScan
    case recognizeText
    case smartRedact
    case signatureVault

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fillForMe: return String(localized: "Fill it for me")
        case .askFolio: return String(localized: "Ask Folio")
        case .ocrScan: return String(localized: "Scan to searchable PDF")
        case .recognizeText: return String(localized: "Recognize text")
        case .smartRedact: return String(localized: "Smart Redact")
        case .signatureVault: return String(localized: "Signature vault")
        }
    }

    var detail: String {
        switch self {
        case .fillForMe:
            return String(localized: "Folio looks for the blanks on a form and puts your saved details in them. You check every answer before anything is added.")
        case .askFolio:
            return String(localized: "Say what you want, like “sign page 3 and black out my account number”. Folio shows you its plan first.")
        case .ocrScan:
            return String(localized: "Scans get an invisible text layer, so you can search, select and copy them.")
        case .recognizeText:
            return String(localized: "Give an image-only PDF real text, read on your device.")
        case .smartRedact:
            return String(localized: "Folio looks for ID, card, account and phone numbers and emails. You choose what to black out for good.")
        case .signatureVault:
            return String(localized: "Keep more than one signature or set of initials, ready to place.")
        }
    }

    var symbol: String {
        switch self {
        case .fillForMe: return "text.badge.checkmark"
        case .askFolio: return "sparkles"
        case .ocrScan: return "doc.text.viewfinder"
        case .recognizeText: return "text.magnifyingglass"
        case .smartRedact: return "eye.slash"
        case .signatureVault: return "signature"
        }
    }
}
