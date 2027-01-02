import Foundation

struct HarnessSwitchPermit: Sendable {
    enum Grant: Equatable, Sendable {
        case none
        case basic
        case elevated

        func check(elevates: Bool) throws {
            switch self {
            case .none: throw HarnessSwitchError.deviceRemoved
            case .basic where elevates: throw HarnessSwitchError.needsFullAccess
            case .basic, .elevated: return
            }
        }
    }

    let read: @Sendable () async -> Grant
}
