import Foundation

@MainActor
final class BrowserAddressHistory {
    struct Page: Codable, Equatable, Sendable {
        var url: String
        var title: String
        var visitCount: Int
        var typedCount: Int
        var lastVisit: Date
        var visits: [Visit]
    }

    struct Visit: Codable, Equatable, Sendable {
        var date: Date
        var typed: Bool
    }

    struct Search: Codable, Equatable, Sendable {
        var terms: String
        var count: Int
        var lastVisit: Date
    }

    private struct Saved: Codable {
        var pages: [Page] = []
        var searches: [Search] = []
        var imports: [String: Date]?
    }

    nonisolated static let maxVisitsToScore = 10
    nonisolated static let keptDays = 90
    nonisolated static let maxPages = 5000

    private let file: URL?
    private let now: () -> Date
    private(set) var pages: [String: Page] = [:]
    private(set) var searches: [String: Search] = [:]
    private var imports: [String: Date] = [:]
    private var pageIcons: [String: Data] = [:]
    private var siteIcons: [String: Data] = [:]
    static let maxIcons = 1000
    private var saveTask: Task<Void, Never>?
    private var isChanged = false
    private var isUnread = false

    init(file: URL?, now: @escaping () -> Date = Date.init) {
        self.file = file
        self.now = now
        takeSaved()
    }

    private func takeSaved() {
        guard let file else { return }
        StateFileWriter.shared.flush()
        let read = Result { try StateFile.readOrSetAside(file) { try JSONDecoder().decode(Saved.self, from: $0) } }
        guard case let .success(found) = read else {
            isUnread = true
            return
        }
        isUnread = false
        guard let saved = found else { return }
        let oldest = now().addingTimeInterval(-Double(Self.keptDays) * 86_400)
        for page in saved.pages where page.lastVisit >= oldest {
            guard var known = pages[page.url] else {
                pages[page.url] = page
                continue
            }
            known.visitCount += page.visitCount
            known.typedCount += page.typedCount
            known.lastVisit = max(known.lastVisit, page.lastVisit)
            known.visits = Array((known.visits + page.visits).sorted { $0.date > $1.date }.prefix(Self.maxVisitsToScore))
            if known.title.isEmpty { known.title = page.title }
            pages[page.url] = known
        }
        for search in saved.searches where search.lastVisit >= oldest {
            let key = search.terms.lowercased()
            guard var known = searches[key] else {
                searches[key] = search
                continue
            }
            known.count += search.count
            known.lastVisit = max(known.lastVisit, search.lastVisit)
            searches[key] = known
        }
        imports.merge(saved.imports ?? [:]) { max($0, $1) }
    }

    func noteVisit(_ address: String, typed: Bool) {
        guard let url = Self.keptAddress(address) else { return }
        let date = now()
        if let terms = BrowserURLPolicy.searchTerms(in: url) {
            let key = terms.lowercased()
            var search = searches[key] ?? Search(terms: terms, count: 0, lastVisit: date)
            search.count += 1
            search.lastVisit = date
            searches[key] = search
        } else {
            var page = pages[url] ?? Page(url: url, title: "", visitCount: 0, typedCount: 0, lastVisit: date, visits: [])
            page.visitCount += 1
            if typed { page.typedCount += 1 }
            page.lastVisit = date
            page.visits.insert(Visit(date: date, typed: typed), at: 0)
            page.visits = Array(page.visits.prefix(Self.maxVisitsToScore))
            pages[url] = page
        }
        scheduleSave()
    }

    func noteTitle(_ title: String, of address: String) {
        guard let url = Self.keptAddress(address), var page = pages[url], page.title != title else { return }
        page.title = title
        pages[url] = page
        scheduleSave()
    }

    nonisolated static func keptAddress(_ address: String) -> String? {
        guard var components = URLComponents(string: address),
              let scheme = components.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return nil }
        components.user = nil
        components.password = nil
        return components.string
    }

    func noteIcon(_ png: Data, of address: String) {
        guard let page = Self.keptAddress(address) else { return }
        if pageIcons.count >= Self.maxIcons, pageIcons[page] == nil { pageIcons.removeAll() }
        pageIcons[page] = png
        if !png.isEmpty, let site = Self.site(of: address) { siteIcons[site] = png }
    }

    func icon(of address: String) -> Data? {
        if let page = Self.keptAddress(address), let png = pageIcons[page] { return png.isEmpty ? nil : png }
        return Self.site(of: address).flatMap { siteIcons[$0] }
    }

    func topSites(limit: Int) -> [Page] {
        let date = now()
        var sites: [String: (page: Page, best: Double, score: Double)] = [:]
        for page in pages.values {
            guard let site = Self.site(of: page.url) else { continue }
            let frequency = BrowserAddressRanking.frequency(of: page, now: date)
            guard frequency > 0 else { continue }
            if let known = sites[site] {
                let better = frequency != known.best ? frequency > known.best : page.lastVisit > known.page.lastVisit
                sites[site] = better ? (page, frequency, known.score + frequency) : (known.page, known.best, known.score + frequency)
            } else {
                sites[site] = (page, frequency, frequency)
            }
        }
        return sites.values.sorted { $0.score != $1.score ? $0.score > $1.score : $0.page.url < $1.page.url }
            .prefix(limit).map(\.page)
    }

    nonisolated static func site(of address: String) -> String? {
        guard let components = URLComponents(string: address),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = components.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return components.port.map { "\(host):\($0)" } ?? host
    }

    func remove(page address: String) {
        guard pages.removeValue(forKey: address) != nil else { return }
        scheduleSave()
    }

    func remove(site address: String) {
        guard let site = Self.site(of: address) else { return }
        let count = pages.count
        pages = pages.filter { Self.site(of: $0.key) != site }
        if pages.count != count { scheduleSave() }
    }

    func remove(search terms: String) {
        guard searches.removeValue(forKey: terms.lowercased()) != nil else { return }
        scheduleSave()
    }

    struct Imported: Sendable {
        var pages: [Page] = []
        var searches: [Search] = []
        var newest: Date?
    }

    struct Importer: Sendable {
        let after: Date
        private var pages: [String: Page] = [:]
        private var order: [String] = []
        private var searches: [String: Search] = [:]
        private var newest: Date?

        init(now: Date, since: Date?) {
            after = max(now.addingTimeInterval(-Double(BrowserAddressHistory.keptDays) * 86_400), since ?? .distantPast)
        }

        mutating func add(_ address: String, title: String, date: Date, typed: Bool) {
            guard date > after, let url = BrowserAddressHistory.keptAddress(address) else { return }
            newest = max(newest ?? date, date)
            if let terms = BrowserURLPolicy.searchTerms(in: url) {
                let key = terms.lowercased()
                var search = searches[key] ?? Search(terms: terms, count: 0, lastVisit: date)
                search.count += 1
                search.lastVisit = max(search.lastVisit, date)
                searches[key] = search
                return
            }
            if var page = pages[url] {
                page.visitCount += 1
                if typed { page.typedCount += 1 }
                if page.title.isEmpty { page.title = title }
                if date > page.lastVisit { page.lastVisit = date }
                if page.visits.count < BrowserAddressHistory.maxVisitsToScore { page.visits.append(Visit(date: date, typed: typed)) }
                pages[url] = page
            } else if pages.count < BrowserAddressHistory.maxPages {
                pages[url] = Page(url: url, title: title, visitCount: 1, typedCount: typed ? 1 : 0, lastVisit: date,
                                  visits: [Visit(date: date, typed: typed)])
                order.append(url)
            }
        }

        var result: Imported {
            Imported(pages: order.compactMap { pages[$0] }.map { page in
                var page = page
                page.visits.sort { $0.date > $1.date }
                return page
            }, searches: Array(searches.values), newest: newest)
        }
    }

    func importedUntil(_ source: String) -> Date? { imports[source] }

    func merge(_ imported: Imported, from source: String) {
        for other in imported.pages {
            guard var page = pages[other.url] else {
                pages[other.url] = other
                continue
            }
            page.visitCount += other.visitCount
            page.typedCount += other.typedCount
            if page.title.isEmpty { page.title = other.title }
            page.lastVisit = max(page.lastVisit, other.lastVisit)
            page.visits = Array((page.visits + other.visits).sorted { $0.date > $1.date }.prefix(Self.maxVisitsToScore))
            pages[other.url] = page
        }
        for other in imported.searches {
            let key = other.terms.lowercased()
            guard var search = searches[key] else {
                searches[key] = other
                continue
            }
            search.count += other.count
            search.lastVisit = max(search.lastVisit, other.lastVisit)
            searches[key] = search
        }
        if let newest = imported.newest { imports[source] = max(imports[source] ?? newest, newest) }
        scheduleSave()
    }

    private func scheduleSave() {
        guard file != nil else { return }
        isChanged = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func saveBeforeQuitting() {
        guard isChanged else { return }
        saveTask?.cancel()
        save(waiting: true)
    }

    func save(waiting: Bool = false) {
        guard let file else { return }
        if isUnread, !StateFile.isHeld(file) { takeSaved() }
        guard !isUnread else { return }
        isChanged = false
        let oldest = now().addingTimeInterval(-Double(Self.keptDays) * 86_400)
        if pages.values.contains(where: { $0.lastVisit < oldest }) { pages = pages.filter { $0.value.lastVisit >= oldest } }
        if pages.count > Self.maxPages {
            let kept = pages.values.sorted { $0.lastVisit > $1.lastVisit }.prefix(Self.maxPages)
            pages = Dictionary(uniqueKeysWithValues: kept.map { ($0.url, $0) })
        }
        if searches.values.contains(where: { $0.lastVisit < oldest }) {
            searches = searches.filter { $0.value.lastVisit >= oldest }
        }
        let pages = pages, searches = searches, imports = imports
        StateFileWriter.shared.write(file) {
            let saved = Saved(pages: pages.values.sorted { $0.lastVisit > $1.lastVisit },
                              searches: searches.values.sorted { $0.lastVisit > $1.lastVisit },
                              imports: imports.isEmpty ? nil : imports)
            try StateFile.write(JSONEncoder().encode(saved), to: file)
        }
        if waiting { StateFileWriter.shared.flush() }
    }
}
