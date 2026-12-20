import Foundation

/// Product switches that are decided by the owner, not the person using Folio.
enum FeatureOptions {
    /// Let people fill their first real form without Pro. Off until the owner
    /// decides; debug builds can turn it on with `-first-form-free`.
    static var firstRealFormFree: Bool {
        #if DEBUG
        if CommandLine.arguments.contains("-first-form-free") { return true }
        #endif
        return false
    }

    private static let usedKey = "fill.firstFreeFormUsed"

    static func mayFillFreely(_ record: DocumentRecord, defaults: UserDefaults = .standard) -> Bool {
        guard firstRealFormFree else { return false }
        let used = defaults.string(forKey: usedKey)
        return used == nil || used == record.id.uuidString
    }

    static func noteFilled(_ record: DocumentRecord, isPro: Bool, defaults: UserDefaults = .standard) {
        guard firstRealFormFree, !isPro, !record.isSampleDocument, defaults.string(forKey: usedKey) == nil else { return }
        defaults.set(record.id.uuidString, forKey: usedKey)
    }
}
