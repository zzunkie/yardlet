import Foundation

enum WindowsUnfinishedSaves {
    private static let oldest: TimeInterval = 2 * 24 * 60 * 60

    static func removeOld(in root: URL) {
        Task.detached(priority: .background) { remove(in: root, before: Date(timeIntervalSinceNow: -oldest)) }
    }

    @discardableResult
    static func remove(in root: URL, before date: Date) -> Int {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        func contents(of folder: URL) -> [(url: URL, values: URLResourceValues)] {
            let found = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
            return (found ?? []).compactMap { url in (try? url.resourceValues(forKeys: keys)).map { (url, $0) } }
        }
        let top = contents(of: root)
        let folders = top.filter { $0.values.isDirectory == true && $0.values.isSymbolicLink != true }.map(\.url)
        var removed = 0
        for (url, values) in top + folders.flatMap(contents) where isUnfinishedSave(url.lastPathComponent) {
            guard values.isRegularFile == true, let written = values.contentModificationDate, written < date,
                  (try? FileManager.default.removeItem(at: url)) != nil else { continue }
            removed += 1
        }
        return removed
    }

    static func isUnfinishedSave(_ name: String) -> Bool {
        name.wholeMatch(of: /\.dat\.nosync[0-9A-F]{1,8}\.[A-Za-z0-9]{6}/) != nil
    }
}
