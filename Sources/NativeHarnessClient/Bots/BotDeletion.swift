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
        try lock.withLock {
            let folder = try folder(for: botID)
            try BotFiles.checkFolder(folder, in: root)
            let workingFolder = try state.workingFolder(botID: botID)
            let working = BotFiles.entries(in: workingFolder)
            return BotDeletionPreview(botID: botID, definitionFolder: folder,
                                      definitionFiles: BotFiles.entries(in: folder).map(\.relativePath),
                                      state: try state.counts(for: botID), workingFolder: workingFolder,
                                      workingFolderFiles: working.count, workingFolderBytes: working.reduce(0) { $0 + $1.bytes })
        }
    }

    func deleteBot(_ preview: BotDeletionPreview, includingSharedMemories: Bool = false) throws {
        try lock.withLock {
            let manager = FileManager.default
            if let workingFolder = preview.workingFolder, BotFiles.exists(workingFolder) {
                try manager.removeItem(at: workingFolder)
            }
            if BotFiles.exists(preview.definitionFolder) {
                try manager.removeItem(at: preview.definitionFolder)
            }
            try state.deleteBot(preview.botID, includingSharedMemories: includingSharedMemories)
        }
    }
}
