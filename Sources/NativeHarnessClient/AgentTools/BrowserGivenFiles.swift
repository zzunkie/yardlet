import Foundation

@MainActor
struct BrowserGivenFiles {
    static let age: TimeInterval = 24 * 3600

    private struct Copy {
        let folder: URL
        let givenAt: Date
        let isClosed: () -> Bool
    }

    private var copies: [Copy] = []

    mutating func note(_ paths: [String], isClosed: @escaping () -> Bool, now: Date = Date()) {
        copies += paths.map { Copy(folder: URL(filePath: $0).deletingLastPathComponent(), givenAt: now, isClosed: isClosed) }
    }

    mutating func takeUnneeded(now: Date = Date()) -> [URL] {
        let unneeded = copies.filter { now.timeIntervalSince($0.givenAt) > Self.age && $0.isClosed() }.map(\.folder)
        copies.removeAll { unneeded.contains($0.folder) }
        return unneeded
    }
}
