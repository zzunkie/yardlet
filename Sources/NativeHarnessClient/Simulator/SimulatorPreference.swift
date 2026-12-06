import Foundation

enum SimulatorPreference {
    static let key = "YardletSimulator"

#if os(macOS)
    static let isOffered = true
#else
    static let isOffered = false
#endif

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        isOffered && (defaults.object(forKey: key) as? Bool ?? true)
    }
}

enum SimulatorTabSymbol {
    static func name(for platform: SimulatorPlatform?) -> String {
        switch platform {
        case .android: "smartphone"
        case .iOS, nil: "iphone"
        }
    }
}
