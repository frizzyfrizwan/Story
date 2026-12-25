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

    /// The paywall's first line: the thing the person just asked for.
    var headline: String {
        switch self {
        case .fillForMe: return String(localized: "Fill your next form")
        case .askFolio: return String(localized: "Tell Folio what to do")
        case .ocrScan: return String(localized: "Find a word in your scan")
        case .recognizeText: return String(localized: "Find a word in this document")
        case .smartRedact: return String(localized: "Review private details before sharing")
        case .signatureVault: return String(localized: "Keep more than one signature")
        }
    }

    var pitch: String {
        switch self {
        case .fillForMe: return String(localized: "Reuse your details, review each answer and sign when you're ready.")
        case .askFolio: return String(localized: "Say “sign page 3” or “delete the last page”. Folio shows you the steps before it does them.")
        case .ocrScan: return String(localized: "Add searchable text while keeping the scanned page.")
        case .recognizeText: return String(localized: "Add searchable text while keeping the pages as they look.")
        case .smartRedact: return String(localized: "Choose which detected details to remove from the copy.")
        case .signatureVault: return String(localized: "Save another signature or a set of initials, ready to place.")
        }
    }

    /// The way on without paying, in the words of the job at hand.
    var freeWay: String {
        switch self {
        case .fillForMe: return String(localized: "Keep filling by hand")
        case .askFolio: return String(localized: "Keep editing by hand")
        case .ocrScan: return String(localized: "Keep the scan as it is")
        case .recognizeText: return String(localized: "Keep the document as it is")
        case .smartRedact: return String(localized: "Black things out by hand")
        case .signatureVault: return String(localized: "Use the one I have")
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
