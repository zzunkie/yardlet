import Foundation
import UWP
import WinUI

@MainActor
struct SettingRowSource {
    var value: @MainActor (YardletSetting) -> String?
    var set: @MainActor (YardletSetting, String) async -> String?
    var isEditable: @MainActor (YardletSetting) -> Bool = { _ in true }
    var isReached: @MainActor () -> Bool = { true }

    static func app(_ context: @escaping @MainActor () -> YardletSettingsContext) -> Self {
        Self(value: { $0.value(in: context()) }, set: { await $0.set($1, in: context()) })
    }
}

@MainActor
final class CatalogSettingRows {
    let view: Border
    private let group: SettingsGroup
    private let settings: [YardletSetting]
    private let source: SettingRowSource
    private let log: QAEventLog
    private var toggles: [String: ToggleSwitch] = [:]
    private var choices: [String: (holder: ContentControl, shown: String)] = [:]
    private var details: [String: TextBlock] = [:]
    private var hints: [String: String] = [:]
    private var notes: [String: String] = [:]
    private var refusals: [String: String] = [:]
    private var wasReached = true
    private var changing: [String: [String]] = [:]
    private var lines: [Border] = []
    private(set) var places: [String: FrameworkElement] = [:]
    var onSet: @MainActor (YardletSetting, String) -> Void = { _, _ in }

    convenience init(_ settings: [YardletSetting], log: QAEventLog, group: SettingsGroup = SettingsGroup(),
                     context: @escaping @MainActor () -> YardletSettingsContext) {
        self.init(settings, log: log, group: group, source: .app(context))
    }

    init(_ settings: [YardletSetting], log: QAEventLog, group: SettingsGroup = SettingsGroup(), source: SettingRowSource) {
        self.settings = settings
        self.source = source
        self.log = log
        self.group = group
        view = group.view
        let explained = settings.filter { Self.isExplained($0, in: settings) }
        for setting in settings where !explained.contains(where: { $0.id == setting.id }) {
            let below = explained.filter { $0.shownWhileOn == setting.id }
            let line = group.append(row(for: setting, below: below))
            lines.append(line)
            places[setting.id] = line
        }
        if SettingsStyle.look.isDesign {
            keepRoomForNotes()
            TextScale.shared.follow(self) { [weak self] in self?.keepRoomForNotes() }
        }
        refresh()
    }

    private func keepRoomForNotes() { SettingsGroup.keepRoomForNote(in: lines) }

    func append(_ content: UIElement) -> Border { group.append(content, padding: 0) }

    private static func isExplained(_ setting: YardletSetting, in settings: [YardletSetting]) -> Bool {
        guard !setting.isSwitch, let parent = setting.shownWhileOn, settings.contains(where: { $0.id == parent }) else { return false }
        return setting.choices.allSatisfy { $0.detail != nil }
    }

    func refresh() {
        let isReached = source.isReached()
        if isReached, !wasReached, !refusals.isEmpty {
            refusals = [:]
            for setting in settings { describe(setting) }
        }
        wasReached = isReached
        for setting in settings where changing[setting.id] == nil {
            let shown = source.value(setting)
            if setting.shownWhileOn != nil { places[setting.id]?.visibility = shown == nil ? .collapsed : .visible }
            guard let value = shown else { continue }
            if let toggle = toggles[setting.id] {
                let isOn = value == YardletSetting.on
                if toggle.isOn != isOn { toggle.isOn = isOn }
            } else if let choice = choices[setting.id], choice.shown != value {
                choices[setting.id]?.shown = value
                let index = setting.choices.firstIndex { $0.value == value }
                if !SettingsGroup.choose(index, in: choice.holder.content as? UIElement) {
                    choice.holder.content = control(for: setting, selected: value)
                    hints[setting.id] = nil
                }
            }
            showHint(of: setting)
            let isEditable = source.isEditable(setting)
            for case let control? in [toggles[setting.id], choices[setting.id]?.holder] as [Control?] {
                if control.isEnabled != isEditable { control.isEnabled = isEditable }
            }
        }
    }

    func note(_ words: String?, for setting: YardletSetting) {
        guard notes[setting.id] != words else { return }
        notes[setting.id] = words
        describe(setting)
    }

    private func showHint(of setting: YardletSetting) {
        let hint = setting.hint(keys: .current()) ?? ""
        guard hint != hints[setting.id] ?? "" else { return }
        hints[setting.id] = hint
        for case let control? in [toggles[setting.id], choices[setting.id]?.holder] as [Control?] {
            try? ToolTipService.setToolTip(control, hint.isEmpty ? nil : hint)
        }
        SettingsGroup.explain(hint, named: setting.title, in: choices[setting.id]?.holder.content as? UIElement)
        for case let element? in [toggles[setting.id], details[setting.id]] as [FrameworkElement?] {
            try? AutomationProperties.setHelpText(element, hint)
        }
    }

    private func describe(_ setting: YardletSetting) {
        guard let detail = details[setting.id] else {
            let above = settings.first { $0.id == setting.shownWhileOn }
            if let above, details[above.id] != nil { describe(above) }
            return
        }
        let below = settings.filter { details[$0.id] == nil && $0.shownWhileOn == setting.id }
        let lines = ([setting.detail, setting.note, notes[setting.id], refusals[setting.id]] + below.map { refusals[$0.id] })
            .compactMap(\.self).filter { !$0.isEmpty }
        WholeWords.show(lines.joined(separator: "\n"), in: detail)
        detail.visibility = lines.isEmpty ? .collapsed : .visible
    }

    private func row(for setting: YardletSetting, below: [YardletSetting]) -> UIElement {
        let control: FrameworkElement
        if setting.isSwitch {
            let toggle = SettingsGroup.toggle(named: setting.controlLabel ?? setting.title)
            toggles[setting.id] = toggle
            toggle.isOn = source.value(setting) == YardletSetting.on
            toggle.toggled.addHandler { [weak self] sender, _ in
                guard let toggle = sender as? ToggleSwitch else { return }
                self?.set(setting, to: toggle.isOn ? YardletSetting.on : YardletSetting.off)
            }
            control = toggle
        } else {
            control = holder(for: setting)
        }
        let (row, detail) = SettingsGroup.row(title: setting.title, control: control)
        details[setting.id] = detail
        describe(setting)
        guard !below.isEmpty else { return row }
        let content = StackPanel()
        content.spacing = 6
        content.children.append(row)
        for setting in below {
            let list = holder(for: setting)
            list.horizontalContentAlignment = .stretch
            places[setting.id] = list
            content.children.append(list)
        }
        return content
    }

    private func holder(for setting: YardletSetting) -> ContentControl {
        let holder = ContentControl()
        holder.isTabStop = false
        choices[setting.id] = (holder, "")
        return holder
    }

    private func control(for setting: YardletSetting, selected: String) -> FrameworkElement {
        let pick: @MainActor (String) -> Void = { [weak self] value in
            self?.choices[setting.id]?.shown = value
            self?.set(setting, to: value)
        }
        guard !Self.isExplained(setting, in: settings) else {
            return ChoiceRadios.make(named: setting.title, options: setting.choices, selected: selected, pick: pick)
        }
        return SettingsGroup.choice(named: setting.title, options: setting.choices.map { ($0.value, $0.title) },
                                    selected: selected, pick: pick)
    }

    private func set(_ setting: YardletSetting, to value: String) {
        guard (changing[setting.id]?.last ?? source.value(setting)) != value else { return }
        changing[setting.id, default: []].append(value)
        Task {
            let refusal = await source.set(setting, value)
            changing[setting.id]?.removeFirst()
            if changing[setting.id]?.isEmpty == true { changing[setting.id] = nil }
            log.write("settings: \(setting.id) \(refusal == nil ? value : "refused")")
            refusals[setting.id] = refusal
            if refusal == nil { onSet(setting, value) }
            describe(setting)
            refresh()
        }
    }
}
