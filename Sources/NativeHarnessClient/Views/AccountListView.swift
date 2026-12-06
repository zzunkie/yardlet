import SwiftUI

/// The one account list. The new-task account chip, a task's account sheet, a limit card's
/// "Continue with another account" and Settings › Harness Accounts all show it, each in its own mode: the
/// same rows, freshness wording and refresh button in the same places for every harness. Where an account
/// is chosen for a task its limits are bars with their resets; Settings › Harness Accounts says them on one
/// line with their resets under it, and Settings › Usage has the bars. Readings and checks belong to the
/// `ProviderConnectionStore`.
struct AccountList: View {
    let mode: AccountListMode
    @Bindable var store: ProviderConnectionStore
    let runtimeSelections: RuntimeSelectionStore
    /// Choosing a row the mode lets the user choose.
    let onChoose: (AccountChoice) -> Void
    /// Choosing Automatic, the new task's row above the accounts while more than one of them is in
    /// automatic assignment (`ProviderConnectionStore.offersAutomaticNewTaskAccount`).
    var onChooseAutomatic: (() -> Void)? = nil
    /// The harness's own sign-in for a row that needs it (new task and Settings only).
    var onConnect: ((AccountChoice) -> Void)? = nil
    /// Settings only: the harness's sign-in again for a signed-in row, in its own folder
    /// (`AccountListProjection.offersRenewal`).
    var onRenew: ((AccountChoice) -> Void)? = nil
    /// Adding an account: for the new task's harness, or for the Settings filter's harness.
    var onAdd: ((HarnessKind?) -> Void)? = nil
    /// Opening Settings › Harness Accounts (new task only).
    var onManage: (() -> Void)? = nil
    /// Closing the sheet the list is shown in.
    var onDone: (() -> Void)? = nil
    /// Settings only: linking a saved Claude account's folder with the default folder, taking a
    /// saved account off the list or signing it out and deleting it, and adding a folder found
    /// with a login (`DiscoveredAccountHome`).
    var onShare: ((ProviderConnection) -> Void)? = nil
    var onRemove: ((ProviderConnection, AccountRemoval) -> Void)? = nil
    var onAddFound: ((DiscoveredAccountHome) -> Void)? = nil
    /// Settings only: signing a harness's default login out, alone or to sign in with another account.
    var onSignOut: ((HarnessKind, DefaultLoginAction) -> Void)? = nil
    /// Settings › Harness Accounts' harness filter, and how harnesses are used for its default scope. Nil
    /// usage lists every available harness.
    var harnessFilter: Binding<HarnessKind?> = .constant(nil)
    var harnessUsage: AccountHarnessScope.Usage? = nil
    /// The scrolling list's largest height inside a popover or sheet; nil fills the space.
    var maxListHeight: CGFloat? = nil
    var canChooseAccounts = true
    var remoteNote: String? = nil
    var continuesAtUsageLimit: Binding<Bool>? = nil
    var movesTasksToAccountWithRoom: Binding<Bool>? = nil
    @State private var search = ""
    @State private var showsAllHarnesses = false
    /// The row ↑ and ↓ moved to, which Return chooses, where the list chooses an account.
    @State private var highlighted: String?
    @FocusState private var isListFocused: Bool

    private var choices: [AccountChoice] {
        AccountListProjection.choices(mode, store: store, manageHarnesses: manageHarnesses, search: search)
    }

    /// Where a report about the list's error says it was sent from.
    private var feedbackSurface: PrivateFeedbackContext.Surface {
        switch mode {
        case .newTask: .home
        case .switchTask, .continueAfterLimit: .localTask
        case .manage: .settings
        }
    }

    var body: some View {
        let choices = choices
        VStack(alignment: .leading, spacing: 12) {
            header(choices: choices)
            if mode == .manage { harnessFilterBar }
            if let remoteNote {
                Text(remoteNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error = store.errorMessage {
                Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                SendProblemReportLink(surface: feedbackSurface, failure: .init(
                    kind: "accountCheck", code: PrivateFeedbackContext.errorCode(in: error)))
            }
            if let empty = AccountListProjection.emptyText(mode, choices: choices, search: search) {
                Text(empty).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            list(choices: choices)
            footer
        }
        .lineSpacing(3)
        .environment(\.usageResetContext, UsageResetContext(store: store, runtimeSelections: runtimeSelections))
        .task(id: mode) {
            // Settings checks once per presentation, whichever section shows, so its list does not.
            guard mode != .manage else { return }
            await check(choices: choices, policy: .ifStale)
        }
    }

    // MARK: Header and footer

    @ViewBuilder private func header(choices: [AccountChoice]) -> some View {
        HStack(alignment: .center, spacing: 12) {
            switch mode {
            case let .newTask(harness):
                HarnessIdentityLabel(harness: harness)
                Spacer(minLength: 8)
            case let .switchTask(session), let .continueAfterLimit(session):
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.string(mode == .switchTask(session) ? "Choose account" : "Continue with another account"))
                        .font(.headline)
                    Text(session.title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
            case .manage:
                TextField(L10n.string("Search accounts"), text: $search).textFieldStyle(.roundedBorder)
            }
            Button { Task { await check(choices: choices, policy: .refresh) } } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help(L10n.string("Refresh usage")).accessibilityLabel(L10n.string("Refresh usage"))
            .disabled(store.isChecking(anyOf: AccountListProjection.harnesses(mode, manageHarnesses: manageHarnesses)))
            if mode == .manage, let onAdd {
                Button(L10n.string("Add account")) { onAdd(harnessFilter.wrappedValue) }
                    .disabled(harnessFilter.wrappedValue.map {
                        !HarnessConnectionCapabilities.capabilities(for: $0).supportsSeparateHome
                    } ?? false)
                    .settingsAnchor(SettingsSearch.Anchor.addAccount)
            }
            if let onDone {
                Button(L10n.string("Done"), action: onDone).keyboardShortcut(MacShortcut.dismiss.binding)
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if case let .newTask(harness) = mode, onAdd != nil || onManage != nil {
            Divider()
            HStack {
                if let onAdd, HarnessConnectionCapabilities.capabilities(for: harness).supportsSeparateHome {
                    Button(L10n.string("Add another account")) { onAdd(harness) }
                }
                Spacer()
                if let onManage { Button(L10n.string("Manage accounts"), action: onManage) }
            }.font(.callout)
        } else if mode == .manage {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(YardletSetting.newTaskAccountAutomatically.title).font(SettingsMetrics.titleFont)
                    Text(YardletSetting.newTaskAccountAutomatically.detail ?? "")
                        .font(SettingsMetrics.detailFont).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle(YardletSetting.newTaskAccountAutomatically.title, isOn: Binding(
                    get: { store.picksNewTaskAccount }, set: { store.setPicksNewTaskAccount($0) }))
                    .labelsHidden().toggleStyle(.paritySwitch).controlSize(.small)
                    .disabled(!canChooseAccounts)
            }
            .settingsAnchor(YardletSetting.newTaskAccountAutomatically.id)
            .padding(.bottom, showsClaudeCodeSettings ? 0 : 12)
            if showsClaudeCodeSettings {
                Divider()
                UsageLimitAutoContinueSettingRow(isOn: continuesAtUsageLimit, isEnabled: canChooseAccounts)
                    .padding(.bottom, showsAccountMoveSetting ? 0 : 12)
            }
            if showsAccountMoveSetting {
                Divider()
                AccountMoveSettingRow(isOn: movesTasksToAccountWithRoom, isEnabled: canChooseAccounts)
            }
        }
    }

    /// The Claude Code accounts' own settings show unless the list is filtered to another harness.
    private var showsClaudeCodeSettings: Bool {
        harnessFilter.wrappedValue.map { $0 == .claudeCode } ?? true
    }

    /// Moving Claude Code tasks to an account with room has somewhere to move them once a Claude Code
    /// account is saved besides the default login.
    private var showsAccountMoveSetting: Bool {
        showsClaudeCodeSettings && !store.connections(for: .claudeCode).isEmpty
    }

    // MARK: List

    /// The rows the keyboard goes through, in the order shown: those a choosing list lets the person choose.
    private func keyboardChoices(_ groups: [AccountGroup]) -> [AccountChoice] {
        guard mode != .manage, canChooseAccounts else { return [] }
        return groups.flatMap(\.choices).filter { AccountListProjection.canChoose($0, mode: mode) }
    }

    @ViewBuilder private func list(choices: [AccountChoice]) -> some View {
        let groups = AccountListProjection.groups(choices)
        let keyed = keyboardChoices(groups)
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(spacing: mode == .manage ? SettingsMetrics.groupSpacing : 8) {
                if case let .newTask(harness) = mode, let onChooseAutomatic,
                   store.offersAutomaticNewTaskAccount(for: harness) {
                    AutomaticAccountRow(selected: store.startsNewTasksAutomatically(for: harness),
                                        onSelect: onChooseAutomatic)
                }
                if mode == .manage {
                    if !groups.isEmpty {
                        SettingsGroup {
                            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                                if index > 0 {
                                    let bordersSharedAccount = group.choices.count > 1 || groups[index - 1].choices.count > 1
                                    Divider().padding(.leading, bordersSharedAccount ? 0 : 62)
                                }
                                section(group).lineSpacing(1)
                            }
                        }
                    }
                } else {
                    ForEach(groups) { group in section(group) }
                }
                if let onAddFound, !found.isEmpty {
                    DiscoveredAccountsSection(homes: found, onAdd: onAddFound)
                }
            }
            // The card stroke extends just outside its bounds. Keep it inside the scroll viewport.
            .padding([.horizontal, .top], mode == .manage ? 1 : 0)
            .padding(.bottom, mode == .manage ? 16 : 0)
        }
        .frame(maxHeight: maxListHeight)
        // A list that chooses an account takes the keyboard as it opens: ↑ ↓ move between accounts, Return chooses.
        .focusable(!keyed.isEmpty)
        .focusEffectDisabled()
        .focused($isListFocused)
        .modalInitialFocus(keyed.isEmpty ? nil : $isListFocused)
        .modalListNavigation(keyed.map(\.id), selection: $highlighted, proxy: proxy,
                             choose: { id in if let choice = keyed.first(where: { $0.id == id }) { onChoose(choice) } })
        }
    }

    private func section(_ group: AccountGroup) -> some View {
        AccountListSection(group: group, mode: mode, store: store,
            showsHarness: mode == .manage, canChooseAccounts: canChooseAccounts, highlightedID: highlighted,
            onChoose: onChoose,
            onConnect: onConnect, onRenew: onRenew, onShare: onShare, onRemove: onRemove, onSignOut: onSignOut)
    }

    /// Folders with a login that are not saved accounts, for the harnesses and search the list shows.
    private var found: [DiscoveredAccountHome] {
        guard mode == .manage else { return [] }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.discoveredHomes.filter {
            manageHarnesses.contains($0.harness)
                && (query.isEmpty || ($0.title + " " + $0.subtitle).localizedCaseInsensitiveContains(query))
        }
    }

    private func check(choices: [AccountChoice], policy: AccountCheckPolicy) async {
        await store.checkList(mode, choices: choices, manageHarnesses: manageHarnesses,
                              policy: policy, rechecksSubscription: policy == .refresh, runtimeSelections: runtimeSelections)
    }

    // MARK: Settings filter

    private var harnessFilterBar: some View {
        ControlRowLayout(spacing: ParitySpace.s4, rowSpacing: ParitySpace.s4) {
            if harnessUsage != nil {
                filterButton(L10n.string("In use"), for: .inUse)
            }
            filterButton(L10n.string("All"), for: harnessUsage == nil ? .inUse : .all)
            ForEach(filterHarnesses, id: \.self) { harness in
                filterButton(harness.displayName, for: .harness(harness))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Harness"))
    }

    private func filterButton(_ title: String, for option: AccountHarnessScope.Filter) -> some View {
        AccountHarnessButton(title: title, harnessIcon: option.harness, showsHarnessName: false,
                             option: option, selection: filter)
    }

    private var availableHarnesses: [HarnessKind] {
        let catalog = HarnessCatalog.builtIns.map(\.id)
        return AccountHarnessScope.available(
            catalog: catalog,
            installed: Set(catalog.filter { runtimeSelections.knownURL(for: $0) != nil }),
            savedAccounts: Set(store.connections.map(\.harness)),
            signedInDefaults: Set(store.defaultSnapshots.values.filter { $0.state == .signedIn }.map(\.harness))
        )
    }
    private var harnessesInUse: [HarnessKind] {
        guard let harnessUsage else { return availableHarnesses }
        return AccountHarnessScope.inUse(available: availableHarnesses, withTasks: harnessUsage.withTasks,
            withSubagents: harnessUsage.withSubagents, savedAccounts: Set(store.connections.map(\.harness)),
            chosenForNewTask: harnessUsage.chosenForNewTask)
    }
    /// Every harness the filter offers, including one a caller asked for that is not available.
    private var filterHarnesses: [HarnessKind] {
        guard let chosen = harnessFilter.wrappedValue, !availableHarnesses.contains(chosen) else { return availableHarnesses }
        return availableHarnesses + [chosen]
    }
    private var filter: Binding<AccountHarnessScope.Filter> {
        Binding(get: {
            harnessFilter.wrappedValue.map { .harness($0) } ?? (showsAllHarnesses ? .all : .inUse)
        }, set: { value in
            harnessFilter.wrappedValue = value.harness
            showsAllHarnesses = value == .all
        })
    }
    private var manageHarnesses: [HarnessKind] {
        guard mode == .manage else { return [] }
        return AccountHarnessScope.harnesses(for: filter.wrappedValue, available: availableHarnesses,
            inUse: harnessesInUse)
    }
}

/// Automatic in the new task's account list: each new task starts on the account automatic assignment
/// picks when it is sent. Drawn as an account row is, with the same mark when chosen.
struct AutomaticAccountRow: View {
    let selected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? ParityTheme.accent : Color.secondary.opacity(0.5))
                    .font(.system(size: 15))
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.string("Automatic")).font(.system(size: 13, weight: .medium))
                    Text(L10n.string("Each new task starts on the account with the most room left in its limits"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(selected ? ParityTheme.selectedFill : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityValue(selected ? L10n.string("Selected for new tasks") : "")
    }
}

/// One account in a list. An account reached through one connection is one row; an account
/// several connections share (the same ChatGPT login through Codex and OpenCode, say) shows its
/// name, limits and freshness once, with a row per connection underneath.
struct AccountListSection: View {
    let group: AccountGroup
    let mode: AccountListMode
    let store: ProviderConnectionStore
    var showsHarness = false
    var canChooseAccounts = true
    /// The row the keyboard is on.
    var highlightedID: String? = nil
    let onChoose: (AccountChoice) -> Void
    var onConnect: ((AccountChoice) -> Void)? = nil
    var onRenew: ((AccountChoice) -> Void)? = nil
    var onShare: ((ProviderConnection) -> Void)? = nil
    var onRemove: ((ProviderConnection, AccountRemoval) -> Void)? = nil
    var onSignOut: ((HarnessKind, DefaultLoginAction) -> Void)? = nil

    var body: some View {
        Group {
            if group.choices.count == 1, let choice = group.choices.first {
                row(choice, style: .account)
            } else {
                VStack(alignment: .leading, spacing: mode == .manage ? 0 : 2) {
                    AccountGroupHeader(group: group, freshness: freshness, isManaged: mode == .manage)
                    ForEach(group.choices) { choice in
                        if mode == .manage { Divider().padding(.leading, 62) }
                        row(choice, style: .member)
                    }
                }
                .padding(.bottom, mode == .manage ? 0 : 6)
            }
        }
        .background(mode == .manage ? Color.clear : ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
    }

    private var freshness: AccountFreshness {
        AccountFreshnessProjection.freshness(of: group.choices, status: store.readingStatus(for:),
            isChecking: store.isChecking)
    }

    private func row(_ choice: AccountChoice, style: AccountRow.Style) -> some View {
        let canChoose = canChooseAccounts && AccountListProjection.canChoose(choice, mode: mode)
        // A harness automatic assignment never uses has nothing to include or leave out.
        let managesAssignment = mode == .manage && choice.duplicateOf == nil && ProviderConnectionStore.allowsAutomaticAssignment(choice.harness)
        let taskMove = mode == .manage ? choice.connection.flatMap { store.taskMoves[$0.id] } : nil
        return AccountRow(choice: choice, style: style, memberTitle: group.memberTitle(choice),
            selected: AccountListProjection.isSelected(choice, mode: mode, store: store),
            canChoose: canChoose,
            isHighlighted: highlightedID == choice.id,
            isManaged: mode == .manage,
            selectedValue: mode.session == nil ? L10n.string("Selected for new tasks") : L10n.string("Current account"),
            showsHarness: showsHarness,
            freshness: style == .account ? freshness : nil,
            usage: style == .account ? group : nil,
            automaticAssignment: managesAssignment ? store.isInAutomaticAssignment(choice) : nil,
            taskMove: taskMove,
            taskMoveTargetTitle: taskMove.map { store.displayName(of: $0.target) },
            onSelect: { if canChoose { onChoose(choice) } },
            onConnect: onConnect.flatMap { connect in
                AccountListProjection.offersConnect(choice, mode: mode) ? { connect(choice) } : nil
            },
            onRenew: onRenew.flatMap { renew in
                AccountListProjection.offersRenewal(choice, mode: mode) ? { renew(choice) } : nil
            },
            showsRenewal: AccountListProjection.offersRenewalOnRow(choice, mode: mode),
            onSetAutomaticAssignment: managesAssignment && canChooseAccounts ? { store.setInAutomaticAssignment($0, for: choice) } : nil,
            onShare: sharing(choice),
            onRemove: removals(choice),
            onSignOut: signOuts(choice))
            .id(choice.id)
    }

    /// The default login's sign-out, alone or to sign in with another account, where the harness
    /// offers it (`AccountListProjection.defaultLoginActions`).
    private func signOuts(_ choice: AccountChoice) -> [DefaultLoginAction: () -> Void] {
        guard let onSignOut else { return [:] }
        return Dictionary(uniqueKeysWithValues: AccountListProjection.defaultLoginActions(choice, mode: mode).map { action in
            (action, { onSignOut(choice.harness, action) })
        })
    }

    /// A saved account can leave the list; one in a folder Yardlet made can also be signed out
    /// and deleted.
    private func removals(_ choice: AccountChoice) -> [AccountRemoval: () -> Void] {
        guard let onRemove, let connection = choice.connection else { return [:] }
        var actions: [AccountRemoval: () -> Void] = [.fromList: { onRemove(connection, .fromList) }]
        if store.canSignOutAndDelete(connection) {
            actions[.signOutAndDelete] = { onRemove(connection, .signOutAndDelete) }
        }
        return actions
    }

    /// A saved Claude account whose conversations are not the default login's can be linked to it.
    private func sharing(_ choice: AccountChoice) -> (() -> Void)? {
        guard let onShare, let connection = choice.connection, choice.harness == .claudeCode,
              !store.sharesConversationsWithDefaultLogin(choice) else { return nil }
        return { onShare(connection) }
    }
}

/// An account's row. As a whole account it names the account and shows its limits and how
/// current they are; under an account block it names its connection and that connection's status.
struct AccountRow: View {
    enum Style { case account, member }

    let choice: AccountChoice
    var style: Style = .account
    /// How the row names itself under an account block (`AccountGroup.memberTitle`).
    var memberTitle: String? = nil
    var accountLine: String? = nil
    let selected: Bool
    var canChoose = true
    /// The row the keyboard is on, outlined as a focused row is.
    var isHighlighted = false
    /// Settings puts this row in a bordered group and summarizes limits on one line.
    var isManaged = false
    /// What the selected mark means to VoiceOver.
    var selectedValue = L10n.string("Selected for new tasks")
    var showsHarness = false
    var freshness: AccountFreshness? = nil
    /// The account the limits are drawn from; nil for a member row, whose account shows them.
    var usage: AccountGroup? = nil
    /// Whether tasks an agent starts may run on it; nil where the list does not say.
    var automaticAssignment: Bool? = nil
    /// How moving its tasks to another folder of the account goes, while it does (Settings only).
    var taskMove: AccountTaskMove? = nil
    /// How the move's message names the folder the tasks go to, as the account list names it.
    var taskMoveTargetTitle: String? = nil
    let onSelect: () -> Void
    var onConnect: (() -> Void)? = nil
    /// The row's menu item that signs it in again, and whether the row also shows it as a button.
    var onRenew: (() -> Void)? = nil
    var showsRenewal = false
    /// The row's menu item that includes it in automatic assignment or leaves it out (Settings only).
    var onSetAutomaticAssignment: ((Bool) -> Void)? = nil
    /// The row's menu items that link its folder with the default folder and remove the account.
    var onShare: (() -> Void)? = nil
    var onRemove: [AccountRemoval: () -> Void] = [:]
    /// The default login's menu items that sign it out, alone or to sign in with another account.
    var onSignOut: [DefaultLoginAction: () -> Void] = [:]

    var body: some View {
        AccountRowColumns(spacing: isManaged ? 8 : 12) {
            identityButton
            trailing
            if let onConnect {
                Button(L10n.string(choice.needsProvider ? "Choose provider"
                    : AccountConnectionPresentation.usesProviderLanguage(choice.harness) ? "Connect" : "Sign in"), action: onConnect)
                    .controlSize(.small)
            }
            if hasMenu {
                Menu { menuItems } label: {
                    Label(L10n.format("More for %@", title), systemImage: "ellipsis").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(.horizontal, isManaged ? 0 : 12).padding(.vertical, isManaged ? 8 : 12)
        .frame(minHeight: isManaged ? 54 : 68)
        .background(selected && !isManaged ? ParityTheme.selectedFill : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            if isHighlighted { RoundedRectangle(cornerRadius: 10).strokeBorder(ParityTheme.accent, lineWidth: 2) }
        }
        .contextMenu { menuItems }
    }

    private var hasMenu: Bool {
        (onSetAutomaticAssignment != nil && automaticAssignment != nil) || onShare != nil || !onRemove.isEmpty
            || !onSignOut.isEmpty || onRenew != nil
    }

    @ViewBuilder private var menuItems: some View {
        if let onSetAutomaticAssignment, let automaticAssignment {
            Toggle(L10n.string("Include in Automatic Assignment"), isOn: Binding(
                get: { automaticAssignment }, set: { onSetAutomaticAssignment($0) }))
        }
        if let onShare { Button(L10n.string("Share With the Default Folder…"), action: onShare) }
        if let onRenew { Button(L10n.string("Sign In Again…"), action: onRenew) }
        if let signIn = onSignOut[.signInWithAnotherAccount] {
            Button(L10n.string("Sign In With Another Account…"), action: signIn)
        }
        if !onRemove.isEmpty || onSignOut[.signOut] != nil { Divider() }
        if let signOut = onSignOut[.signOut] {
            Button(L10n.string(AccountConnectionPresentation.usesProviderLanguage(choice.harness)
                ? "Disconnect Provider…" : "Sign Out…"), role: .destructive, action: signOut)
        }
        if let remove = onRemove[.fromList] { Button(L10n.string("Remove from List…"), action: remove) }
        if let delete = onRemove[.signOutAndDelete] {
            Button(L10n.string("Sign Out and Delete…"), role: .destructive, action: delete)
        }
    }

    private var title: String { style == .member ? memberTitle ?? choice.connectionTitle : choice.title }
    /// The organization beside an account's address; a member row names its connection instead.
    private var organization: String? { style == .member ? nil : choice.organizationTitle }
    private var subtitle: String { accountLine ?? (style == .member ? choice.subtitle : AccountListProjection.accountLine(choice)) }
    /// Said only of an account that could otherwise be used: signed in, and left out.
    private var isExcludedFromAutomaticAssignment: Bool {
        automaticAssignment == false && choice.snapshot?.state == .signedIn
    }

    private var taskMoveLine: String? {
        guard let taskMove else { return nil }
        if let failure = taskMove.failure { return failure }
        let target = taskMoveTargetTitle ?? taskMove.target.name
        return taskMove.waiting == 0 ? L10n.format("Moving its tasks to %@…", target)
            : L10n.format("%lld tasks move to %@ when their turns end", Int64(taskMove.waiting), target)
    }

    private var identityButton: some View {
        let warning = choice.snapshot?.expiryWarning()
        return Button(action: onSelect) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? ParityTheme.accent : Color.secondary.opacity(canChoose ? 0.5 : 0.25))
                    .font(.system(size: 15))
                if showsHarness, let descriptor = HarnessCatalog.descriptor(for: choice.harness) {
                    HarnessLogoView(descriptor: descriptor, size: 24)
                }
                VStack(alignment: .leading, spacing: isManaged ? 2 : 3) {
                    AccountTitleLine(title: title, organization: organization, weight: .medium)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(isManaged ? 2 : 1)
                        .accountDetailLine()
                    if choice.duplicateOf != nil {
                        Text(AccountChoice.duplicateGuidance).font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).accountDetailLine()
                    } else if let warning {
                        Text(warning).font(.system(size: 10.5)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).accountDetailLine()
                    }
                    if let freshness { AccountFreshnessLine(freshness: freshness).accountDetailLine() }
                    if isExcludedFromAutomaticAssignment {
                        Text(L10n.string("Excluded from automatic assignment"))
                            .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                            .accountDetailLine()
                    }
                    if let taskMoveLine {
                        Text(taskMoveLine).font(.system(size: 10.5))
                            .foregroundStyle(taskMove?.failure == nil ? Color.secondary : Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .accountDetailLine()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The row a task already runs under stays readable; it simply has nothing to do.
        .disabled(!canChoose && !selected && choice.duplicateOf == nil)
        .allowsHitTesting(canChoose)
        .accessibilityLabel(title + (organization.map { ", " + $0 } ?? "") + ", " + subtitle
            + (warning.map { ", " + $0 } ?? "")
            + (isExcludedFromAutomaticAssignment ? ", " + L10n.string("Excluded from automatic assignment") : "")
            + (choice.duplicateOf == nil ? "" : ", " + AccountChoice.duplicateGuidance)
            + (taskMoveLine.map { ", " + $0 } ?? ""))
        .accessibilityValue(selected ? selectedValue : choice.status)
        .help(choice.snapshot?.detail ?? choice.status)
    }

    /// The limits or status, with the sign-in again under them while the login expires, so the button
    /// takes no width from the account's address.
    private var trailing: some View {
        VStack(alignment: .trailing, spacing: 6) {
            trailingStatus
            if showsRenewal, let onRenew {
                Button(L10n.string("Renew sign-in"), action: onRenew).controlSize(.small).fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder private var trailingStatus: some View {
        if choice.duplicateOf != nil {
            Text(choice.status).font(.system(size: 11)).foregroundStyle(.secondary)
        } else if let usage, !usage.usageBlocks.isEmpty {
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(usage.usageBlocks) { block in
                    AccountUsageBlockView(title: choice.fullTitle, block: block, resetChoice: usage.resetChoice(for: block),
                                          isSummary: isManaged)
                }
            }
            // Against the row's end when the column is wider than its lines (their resets on lines of their own).
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            let status = usage == nil ? choice.status : (usage?.usageUnavailableText ?? choice.usageUnavailableText)
            // A login named by its state says it once, in its title.
            Text(status == title ? "" : status)
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .multilineTextAlignment(isManaged ? .trailing : .leading)
                .frame(width: isManaged ? nil : 190, alignment: .trailing)
                .help(choice.snapshot?.detail ?? choice.status)
        }
    }
}

/// The name, provider, plan and freshness of an account several connections share, with its limits.
private struct AccountGroupHeader: View {
    let group: AccountGroup
    let freshness: AccountFreshness
    var isManaged = false
    private var organization: String? { group.choices.lazy.compactMap(\.organizationTitle).first }

    var body: some View {
        AccountRowColumns(alignsTop: !isManaged, spacing: isManaged ? 8 : 12) {
            VStack(alignment: .leading, spacing: isManaged ? 2 : 3) {
                AccountTitleLine(title: group.identity.displayLabel, organization: organization, weight: .semibold)
                Text(AccountListProjection.groupLine(group)).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(isManaged ? 2 : 1)
                    .accountDetailLine()
                AccountFreshnessLine(freshness: freshness).accountDetailLine()
            }.frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(group.identity.displayLabel + (organization.map { ", " + $0 } ?? "") + ", "
                    + AccountListProjection.groupLine(group))
            if group.usageBlocks.isEmpty {
                Text(group.usageUnavailableText).font(.system(size: 11)).foregroundStyle(.secondary)
                    .multilineTextAlignment(isManaged ? .trailing : .leading)
                    .frame(width: isManaged ? nil : 190, alignment: .trailing)
            } else {
                VStack(alignment: .trailing, spacing: 8) {
                    ForEach(group.usageBlocks) { block in
                        AccountUsageBlockView(title: group.identity.displayLabel + (organization.map { " (\($0))" } ?? ""),
                                              block: block,
                                              resetChoice: group.resetChoice(for: block), isSummary: isManaged)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, isManaged ? 0 : 12).padding(.top, isManaged ? 8 : 12).padding(.bottom, isManaged ? 8 : 4)
    }
}

/// An account's row or block header: the account, then its limits or status, then any button. The
/// limits keep the width they need while that leaves the account room for its whole address;
/// otherwise their long names shorten (`AccountLimitWindowList.nameShortening`) as far as the address
/// needs and they can go. The account's other lines take whatever width the column has.
private struct AccountRowColumns: Layout {
    var alignsTop = false
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = arrange(width: proposal.width, subviews: subviews)
        return CGSize(width: proposal.width ?? frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(width: bounds.width, subviews: subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    /// The first subview is the account, whose own width is its address's (`accountDetailLine`); the
    /// next, the limits or status, gives way; any after it (a button) keep their width.
    private func arrange(width proposed: CGFloat?, subviews: Subviews) -> [CGRect] {
        guard let account = subviews.first else { return [] }
        let others = subviews.dropFirst()
        let own = others.map { $0.sizeThatFits(.unspecified).width }
        let least = others.enumerated().map { index, subview in
            index == 0 ? subview.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width : own[index]
        }
        let gaps = spacing * CGFloat(others.count)
        let address = account.sizeThatFits(.unspecified).width
        let width = proposed ?? address + gaps + own.reduce(0, +)
        let room = width - gaps - own.reduce(0, +)
        let accountWidth = max(0, room, min(address, width - gaps - least.reduce(0, +)))
        var widths = [accountWidth] + own
        if widths.count > 1 { widths[1] = max(least[0], own[0] - (accountWidth - room)) }
        let heights = zip(subviews, widths).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
        let height = heights.max() ?? 0
        var x: CGFloat = 0
        return zip(widths, heights).map { cellWidth, cellHeight in
            defer { x += cellWidth + spacing }
            return CGRect(x: x, y: alignsTop ? 0 : (height - cellHeight) / 2, width: cellWidth, height: cellHeight)
        }
    }
}

private extension View {
    /// A line under an account's address (its connection, plan or freshness): as wide as the column,
    /// but no part of the column's own width, which is the address's (`AccountRowColumns`).
    func accountDetailLine() -> some View {
        frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

/// How a saved account leaves Settings › Harness Accounts.
enum AccountRemoval: Hashable {
    /// Off Yardlet's list only; the login and its folder stay.
    case fromList
    /// Signed out by its CLI, then off the list with the folder Yardlet made in the Trash.
    case signOutAndDelete
}

/// An account's address with its organization after it ("(Personal)", "(Example Team)"), so one
/// address's two accounts read apart. In a narrow row the address shortens in the middle first,
/// because the organization is what tells the two apart; the line never wraps.
struct AccountTitleLine: View {
    let title: String
    let organization: String?
    var weight: Font.Weight = .medium

    var body: some View {
        TitleAndOrganization {
            Text(title).lineLimit(1).truncationMode(organization == nil ? .tail : .middle)
            if let organization {
                Text("(\(organization))").foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
        }
        .font(.system(size: 13, weight: weight))
    }

    /// The address, then its organization 4 points after it. In a narrow line the address shortens first,
    /// down to 72 points; only a team name longer than what is left shortens too.
    private struct TitleAndOrganization: Layout {
        private let spacing: CGFloat = 4
        private let leastAddress: CGFloat = 72

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let frames = arrange(width: proposal.width, subviews: subviews)
            return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            for (subview, frame) in zip(subviews, arrange(width: bounds.width, subviews: subviews)) {
                subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                              proposal: ProposedViewSize(frame.size))
            }
        }

        private func arrange(width proposed: CGFloat?, subviews: Subviews) -> [CGRect] {
            let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
            guard ideal.count == 2 else {
                let width = min(proposed ?? ideal.first?.width ?? 0, ideal.first?.width ?? 0)
                return ideal.first.map { [CGRect(x: 0, y: 0, width: width, height: $0.height)] } ?? []
            }
            var address = ideal[0].width, organization = ideal[1].width
            if let proposed, address + spacing + organization > proposed {
                address = max(min(address, leastAddress), proposed - spacing - organization)
                organization = max(0, min(organization, proposed - spacing - address))
                // A shortened address is narrower than the room it was given; the organization follows what it draws.
                address = min(address, subviews[0].sizeThatFits(ProposedViewSize(width: address, height: nil)).width)
            }
            let height = max(ideal[0].height, ideal[1].height)
            return [CGRect(x: 0, y: (height - ideal[0].height) / 2, width: address, height: ideal[0].height),
                    CGRect(x: address + spacing, y: (height - ideal[1].height) / 2, width: organization,
                           height: ideal[1].height)]
        }
    }
}

/// Settings › Harness Accounts' folders with a Claude or Codex login that are not saved accounts, each
/// with where it was found and a button that adds it as it is (or, for a Claude folder whose
/// conversations are apart, after showing what linking it would change).
struct DiscoveredAccountsSection: View {
    let homes: [DiscoveredAccountHome]
    let onAdd: (DiscoveredAccountHome) -> Void

    var body: some View {
        SettingsGroup(title: L10n.string("Accounts You Can Add")) {
            ForEach(homes) { home in
                if home.id != homes.first?.id { Divider().padding(.leading, 36) }
                HStack(spacing: 12) {
                    if let descriptor = HarnessCatalog.descriptor(for: home.harness) {
                        HarnessLogoView(descriptor: descriptor, size: 24)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        AccountTitleLine(title: home.email ?? home.title,
                                         organization: home.email == nil ? nil
                                             : AccountIdentityProjection.organizationTitle(home.organization, of: home.email))
                        Text(home.subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        if home.harness == .claudeCode, !home.sharesConversations {
                            Text(L10n.string("Keeps its own conversation history"))
                                .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    Button(L10n.string("Add")) { onAdd(home) }.controlSize(.small)
                        .accessibilityLabel(L10n.format("Add %@", home.title))
                }
                .padding(.vertical, 9)
                .help(home.path)
            }
        }
    }
}

/// "Updated 3 min ago" under an account, with a spinner while a new check runs. A check that
/// could not finish says so next to the time of the reading still shown.
struct AccountFreshnessLine: View {
    let freshness: AccountFreshness

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if let text = AccountFreshnessProjection.text(freshness, now: context.date) {
                HStack(spacing: 5) {
                    if freshness.isChecking { ProgressView().controlSize(.mini) }
                    Text(text).lineLimit(1)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(freshness.status == .checkFailed && !freshness.isChecking
                    ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
            }
        }
    }
}

/// One reading of an account's limits: the first two its summary names as limit window rows, and every limit with
/// its exact reset a click away. Resets of the limits the account holds show under them.
struct AccountUsageBlockView: View {
    let title: String
    let block: AccountUsageBlock
    /// The connection whose harness reported resets of these limits.
    var resetChoice: AccountChoice? = nil
    /// Settings › Harness Accounts: what is left on one line, in the menus' words, and when those windows
    /// reset under it. The bars and pace are Settings › Usage's.
    var isSummary = false
    @State private var showsAllLimits = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            if let harnessTitle = block.title {
                Text(harnessTitle).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Button { showsAllLimits = true } label: {
                Group {
                    if isSummary {
                        summary
                    } else {
                        // The windows a summary names (one a model group's where limits come in groups).
                        let shown = MenuBarMenuProjection.summaryMetrics(block.metrics).prefix(2).map(\.metric)
                        HStack(spacing: 10) {
                            AccountLimitWindowList(metrics: shown, reset: .time, shortensLongNames: true)
                            VStack(spacing: 5) {
                                Image(systemName: "chevron.down")
                                if block.metrics.count > shown.count {
                                    Text("+\(block.metrics.count - shown.count)").monospacedDigit()
                                }
                            }.font(.caption2).foregroundStyle(.secondary).fixedSize()
                        }
                        // As wide as its limits need, or narrower where the account's address needs the room.
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(lastChecked)
            .accessibilityLabel(L10n.string("View all limits"))
            .accessibilityValue((block.metrics.map { "\($0.label): \($0.detail)" }
                + (isSummary ? [MenuBarMenuProjection.windowResetSummary(block.metrics)].compactMap { $0 } : []))
                .joined(separator: ", "))
            .popover(isPresented: $showsAllLimits) {
                AccountLimitsView(title: title, metrics: block.metrics, checkedAt: block.checkedAt)
            }
            if let resetChoice { UsageResetButton(choice: resetChoice) }
        }
    }

    /// "5h 72% left · Weekly 41% left", a nearly spent window in orange, and how many windows it leaves out.
    private var summary: some View {
        let parts = MenuBarMenuProjection.windowSummary(block.metrics)
        let line = parts.enumerated().reduce(Text(verbatim: "")) { line, part in
            line + Text(verbatim: part.offset == 0 ? "" : " · ")
                + Text(verbatim: part.element.text)
                .foregroundStyle(part.element.window.isNearlySpent ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
        }
        return VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 6) {
                line.font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                if block.metrics.count > parts.count {
                    Text("+\(block.metrics.count - parts.count)").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .fixedSize()
            // Under what is left, when each of those windows resets, so it reads without opening the limits:
            // on one line, or a line each where the account's address needs the room.
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let resets = MenuBarMenuProjection.windowResets(block.metrics, now: context.date)
                if !resets.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        resetLine(resets.joined(separator: " · "))
                        VStack(alignment: .trailing, spacing: 1) {
                            ForEach(Array(resets.enumerated()), id: \.offset) { resetLine($0.element) }
                        }
                    }
                }
            }
        }
    }

    private func resetLine(_ times: String) -> some View {
        Text(L10n.format("Resets %@", times)).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary)
            .lineLimit(1).fixedSize()
    }

    private var lastChecked: String {
        guard let checkedAt = block.checkedAt else { return "" }
        return L10n.format("Last checked: %@", checkedAt.formatted(date: .abbreviated, time: .shortened))
    }
}

/// Every limit of one reading, with its exact reset, in the same rows as beside the account.
struct AccountLimitsView: View {
    let title: String
    let metrics: [AccountUsageMetric]
    let checkedAt: Date?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.string("Account limits")).font(.headline)
            Text(title).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            // As tall as its rows, up to the popover's limit.
            ScrollView {
                AccountLimitWindowList(metrics: metrics, reset: .absolute, fontSize: 12, rowSpacing: 8)
                    .padding(.vertical, 2)
            }
            .frame(maxHeight: 390)
            .fixedSize(horizontal: false, vertical: true)
            if let checkedAt {
                Text(L10n.format("Last checked: %@", checkedAt.formatted(date: .abbreviated, time: .shortened)))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(18).frame(width: 500)
    }
}

/// Settings › Harness Accounts' switch for moving Claude Code tasks to an account with room
/// (`AccountMovePreference`), shown once there is another Claude Code account to move to.
struct AccountMoveSettingRow: View {
    var isOn: Binding<Bool>? = nil
    var isEnabled: Bool = true
    @AppStorage(AccountMovePreference.key, store: .yardlet) private var movesTasks = true

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(YardletSetting.moveTasksToAccountsWithRoom.title).font(SettingsMetrics.titleFont)
                Text(YardletSetting.moveTasksToAccountsWithRoom.detail ?? "")
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(YardletSetting.moveTasksToAccountsWithRoom.title, isOn: isOn ?? $movesTasks)
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
                .disabled(!isEnabled)
        }
        .settingsAnchor(YardletSetting.moveTasksToAccountsWithRoom.id)
        .padding(.bottom, 12)
    }
}
