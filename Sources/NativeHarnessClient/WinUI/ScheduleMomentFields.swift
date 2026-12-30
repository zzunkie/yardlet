import Foundation
import UWP
import WinUI

@MainActor
final class ScheduleChoiceField {
    let view: Button
    private let name: String
    private let title: TextBlock?
    private let options: @MainActor () -> (titles: [String], chosen: Int?)
    private let pick: @MainActor (Int) -> Void
    private let menu = MenuFlyout()

    init(_ name: String, options: @escaping @MainActor () -> (titles: [String], chosen: Int?),
         pick: @escaping @MainActor (Int) -> Void) {
        self.name = name
        self.options = options
        self.pick = pick
        (view, title) = SettingsGroup.choiceControl(named: name, title: "")
        menu.opening.addHandler { [weak self] _, _ in self?.fill() }
        view.flyout = menu
    }

    func show(_ words: String) {
        title?.text = words
        try? AutomationProperties.setName(view, "\(name), \(words)")
    }

    private func fill() {
        menu.items.clear()
        let options = options()
        for (index, title) in options.titles.enumerated() {
            let item = RadioMenuFlyoutItem()
            item.text = title
            item.groupName = name
            item.isChecked = index == options.chosen
            item.click.addHandler { [weak self] _, _ in self?.pick(index) }
            menu.items.append(item)
        }
    }
}

@MainActor
final class ScheduleTimeField {
    let view = StackPanel()
    private(set) var isComplete = true
    private var time: ScheduleTime
    private let clock: ScheduleClock
    private let changed: @MainActor (ScheduleTime) -> Void
    private let minute = TextBox()
    private lazy var hour = ScheduleChoiceField(L10n.string("Hour"), options: { [weak self] in
        guard let self else { return ([], nil) }
        return (self.clock.hours, self.clock.hourIndex(of: self.time))
    }, pick: { [weak self] index in
        guard let self else { return }
        self.set(hour: self.clock.hour(index, period: self.clock.periodIndex(of: self.time)))
    })
    private lazy var period = ScheduleChoiceField(L10n.string("AM or PM"), options: { [weak self] in
        guard let self else { return ([], nil) }
        return (self.clock.periods, self.clock.periodIndex(of: self.time))
    }, pick: { [weak self] index in
        guard let self else { return }
        self.set(hour: self.clock.hour(self.clock.hourIndex(of: self.time), period: index))
    })

    init(_ time: ScheduleTime, calendar: Calendar, changed: @escaping @MainActor (ScheduleTime) -> Void) {
        self.time = time
        self.changed = changed
        clock = ScheduleClock(calendar: calendar)
        makeMinute()
        let colon = SettingsGroup.text(":")
        colon.verticalAlignment = .center
        var parts: [FrameworkElement] = [hour.view, colon, minute]
        if !clock.periods.isEmpty { parts.insert(period.view, at: clock.startsWithPeriod ? 0 : parts.count) }
        view.orientation = .horizontal
        view.spacing = 4
        for part in parts { view.children.append(part) }
        showHour()
    }

    func read() {
        guard let typed = ScheduleClock.minute(from: minute.text) else {
            guard isComplete else { return }
            isComplete = false
            return changed(time)
        }
        guard !isComplete || typed != time.minute else { return }
        isComplete = true
        time.minute = typed
        changed(time)
    }

    private func makeMinute() {
        minute.text = String(format: "%02d", time.minute)
        minute.maxLength = 2
        minute.textWrapping = .wrap
        minute.textAlignment = .center
        minute.fontSize = 13
        minute.minWidth = 0
        minute.width = TextScale.shared.value.width(40, holding: 13)
        minute.minHeight = ComposerParts.controlHeight
        minute.padding = Thickness(left: 4, top: 3, right: 4, bottom: 3)
        minute.verticalAlignment = .center
        try? AutomationProperties.setName(minute, L10n.string("Minute"))
        minute.textChanged.addHandler { [weak self] _, _ in self?.read() }
        minute.gotFocus.addHandler { [weak self] _, _ in try? self?.minute.selectAll() }
        minute.lostFocus.addHandler { [weak self] _, _ in self?.finish() }
    }

    private func finish() {
        read()
        let whole = String(format: "%02d", time.minute)
        if isComplete, minute.text != whole { minute.text = whole }
    }

    private func set(hour: Int) {
        time.hour = hour
        showHour()
        changed(time)
    }

    private func showHour() {
        hour.show(clock.hours[clock.hourIndex(of: time)])
        if !clock.periods.isEmpty { period.show(clock.periods[clock.periodIndex(of: time)]) }
    }
}

@MainActor
final class ScheduleDateField {
    let view = StackPanel()
    private let calendar: Calendar
    private let now: @MainActor () -> Date
    private let moment: @MainActor () -> Date
    private let pick: @MainActor (Date) -> Void
    private var parts: [(part: ScheduleDatePart, field: ScheduleChoiceField)] = []

    init(calendar: Calendar, now: @escaping @MainActor () -> Date, moment: @escaping @MainActor () -> Date,
         pick: @escaping @MainActor (Date) -> Void) {
        self.calendar = calendar
        self.now = now
        self.moment = moment
        self.pick = pick
        view.orientation = .horizontal
        view.spacing = 4
        for part in ScheduleDatePart.ordered(calendar: calendar) {
            let field = ScheduleChoiceField(part.name, options: { [weak self] in self?.options(part) ?? ([], nil) },
                                            pick: { [weak self] in self?.choose($0, part) })
            parts.append((part, field))
            view.children.append(field.view)
        }
        show()
    }

    private func choices(_ part: ScheduleDatePart) -> [Date] { part.choices(for: moment(), now: now(), calendar: calendar) }

    private func options(_ part: ScheduleDatePart) -> (titles: [String], chosen: Int?) {
        let choices = choices(part), current = part.value(of: moment(), calendar: calendar)
        return (choices.map { part.title(of: $0, calendar: calendar) },
                choices.firstIndex { part.value(of: $0, calendar: calendar) == current })
    }

    private func choose(_ index: Int, _ part: ScheduleDatePart) {
        let choices = choices(part)
        guard choices.indices.contains(index) else { return }
        pick(choices[index])
        show()
    }

    private func show() {
        for (part, field) in parts { field.show(part.title(of: moment(), calendar: calendar)) }
    }
}
