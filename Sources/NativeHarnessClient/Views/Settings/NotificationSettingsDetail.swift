import SwiftUI

struct NotificationSettingsDetail: View {
    let notifications: SystemNotificationSettingsModel
    let mailAccounts: [MailNotificationAccount]
    let showsNewMail: Bool
    @Environment(\.settingsWindowStyle) private var isWindowStyle
    @AppStorage(PersonalAgentNotificationPreference.key) private var notifiesPersonalAgentMessages = true
    @AppStorage(TaskNotificationKind.turnEndedKey) private var turnCompletion = TurnCompletionNotifications.whenNotShown.rawValue
    @AppStorage(NotificationSound.key) private var sound = NotificationSound.standard

    static var routingSummary: String { NotificationRouting.summary }

    var body: some View {
        if isWindowStyle {
            VStack(alignment: .leading, spacing: ParitySpace.s24) {
                SettingsWindowGroup { kinds }
                SettingsWindowGroup(note: Self.routingSummary) { soundRow }
                if !notifications.authorization.isDeliverable {
                    SettingsWindowGroup { NotificationAuthorizationRow(notifications: notifications) }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                SettingsGroup {
                    NotificationAuthorizationRow(notifications: notifications)
                    Divider()
                    kinds
                    Divider()
                    soundRow
                }
                Text(Self.routingSummary)
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var kinds: some View {
        NotificationKindRow(setting: .approvalNotifications) { flagSwitch(.approvalNotifications) }
        Divider()
        NotificationKindRow(setting: .questionNotifications) { flagSwitch(.questionNotifications) }
        Divider()
        NotificationKindRow(setting: .turnCompletionNotifications) {
            menu(.turnCompletionNotifications, selection: $turnCompletion)
        }
        Divider()
        NotificationKindRow(setting: .personalAgentMessages) {
            Toggle(YardletSetting.personalAgentMessages.title, isOn: $notifiesPersonalAgentMessages)
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
        }
        if showsNewMail {
            Divider()
            MailNotificationRows(accounts: mailAccounts)
        }
    }

    private var soundRow: some View {
        NotificationKindRow(setting: .notificationSound) {
            menu(.notificationSound, selection: Binding(
                get: { NotificationSound.offered(sound) },
                set: { choice in
                    sound = choice
                    NotificationSoundPreview.play(choice)
                }))
        }
    }

    @ViewBuilder
    private func flagSwitch(_ setting: YardletSetting) -> some View {
        if case let .flag(key, defaultValue) = setting.storage {
            NotificationFlagSwitch(label: setting.title, key: key, defaultValue: defaultValue)
        }
    }

    private func menu(_ setting: YardletSetting, selection: Binding<String>) -> some View {
        SettingsChoice(label: setting.title, options: setting.choices.map(\.value), selection: selection,
                       title: setting.choiceTitle) {
            Picker(setting.title, selection: selection) {
                ForEach(setting.choices, id: \.value) { choice in
                    Text(choice.title).tag(choice.value)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .controlSize(.small)
        }
    }
}

struct NotificationKindRow<Control: View>: View {
    let title: String
    var detail: String?
    var symbol: String?
    var anchor: String?
    @ViewBuilder let control: () -> Control
    @Environment(\.settingsWindowStyle) private var isWindowStyle

    init(setting: YardletSetting, @ViewBuilder control: @escaping () -> Control) {
        title = setting.title
        detail = setting.detail
        symbol = setting.symbol.isEmpty ? nil : setting.symbol
        anchor = setting.id
        self.control = control
    }

    init(title: String, detail: String? = nil, symbol: String? = nil, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.control = control
    }

    var body: some View {
        if isWindowStyle {
            SettingsWindowRow {
                HStack(alignment: .center, spacing: ParitySpace.s12) {
                    Image(systemName: symbol ?? "circle")
                        .font(.parity(.control, scale: 1.15))
                        .foregroundStyle(ParityTheme.text)
                        .frame(width: 22)
                        .opacity(symbol == nil ? 0 : 1)
                        .accessibilityHidden(true)
                    SettingsWindowWords(title: title, detail: detail)
                }
            } control: {
                control()
            }
            .settingsAnchor(anchor)
        } else {
            SettingsRow(title: title, detail: detail, anchor: anchor, control: control)
        }
    }
}

private struct NotificationFlagSwitch: View {
    let label: String
    @AppStorage private var isOn: Bool

    init(label: String, key: String, defaultValue: Bool) {
        self.label = label
        _isOn = AppStorage(wrappedValue: defaultValue, key)
    }

    var body: some View {
        Toggle(label, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.paritySwitch)
            .controlSize(.small)
    }
}

struct NotificationAuthorizationRow: View {
    let notifications: SystemNotificationSettingsModel

    var body: some View {
        SettingsRow(title: L10n.string("macOS notifications"),
                    detail: L10n.string("Allow Yardlet's notifications in macOS for the settings below."),
                    anchor: SettingsSearch.Anchor.macOSNotifications) {
            if !notifications.statusLabel.isEmpty {
                Text(notifications.statusLabel)
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondaryText)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if notifications.authorization == .denied {
                Button(L10n.string("Open System Settings")) {
                    notifications.openSystemSettings()
                }
                .accessibilityHint(L10n.string("Allow notifications for Yardlet in macOS settings."))
            } else if !notifications.authorization.isDeliverable {
                Button(L10n.string("Enable notifications")) {
                    Task { await notifications.requestAuthorization() }
                }
                .disabled(notifications.isLoading)
            }
            Button {
                Task { await notifications.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(notifications.isLoading)
            .help(L10n.string("Refresh notification status"))
            .accessibilityLabel(L10n.string("Refresh notification status"))
        }
        .controlSize(.small)
    }
}
