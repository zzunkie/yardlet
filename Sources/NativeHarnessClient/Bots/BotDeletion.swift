import Foundation

struct BotDeletionPreview: Equatable, Sendable {
    var botID: String
    var definitionFolder: URL
    var definitionFiles: [String]
    var state: BotStateCounts
    var workingFolder: URL?
    var workingFolderFiles: Int
    var workingFolderBytes: Int64
}

extension BotDefinitionStore {
    func deletionPreview(botID: String) throws -> BotDeletionPreview {
        let folder = try folder(for: botID)
        let base = folder.standardizedFileURL.path(percentEncoded: false)
        var files: [String] = []
        if let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in enumerator
            where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                files.append(String(url.standardizedFileURL.path(percentEncoded: false).dropFirst(base.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/\\")))
            }
        }
        let workingFolder = try state.workingFolder(botID: botID)
        let contents = BotWorkingFolders.contents(of: workingFolder)
        return BotDeletionPreview(botID: botID, definitionFolder: folder, definitionFiles: files.sorted(),
                                  state: try state.counts(for: botID), workingFolder: workingFolder,
                                  workingFolderFiles: contents.files, workingFolderBytes: contents.bytes)
    }

    func deleteBot(_ preview: BotDeletionPreview, includingSharedMemories: Bool = false) throws {
        let manager = FileManager.default
        if let workingFolder = preview.workingFolder, manager.fileExists(atPath: workingFolder.path(percentEncoded: false)) {
            try manager.removeItem(at: workingFolder)
        }
        if manager.fileExists(atPath: preview.definitionFolder.path(percentEncoded: false)) {
            try manager.removeItem(at: preview.definitionFolder)
        }
        try state.deleteBot(preview.botID, includingSharedMemories: includingSharedMemories)
    }
}
