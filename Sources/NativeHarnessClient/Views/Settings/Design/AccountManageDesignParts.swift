import SwiftUI

struct AccountManageHeader: View {
    @Binding var search: String
    let isChecking: Bool
    let canAdd: Bool
    let refresh: () -> Void
    let add: (() -> Void)?
    let done: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: ParitySpace.s8) {
            DesignField(label: L10n.string("Search accounts"), text: $search, kind: .search)
            DesignIconButton(systemName: "arrow.clockwise", help: L10n.string("Refresh usage"),
                             size: DesignMetrics.button, action: refresh)
                .disabled(isChecking)
            if let add {
                Button(L10n.string("Add account"), action: add)
                    .designButton(.secondary)
                    .disabled(!canAdd)
                    .settingsAnchor(SettingsSearch.Anchor.addAccount)
            }
            if let done {
                Button(L10n.string("Done"), action: done)
                    .designButton(.secondary)
                    .keyboardShortcut(MacShortcut.dismiss.binding)
            }
        }
    }
}

struct AccountManageSettingsCard: View {
    let picksNewTaskAccount: Binding<Bool>
    let canChooseAccounts: Bool
    let showsClaudeCodeSettings: Bool
    let showsAccountMoveSetting: Bool
    let continuesAtUsageLimit: Binding<Bool>?
    let movesTasksToAccountWithRoom: Binding<Bool>?
    @AppStorage(UsageLimitAutoContinuePreference.key, store: .yardlet) private var continuesAtLimit = true
    @AppStorage(AccountMovePreference.key, store: .yardlet) private var movesTasks = true

    var body: some View {
        SettingsWindowGroup {
            row(.newTaskAccountAutomatically, isOn: picksNewTaskAccount)
            if showsClaudeCodeSettings {
                Divider()
                row(.continueAtUsageLimit, isOn: continuesAtUsageLimit ?? $continuesAtLimit)
            }
            if showsAccountMoveSetting {
                Divider()
                row(.moveTasksToAccountsWithRoom, isOn: movesTasksToAccountWithRoom ?? $movesTasks)
            }
        }
    }

    private func row(_ setting: YardletSetting, isOn: Binding<Bool>) -> some View {
        SettingsWindowRow {
            SettingsWindowWords(title: setting.title, detail: setting.detail)
        } control: {
            Toggle(setting.title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
                .disabled(!canChooseAccounts)
        }
        .settingsAnchor(setting.id)
    }
}
