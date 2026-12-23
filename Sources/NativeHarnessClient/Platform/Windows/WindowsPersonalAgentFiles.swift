import Foundation

extension PersonalAgentDrafts {
    static let live = PersonalAgentDrafts(directory: PersonalAgentWindowsFolders.drafts)
}

extension PersonalAgentCacheFiles {
    static let live = PersonalAgentCacheFiles(directory: PersonalAgentWindowsFolders.kept)
}

enum PersonalAgentWindowsFolders {
    static var drafts: URL { folder("personal-agent-drafts") }
    static var kept: URL { folder("personal-agents") }
    static var responses: URL { folder("personal-agent-responses") }

    private static func folder(_ name: String) -> URL {
        ((try? WindowsDataFolder.url()) ?? FileManager.default.temporaryDirectory
            .appending(path: "Yardlet", directoryHint: .isDirectory))
            .appending(path: name, directoryHint: .isDirectory)
    }
}
