import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class NotificationSettings {
    let view = StackPanel()
    private let status: SystemNotificationSettingsModel
    private let rows: CatalogSettingRows
    private let words = SettingsGroup.text("")
    private let place: FrameworkElement
    private var generation = 0

    init(center: any SystemNotificationCenter, log: QAEventLog, context: @escaping @MainActor () -> YardletSettingsContext) {
        status = SystemNotificationSettingsModel(center: center)
        let settings = YardletSettingCatalog.all.filter {
            $0.section == .notifications && ($0.id == YardletSetting.newMail.id || $0.isShown(in: context()))
        }
        rows = CatalogSettingRows(settings, log: log, context: context)
        let open = SettingsGroup.button(L10n.string("Open Windows Settings")) { WindowsSettingsPage.notifications.open() }
        words.verticalAlignment = .center
        let control = ConversationStyle.row([words, open], spacing: 10)
        let row = SettingsGroup.row(title: L10n.string("Windows notifications"),
                                    description: L10n.string("Allow Yardlet's notifications in Windows for the settings below."),
                                    control: control).row
        let system = SettingsGroup()
        place = system.append(row)
        view.spacing = 12
        view.children.append(system.view)
        view.children.append(rows.view)
        rows.onSet = { setting, value in
            if setting.id == YardletSetting.notificationSound.id { WindowsNotificationSound.play(value) }
        }
        view.loaded.addHandler { [weak self] _, _ in self?.refresh() }
        follow()
    }

    var places: [String: FrameworkElement] {
        rows.places.merging([WindowsSettingsSearch.windowsNotifications: place]) { first, _ in first }
    }

    func refresh() {
        rows.refresh()
        Task { await status.refresh() }
    }

    private func follow() {
        generation += 1
        let current = generation
        words.text = withObservationTracking {
            status.statusLabel
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
    }
}
