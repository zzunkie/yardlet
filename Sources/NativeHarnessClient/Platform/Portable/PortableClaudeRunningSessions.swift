import Foundation

extension ClaudeConversationCatalog {
    static func runningSessionIDs(configDirectory: URL, excludingProcessesOf owner: Int32 = 0) -> Set<String> { [] }
    @discardableResult
    static func endYardletLeftovers(holding sessionID: String, configDirectory: URL) -> [Int32] { [] }
}
