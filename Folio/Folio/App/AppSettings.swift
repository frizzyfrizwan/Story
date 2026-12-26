import Foundation

/// Lightweight user preferences backed by UserDefaults.
@MainActor @Observable
final class AppSettings {
    private let defaults: UserDefaults

    private enum Key {
        static let drawWithFinger = "settings.drawWithFinger"
        static let scanPageSize = "settings.scanPageSize"
        static let recognizeTextOnScan = "settings.recognizeTextOnScan"
        static let hasSeenWelcome = "settings.hasSeenWelcome"
        static let librarySort = "settings.librarySort"
        static let finishedExports = "settings.finishedExports"
        static let reviewAskedVersion = "settings.reviewAskedVersion"
        static let reviewAskedAt = "settings.reviewAskedAt"
    }

    var drawWithFinger: Bool {
        didSet { defaults.set(drawWithFinger, forKey: Key.drawWithFinger) }
    }

    var scanPageSize: ScanPageSize {
        didSet { defaults.set(scanPageSize.rawValue, forKey: Key.scanPageSize) }
    }

    /// Default state of the "Recognize text" toggle when reviewing a scan.
    var recognizeTextOnScan: Bool {
        didSet { defaults.set(recognizeTextOnScan, forKey: Key.recognizeTextOnScan) }
    }

    var hasSeenWelcome: Bool {
        didSet { defaults.set(hasSeenWelcome, forKey: Key.hasSeenWelcome) }
    }

    var librarySort: LibrarySort {
        didSet { defaults.set(librarySort.rawValue, forKey: Key.librarySort) }
    }

    /// Copies of the person's own documents that were shared or saved.
    private(set) var finishedExports: Int {
        didSet { defaults.set(finishedExports, forKey: Key.finishedExports) }
    }

    /// Set when now is a good moment to ask for a rating. Not saved.
    var reviewPromptDue = false

    func noteFinishedExport(version: String = Bundle.main.shortVersion, now: Date = .now) {
        finishedExports += 1
        if ReviewPrompt.shouldAsk(
            finishedExports: finishedExports,
            askedVersion: defaults.string(forKey: Key.reviewAskedVersion),
            askedAt: defaults.object(forKey: Key.reviewAskedAt) as? Date,
            version: version,
            now: now
        ) {
            reviewPromptDue = true
        }
    }

    func noteReviewAsked(version: String = Bundle.main.shortVersion, now: Date = .now) {
        reviewPromptDue = false
        defaults.set(version, forKey: Key.reviewAskedVersion)
        defaults.set(now, forKey: Key.reviewAskedAt)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        drawWithFinger = defaults.object(forKey: Key.drawWithFinger) as? Bool ?? true
        scanPageSize = ScanPageSize(rawValue: defaults.string(forKey: Key.scanPageSize) ?? "") ?? .auto
        recognizeTextOnScan = defaults.object(forKey: Key.recognizeTextOnScan) as? Bool ?? true
        hasSeenWelcome = defaults.bool(forKey: Key.hasSeenWelcome)
        librarySort = LibrarySort(rawValue: defaults.string(forKey: Key.librarySort) ?? "") ?? .recent
        finishedExports = defaults.integer(forKey: Key.finishedExports)
    }
}

/// When to ask for an App Store rating: after something worked twice, once a
/// version, and never more than every four months. Nothing is offered for it.
enum ReviewPrompt {
    static func shouldAsk(finishedExports: Int, askedVersion: String?, askedAt: Date?, version: String, now: Date) -> Bool {
        guard finishedExports >= 2, askedVersion != version else { return false }
        guard let askedAt else { return true }
        return now.timeIntervalSince(askedAt) > 120 * 86_400
    }
}

extension Bundle {
    var shortVersion: String { infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0" }
}

enum ScanPageSize: String, CaseIterable, Identifiable {
    case auto, letter, a4

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return String(localized: "Match scan")
        case .letter: return String(localized: "US Letter")
        case .a4: return String(localized: "A4")
        }
    }

    var subtitle: String {
        switch self {
        case .auto: return String(localized: "Page takes the shape of what you scanned")
        case .letter: return "8.5 × 11 in"
        case .a4: return "210 × 297 mm"
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case recent, name, size

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: return String(localized: "Recently edited")
        case .name: return String(localized: "Name")
        case .size: return String(localized: "Size")
        }
    }
}
