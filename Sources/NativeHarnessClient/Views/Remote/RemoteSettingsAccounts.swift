import SwiftUI

struct RemoteSettingsAccountsSection: View {
    @Bindable var model: RemoteHostModel
    var initialHarness: HarnessKind? = nil
    @State private var addingAccount = false
    @State private var setupExpanded = false

    var body: some View {
        ConnectionCenterContent(
            tab: .accounts,
            model: model.remoteAccountCenterModel,
            runtimeSelections: model.remoteRuntimeSelections,
            connections: model.remoteConnections,
            harnessUsage: model.remoteAccountHarnessUsage,
            initialHarness: initialHarness,
            addingAccount: $addingAccount,
            setupExpanded: $setupExpanded,
            allowsAccountManagement: false,
            canChooseAccounts: model.canEditHostSettings,
            remoteNote: model.remoteAccountsNote,
            continuesAtUsageLimit: Binding(
                get: { model.hostAccountsState?.continuesAtUsageLimit ?? true },
                set: { model.setHostAccountSetting(YardletSetting.continueAtUsageLimit.id, enabled: $0) }
            ),
            movesTasksToAccountWithRoom: Binding(
                get: { model.hostAccountsState?.movesTasksToAccountWithRoom ?? true },
                set: { model.setHostAccountSetting(YardletSetting.moveTasksToAccountsWithRoom.id, enabled: $0) }
            ),
            onFinish: {}
        )
        .task {
            await model.watchHostAccounts()
        }
        .onDisappear {
            model.unwatchHostAccounts()
        }
    }
}

struct RemoteSettingsHarnessesSection: View {
    @Bindable var model: RemoteHostModel
    var initialSelectedHarness: HarnessKind? = nil
    var showsInitialConnectionDetails = false
    @State private var addingAccount = false
    @State private var setupExpanded = false

    var body: some View {
        ConnectionCenterContent(
            tab: .harnesses,
            model: model.remoteAccountCenterModel,
            runtimeSelections: model.remoteRuntimeSelections,
            connections: model.remoteConnections,
            harnessUsage: model.remoteAccountHarnessUsage,
            initialHarness: nil,
            addingAccount: $addingAccount,
            setupExpanded: $setupExpanded,
            allowsAccountManagement: false,
            canChooseAccounts: model.canEditHostSettings,
            remoteNote: model.remoteHarnessesNote,
            initialSelectedHarness: initialSelectedHarness,
            showsInitialConnectionDetails: showsInitialConnectionDetails,
            onFinish: {}
        )
        .task {
            await model.watchHostAccounts()
        }
        .onDisappear {
            model.unwatchHostAccounts()
        }
    }
}

struct RemoteSettingsConnectorsSection: View {
    @Bindable var model: RemoteHostModel
    @State private var setup: Setup?

    private struct Setup: Identifiable {
        let id = UUID()
        var record: ConnectorRecord? = nil
    }

    var body: some View {
        ConnectorSettingsView(
            center: model.remoteConnectorCenter,
            isRemote: true,
            canEditSettings: model.canEditHostSettings,
            remoteNote: model.remoteConnectorsNote,
            claudeAIConnectorsOverride: Binding(
                get: { model.hostAccountsState?.claudeAIConnectors ?? false },
                set: { model.setHostConnector(YardletSetting.claudeAIConnectors.id, enabled: $0) }
            ),
            onRemoteAdd: model.hostAccountsState?.connectorSetup == true ? { setup = Setup() } : nil,
            onRemoteConnect: model.hostAccountsState?.connectorSetup == true ? { setup = Setup(record: $0) } : nil
        )
        .task {
            await model.watchHostAccounts()
        }
        .onDisappear {
            model.unwatchHostAccounts()
        }
        .sheet(item: $setup) { selection in
            RemoteConnectorSetupSheet(model: model, reconnecting: selection.record) { setup = nil }
        }
    }
}

extension RemoteHostModel {
    func accountsSettingsSectionView(initialHarness: HarnessKind? = nil) -> some View {
        RemoteSettingsAccountsSection(model: self, initialHarness: initialHarness)
    }

    func harnessesSettingsSectionView(
        initialSelectedHarness: HarnessKind? = nil,
        showsInitialConnectionDetails: Bool = false
    ) -> some View {
        RemoteSettingsHarnessesSection(
            model: self,
            initialSelectedHarness: initialSelectedHarness,
            showsInitialConnectionDetails: showsInitialConnectionDetails
        )
    }

    func connectorsSettingsSectionView() -> some View {
        RemoteSettingsConnectorsSection(model: self)
    }
}
