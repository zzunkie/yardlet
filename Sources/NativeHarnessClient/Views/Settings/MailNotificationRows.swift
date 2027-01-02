import SwiftUI

struct MailNotificationRows: View {
    let accounts: [MailNotificationAccount]
    @State private var modes: [UUID: MailNotificationMode] = [:]
    @State private var shared: MailNotificationMode = .off

    private var store: MailNotificationModes { MailNotificationModes() }

    var body: some View {
        Group {
            if accounts.count > 1 {
                NotificationKindRow(setting: .newMail) { EmptyView() }
                ForEach(accounts) { account in
                    Divider()
                    NotificationKindRow(title: account.address) {
                        picker(account.address, selection: binding(for: account.id))
                    }
                }
            } else {
                NotificationKindRow(setting: .newMail) {
                    picker(YardletSetting.newMail.title, selection: accounts.first.map { binding(for: $0.id) } ?? sharedBinding)
                }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: accounts) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.yardlet)) { _ in
            reload()
        }
    }

    private func reload() {
        modes = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, store.mode(for: $0.id)) })
        shared = store.fallbackMode
    }

    private func binding(for account: UUID) -> Binding<MailNotificationMode> {
        Binding(get: { modes[account] ?? store.mode(for: account) }, set: { mode in
            modes[account] = mode
            store.set(mode, for: account)
        })
    }

    private var sharedBinding: Binding<MailNotificationMode> {
        Binding(get: { shared }, set: { mode in
            shared = mode
            store.setAll(mode)
        })
    }

    private func picker(_ label: String, selection: Binding<MailNotificationMode>) -> some View {
        SettingsChoice(label: label, options: MailNotificationMode.allCases, selection: selection, title: \.title) {
            Picker(label, selection: selection) {
                ForEach(MailNotificationMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .controlSize(.small)
        }
    }
}
