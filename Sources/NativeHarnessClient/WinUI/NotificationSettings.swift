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
    private let open = SettingsGroup.button(L10n.string("Open Windows Settings")) { WindowsSettingsPage.notifications.open() }
    private let again = ComposerParts.iconButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh notification status"),
                                                 foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
    private let place: FrameworkElement
    private var generation = 0

    init(center: any SystemNotificationCenter, log: QAEventLog, context: @escaping @MainActor () -> YardletSettingsContext) {
        status = SystemNotificationSettingsModel(center: center)
        let settings = YardletSettingCatalog.all.filter {
            $0.section == .notifications && ($0.id == YardletSetting.newMail.id || $0.isShown(in: context()))
        }
        words.verticalAlignment = .center
        open.visibility = .collapsed
        again.margin = Thickness(left: 0, top: -4, right: -8, bottom: -4)
        let control = ConversationStyle.row([words, open, again], spacing: 8)
        let row = SettingsGroup.row(title: L10n.string("Windows notifications"),
                                    description: L10n.string("Allow Yardlet's notifications in Windows for the settings below."),
                                    control: control).row
        let group = SettingsGroup()
        place = group.append(row)
        rows = CatalogSettingRows(settings, log: log, group: group, context: context)
        view.children.append(rows.view)
        again.click.addHandler { [weak self] _, _ in self?.refresh() }
        rows.onSet = { setting, value in
            if setting.id == YardletSetting.notificationSound.id { WindowsNotificationSound.play(value) }
        }
        view.loaded.addHandler { [weak self] _, _ in self?.refresh() }
        follow()
    }

    var places: [String: FrameworkElement] {
        rows.places.merging([WindowsSettingsSearch.windowsNotifications: place]) { first, _ in first }
    }

    func refreshRows() { rows.refresh() }

    func refresh() {
        rows.refresh()
        Task { await status.refresh() }
    }

    private func follow() {
        generation += 1
        let current = generation
        let authorization = withObservationTracking {
            status.authorization
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        WholeWords.show(authorization.displayName, in: words)
        open.visibility = authorization == .denied || authorization == .unknown ? .visible : .collapsed
    }
}
