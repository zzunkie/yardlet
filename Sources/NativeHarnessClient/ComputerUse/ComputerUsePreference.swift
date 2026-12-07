import Foundation

enum ComputerUsePreference {
    static let key = "YardletComputerUse"

#if os(macOS)
    static let isOffered = true
#else
    static let isOffered = false
#endif

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        isOffered && (defaults.object(forKey: key) as? Bool ?? false)
    }
}
