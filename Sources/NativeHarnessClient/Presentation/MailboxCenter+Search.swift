import Foundation

extension MailboxCenter {
    func search(_ query: String, accountID: UUID? = nil) async -> (threads: [MailThreadSummary], failures: [UUID: MailFailure]) {
        await gather(accountID) { transport in try await transport.search(query, pageToken: nil) }
    }

    func find(_ query: MailSearchQuery) async -> (threads: [MailThreadSummary], failures: [UUID: MailFailure]) {
        guard !query.isEmpty else { return ([], [:]) }
        noteRecentSearch(query)
        let found = await gather(query.accountID) { transport in try await transport.find(query, pageToken: nil) }
        return (found.threads.filter(query.admits), found.failures)
    }

    private func gather(_ accountID: UUID?, _ ask: @escaping @Sendable (any MailAccountTransport) async throws -> MailPage) async
        -> (threads: [MailThreadSummary], failures: [UUID: MailFailure]) {
        let targets = transports.filter { accountID == nil || $0.key == accountID }
        var found: [MailThreadSummary] = [], failures: [UUID: MailFailure] = [:]
        await withTaskGroup(of: (UUID, Result<[MailThreadSummary], Error>).self) { group in
            for (id, transport) in targets {
                group.addTask {
                    do { return (id, .success(try await ask(transport).threads)) } catch { return (id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                switch result {
                case let .success(threads): found += threads
                case let .failure(error): failures[id] = Self.failure(error)
                }
            }
        }
        return (found.sorted { $0.date > $1.date }, failures)
    }

    func noteRecentSearch(_ query: MailSearchQuery) {
        let store = MailRecentSearches(defaults: defaults)
        recentSearches = store.noting(query, in: recentSearches)
    }

    func removeRecentSearch(_ query: MailSearchQuery) {
        let store = MailRecentSearches(defaults: defaults)
        recentSearches = store.saving(recentSearches.filter { $0 != query })
    }

    func clearRecentSearches() {
        recentSearches = MailRecentSearches(defaults: defaults).saving([])
    }

    func forgetRecentSearches(of accountID: UUID) {
        guard recentSearches.contains(where: { $0.accountID == accountID }) else { return }
        recentSearches = MailRecentSearches(defaults: defaults).saving(recentSearches.filter { $0.accountID != accountID })
    }
}

struct MailRecentSearches {
    static let limit = 5
    let defaults: UserDefaults?

    func load() -> [MailSearchQuery] {
        guard let data = defaults?.data(forKey: MailboxPreference.recentSearchesKey),
              let list = try? JSONDecoder().decode([MailSearchQuery].self, from: data) else { return [] }
        return Array(list.prefix(Self.limit))
    }

    func noting(_ query: MailSearchQuery, in list: [MailSearchQuery]) -> [MailSearchQuery] {
        saving([query] + list.filter { $0 != query })
    }

    @discardableResult
    func saving(_ list: [MailSearchQuery]) -> [MailSearchQuery] {
        let kept = Array(list.prefix(Self.limit))
        guard let defaults else { return kept }
        if kept.isEmpty {
            defaults.removeObject(forKey: MailboxPreference.recentSearchesKey)
        } else if let data = try? JSONEncoder().encode(kept) {
            defaults.set(data, forKey: MailboxPreference.recentSearchesKey)
        }
        return kept
    }
}
