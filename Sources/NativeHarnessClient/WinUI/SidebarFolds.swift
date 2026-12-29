import Foundation
import Observation

@MainActor
@Observable
final class SidebarFolds {
    private static let hostsKey = "Yardlet.sidebar.collapsedHosts"
    private static let hostProjectsKey = "Yardlet.sidebar.collapsedHostProjects"

    let projects: SidebarDisclosureStore
    private(set) var hosts: [String: Bool]
    @ObservationIgnored private var hostProjects: [String: SidebarDisclosureStore] = [:]
    @ObservationIgnored private var savedHostProjects: [String: [String]]
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .yardlet) {
        self.defaults = defaults
        projects = SidebarDisclosureStore(defaults: defaults)
        hosts = defaults?.dictionary(forKey: Self.hostsKey) as? [String: Bool] ?? [:]
        savedHostProjects = defaults?.dictionary(forKey: Self.hostProjectsKey) as? [String: [String]] ?? [:]
    }

    func setHost(_ key: String, isCollapsed: Bool) {
        guard hosts[key] != isCollapsed else { return }
        hosts[key] = isCollapsed
        defaults?.set(hosts, forKey: Self.hostsKey)
    }

    func keepHosts(_ keys: Set<String>) {
        saveHostProjects(savedHostProjects.filter { keys.contains(DesktopHostID.remote($0.key).disclosureKey) })
        let kept = hosts.filter { keys.contains($0.key) }
        guard kept.count != hosts.count else { return }
        hosts = kept
        defaults?.set(kept, forKey: Self.hostsKey)
    }

    func projects(of hostID: String) -> SidebarDisclosureStore {
        if let store = hostProjects[hostID] { return store }
        let store = SidebarDisclosureStore(collapsed: savedHostProjects[hostID] ?? []) { [weak self] collapsed in
            guard let self else { return }
            var saved = self.savedHostProjects
            saved[hostID] = collapsed.isEmpty ? nil : collapsed
            self.saveHostProjects(saved)
        }
        hostProjects[hostID] = store
        return store
    }

    private func saveHostProjects(_ saved: [String: [String]]) {
        guard saved != savedHostProjects else { return }
        savedHostProjects = saved
        defaults?.set(saved, forKey: Self.hostProjectsKey)
    }

    func keepProjects(of hostIDs: Set<String>) {
        hostProjects = hostProjects.filter { hostIDs.contains($0.key) }
    }

    func forgetSearch() {
        for store in [projects] + hostProjects.values { store.forgetSearch() }
    }
}
