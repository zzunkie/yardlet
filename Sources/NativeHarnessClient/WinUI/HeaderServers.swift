import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class HeaderServers {
    enum Extent: Equatable {
        case all, first, none

        static func fitting(_ width: Double) -> Extent {
            if width >= 420 { return .all }
            return width >= 320 ? .first : .none
        }

        static func fitting(_ width: Double, servers: Int, otherPullRequests others: Int, textFactor: Double = 1) -> Extent {
            let width = width / max(1, textFactor)
            guard others > 0 else { return fitting(width) }
            let badges = Double(min(others, HeaderOtherPullRequests.badgeLimit)) * badgeWidth
            let menu = others > HeaderOtherPullRequests.badgeLimit ? menuWidth : 0
            if width >= (servers > 0 ? 570 : 370) + badges + menu { return .all }
            return width >= (servers > 0 ? 400 : 300) + menuWidth ? .first : .none
        }

        static let badgeWidth: Double = 72
        private static let menuWidth: Double = 88
    }

    let view = StackPanel()
    var onCount: @MainActor () -> Void = {}
    var fallback: WinUI.Control?
    private let link = Button()
    private let globe = ComposerParts.glyph("\u{E774}", size: 11)
    private let address = ConversationStyle.steady(ComposerParts.label("", size: 12, weight: 400))
    private let others = DropDownButton()
    private let othersCount = ComposerParts.label("", size: 12, weight: 400)
    private let read: @MainActor (UUID) -> [TaskServerPort]
    private let open: @MainActor (TaskServerPort) -> Void
    private var task: UUID?
    private var reads = 0
    private var servers: [TaskServerPort] = []
    private var extent = Extent.none

    init(read: @escaping @MainActor (UUID) -> [TaskServerPort], open: @escaping @MainActor (TaskServerPort) -> Void) {
        self.read = read
        self.open = open
        view.orientation = .horizontal
        view.spacing = 2
        view.verticalAlignment = .center
        view.visibility = .collapsed

        let words = StackPanel()
        words.orientation = .horizontal
        words.spacing = 4
        words.children.append(globe)
        words.children.append(address)
        link.content = words
        SidebarStyle.stylePlain(link)
        others.content = othersCount
        SidebarStyle.stylePlain(others)
        for button in [link, others] {
            button.padding = Thickness(left: 4, top: 3, right: 4, bottom: 3)
            button.cornerRadius = ConversationStyle.corners(6)
            button.verticalAlignment = .center
            view.children.append(button)
        }
        try? AutomationProperties.setName(others, L10n.string("This task's servers"))
        link.click.addHandler { [weak self] _, _ in
            guard let self, let first = self.servers.first else { return }
            self.open(first)
        }
        link.pointerEntered.addHandler { [weak self] _, _ in self?.color(WindowsTheme.text) }
        link.pointerExited.addHandler { [weak self] _, _ in self?.color(WindowsTheme.secondaryText) }
    }

    var interactive: [FrameworkElement] {
        guard view.visibility == .visible else { return [] }
        return others.visibility == .visible ? [link, others] : [link]
    }

    func show(_ next: UUID?) {
        guard next != task else { return }
        task = next
        follow()
    }

    var count: Int { servers.count }

    func fit(_ next: Extent) {
        guard next != extent else { return }
        extent = next
        place()
    }

    private func follow() {
        reads += 1
        let current = reads
        guard let task else {
            draw([])
            return
        }
        let found = withObservationTracking {
            ShownPreferences.shared.showsTaskServers ? read(task) : []
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.reads == current else { return }
                self.follow()
            }
        }
        draw(found)
    }

    private func draw(_ next: [TaskServerPort]) {
        guard next != servers else { return }
        let before = servers.count
        servers = next
        defer { if next.count != before { onCount() } }
        if let first = next.first {
            address.text = first.address
            try? AutomationProperties.setName(link, TaskServerWords.opening(first))
            let help = TaskServerWords.help(next)
            HoverHint.show(help, on: link)
            try? ToolTipService.setToolTip(others, help)
        }
        if let count = TaskServerWords.others(than: next) {
            othersCount.text = count
            let menu = MenuFlyout()
            for server in next {
                menu.items.append(ComposerParts.menuItem(TaskServerWords.line(server)) { [weak self] in self?.open(server) })
            }
            others.flyout = menu
        }
        place()
    }

    private func place() {
        KeptKeyboard.show(view, when: !servers.isEmpty && extent != .none, or: fallback)
        KeptKeyboard.show(others, when: servers.count > 1 && extent == .all, or: link)
    }

    private func color(_ color: ThemeColor) {
        globe.foreground = color.brush
        address.foreground = color.brush
    }
}
