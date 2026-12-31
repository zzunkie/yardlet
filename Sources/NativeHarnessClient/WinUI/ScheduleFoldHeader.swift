import Foundation
import UWP
import WinUI

@MainActor
enum ScheduleFoldHeader {
    static func title(_ section: ScheduleListSections.Section) -> String {
        section == .off ? L10n.string("Off scheduled tasks group") : L10n.string("Completed scheduled tasks group")
    }

    static func name(_ section: ScheduleListSections.Section, _ entries: [ScheduleListSections.Entry], isOpen: Bool) -> String {
        let stopped = stoppedCount(section, entries)
        let warning = stopped == 0 ? nil : stopped == 1 ? L10n.string("1 stopped schedule")
            : L10n.format("%lld stopped schedules", Int64(stopped))
        return [title(section), L10n.format("%lld scheduled tasks", Int64(entries.count)), warning,
                L10n.string(isOpen ? "Expanded" : "Collapsed")].compactMap { $0 }.joined(separator: ", ")
    }

    private static func stoppedCount(_ section: ScheduleListSections.Section, _ entries: [ScheduleListSections.Entry]) -> Int {
        section == .off ? entries.filter(\.schedule.hasStoppedItself).count : 0
    }

    static func make(_ section: ScheduleListSections.Section, _ entries: [ScheduleListSections.Entry], isOpen: Bool,
                     offersDeletion: Bool, deleteAll: @escaping @MainActor () -> Void,
                     toggle: @escaping @MainActor () -> Void) -> (view: FrameworkElement, button: Button, more: Button?) {
        let button = Button()
        SidebarStyle.stylePlain(button)
        SidebarStyle.least(SidebarStyle.secondaryLineHeight, of: button)
        button.padding = Thickness(left: 0, top: 0, right: SidebarStyle.rowTrailingPadding, bottom: 0)
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = 4
        let words = SidebarStyle.label(title(section))
        line.children.append(words)
        line.children.append(SidebarStyle.label("\(entries.count)", size: SidebarStyle.labelFontSize,
                                                color: WindowsTheme.tertiaryText))
        if stoppedCount(section, entries) > 0 {
            line.children.append(SidebarStyle.glyph(ComposerParts.Glyph.warning, size: 9, color: SidebarStyle.orange))
        }
        line.children.append(SidebarStyle.glyph(isOpen ? "\u{E70D}" : "\u{E76C}", size: 8, color: WindowsTheme.secondaryText))
        line.margin = Thickness(left: SidebarStyle.labelLeading - SidebarStyle.rowInset, top: 0, right: 0, bottom: 0)
        button.content = line
        try? AutomationProperties.setName(button, name(section, entries, isOpen: isOpen))
        button.click.addHandler { _, _ in toggle() }
        let row = Grid()
        row.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        row.background = SidebarStyle.clear
        row.children.append(button)
        row.pointerEntered.addHandler { _, _ in words.foreground = WindowsTheme.text.brush }
        row.pointerExited.addHandler { _, _ in words.foreground = WindowsTheme.secondaryText.brush }
        guard offersDeletion else { return (row, button, nil) }
        button.contextFlyout = menu(deleteAll)
        let more = moreButton(section, menu(deleteAll))
        row.children.append(more)
        row.pointerEntered.addHandler { _, _ in more.opacity = 1 }
        row.pointerExited.addHandler { _, _ in more.opacity = more.focusState == .keyboard ? 1 : 0 }
        return (row, button, more)
    }

    private static func menu(_ deleteAll: @escaping @MainActor () -> Void) -> MenuFlyout {
        let menu = MenuFlyout()
        menu.items.append(TaskActions.item(L10n.string("Delete All…"), action: deleteAll))
        return menu
    }

    private static func moreButton(_ section: ScheduleListSections.Section, _ menu: MenuFlyout) -> Button {
        let more = Button()
        SidebarStyle.stylePlain(more)
        more.horizontalAlignment = .right
        more.verticalAlignment = .center
        more.width = 24
        more.height = 24
        more.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        more.margin = Thickness(left: 0, top: 0, right: 3, bottom: 0)
        more.cornerRadius = ConversationStyle.corners(6)
        more.opacity = 0
        let dots = SidebarStyle.glyph("\u{E712}", size: 11, color: WindowsTheme.secondaryText)
        dots.horizontalAlignment = .center
        more.content = dots
        let name = L10n.format("%@ options", title(section))
        try? AutomationProperties.setName(more, name)
        try? ToolTipService.setToolTip(more, name)
        more.gotFocus.addHandler { sender, _ in
            guard let more = sender as? Button, more.focusState == .keyboard else { return }
            more.opacity = 1
        }
        more.lostFocus.addHandler { sender, _ in (sender as? Button)?.opacity = 0 }
        more.flyout = menu
        return more
    }
}
