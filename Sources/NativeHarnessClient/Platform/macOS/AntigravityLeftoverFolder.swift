import Foundation

enum AntigravityLeftoverFolder {
    static let name = "antigravity"

    static func url(cachesDirectory: URL) -> URL {
        cachesDirectory
            .appending(path: YardletProduct.bundleIdentifier, directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .isDirectory)
    }

    @discardableResult
    static func removeIfPresent(cachesDirectory: URL?, fileManager: FileManager = .default) -> Bool {
        guard let cachesDirectory else { return false }
        let folder = url(cachesDirectory: cachesDirectory)
        guard fileManager.fileExists(atPath: folder.path(percentEncoded: false)) else { return false }
        return (try? fileManager.removeItem(at: folder)) != nil
    }
}
