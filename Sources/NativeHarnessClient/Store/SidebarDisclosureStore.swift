import Foundation
import Observation

@MainActor
@Observable
final class SidebarDisclosureStore {
    static let collapsedProjectsKey = "Yardlet.sidebar.collapsedProjects"

    private(set) var collapsedKeys: Set<String>
    private(set) var revealedPages: [String: Int] = [:]

    @ObservationIgnored private let save: @MainActor ([String]) -> Void

    convenience init(defaults: UserDefaults? = .yardlet) {
        self.init(collapsed: defaults?.stringArray(forKey: Self.collapsedProjectsKey) ?? []) {
            defaults?.set($0, forKey: Self.collapsedProjectsKey)
        }
    }

    init(collapsed: [String], save: @escaping @MainActor ([String]) -> Void) {
        self.save = save
        collapsedKeys = Set(collapsed)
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
        save(collapsedKeys.sorted())
    }
}
