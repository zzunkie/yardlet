import Foundation

enum MemorySaverPreference {
    static let key = "YardletMemorySaver"
    static let levelKey = "YardletMemorySaverLevel"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    static func level(in defaults: UserDefaults = .yardlet) -> BrowserMemorySaver.Level {
        defaults.string(forKey: levelKey).flatMap(BrowserMemorySaver.Level.init(rawValue:)) ?? .balanced
    }
}
