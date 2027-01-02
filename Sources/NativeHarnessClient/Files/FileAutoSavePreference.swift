import Foundation

enum FileAutoSavePreference {
    static let key = "YardletFilesAutoSave"

    static func isEnabled(in defaults: UserDefaults = .yardlet) -> Bool {
        guard defaults.object(forKey: key) != nil else { return true }
        return defaults.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .yardlet) {
        defaults.set(enabled, forKey: key)
    }
}
