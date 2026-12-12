import Foundation

/// The kinds of value "Fill it for me" knows how to put into a form.
enum ProfileField: String, CaseIterable, Codable, Identifiable {
    case fullName, firstName, lastName, email, phone
    case address, street, city, state, postalCode, country
    case dateOfBirth, company, jobTitle
    case date, signature, initials

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullName: return "Full name"
        case .firstName: return "First name"
        case .lastName: return "Last name"
        case .email: return "Email"
        case .phone: return "Phone"
        case .address: return "Address"
        case .street: return "Street"
        case .city: return "City"
        case .state: return "State"
        case .postalCode: return "ZIP code"
        case .country: return "Country"
        case .dateOfBirth: return "Date of birth"
        case .company: return "Company"
        case .jobTitle: return "Job title"
        case .date: return "Today's date"
        case .signature: return "Signature"
        case .initials: return "Initials"
        }
    }

    var symbol: String {
        switch self {
        case .fullName, .firstName, .lastName: return "person"
        case .email: return "envelope"
        case .phone: return "phone"
        case .address, .street, .city, .state, .postalCode, .country: return "house"
        case .dateOfBirth: return "gift"
        case .company, .jobTitle: return "briefcase"
        case .date: return "calendar"
        case .signature: return "signature"
        case .initials: return "textformat.abc"
        }
    }

    /// Signature and initials are images, everything else is typed text.
    var isMark: Bool { self == .signature || self == .initials }
}

/// The user's own details. Kept only on this device.
struct MeProfile: Codable, Equatable {
    var fullName = ""
    var email = ""
    var phone = ""
    var street = ""
    var city = ""
    var state = ""
    var postalCode = ""
    var country = ""
    var dateOfBirth = ""
    var company = ""
    var jobTitle = ""

    var isEmpty: Bool {
        [fullName, email, phone, street, city, postalCode].allSatisfy { $0.trimmed.isEmpty }
    }

    private var nameParts: [String] {
        fullName.trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    var firstName: String { nameParts.first ?? "" }
    var lastName: String { nameParts.count > 1 ? nameParts.last ?? "" : "" }

    var initials: String {
        nameParts.compactMap(\.first).map { String($0).uppercased() }.joined()
    }

    /// "Miami, FL 33101"
    var cityStateZip: String {
        let region = [state.trimmed, postalCode.trimmed].filter { !$0.isEmpty }.joined(separator: " ")
        return [city.trimmed, region].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var fullAddress: String {
        [street.trimmed, cityStateZip].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The text to type for a field, or "" when the profile doesn't have it.
    func value(for field: ProfileField, today: Date = .now) -> String {
        switch field {
        case .fullName: return fullName.trimmed
        case .firstName: return firstName
        case .lastName: return lastName
        case .email: return email.trimmed
        case .phone: return phone.trimmed
        case .address: return fullAddress
        case .street: return street.trimmed
        case .city: return city.trimmed
        case .state: return state.trimmed
        case .postalCode: return postalCode.trimmed
        case .country: return country.trimmed
        case .dateOfBirth: return dateOfBirth.trimmed
        case .company: return company.trimmed
        case .jobTitle: return jobTitle.trimmed
        case .date: return today.formatted(date: .numeric, time: .omitted)
        case .signature, .initials: return ""
        }
    }
}

/// Persists the profile in a file that iOS keeps encrypted while the phone
/// is locked, plus which saved signature and initials to use by default.
@MainActor @Observable
final class MeProfileStore {
    private(set) var profile: MeProfile
    var defaultSignatureID: UUID? = nil {
        didSet { defaults.set(defaultSignatureID?.uuidString, forKey: Key.signature) }
    }
    var defaultInitialsID: UUID? = nil {
        didSet { defaults.set(defaultInitialsID?.uuidString, forKey: Key.initials) }
    }

    private let fileURL: URL
    private let defaults: UserDefaults

    private enum Key {
        static let signature = "me.defaultSignatureID"
        static let initials = "me.defaultInitialsID"
    }

    init(directory: URL? = nil, defaults: UserDefaults = .standard) {
        let base = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Folio", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("me.json")
        self.defaults = defaults
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(MeProfile.self, from: data) {
            profile = saved
        } else {
            profile = MeProfile()
        }
        defaultSignatureID = defaults.string(forKey: Key.signature).flatMap(UUID.init(uuidString:))
        defaultInitialsID = defaults.string(forKey: Key.initials).flatMap(UUID.init(uuidString:))
    }

    func save(_ newProfile: MeProfile) {
        profile = newProfile
        guard let data = try? JSONEncoder().encode(newProfile) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clear() {
        profile = MeProfile()
        try? FileManager.default.removeItem(at: fileURL)
    }
}
