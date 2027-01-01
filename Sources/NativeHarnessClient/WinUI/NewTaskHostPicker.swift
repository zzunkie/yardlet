import Foundation
import UWP
import WinUI

struct NewTaskHostChoice {
    private(set) var host = DesktopHostID.local

    mutating func choose(_ host: DesktopHostID) { self.host = host }

    mutating func forget(_ hostID: String) {
        if host == .remote(hostID) { host = .local }
    }

    func otherComputer(isPaired: (String) -> Bool) -> String? {
        guard case let .remote(hostID) = host, isPaired(hostID) else { return nil }
        return hostID
    }
}

@MainActor
final class NewTaskHostPlace {
    let view = Border()

    init() { view.horizontalAlignment = .center }
}

@MainActor
final class NewTaskHostPicker {
    let view = Button()
    var onPick: (DesktopHostID) -> Void = { _ in }
    private let mark = ComposerParts.glyph("", size: 12)
    private let words = ComposerParts.label("", weight: 400)
    private var place: NewTaskHostPlace?
    private var drawn: [MultiHostSidebarProjection.HostChoice] = []
    private var chosen: DesktopHostID?

    init() {
        ComposerParts.styleFlat(view)
        SidebarStyle.least(24, of: view)
        view.padding = Thickness(left: 6, top: 0, right: 6, bottom: 0)
        view.margin = Thickness(left: 0, top: 5, right: 0, bottom: 0)
        view.visibility = .collapsed
        let row = Grid()
        row.columnSpacing = 4
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let chevron = ComposerParts.glyph(ComposerParts.Glyph.chevronDown, size: 9)
        for (column, part) in ([mark, words, chevron] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(part, Int32(column))
            row.children.append(part)
        }
        view.content = row
        try? AutomationProperties.setName(view, L10n.string("Computer"))
    }

    func move(to next: NewTaskHostPlace?) {
        guard next !== place else { return }
        place?.view.child = nil
        next?.view.child = view
        place = next
    }

    func show(_ hosts: [MultiHostSidebarProjection.HostChoice], chosen: DesktopHostID) {
        view.visibility = hosts.count > 1 ? .visible : .collapsed
        guard hosts != drawn || chosen != self.chosen else { return }
        drawn = hosts
        self.chosen = chosen
        let host = hosts.first { $0.host == chosen }
        let name = host.map(Self.name) ?? L10n.string("This PC")
        mark.glyph = SidebarHostStyle.glyph(chosen, os: host?.os ?? .unknown)
        words.text = L10n.format("On %@", name)
        try? AutomationProperties.setItemStatus(view, name)
        try? ToolTipService.setToolTip(view, words.text)
        let menu = DesignMenus.menu(of: .home)
        for host in hosts { menu.items.append(item(host, isChosen: host.host == chosen)) }
        view.flyout = menu
    }

    func hide() {
        view.visibility = .collapsed
    }

    private static func name(_ host: MultiHostSidebarProjection.HostChoice) -> String {
        host.host == .local ? L10n.string("This PC") : host.name
    }

    private func item(_ host: MultiHostSidebarProjection.HostChoice, isChosen: Bool) -> RadioMenuFlyoutItem {
        let item = RadioMenuFlyoutItem(), name = Self.name(host), id = host.host
        item.text = host.unavailable.map { L10n.format("%@, %@", name, SidebarHostStyle.unavailable($0)) } ?? name
        item.groupName = "computer"
        item.isChecked = isChosen
        item.isEnabled = host.unavailable == nil
        item.click.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.onPick(id) }
        }
        return item
    }
}
