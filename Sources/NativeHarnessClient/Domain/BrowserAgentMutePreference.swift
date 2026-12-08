import Foundation

enum BrowserAgentMutePreference {
    static let key = "YardletBrowserMuteAgentTabs"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}
