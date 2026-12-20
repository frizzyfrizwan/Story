import Foundation

/// Where help and feedback go. The support address is the owner's to set,
/// as `FolioSupportEmail` in Info.plist; until then feedback is handed to the
/// share sheet and the person picks where it goes.
enum SupportConfig {
    static let appID = "6819073331"
    static let website = URL(string: "https://frizzyfrizwan.github.io/Story/folio/")!
    static let privacyPolicy = URL(string: "https://frizzyfrizwan.github.io/Story/folio/privacy.html")!
    static let writeReview = URL(string: "https://apps.apple.com/app/id\(appID)?action=write-review")!
    static let manageSubscriptions = URL(string: "https://apps.apple.com/account/subscriptions")!

    static var email: String? {
        let value = (Bundle.main.object(forInfoDictionaryKey: "FolioSupportEmail") as? String)?.trimmed ?? ""
        return value.contains("@") ? value : nil
    }
}
