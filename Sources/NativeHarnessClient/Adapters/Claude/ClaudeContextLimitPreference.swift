import Foundation

enum ClaudeContextLimitPreference {
    static let key = "YardletClaudeContextLimit"

    static func tokens(in defaults: UserDefaults = .yardlet) -> UInt64? {
        ClaudeLaunchOption.contextLimitTokens(defaults.string(forKey: key))
    }
}
