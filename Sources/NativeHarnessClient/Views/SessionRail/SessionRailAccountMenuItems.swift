import SwiftUI
import YardletRemote

/// The host owns the account bindings. A remote window receives only the IDs and readings it offers.
enum SessionRailAccountMenu {
    case local(session: SessionRecord, store: ProviderConnectionStore, runtimes: RuntimeSelectionStore,
               choose: (ProviderConnection) -> Void, manage: () -> Void)
    case remote(taskID: String, harness: HarnessKind, model: RemoteHostModel)
}

struct SessionRailAccountMenuItems: View {
    let menu: SessionRailAccountMenu
    let currentName: String
    @Environment(\.taskAccountMove) private var pendingMove

    var body: some View {
        switch menu {
        case let .local(session, store, runtimes, choose, manage):
            let mode = AccountListMode.switchTask(session)
            let choices = AccountListProjection.choices(mode, store: store)
            let rows = choices.compactMap { choice -> RailAccountRow? in
                if AccountListProjection.isSelected(choice, mode: mode, store: store) {
                    return RailAccountRow(id: choice.id, choice: choice)
                }
                guard AccountListProjection.canChoose(choice, mode: mode), let connection = choice.connection else { return nil }
                return RailAccountRow(id: choice.id, choice: choice, choose: { choose(connection) })
            }
            RailAccountRows(rows: rows, currentName: currentName, cancel: pendingMove?.cancel, manage: manage,
                refresh: { await store.checkList(mode, choices: choices, runtimeSelections: runtimes) })
        case let .remote(taskID, harness, model):
            RemoteRailAccountRows(taskID: taskID, harness: harness, model: model, currentName: currentName)
                .id(taskID)
        }
    }
}

private struct RailAccountRow: Identifiable {
    let id: String
    let choice: AccountChoice
    /// The current account is checked and has no action.
    var choose: (() -> Void)?
}

private struct RailAccountRows: View {
    let rows: [RailAccountRow]
    let currentName: String
    let cancel: (() -> Void)?
    let manage: (() -> Void)?
    var refresh: (() async -> Void)?

    var body: some View {
        // Older hosts omit the current account when it is the default login or no longer saved.
        if !rows.contains(where: { $0.choose == nil }) {
            Toggle(currentName, isOn: .constant(true))
                .disabled(true)
                .task(id: currentName) { await refresh?() }
        }
        ForEach(rows) { row in
            if let choose = row.choose {
                Button(action: choose) { label(for: row.choice) }
            } else {
                Toggle(isOn: .constant(true)) { label(for: row.choice) }
                    .disabled(true)
                    .task(id: currentName) { await refresh?() }
            }
        }
        if let cancel {
            Divider()
            Button(L10n.string("Cancel account change"), action: cancel)
        }
        if rows.allSatisfy({ $0.choose == nil }) {
            Text(L10n.string("No other account can continue this task."))
            if let manage {
                Divider()
                Button(L10n.string("Manage accounts"), action: manage)
            }
        }
    }

    @ViewBuilder private func label(for choice: AccountChoice) -> some View {
        let limits = MenuBarMenuProjection.windowSummary(choice.quotas).map(\.text)
        let usage = limits.isEmpty ? choice.usageUnavailableText : limits.joined(separator: " · ")
        Text(verbatim: choice.title)
        Text(verbatim: [choice.organizationTitle, usage].compactMap { $0 }.joined(separator: " · "))
    }
}

private struct RemoteRailAccountRows: View {
    let taskID: String
    let harness: HarnessKind
    let model: RemoteHostModel
    let currentName: String
    @State private var accounts: [RemoteAccount]?
    @State private var error: String?
    @State private var latestRead: UUID?

    var body: some View {
        if let accounts {
            RailAccountRows(rows: rows(for: accounts), currentName: currentName,
                cancel: model.task(taskID)?.notices?.accountName == nil ? nil : { model.send(.cancelAccountMove(taskID: taskID)) },
                manage: model.offersHostSettings && model.offersHostAccounts ? { manage() } : nil,
                refresh: { await reload() })
            // The remote window already follows the host's account list for its sidebar.
            .onChange(of: model.hostAccountsState?.accounts) { Task { await reload() } }
            .onChange(of: model.showsSettings) { _, shown in if !shown { Task { await reload() } } }
        } else {
            Text(error ?? L10n.string("Loading…"))
                .task(id: model.showsSettings ? nil : currentName) { await reload() }
            if error != nil {
                Button(L10n.string("Retry")) { Task { await reload() } }
            }
        }
    }

    private func rows(for accounts: [RemoteAccount]) -> [RailAccountRow] {
        accounts.compactMap { account -> RailAccountRow? in
            let choice = RemoteTaskAccounts.choice(account, harness: harness)
            if account.current == true { return RailAccountRow(id: account.id, choice: choice) }
            guard account.canChooseForTask else { return nil }
            return RailAccountRow(id: account.id, choice: choice, choose: {
                Task {
                    _ = await model.chooseTaskAccount(account.id, taskID: taskID)
                    await reload()
                }
            })
        }
    }

    private func manage() {
        model.openSettings(section: SettingsSection.accounts.rawValue)
        latestRead = nil
        accounts = nil
        error = nil
    }

    private func reload() async {
        guard !Task.isCancelled, !model.showsSettings else { return }
        // A reply from before a switch or a visit to Settings can arrive after a newer reading.
        let read = UUID()
        latestRead = read
        do {
            let fresh = try await model.readTaskAccounts(taskID)
            guard !Task.isCancelled, latestRead == read else { return }
            accounts = fresh
            error = nil
        } catch {
            guard !Task.isCancelled, latestRead == read else { return }
            self.error = RemoteHostModel.message(for: error, host: model.name)
            accounts = nil
        }
    }
}
