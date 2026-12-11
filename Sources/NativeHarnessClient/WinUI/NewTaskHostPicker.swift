import Foundation
import UWP
import WinUI

@MainActor
final class NewTaskHostPicker {
    let view = ScrollViewer()
    var onPick: (DesktopHostID) -> Void = { _ in }
    private let row = StackPanel()
    private var drawn: [MultiHostSidebarProjection.HostChoice] = []
    private var chosen: DesktopHostID?

    init() {
        row.orientation = .horizontal
        row.spacing = 6
        row.horizontalAlignment = .center
        row.padding = Thickness(left: 24, top: 14, right: 24, bottom: 0)
        view.horizontalScrollBarVisibility = .hidden
        view.horizontalScrollMode = .enabled
        view.verticalScrollBarVisibility = .disabled
        view.verticalScrollMode = .disabled
        view.horizontalAlignment = .center
        view.content = row
        try? AutomationProperties.setName(row, L10n.string("Start on"))
    }

    func show(_ hosts: [MultiHostSidebarProjection.HostChoice], chosen: DesktopHostID) {
        guard hosts != drawn || chosen != self.chosen else { return }
        drawn = hosts
        self.chosen = chosen
        row.children.clear()
        let label = SidebarStyle.label(L10n.string("Start on"), size: SidebarStyle.labelFontSize,
                                       color: WindowsTheme.tertiaryText)
        label.margin = Thickness(left: 0, top: 0, right: 4, bottom: 0)
        row.children.append(label)
        for host in hosts { row.children.append(button(host, isChosen: host.host == chosen)) }
    }

    private func button(_ host: MultiHostSidebarProjection.HostChoice, isChosen: Bool) -> Button {
        let button = Button()
        SidebarStyle.stylePlain(button)
        button.horizontalAlignment = .center
        button.height = 28
        button.padding = Thickness(left: 10, top: 0, right: 12, bottom: 0)
        button.cornerRadius = CornerRadius(topLeft: 14, topRight: 14, bottomRight: 14, bottomLeft: 14)
        button.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        button.borderBrush = (isChosen ? WindowsTheme.strongSeparator : WindowsTheme.separator).brush
        if isChosen { button.background = WindowsTheme.selectedFill.brush }
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = 6
        let mark = SidebarStyle.glyph(SidebarHostStyle.glyph(host.host, os: host.os), size: 12,
                                      color: WindowsTheme.secondaryText)
        mark.verticalAlignment = .center
        line.children.append(mark)
        let title = host.host == .local ? L10n.string("This PC") : host.name
        let name = SidebarStyle.label(title, size: SidebarStyle.titleFontSize, color: WindowsTheme.text,
                                      semibold: isChosen)
        name.maxWidth = 160
        line.children.append(name)
        var spoken = title
        if let reason = host.unavailable {
            let words = SidebarHostStyle.unavailable(reason)
            line.children.append(SidebarStyle.label("· " + words, size: SidebarStyle.labelFontSize,
                                                    color: WindowsTheme.tertiaryText))
            spoken = L10n.format("%@, %@", title, words)
            button.isEnabled = false
        }
        button.content = line
        try? AutomationProperties.setName(button, spoken)
        let id = host.host
        button.click.addHandler { [weak self] _, _ in self?.onPick(id) }
        return button
    }
}
