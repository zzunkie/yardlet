import Foundation
import UWP
import WinUI

@MainActor
final class MailNotificationSettings {
    let view = StackPanel()
    private let accounts: @MainActor () -> [MailNotificationAccount]
    private let context: @MainActor () -> YardletSettingsContext
    private var shown: [MailNotificationAccount]?
    private var pickers: [(account: UUID?, control: Button)] = []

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
        guard listed != shown else { return followModes() }
        shown = listed
        KeptKeyboard.keep(in: view) { draw(listed) }
    }

    private func followModes() {
        let store = MailNotificationModes(defaults: context().defaults)
        for (account, control) in pickers {
            let mode = account.map(store.mode(for:)) ?? store.fallbackMode
            _ = SettingsGroup.choose(MailNotificationMode.allCases.firstIndex(of: mode), in: control)
        }
    }

    private func draw(_ listed: [MailNotificationAccount]) {
        view.children.clear()
        pickers = []
        let setting = YardletSetting.newMail
        let group = SettingsGroup()
        let store = MailNotificationModes(defaults: context().defaults)
        let options = MailNotificationMode.allCases.map { (value: $0.rawValue, title: $0.title) }
        if listed.count > 1 {
            group.append(SettingsGroup.row(title: setting.title, description: setting.detail).row)
            for account in listed {
                let picker = SettingsGroup.picker(named: account.address, options: options,
                                                  selected: store.mode(for: account.id).rawValue) { value in
                    if let mode = MailNotificationMode(rawValue: value) { store.set(mode, for: account.id) }
                }
                pickers.append((account.id, picker))
                group.append(SettingsGroup.row(title: account.address, control: picker).row)
            }
        } else {
            let selected = listed.first.map { store.mode(for: $0.id) } ?? store.fallbackMode
            let picker = SettingsGroup.picker(named: setting.title, options: options, selected: selected.rawValue) { value in
                guard let mode = MailNotificationMode(rawValue: value) else { return }
                if let account = listed.first { store.set(mode, for: account.id) } else { store.setAll(mode) }
            }
            pickers.append((listed.first?.id, picker))
            group.append(SettingsGroup.row(title: setting.title, description: setting.detail, control: picker).row)
        }
        view.children.append(group.view)
    }
}
