import Foundation

enum ReportingPreference {
    // Keep the 1.2.9 key so an explicit opt-out survives an upgrade.
    private static let key = "com.irspeedy.client.mac.diagnosticsConsent"

    static func enabled(_ choice: Bool? = nil, in defaults: UserDefaults = .standard) -> Bool {
        if let choice { defaults.set(choice, forKey: key) }
        guard let stored = defaults.object(forKey: key) else { return true }
        return (stored as? Bool) == true
    }
}
