import Foundation
import Observation

@MainActor
@Observable
final class MCPRegistryDirectory {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var browsed: [MCPRegistryEntry] = []
    private(set) var browsePhase: Phase = .idle
    private(set) var hasMore = false
    private(set) var searched: (query: String, entries: [MCPRegistryEntry])?
    private(set) var searchPhase: Phase = .idle

    @ObservationIgnored private let client: MCPRegistryClient?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var loading: Task<Void, Never>?
    static let maximumAge: TimeInterval = 6 * 60 * 60
    static let maximumBrowsed = 2_000

    init(client: MCPRegistryClient?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client
        self.now = now
    }

    func show(_ entries: [MCPRegistryEntry], search: (query: String, entries: [MCPRegistryEntry])? = nil) {
        browsed = entries
        browsePhase = .loaded
        searched = search
        searchPhase = search == nil ? .idle : .loaded
        loadedAt = now()
    }

    func loadIfNeeded() async {
        if let loadedAt, now().timeIntervalSince(loadedAt) < Self.maximumAge, browsePhase == .loaded { return }
        if client != nil, browsePhase == .loaded || browsePhase == .idle || browsePhase.isFailure {
            browsed = []
            cursor = nil
            hasMore = false
            await loadPage()
        }
    }

    func loadMore() async {
        guard hasMore, loading == nil else { return }
        await loadPage()
    }

    private func loadPage() async {
        if let loading { return await loading.value }
        guard let client else { return }
        let task = Task { [cursor] in
            browsePhase = .loading
            do {
                let page = try await client.browse(cursor: cursor)
                browsed = MCPRegistryEntry.merged([browsed, page.entries])
                self.cursor = page.nextCursor
                hasMore = page.nextCursor != nil && browsed.count < Self.maximumBrowsed
                loadedAt = now()
                browsePhase = .loaded
            } catch {
                browsePhase = .failed(error.localizedDescription)
            }
        }
        loading = task
        await task.value
        loading = nil
    }

    func search(_ query: String) async {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            searched = nil
            searchPhase = .idle
            return
        }
        guard searched?.query != words else {
            searchPhase = .loaded
            return
        }
        guard let client else { return }
        searchPhase = .loading
        do {
            let lists = try await client.search(words)
            guard !Task.isCancelled else { return }
            searched = (words, MCPRegistryEntry.merged(lists))
            searchPhase = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            searched = nil
            searchPhase = .failed(error.localizedDescription)
        }
    }

    func entries(query: String, excludingAddresses excluded: Set<String>) -> [MCPRegistryEntry] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            return MCPRegistryEntry.ranked(MCPRegistryEntry.merged([browsed], excludingAddresses: excluded)
                .filter(\.showsWithoutSearch))
        }
        let found = searched?.query == words ? searched?.entries ?? [] : []
        return MCPRegistryEntry.ranked(MCPRegistryEntry.merged([found, browsed.filter { $0.matches(words) }],
                                                                excludingAddresses: excluded))
    }
}

private extension MCPRegistryDirectory.Phase {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
