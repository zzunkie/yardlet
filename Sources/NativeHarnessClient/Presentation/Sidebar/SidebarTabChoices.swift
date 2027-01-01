import Foundation
import Observation

struct SidebarTabItem: Equatable, Sendable {
    let tab: SidebarTab
    var isSelected = false
    var isMarked = false
}

struct SidebarTabChoices: Equatable, Sendable {
    let items: [SidebarTabItem]

    init(shown: [SidebarTab], current: SidebarTab, marked: Set<SidebarTab> = []) {
        let selected = shown.contains(current) ? current : .tasks
        items = shown.map { SidebarTabItem(tab: $0, isSelected: $0 == selected, isMarked: $0 != selected && marked.contains($0)) }
    }

    var isShown: Bool { SidebarTabVisibility.showsStrip(items.map(\.tab)) }

    func tab(from tab: SidebarTab, by step: Int) -> SidebarTab? {
        guard let index = items.firstIndex(where: { $0.tab == tab }), items.indices.contains(index + step) else { return nil }
        return items[index + step].tab
    }

    static func marked(hasUnseenMail: Bool, current: SidebarTab, tasksNeedAnswer: @autoclosure () -> Bool) -> Set<SidebarTab> {
        var marked: Set<SidebarTab> = hasUnseenMail ? [.mail] : []
        if current != .tasks, tasksNeedAnswer() { marked.insert(.tasks) }
        return marked
    }
}

@MainActor @Observable
final class SidebarTabsShown {
    private(set) var tabs: [SidebarTab]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(in defaults: UserDefaults = .yardlet) {
        self.defaults = defaults
        tabs = SidebarTabVisibility.shown(in: defaults)
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.read() }
        }
    }

    func set(_ tab: SidebarTab, isShown: Bool) {
        SidebarTabVisibility.set(tab, isShown: isShown, in: defaults)
        read()
    }

    func end() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func read() {
        let next = SidebarTabVisibility.shown(in: defaults)
        if next != tabs { tabs = next }
    }
}
