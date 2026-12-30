import SwiftUI

private struct BotCenterKey: EnvironmentKey {
    static let defaultValue: BotCenter? = nil
}

extension EnvironmentValues {
    var botCenter: BotCenter? {
        get { self[BotCenterKey.self] }
        set { self[BotCenterKey.self] = newValue }
    }
}
