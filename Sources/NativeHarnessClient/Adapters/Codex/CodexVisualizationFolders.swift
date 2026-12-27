import Foundation
import YardletRemote

struct CodexVisualizationFolders: Sendable {
    let codexHome: URL
    let listURL: URL

    init(codexHome: URL, listURL: URL) {
        self.codexHome = codexHome.standardizedFileURL
        self.listURL = listURL
    }

    init(paths: CodexEnvironmentPaths, scope: SessionEnvironmentScope) {
        self.init(codexHome: scope == .native ? paths.nativeHomeURL : paths.runtimeHomeURL,
                  listURL: paths.harnessRootURL.appending(path: "visualization-folders.txt"))
    }

    private static let lock = NSLock()

    func folder(threadID: String) -> URL? {
        guard let date = Self.date(threadID: threadID) else { return nil }
        return codexHome.appending(path: "visualizations", directoryHint: .isDirectory)
            .appending(path: date, directoryHint: .isDirectory)
            .appending(path: threadID, directoryHint: .isDirectory)
    }

    static func date(threadID: String) -> String? {
        let hex = threadID.replacingOccurrences(of: "-", with: "").lowercased()
        guard hex.count == 32, hex.allSatisfy(\.isHexDigit), hex[hex.index(hex.startIndex, offsetBy: 12)] == "7",
              let milliseconds = UInt64(hex.prefix(12), radix: 16) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day],
                                            from: Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return String(format: "%04d/%02d/%02d", year, month, day)
    }

    func prepare(threadID: String) -> (folder: URL, made: [URL])? {
        guard let folder = folder(threadID: threadID) else { return nil }
        let manager = FileManager.default
        var missing: [URL] = []
        var place = folder
        while !manager.fileExists(atPath: place.nativePath), place.path(percentEncoded: false) != codexHome.path(percentEncoded: false) {
            missing.insert(place, at: 0)
            place = place.deletingLastPathComponent()
        }
        guard manager.fileExists(atPath: codexHome.nativePath), !isLinked(folder) else { return nil }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        if missing.contains(folder) { list(add: folder) }
        return (folder, missing)
    }

    func finish(made: [URL]) {
        let manager = FileManager.default
        for folder in made.reversed() {
            guard (try? manager.contentsOfDirectory(atPath: folder.nativePath))?.isEmpty == true else { break }
            try? manager.removeItem(at: folder)
        }
        if let thread = made.last, !manager.fileExists(atPath: thread.nativePath) { list(remove: thread) }
    }

    func remove(threadID: String) {
        guard let folder = folder(threadID: threadID), listed(folder) else { return }
        if !isLinked(folder) { try? FileManager.default.removeItem(at: folder) }
        list(remove: folder)
    }

    private func isLinked(_ folder: URL) -> Bool {
        var place = folder
        let home = codexHome.path(percentEncoded: false)
        while place.path(percentEncoded: false).count > home.count {
            if (try? place.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return true }
            place = place.deletingLastPathComponent()
        }
        return false
    }

    private func listed(_ folder: URL) -> Bool {
        Self.lock.withLock { readList().contains(folder.nativePath) }
    }

    private func list(add folder: URL) {
        Self.lock.withLock {
            var paths = readList()
            guard !paths.contains(folder.nativePath) else { return }
            paths.append(folder.nativePath)
            writeList(paths)
        }
    }

    private func list(remove folder: URL) {
        Self.lock.withLock {
            let paths = readList()
            guard paths.contains(folder.nativePath) else { return }
            writeList(paths.filter { $0 != folder.nativePath })
        }
    }

    private func readList() -> [String] {
        guard let text = try? String(contentsOf: listURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    private func writeList(_ paths: [String]) {
        let manager = FileManager.default
        if paths.isEmpty {
            try? manager.removeItem(at: listURL)
            return
        }
        try? manager.createDirectory(at: listURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? KeptFile.replace(listURL, with: Data((paths.joined(separator: "\n") + "\n").utf8))
    }
}
