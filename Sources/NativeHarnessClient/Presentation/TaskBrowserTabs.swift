import Foundation
import Observation

struct BrowserTabPage: Codable, Equatable, Sendable {
    var key: UUID
    var address: String
    var title: String
}

struct BrowserVisitedPage: Codable, Equatable, Sendable {
    var address: String
    var title: String
    var visited: Date
    var closed: Date?
}

enum BrowserPageSuggestionPreference {
    static let key = "YardletBrowserPageSuggestions"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

enum BrowserTabAudio: Equatable, Sendable {
    case playing, muted
}

@MainActor @Observable
final class TaskBrowserTabs {
    struct Tab: Equatable {
        var address = ""
        var title = ""
        var favicon: Data?
        var isLoading = false
        var wait: BrowserPersonWait?
        var site: String?
        var isAgentUsing = false
        var isDiscarded = false
        var audio: BrowserTabAudio?
        var isMuted = false
    }

    private(set) var tabs: [UUID: Tab]
    private(set) var visited: [BrowserVisitedPage]
    @ObservationIgnored private var counted: [UUID: String] = [:]
    @ObservationIgnored private let keepsVisited: () -> Bool
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var previews: [UUID: BrowserPreviewModel] = [:]
    @ObservationIgnored var onChange: (() -> Void)?

    static let keptPages = 20

    init(pages: [BrowserTabPage] = [], visited: [BrowserVisitedPage] = [],
         keepsVisited: @escaping () -> Bool = { BrowserPageSuggestionPreference.isOn() }, now: @escaping () -> Date = Date.init) {
        tabs = Dictionary(pages.map { ($0.key, Tab(address: $0.address, title: $0.title)) }) { first, _ in first }
        counted = Dictionary(pages.map { ($0.key, $0.address) }) { first, _ in first }
        self.keepsVisited = keepsVisited
        self.now = now
        self.visited = keepsVisited() ? Array(visited.prefix(Self.keptPages)) : []
    }

    func tab(_ key: UUID) -> Tab? { tabs[key] }

    func update(_ key: UUID, address: String?, title: String, favicon: Data?, isLoading: Bool, isDiscarded: Bool = false) {
        var tab = tabs[key] ?? Tab()
        if let address, !address.isEmpty, address != "about:blank" { tab.address = address }
        tab.title = title
        tab.favicon = favicon
        tab.isLoading = isLoading
        tab.isDiscarded = isDiscarded
        let noted = noteVisit(of: key, address: tab.address, title: tab.title)
        guard tab != tabs[key] else {
            if noted { onChange?() }
            return
        }
        let saved = tabs[key].map { ($0.address, $0.title) }
        tabs[key] = tab
        if noted || saved.map({ $0 != (tab.address, tab.title) }) ?? true { onChange?() }
    }

    private func noteVisit(of key: UUID, address: String, title: String) -> Bool {
        guard keepsVisited(), let page = BrowserAddressHistory.keptAddress(address) else { return false }
        let title = title == address || title == page ? "" : title
        if counted[key] != address {
            counted[key] = address
            visited.removeAll { BrowserURLPolicy.sameAddress($0.address, page) }
            visited.insert(BrowserVisitedPage(address: page, title: title, visited: now()), at: 0)
            if visited.count > Self.keptPages { visited.removeLast(visited.count - Self.keptPages) }
            return true
        }
        guard let index = visited.firstIndex(where: { $0.address == page }), visited[index].title != title else { return false }
        visited[index].title = title
        return true
    }

    func suggestedPages(limit: Int) -> [BrowserVisitedPage] {
        guard keepsVisited() else { return [] }
        let open = tabs.values.map(\.address)
        let offered = visited.filter { page in !open.contains { BrowserURLPolicy.sameAddress($0, page.address) } }
        let closed = offered.filter { $0.closed != nil }.sorted { ($0.closed ?? .distantPast) > ($1.closed ?? .distantPast) }
        let seen = offered.filter { $0.closed == nil }.sorted { $0.visited > $1.visited }
        return Array((closed + seen).prefix(limit))
    }

    func removeVisited(_ address: String) {
        let count = visited.count
        visited.removeAll { $0.address == address }
        if visited.count != count { onChange?() }
    }

    func mark(_ key: UUID, wait: BrowserPersonWait?, site: String?, isAgentUsing: Bool, audio: BrowserTabAudio? = nil,
              isMuted: Bool = false) {
        guard var tab = tabs[key] else { return }
        tab.audio = audio
        tab.isMuted = isMuted
        tab.wait = wait
        tab.site = wait == nil ? nil : site
        tab.isAgentUsing = isAgentUsing
        guard tab != tabs[key] else { return }
        tabs[key] = tab
    }

    func setAddress(_ address: String, for key: UUID) {
        guard tabs[key]?.address != address else { return }
        tabs[key, default: Tab()].address = address
        onChange?()
    }

    func remove(_ keys: some Sequence<UUID>) {
        var changed = false
        for key in keys {
            if let tab = tabs.removeValue(forKey: key) {
                changed = true
                noteClosed(tab)
            }
            counted.removeValue(forKey: key)
            previews.removeValue(forKey: key)?.terminateForApplicationShutdown()
        }
        if changed { onChange?() }
    }

    private func noteClosed(_ tab: Tab) {
        guard keepsVisited(), let page = BrowserAddressHistory.keptAddress(tab.address) else { return }
        let date = now()
        var closed = visited.first { $0.address == page }
            ?? BrowserVisitedPage(address: page, title: tab.title == tab.address ? "" : tab.title, visited: date)
        closed.closed = date
        visited.removeAll { $0.address == page }
        visited.insert(closed, at: 0)
        if visited.count > Self.keptPages { visited.removeLast(visited.count - Self.keptPages) }
    }

    func preferences(order: [UUID], latest: UUID?) -> BrowserPreviewPreferences? {
        let pages = order.compactMap { key -> BrowserTabPage? in
            let address = tabs[key]?.address ?? ""
            guard !address.isEmpty else { return nil }
            return BrowserTabPage(key: key, address: address, title: tabs[key]?.title ?? "")
        }
        let visited = keepsVisited() && !visited.isEmpty ? visited : nil
        guard !pages.isEmpty || visited != nil else { return nil }
        let latestAddress = latest.flatMap { tabs[$0]?.address } ?? ""
        return BrowserPreviewPreferences(
            address: latestAddress.isEmpty ? pages.last?.address ?? "" : latestAddress,
            tabs: pages.count > 1 ? pages.map(\.address) : nil,
            selectedTab: pages.count > 1 ? pages.firstIndex { $0.key == latest } ?? 0 : nil,
            pages: pages.isEmpty ? nil : pages,
            visited: visited)
    }

    func preview(for key: UUID) -> BrowserPreviewModel {
        if let preview = previews[key] { return preview }
        let preview = BrowserPreviewModel(preferences: .init(address: tabs[key]?.address ?? ""))
        preview.onChange = { [weak self, weak preview] in
            guard let self, let preview else { return }
            self.update(key, address: preview.address, title: preview.title, favicon: nil, isLoading: preview.isLoading)
        }
        previews[key] = preview
        return preview
    }

    func terminateForApplicationShutdown() {
        for preview in previews.values { preview.terminateForApplicationShutdown() }
    }
}

extension BrowserPreviewPreferences {
    var legacyPages: (pages: [BrowserTabPage], fronted: Int) {
        let addresses = tabs.flatMap { $0.isEmpty ? nil : $0 } ?? [address]
        let pages = addresses.map { BrowserTabPage(key: UUID(), address: $0, title: "") }
        return (pages, min(max(0, selectedTab ?? 0), max(0, pages.count - 1)))
    }
}
