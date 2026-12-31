import Foundation

enum WindowsLeftTemporaryItems {
    static let age: TimeInterval = 3 * 24 * 3600
    static let folderPrefixes = ["Yardlet-ClaudeUsage-", "Yardlet-CLICheck-", "Yardlet-TaskTitle-", "yardlet-shell-",
                                 "nhc-empty-", "yardlet-antigravity-index-", "yardlet-opencode-usage-",
                                 "Yardlet browser import "]
    static let fileNames: [(prefix: String, endings: [String])] = [
        ("nhc-diff-", [".txt", ".err", ".in"]), ("nhc-worktree-", [".out", ".err"]),
        ("nhc-paths-", [".txt"]), ("nhc-index-", ["", ".lock"])
    ]
    private static let mostFiles = 4

    @discardableResult
    static func remove(in temporary: URL, startedAt: Date, now: Date = Date()) -> [String] {
        let limit = min(now - age, startedAt)
        return ((try? FileManager.default.contentsOfDirectory(atPath: temporary.nativePath)) ?? []).filter { name in
            if isFolderName(name) {
                WindowsOldTemporary.removeFolder(temporary.appending(path: name, directoryHint: .isDirectory),
                                                 holding: mostFiles, untouchedSince: limit)
            } else if isFileName(name) {
                WindowsOldTemporary.removeFile(temporary.appending(path: name, directoryHint: .notDirectory),
                                               untouchedSince: limit)
            } else {
                false
            }
        }
    }

    private static func isFolderName(_ name: String) -> Bool {
        folderPrefixes.contains { name.hasPrefix($0) && UUID(uuidString: String(name.dropFirst($0.count))) != nil }
    }

    private static func isFileName(_ name: String) -> Bool {
        fileNames.contains { prefix, endings in
            let own = name.dropFirst(prefix.count)
            return name.hasPrefix(prefix) && UUID(uuidString: String(own.prefix(36))) != nil
                && endings.contains(String(own.dropFirst(36)))
        }
    }
}
