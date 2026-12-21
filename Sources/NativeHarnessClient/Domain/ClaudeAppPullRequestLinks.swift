import Foundation

final class ClaudeAppPullRequestLinks: @unchecked Sendable {
    private struct Cached {
        let modified: Date?
        let size: Int?
        let session: ClaudeDesktopSessionCatalog.Session?
    }

    private let root: URL
    private let interval: TimeInterval
    private let lock = NSLock()
    private var files: [URL: Cached] = [:]
    private var links: [String: [TaskPullRequestLink]] = [:]
    private var readAt: Date?

    init(root: URL, interval: TimeInterval = 5) {
        self.root = root
        self.interval = interval
    }

    func links(for providerSessionID: String, now: Date = Date()) -> [TaskPullRequestLink] {
        lock.withLock {
            if readAt.map({ abs(now.timeIntervalSince($0)) >= interval }) ?? true {
                readAt = now
                read()
            }
            return links[providerSessionID.lowercased()] ?? []
        }
    }

    private func read() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        var kept: [URL: Cached] = [:]
        for file in ClaudeDesktopSessionCatalog.sessionFiles(in: root) {
            let values = try? URL(filePath: file.path(percentEncoded: false)).resourceValues(forKeys: keys)
            let modified = values?.contentModificationDate
            let size = values?.fileSize
            if let known = files[file], known.modified == modified, known.size == size {
                kept[file] = known
            } else {
                let session = (try? Data(contentsOf: file)).flatMap(ClaudeDesktopSessionCatalog.session(from:))
                kept[file] = Cached(modified: modified, size: size, session: session)
            }
        }
        files = kept
        let sessions = kept.values.compactMap(\.session).filter { !$0.pullRequests.isEmpty }
            .sorted { ($0.lastActivityAt ?? .distantPast) > ($1.lastActivityAt ?? .distantPast) }
        links = Dictionary(sessions.map { ($0.cliSessionID, $0.pullRequests) }) { first, _ in first }
    }
}
