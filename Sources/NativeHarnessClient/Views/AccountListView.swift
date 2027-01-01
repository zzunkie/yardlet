import SwiftUI

struct AccountList: View {
    let mode: AccountListMode
    @Bindable var store: ProviderConnectionStore
    let runtimeSelections: RuntimeSelectionStore
    let onChoose: (AccountChoice) -> Void
    var onChooseAutomatic: (() -> Void)? = nil
    var onConnect: ((AccountChoice) -> Void)? = nil
    var onRenew: ((AccountChoice) -> Void)? = nil
    var onAdd: ((HarnessKind?) -> Void)? = nil
    var onManage: (() -> Void)? = nil
    var onDone: (() -> Void)? = nil
    var onShare: ((ProviderConnection) -> Void)? = nil
    var onRemove: ((ProviderConnection, AccountRemoval) -> Void)? = nil
    var onAddFound: ((DiscoveredAccountHome) -> Void)? = nil
    var onSignOut: ((HarnessKind, DefaultLoginAction) -> Void)? = nil
    var harnessFilter: Binding<HarnessKind?> = .constant(nil)
    var harnessUsage: AccountHarnessScope.Usage? = nil
    var maxListHeight: CGFloat? = nil
    var canChooseAccounts = true
    var remoteNote: String? = nil
    var continuesAtUsageLimit: Binding<Bool>? = nil
    var movesTasksToAccountWithRoom: Binding<Bool>? = nil
    @State private var search = ""
    @State private var showsAllHarnesses = false
    @State private var highlighted: String?
    @FocusState private var isListFocused: Bool

    private var choices: [AccountChoice] {
        AccountListProjection.choices(mode, store: store, manageHarnesses: manageHarnesses, search: search)
    }

    private var feedbackSurface: PrivateFeedbackContext.Surface {
        switch mode {
        case .newTask: .home
        case .switchTask, .continueAfterLimit: .localTask
        case .manage: .settings
        }
    }

    var body: some View {
        let choices = choices
        VStack(alignment: .leading, spacing: ParitySpace.s12) {
            header(choices: choices)
            if mode == .manage { harnessFilterBar }
            if let remoteNote {
                Text(remoteNote).font(.caption).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            if let error = store.errorMessage {
                Text(error).font(.caption).foregroundStyle(.warningTint).fixedSize(horizontal: false, vertical: true)
                SendProblemReportLink(surface: feedbackSurface, failure: .init(
                    kind: "accountCheck"), message: error)
            }
            if let empty = AccountListProjection.emptyText(mode, choices: choices, search: search,
                                                           findsAddable: onAddFound != nil && !found.isEmpty) {
                Text(empty).font(.callout).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            list(choices: choices)
            footer
        }
        .lineSpacing(3)
        .environment(\.usageResetContext, UsageResetContext(store: store, runtimeSelections: runtimeSelections))
        .task(id: mode) {
            guard mode != .manage else { return }
            await check(choices: choices, policy: .ifStale)
        }
    }

    @ViewBuilder private func header(choices: [AccountChoice]) -> some View {
        if NewDesign.isOn, mode == .manage {
            designHeader(choices: choices)
        } else {
            legacyHeader(choices: choices)
        }
    }

    private func designHeader(choices: [AccountChoice]) -> some View {
        AccountManageHeader(
            search: $search,
            isChecking: store.isChecking(anyOf: AccountListProjection.harnesses(mode, manageHarnesses: manageHarnesses)),
            canAdd: !(harnessFilter.wrappedValue.map {
                !HarnessConnectionCapabilities.capabilities(for: $0).supportsSeparateHome
            } ?? false),
            refresh: { Task { await check(choices: choices, policy: .refresh) } },
            add: onAdd.map { onAdd in { onAdd(harnessFilter.wrappedValue) } },
            done: onDone)
    }

    @ViewBuilder private func legacyHeader(choices: [AccountChoice]) -> some View {
        HStack(alignment: .center, spacing: ParitySpace.s12) {
            switch mode {
            case let .newTask(harness):
                HarnessIdentityLabel(harness: harness)
                Spacer(minLength: 8)
            case let .switchTask(session), let .continueAfterLimit(session):
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.string(mode == .switchTask(session) ? "Choose account" : "Continue with another account"))
                        .font(.headline)
                    Text(session.title).font(.callout).foregroundStyle(.secondaryText).lineLimit(1)
                }
                Spacer(minLength: 8)
            case .manage:
                TextField(designPrompt: L10n.string("Search accounts"), text: $search).textFieldStyle(.roundedBorder)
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
        } else if mode == .manage, NewDesign.isOn {
            AccountManageSettingsCard(
                picksNewTaskAccount: Binding(get: { store.picksNewTaskAccount }, set: { store.setPicksNewTaskAccount($0) }),
                canChooseAccounts: canChooseAccounts,
                showsClaudeCodeSettings: showsClaudeCodeSettings,
                showsAccountMoveSetting: showsAccountMoveSetting,
                continuesAtUsageLimit: continuesAtUsageLimit,
                movesTasksToAccountWithRoom: movesTasksToAccountWithRoom)
        } else if mode == .manage {
            Divider()
            HStack(spacing: ParitySpace.s12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(YardletSetting.newTaskAccountAutomatically.title).font(SettingsMetrics.titleFont)
                    Text(YardletSetting.newTaskAccountAutomatically.detail ?? "")
                        .font(SettingsMetrics.detailFont).foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle(YardletSetting.newTaskAccountAutomatically.title, isOn: Binding(
                    get: { store.picksNewTaskAccount }, set: { store.setPicksNewTaskAccount($0) }))
                    .labelsHidden().toggleStyle(.paritySwitch).controlSize(.small)
                    .disabled(!canChooseAccounts)
            }
            .settingsAnchor(YardletSetting.newTaskAccountAutomatically.id)
            .padding(.bottom, showsClaudeCodeSettings ? 0 : ParitySpace.s12)
            if showsClaudeCodeSettings {
                Divider()
                UsageLimitAutoContinueSettingRow(isOn: continuesAtUsageLimit, isEnabled: canChooseAccounts)
                    .padding(.bottom, showsAccountMoveSetting ? 0 : ParitySpace.s12)
            }
            if showsAccountMoveSetting {
                Divider()
                AccountMoveSettingRow(isOn: movesTasksToAccountWithRoom, isEnabled: canChooseAccounts)
            }
        }
    }

    private var showsClaudeCodeSettings: Bool {
        harnessFilter.wrappedValue.map { $0 == .claudeCode } ?? true
    }

    private var showsAccountMoveSetting: Bool {
        showsClaudeCodeSettings && !store.connections(for: .claudeCode).isEmpty
    }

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
            .padding([.horizontal, .top], mode == .manage ? 1 : 0)
            .padding(.bottom, mode == .manage ? ParitySpace.s16 : 0)
        }
        .frame(maxHeight: maxListHeight)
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

    private var found: [DiscoveredAccountHome] {
        guard mode == .manage else { return [] }
        return store.foundAccounts(harnesses: manageHarnesses, search: search)
    }

    private func check(choices: [AccountChoice], policy: AccountCheckPolicy) async {
        await store.checkList(mode, choices: choices, manageHarnesses: manageHarnesses,
                              policy: policy, rechecksSubscription: policy == .refresh, runtimeSelections: runtimeSelections)
    }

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
        AccountHarnessScope.available(store: store, runtimeSelections: runtimeSelections)
    }
    private var harnessesInUse: [HarnessKind] {
        guard let harnessUsage else { return availableHarnesses }
        return AccountHarnessScope.inUse(available: availableHarnesses, usage: harnessUsage, store: store)
    }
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

struct AutomaticAccountRow: View {
    let selected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? ParityTheme.accent : ParityTheme.text2.opacity(0.5))
                    .font(.system(size: 15))
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.string("Automatic")).font(.parity(.control, weight: .medium, scale: 1))
                    Text(L10n.string("Each new task starts on the account with the most room left in its limits"))
                        .font(.system(size: 11)).foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, ParitySpace.s12).padding(.vertical, ParitySpace.s12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(selected ? ParityTheme.selectedFill : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityValue(selected ? L10n.string("Selected for new tasks") : "")
    }
}

struct AccountListSection: View {
    let group: AccountGroup
    let mode: AccountListMode
    let store: ProviderConnectionStore
    var showsHarness = false
    var canChooseAccounts = true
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
        let managesAssignment = mode == .manage && choice.duplicateOf == nil && ProviderConnectionStore.allowsAutomaticAssignment(choice.harness)
        let taskMove = mode == .manage ? choice.connection.flatMap { store.taskMoves[$0.id] } : nil
        return AccountRow(choice: choice, style: style, memberTitle: group.memberTitle(choice),
            accountLine: style == .member ? group.memberLine(choice) : nil,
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

    private func signOuts(_ choice: AccountChoice) -> [DefaultLoginAction: () -> Void] {
        guard let onSignOut else { return [:] }
        return Dictionary(uniqueKeysWithValues: AccountListProjection.defaultLoginActions(choice, mode: mode).map { action in
            (action, { onSignOut(choice.harness, action) })
        })
    }

    private func removals(_ choice: AccountChoice) -> [AccountRemoval: () -> Void] {
        guard let onRemove, let connection = choice.connection else { return [:] }
        var actions: [AccountRemoval: () -> Void] = [.fromList: { onRemove(connection, .fromList) }]
        if store.canSignOutAndDelete(connection) {
            actions[.signOutAndDelete] = { onRemove(connection, .signOutAndDelete) }
        }
        return actions
    }

    private func sharing(_ choice: AccountChoice) -> (() -> Void)? {
        guard let onShare, let connection = choice.connection, store.canOfferSharing(choice) else { return nil }
        return { onShare(connection) }
    }
}

struct AccountRow: View {
    enum Style { case account, member }

    let choice: AccountChoice
    var style: Style = .account
    var memberTitle: String? = nil
    var accountLine: String? = nil
    let selected: Bool
    var canChoose = true
    var isHighlighted = false
    var isManaged = false
    var selectedValue = L10n.string("Selected for new tasks")
    var showsHarness = false
    var freshness: AccountFreshness? = nil
    var usage: AccountGroup? = nil
    var automaticAssignment: Bool? = nil
    var taskMove: AccountTaskMove? = nil
    var taskMoveTargetTitle: String? = nil
    let onSelect: () -> Void
    var onConnect: (() -> Void)? = nil
    var onRenew: (() -> Void)? = nil
    var showsRenewal = false
    var onSetAutomaticAssignment: ((Bool) -> Void)? = nil
    var onShare: (() -> Void)? = nil
    var onRemove: [AccountRemoval: () -> Void] = [:]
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
        .padding(.horizontal, isManaged ? 0 : ParitySpace.s12).padding(.vertical, isManaged ? ParitySpace.s8 : ParitySpace.s12)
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
    private var organization: String? { style == .member ? nil : choice.organizationTitle }
    private var subtitle: String { accountLine ?? (style == .member ? choice.subtitle : AccountListProjection.accountLine(choice)) }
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
                    .foregroundStyle(selected ? ParityTheme.accent : ParityTheme.text2.opacity(canChoose ? 0.5 : 0.25))
                    .font(.system(size: 15))
                if showsHarness, let descriptor = HarnessCatalog.descriptor(for: choice.harness) {
                    HarnessLogoView(descriptor: descriptor, size: 24)
                }
                VStack(alignment: .leading, spacing: isManaged ? 2 : 3) {
                    AccountTitleLine(title: title, organization: organization, weight: .medium)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondaryText).lineLimit(isManaged ? 2 : 1)
                        .accountDetailLine()
                    if choice.duplicateOf != nil {
                        Text(AccountChoice.duplicateGuidance).font(.system(size: 11)).foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true).accountDetailLine()
                    } else if let warning {
                        Text(warning).font(.system(size: 10.5)).foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true).accountDetailLine()
                    }
                    if let freshness { AccountFreshnessLine(freshness: freshness).accountDetailLine() }
                    if isExcludedFromAutomaticAssignment {
                        Text(L10n.string("Excluded from automatic assignment"))
                            .font(.system(size: 10.5)).foregroundStyle(.secondaryText).lineLimit(1)
                            .accountDetailLine()
                    }
                    if let taskMoveLine {
                        Text(taskMoveLine).font(.system(size: 10.5))
                            .foregroundStyle(taskMove?.failure == nil ? ParityTheme.text2 : Color.warningTint)
                            .fixedSize(horizontal: false, vertical: true)
                            .accountDetailLine()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            Text(choice.status).font(.system(size: 11)).foregroundStyle(.secondaryText)
        } else if let usage, !usage.usageBlocks.isEmpty {
            VStack(alignment: .trailing, spacing: ParitySpace.s8) {
                ForEach(usage.usageBlocks) { block in
                    AccountUsageBlockView(title: choice.fullTitle, block: block, resetChoice: usage.resetChoice(for: block),
                                          isSummary: isManaged)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            let status = usage == nil ? choice.status : (usage?.usageUnavailableText ?? choice.usageUnavailableText)
            Text(status == title ? "" : status)
                .font(.system(size: 11)).foregroundStyle(.secondaryText)
                .multilineTextAlignment(isManaged ? .trailing : .leading)
                .frame(width: isManaged ? nil : 190, alignment: .trailing)
                .help(choice.snapshot?.detail ?? choice.status)
        }
    }
}

private struct AccountGroupHeader: View {
    let group: AccountGroup
    let freshness: AccountFreshness
    var isManaged = false
    private var organization: String? { group.choices.lazy.compactMap(\.organizationTitle).first }

    var body: some View {
        AccountRowColumns(alignsTop: !isManaged, spacing: isManaged ? 8 : 12) {
            VStack(alignment: .leading, spacing: isManaged ? 2 : 3) {
                AccountTitleLine(title: group.identity.displayLabel, organization: organization, weight: .semibold)
                Text(AccountListProjection.groupLine(group)).font(.system(size: 11)).foregroundStyle(.secondaryText)
                    .lineLimit(isManaged ? 2 : 1)
                    .accountDetailLine()
                AccountFreshnessLine(freshness: freshness).accountDetailLine()
            }.frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(group.identity.displayLabel + (organization.map { ", " + $0 } ?? "") + ", "
                    + AccountListProjection.groupLine(group))
            if group.usageBlocks.isEmpty {
                Text(group.usageUnavailableText).font(.system(size: 11)).foregroundStyle(.secondaryText)
                    .multilineTextAlignment(isManaged ? .trailing : .leading)
                    .frame(width: isManaged ? nil : 190, alignment: .trailing)
            } else {
                VStack(alignment: .trailing, spacing: ParitySpace.s8) {
                    ForEach(group.usageBlocks) { block in
                        AccountUsageBlockView(title: group.identity.displayLabel + (organization.map { " (\($0))" } ?? ""),
                                              block: block,
                                              resetChoice: group.resetChoice(for: block), isSummary: isManaged)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, isManaged ? 0 : ParitySpace.s12).padding(.top, isManaged ? ParitySpace.s8 : ParitySpace.s12).padding(.bottom, isManaged ? ParitySpace.s8 : ParitySpace.s4)
    }
}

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
    func accountDetailLine() -> some View {
        frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

struct AccountTitleLine: View {
    let title: String
    let organization: String?
    var weight: Font.Weight = .medium

    var body: some View {
        TitleAndOrganization {
            Text(title).lineLimit(1).truncationMode(organization == nil ? .tail : .middle)
            if let organization {
                Text("(\(organization))").foregroundStyle(.secondaryText).lineLimit(1).truncationMode(.tail)
            }
        }
        .font(.parity(.control, weight: weight, scale: 1))
    }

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
                address = min(address, subviews[0].sizeThatFits(ProposedViewSize(width: address, height: nil)).width)
            }
            let height = max(ideal[0].height, ideal[1].height)
            return [CGRect(x: 0, y: (height - ideal[0].height) / 2, width: address, height: ideal[0].height),
                    CGRect(x: address + spacing, y: (height - ideal[1].height) / 2, width: organization,
                           height: ideal[1].height)]
        }
    }
}

struct DiscoveredAccountsSection: View {
    let homes: [DiscoveredAccountHome]
    let onAdd: (DiscoveredAccountHome) -> Void

    var body: some View {
        SettingsGroup(title: L10n.string("Accounts You Can Add")) {
            ForEach(homes) { home in
                if home.id != homes.first?.id { Divider().padding(.leading, 36) }
                HStack(spacing: ParitySpace.s12) {
                    if let descriptor = HarnessCatalog.descriptor(for: home.harness) {
                        HarnessLogoView(descriptor: descriptor, size: 24)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        AccountTitleLine(title: home.email ?? home.title,
                                         organization: home.email == nil ? nil
                                             : AccountIdentityProjection.organizationTitle(home.organization, of: home.email))
                        Text(home.subtitle).font(.system(size: 11)).foregroundStyle(.secondaryText)
                            .lineLimit(1).truncationMode(.middle)
                        if home.keepsOwnHistory {
                            Text(L10n.string("Keeps its own conversation history"))
                                .font(.system(size: 10.5)).foregroundStyle(.secondaryText).lineLimit(1)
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
                    ? AnyShapeStyle(Color.warningTint) : AnyShapeStyle.secondaryText)
            }
        }
    }
}

struct AccountUsageBlockView: View {
    let title: String
    let block: AccountUsageBlock
    var resetChoice: AccountChoice? = nil
    var isSummary = false
    @State private var showsAllLimits = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            if let harnessTitle = block.title {
                Text(harnessTitle).font(.system(size: 10.5)).foregroundStyle(.secondaryText).lineLimit(1)
            }
            Button { showsAllLimits = true } label: {
                Group {
                    if isSummary {
                        summary
                    } else {
                        let shown = MenuBarMenuProjection.summaryMetrics(block.metrics).prefix(2).map(\.metric)
                        HStack(spacing: 10) {
                            AccountLimitWindowList(metrics: shown, reset: .time, shortensLongNames: true)
                            VStack(spacing: 5) {
                                Image(systemName: "chevron.down")
                                if block.metrics.count > shown.count {
                                    Text("+\(block.metrics.count - shown.count)").monospacedDigit()
                                }
                            }.font(.caption2).foregroundStyle(.secondaryText).fixedSize()
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(lastChecked)
            .accessibilityLabel(L10n.string("View all limits"))
            .accessibilityValue((block.metrics.map { "\($0.label): \($0.shownDetail)" }
                + (isSummary ? [MenuBarMenuProjection.windowResetSummary(block.metrics)].compactMap { $0 } : []))
                .joined(separator: ", "))
            .popover(isPresented: $showsAllLimits) {
                AccountLimitsView(title: title, metrics: block.metrics, checkedAt: block.checkedAt)
            }
            if let resetChoice { UsageResetButton(choice: resetChoice) }
        }
    }

    private var summary: some View {
        let parts = MenuBarMenuProjection.windowSummary(block.metrics)
        let line = parts.enumerated().reduce(Text(verbatim: "")) { line, part in
            line + Text(verbatim: part.offset == 0 ? "" : " · ")
                + Text(verbatim: part.element.text)
                .foregroundStyle(part.element.window.isLow ? AnyShapeStyle(Color.warningTint) : AnyShapeStyle.secondaryText)
        }
        return VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 6) {
                line.font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondaryText).lineLimit(1)
                if block.metrics.count > parts.count {
                    Text("+\(block.metrics.count - parts.count)").font(.caption2).monospacedDigit().foregroundStyle(.secondaryText)
                }
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondaryText)
            }
            .fixedSize()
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
        Text(L10n.format("Resets %@", times)).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondaryText)
            .lineLimit(1).fixedSize()
    }

    private var lastChecked: String {
        guard let checkedAt = block.checkedAt else { return "" }
        return L10n.format("Last checked: %@", checkedAt.formatted(date: .abbreviated, time: .shortened))
    }
}

struct AccountLimitsView: View {
    let title: String
    let metrics: [AccountUsageMetric]
    let checkedAt: Date?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.string("Account limits")).font(.headline)
            Text(title).font(.callout).foregroundStyle(.secondaryText).textSelection(.enabled)
            ScrollView {
                AccountLimitWindowList(metrics: metrics, reset: .absolute, fontSize: 12, rowSpacing: ParitySpace.s8)
                    .padding(.vertical, 2)
            }
            .frame(maxHeight: 390)
            .fixedSize(horizontal: false, vertical: true)
            if let checkedAt {
                Text(L10n.format("Last checked: %@", checkedAt.formatted(date: .abbreviated, time: .shortened)))
                    .font(.caption).foregroundStyle(.secondaryText)
            }
        }.padding(18).frame(width: 500)
    }
}

struct AccountMoveSettingRow: View {
    var isOn: Binding<Bool>? = nil
    var isEnabled: Bool = true
    @AppStorage(AccountMovePreference.key, store: .yardlet) private var movesTasks = true

    var body: some View {
        HStack(spacing: ParitySpace.s12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(YardletSetting.moveTasksToAccountsWithRoom.title).font(SettingsMetrics.titleFont)
                Text(YardletSetting.moveTasksToAccountsWithRoom.detail ?? "")
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondaryText)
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
        .padding(.bottom, ParitySpace.s12)
    }
}
