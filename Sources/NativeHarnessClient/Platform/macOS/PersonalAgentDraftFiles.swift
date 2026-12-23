import Foundation

extension PersonalAgentDrafts {
    static let live = PersonalAgentDrafts(directory: FileManager.default.homeDirectoryForCurrentUser
        .appending(path: YardletProduct.storageDirectoryName).appending(path: "personal-agent-drafts"))
}

extension PersonalAgentCacheFiles {
    static let live = PersonalAgentCacheFiles(directory: FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Caches/Yardlet/personal-agents", directoryHint: .isDirectory))
}
