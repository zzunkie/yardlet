import Foundation

struct BotInstructionFile: Equatable, Sendable {
    var path: String
    var label: String
}

enum BotInstructionFiles {
    static func read(harnessID: String, configHome: URL? = nil, reported: [String]? = nil,
                     home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     fileManager: FileManager = .default) -> [BotInstructionFile] {
        if let reported {
            return reported.map { BotInstructionFile(path: $0, label: label(for: $0, home: home)) }
        }
        guard let global = HarnessCatalog.descriptor(for: HarnessKind(rawValue: harnessID))?.globalInstructions else {
            return []
        }
        let folder = configHome ?? home.appending(path: global.configFolder, directoryHint: .isDirectory)
        guard let path = InstructionSourceProjection.firstExisting(in: folder, fileNames: global.files,
                                                                   fileManager: fileManager) else { return [] }
        return [BotInstructionFile(path: path, label: label(for: path, home: home))]
    }

    static func line(_ files: [BotInstructionFile]) -> String? {
        files.isEmpty ? nil : files.map(\.label).joined(separator: " · ")
    }

    static func label(for path: String, home: URL) -> String {
        let homePath = home.standardizedFileURL.path(percentEncoded: false)
        let prefix = homePath.hasSuffix("/") ? homePath : homePath + "/"
        return path.hasPrefix(prefix) ? "~/" + path.dropFirst(prefix.count) : path
    }
}
