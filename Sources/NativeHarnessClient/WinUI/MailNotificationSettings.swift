import Foundation
import UWP
import WinUI

@MainActor
final class MailNotificationSettings {
    private struct Shown: Equatable {
        let accounts: [MailNotificationAccount]
        let modes: [MailNotificationMode]
        let fallback: MailNotificationMode
    }

    let view = StackPanel()
    private let accounts: @MainActor () -> [MailNotificationAccount]
    private let context: @MainActor () -> YardletSettingsContext
    private var shown: Shown?

    init(accounts: @escaping @MainActor () -> [MailNotificationAccount],
         context: @escaping @MainActor () -> YardletSettingsContext) {
        self.accounts = accounts
        self.context = context
        view.margin = Thickness(left: 0, top: SettingsStyle.groupSpacing, right: 0, bottom: 0)
        refresh()
    }

    func refresh() {
        guard YardletSetting.newMail.isShown(in: context()) else {
            view.visibility = .collapsed
            return
        }
        view.visibility = .visible
        let listed = accounts()
        let store = MailNotificationModes(defaults: context().defaults)
        let current = Shown(accounts: listed, modes: listed.map { store.mode(for: $0.id) }, fallback: store.fallbackMode)
        guard current != shown else { return }
        shown = current
        view.children.clear()
        let setting = YardletSetting.newMail
        let group = SettingsGroup()
        let options = MailNotificationMode.allCases.map { (value: $0.rawValue, title: $0.title) }
        if listed.count > 1 {
            group.append(SettingsGroup.row(title: setting.title, description: setting.detail).row)
            for account in listed {
                let picker = SettingsGroup.picker(named: account.address, options: options,
                                                  selected: store.mode(for: account.id).rawValue) { value in
                    if let mode = MailNotificationMode(rawValue: value) { store.set(mode, for: account.id) }
                }
                group.append(SettingsGroup.row(title: account.address, control: picker).row)
            }
        } else {
            let selected = listed.first.map { store.mode(for: $0.id) } ?? store.fallbackMode
            let picker = SettingsGroup.picker(named: setting.title, options: options, selected: selected.rawValue) { value in
                guard let mode = MailNotificationMode(rawValue: value) else { return }
                if let account = listed.first { store.set(mode, for: account.id) } else { store.setAll(mode) }
            }
            group.append(SettingsGroup.row(title: setting.title, description: setting.detail, control: picker).row)
        }
        view.children.append(group.view)
    }
}
