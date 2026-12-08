import Foundation

extension UserDefaults {
    static func isolated() -> UserDefaults {
        let suiteName = "EnsembleCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
