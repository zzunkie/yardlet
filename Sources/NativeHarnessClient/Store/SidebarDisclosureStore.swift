import Foundation
import Observation

@MainActor
@Observable
final class SidebarDisclosureStore {
    static let collapsedProjectsKey = "Yardlet.sidebar.collapsedProjects"

    private(set) var collapsedKeys: Set<String>
    private(set) var revealedPages: [String: Int] = [:]

    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .yardlet) {
        self.defaults = defaults
        collapsedKeys = Set(defaults?.stringArray(forKey: Self.collapsedProjectsKey) ?? [])
    }

    var disclosure: SidebarDisclosure {
        SidebarDisclosure(
            collapsedKeys: collapsedKeys,
            revealedPages: revealedPages,
            rowLimit: SidebarDisclosure.codexRowLimit
        )
    }

    func isCollapsed(_ key: String) -> Bool {
        collapsedKeys.contains(key)
    }

    func toggle(_ key: String) {
        if isCollapsed(key) { expand(key) } else { collapse(key) }
    }

    func collapse(_ key: String) {
        revealedPages[key] = nil
        guard collapsedKeys.insert(key).inserted else { return }
        persist()
    }

    func expand(_ key: String) {
        guard collapsedKeys.remove(key) != nil else { return }
        persist()
    }

    func showMore(_ key: String) {
        revealedPages[key, default: 0] += 1
    }

    func forgetSearch() {
        let kept = revealedPages.filter { !$0.key.hasPrefix(SidebarDisclosure.searchKey("")) }
        if kept.count != revealedPages.count { revealedPages = kept }
    }

    private func persist() {
        defaults?.set(collapsedKeys.sorted(), forKey: Self.collapsedProjectsKey)
    }
}
