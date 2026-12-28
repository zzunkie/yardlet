import Foundation

enum NewDesign {
    static let key = "YardletNewDesign"

    nonisolated(unsafe) static var isOn = isRequested(in: .yardlet)

    static func isRequested(in defaults: UserDefaults) -> Bool {
#if os(macOS)
        defaults.bool(forKey: key)
#else
        false
#endif
    }
}
