import YardletRemote

struct RemoteLeftPages {
    static let maxPages = 12
    static let maxPageBytes = 1024 * 1024
    static let maxBytes = 4 * 1024 * 1024

    private var pages: [(page: RemoteHostCache.Page, bytes: Int)] = []

    var taskIDs: [String] { pages.map(\.page.taskID) }
    var bytes: Int { pages.reduce(0) { $0 + $1.bytes } }

    mutating func keep(_ page: RemoteHostCache.Page) {
        pages.removeAll { $0.page.taskID == page.taskID }
        let bytes = page.items.reduce(0) { $0 + RemoteConversationWindow.estimatedBytes($1) }
        guard !page.items.isEmpty, bytes <= Self.maxPageBytes else { return }
        pages.append((page, bytes))
        while pages.count > Self.maxPages || self.bytes > Self.maxBytes { pages.removeFirst() }
    }

    mutating func take(_ taskID: String) -> RemoteHostCache.Page? {
        pages.firstIndex { $0.page.taskID == taskID }.map { pages.remove(at: $0).page }
    }

    mutating func retain(_ taskIDs: Set<String>) {
        pages.removeAll { !taskIDs.contains($0.page.taskID) }
    }
}
