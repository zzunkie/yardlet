import Foundation
import UWP
import WinUI

@MainActor
final class ScheduleDayChoices {
    let view: FrameworkElement
    private var chosen: Set<ScheduleWeekday>
    private var buttons: [(day: ScheduleWeekday, button: ToggleButton)] = []
    private let changed: @MainActor (Set<ScheduleWeekday>) -> Void

    init(_ days: Set<ScheduleWeekday>, calendar: Calendar, changed: @escaping @MainActor (Set<ScheduleWeekday>) -> Void) {
        chosen = days
        self.changed = changed
        let row = WrappingRow(spacing: 4)
        view = row.view
        for day in ScheduleWeekday.ordered(ScheduleWeekday.everyDay, calendar: calendar) {
            buttons.append((day, button(day, calendar: calendar)))
        }
        let sets = [("Weekdays", ScheduleWeekday.weekdays), ("Every day", ScheduleWeekday.everyDay)].map { title, set in
            let link = SettingsGroup.link(L10n.string(title)) { [weak self] in self?.choose(set) }
            link.margin = Thickness(left: 6, top: 0, right: 0, bottom: 0)
            link.verticalAlignment = .center
            return link
        }
        show()
        row.fill(buttons.map(\.button) + sets)
    }

    private func button(_ day: ScheduleWeekday, calendar: Calendar) -> ToggleButton {
        let button = ToggleButton()
        ConversationStyle.paint(button, prefix: "ToggleButton", fill: WindowsTheme.subtleFill, over: WindowsTheme.hoverFill,
                                pressed: WindowsTheme.selectedFill, foreground: WindowsTheme.text)
        let on = WindowsTheme.primaryActionFill
        ConversationStyle.paint(button, prefix: "ToggleButton", state: "Checked", fill: on, over: on, pressed: on,
                                foreground: WindowsTheme.primaryActionForeground)
        button.background = WindowsTheme.subtleFill.brush
        button.foreground = WindowsTheme.text.brush
        button.width = 30
        button.height = 26
        button.minWidth = 0
        button.minHeight = 0
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.cornerRadius = ConversationStyle.corners(6)
        button.fontSize = 12
        button.content = calendar.veryShortWeekdaySymbols[day.rawValue - 1]
        let name = calendar.weekdaySymbols[day.rawValue - 1]
        try? AutomationProperties.setName(button, name)
        try? ToolTipService.setToolTip(button, name)
        button.click.addHandler { [weak self] sender, _ in
            guard let self, let button = sender as? ToggleButton else { return }
            if button.isChecked == true { self.chosen.insert(day) } else { self.chosen.remove(day) }
            self.show()
            self.changed(self.chosen)
        }
        return button
    }

    private func choose(_ set: Set<ScheduleWeekday>) {
        chosen = set
        show()
        changed(set)
    }

    private func show() {
        for (day, button) in buttons {
            let isOn = chosen.contains(day)
            button.isChecked = isOn
            button.fontWeight = UWP.FontWeight(weight: isOn ? 600 : 400)
        }
    }
}
