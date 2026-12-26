import Foundation

extension UserDefaults {
    /// Settings of its own for one test.
    static func fresh() -> UserDefaults { UserDefaults(suiteName: "test.\(UUID().uuidString)")! }
}
