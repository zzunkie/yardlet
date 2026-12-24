import Foundation
import UWP
import WinUI

@MainActor
struct SettingRowSource {
    var value: @MainActor (YardletSetting) -> String?
    var set: @MainActor (YardletSetting, String) async -> String?
    var isEditable: @MainActor (YardletSetting) -> Bool = { _ in true }

    static func app(_ context: @escaping @MainActor () -> YardletSettingsContext) -> Self {
        Self(value: { $0.value(in: context()) }, set: { await $0.set($1, in: context()) })
    }
}

@MainActor
final class CatalogSettingRows {
    let view: Border
    private let settings: [YardletSetting]
    private let source: SettingRowSource
    private let log: QAEventLog
    private var toggles: [String: ToggleSwitch] = [:]
    private var choices: [String: (holder: Border, shown: String)] = [:]
    private var details: [String: TextBlock] = [:]
    private var notes: [String: String] = [:]
    private var refusals: [String: String] = [:]
    private(set) var places: [String: FrameworkElement] = [:]
    var onSet: @MainActor (YardletSetting, String) -> Void = { _, _ in }

    convenience init(_ settings: [YardletSetting], log: QAEventLog,
                     context: @escaping @MainActor () -> YardletSettingsContext) {
        self.init(settings, log: log, source: .app(context))
    }

    init(_ settings: [YardletSetting], log: QAEventLog, source: SettingRowSource) {
        self.settings = settings
        self.source = source
        self.log = log
        let group = SettingsGroup()
        view = group.view
        for setting in settings { places[setting.id] = group.append(row(for: setting)) }
        refresh()
    }

    func refresh() {
        for setting in settings {
            let shown = source.value(setting)
            if setting.shownWhileOn != nil { places[setting.id]?.visibility = shown == nil ? .collapsed : .visible }
            guard let value = shown else { continue }
            if let toggle = toggles[setting.id] {
                let isOn = value == YardletSetting.on
                if toggle.isOn != isOn { toggle.isOn = isOn }
            } else if let choice = choices[setting.id], choice.shown != value {
                choices[setting.id]?.shown = value
                choice.holder.child = control(for: setting, selected: value)
                describe(setting)
            }
            let isEditable = source.isEditable(setting)
            for case let control? in [toggles[setting.id], choices[setting.id]?.holder.child as? Control] {
                if control.isEnabled != isEditable { control.isEnabled = isEditable }
            }
        }
    }

    func note(_ words: String?, for setting: YardletSetting) {
        guard notes[setting.id] != words else { return }
        notes[setting.id] = words
        describe(setting)
    }

    private func describe(_ setting: YardletSetting) {
        let chosen = choices[setting.id].flatMap { choice in setting.choices.first { $0.value == choice.shown }?.detail }
        let lines = [setting.help, chosen ?? "", notes[setting.id] ?? "", refusals[setting.id] ?? ""].filter { !$0.isEmpty }
        details[setting.id]?.text = lines.joined(separator: "\n")
        details[setting.id]?.visibility = lines.isEmpty ? .collapsed : .visible
    }

    private func row(for setting: YardletSetting) -> UIElement {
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
            let holder = Border()
            choices[setting.id] = (holder, "")
            control = holder
        }
        let (row, detail) = SettingsGroup.row(title: setting.title, description: setting.help, control: control)
        details[setting.id] = detail
        return row
    }

    private func control(for setting: YardletSetting, selected: String) -> FrameworkElement {
        SettingsGroup.choice(named: setting.title, options: setting.choices.map { ($0.value, $0.title) },
                             selected: selected) { [weak self] value in
            self?.choices[setting.id]?.shown = value
            self?.set(setting, to: value)
        }
    }

    private func set(_ setting: YardletSetting, to value: String) {
        guard source.value(setting) != value else { return }
        Task {
            let refusal = await source.set(setting, value)
            log.write("settings: \(setting.id) \(refusal == nil ? value : "refused")")
            refusals[setting.id] = refusal
            if refusal == nil { onSet(setting, value) }
            describe(setting)
            refresh()
        }
    }
}
