import Foundation
import UWP
import WinUI

@MainActor
final class CatalogSettingRows {
    let view: Border
    private let settings: [YardletSetting]
    private let context: @MainActor () -> YardletSettingsContext
    private let log: QAEventLog
    private var toggles: [String: ToggleSwitch] = [:]
    private var choices: [String: (holder: Border, shown: String)] = [:]
    private var details: [String: TextBlock] = [:]
    private var notes: [String: String] = [:]
    private var refusals: [String: String] = [:]
    private(set) var places: [String: FrameworkElement] = [:]
    var onSet: @MainActor (YardletSetting, String) -> Void = { _, _ in }

    init(_ settings: [YardletSetting], log: QAEventLog, context: @escaping @MainActor () -> YardletSettingsContext) {
        self.settings = settings
        self.context = context
        self.log = log
        let group = SettingsGroup()
        view = group.view
        for setting in settings { places[setting.id] = group.append(row(for: setting)) }
        refresh()
    }

    func refresh() {
        let context = self.context()
        for setting in settings {
            let shown = setting.value(in: context)
            if setting.shownWhileOn != nil { places[setting.id]?.visibility = shown == nil ? .collapsed : .visible }
            guard let value = shown else { continue }
            if let toggle = toggles[setting.id] {
                let isOn = value == YardletSetting.on
                if toggle.isOn != isOn { toggle.isOn = isOn }
            } else if let choice = choices[setting.id], choice.shown != value {
                choices[setting.id]?.shown = value
                choice.holder.child = control(for: setting, selected: value)
            }
        }
    }

    func note(_ words: String?, for setting: YardletSetting) {
        guard notes[setting.id] != words else { return }
        notes[setting.id] = words
        describe(setting)
    }

    private func describe(_ setting: YardletSetting) {
        let lines = [setting.help, notes[setting.id] ?? "", refusals[setting.id] ?? ""].filter { !$0.isEmpty }
        details[setting.id]?.text = lines.joined(separator: "\n")
        details[setting.id]?.visibility = lines.isEmpty ? .collapsed : .visible
    }

    private func row(for setting: YardletSetting) -> UIElement {
        let control: FrameworkElement
        if setting.isSwitch {
            let toggle = SettingsGroup.toggle(named: setting.controlLabel ?? setting.title)
            toggles[setting.id] = toggle
            toggle.isOn = setting.value(in: context()) == YardletSetting.on
            toggle.toggled.addHandler { [weak self] sender, _ in
                guard let toggle = sender as? ToggleSwitch else { return }
                self?.set(setting, to: toggle.isOn ? YardletSetting.on : YardletSetting.off)
            }
            control = toggle
        } else {
            let holder = Border()
            choices[setting.id] = (holder, "")
            control = holder
        }
        let (row, detail) = SettingsGroup.row(title: setting.title, description: setting.help, control: control)
        details[setting.id] = detail
        return row
    }

    private func control(for setting: YardletSetting, selected: String) -> Button {
        SettingsGroup.choice(named: setting.title, options: setting.choices.map { ($0.value, $0.title) },
                             selected: selected) { [weak self] value in
            self?.choices[setting.id]?.shown = value
            self?.set(setting, to: value)
        }
    }

    private func set(_ setting: YardletSetting, to value: String) {
        guard setting.value(in: context()) != value else { return }
        Task {
            let refusal = await setting.set(value, in: context())
            log.write("settings: \(setting.id) \(refusal == nil ? value : "refused")")
            refusals[setting.id] = refusal
            if refusal == nil { onSet(setting, value) }
            describe(setting)
            refresh()
        }
    }
}
