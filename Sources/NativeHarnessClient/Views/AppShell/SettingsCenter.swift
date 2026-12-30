import SwiftUI
import YardletRemote

enum ConnectionEntryRoute: Equatable {
    case settings(SettingsSection, harness: HarnessKind?)
    case accountSheet

    static func accounts(harness: HarnessKind? = nil, adds: Bool = false, connects: Bool = false) -> Self {
        adds || connects ? .accountSheet : .settings(.accounts, harness: harness)
    }

    static let harnesses = Self.settings(.harnesses, harness: nil)
}

struct SettingsUsageContext {
    var overview: () -> TokenUsageOverview
    var isCounting: () -> Bool
    var limitsCheckedAt: () -> Date?
}

struct SettingsAccountsContext {
    let runtimeSelections: RuntimeSelectionStore
    let connections: ProviderConnectionStore
    var initialHarness: HarnessKind? = nil
    var startsAddingAccount = false
    var harnessUsage: AccountHarnessScope.Usage? = nil
    var codexEnvironmentManager: CodexEnvironmentManager? = nil
    var localSessionUsage: LocalSessionUsageOverview? = nil
    var tasksUsingAccount: ((ProviderConnection) -> AccountTaskCount)? = nil
    var moveTasks: ((ProviderConnection, ProviderConnection) -> Void)? = nil
    var fixtureSnapshots: [HarnessAccountSnapshot]? = nil
    var fixtureLogin: (HarnessKind, AccountInteractiveCommand)? = nil
}

struct SettingsCenterView: View {
    @Environment(\.dismiss) private var dismiss
    let notificationCenter: any SystemNotificationCenter
    let connectors: ConnectorCenter?
    let vault: VaultCenter?
    let accounts: SettingsAccountsContext?
    let remote: RemoteControlService?
    let cliUpdates: CLIUpdateCenter?
    let instructions: YardletInstructionsStore?
    let evaluation: RoutingEvaluationStore?
    let usage: SettingsUsageContext?
    let lidHelper: LidSleepHelper?
    let launchAtLogin: LaunchAtLogin?
    let remoteHost: RemoteHostModel?
    let externalAgents: ExternalAgentBridge?
    let windowRoute: SettingsWindowRoute?
    private let initialSectionRawValue: String?
    @State private var section: SettingsSection
    @State private var focusedSection: SettingsSection?
    @State private var searchText = ""
    @State private var selectedResultID: String?
    @FocusState private var isSearchFocused: Bool
    @State private var visit: SettingsVisit?
    @State private var highlightedAnchor: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appliedInitialRemoteSection = false
    @State private var pendingRemoteConfirmation: RemoteHostSettingsProjection.Confirmation?
    @FocusState private var isSectionListFocused: Bool
    @State private var notifications: SystemNotificationSettingsModel
    @State private var accountCenter: AccountCenterModel
    @State private var hasShownConnectionSection = false
    @State private var addingAccount = false
    private let opensAddingAccount: Bool
    @State private var setupExpanded = false
    @AppStorage(YardletPreferenceKeys.appearance) private var appearanceRawValue =
        YardletAppearancePreference.system.rawValue
    @State private var shortcutEditor: ShortcutEditor
    @State private var themeDraft: AppearanceThemeDraft
    @AppStorage(YardletPreferenceKeys.interfaceSize) private var interfaceSizeRawValue =
        YardletInterfaceSizePreference.standard.rawValue
    @AppStorage(CodeFontPreference.nameKey) private var codeFontName = ""
    @AppStorage(CodeFontPreference.sizeKey) private var codeFontSize = String(CodeFontPreference.standardSize)
    @State private var codeFontFamilies: [String] = []
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(PersonalAgentNotificationPreference.key) private var notifiesPersonalAgentMessages = true
    @AppStorage(MailboxPreference.key) private var showsMailbox = false
    @AppStorage(MailboxPreference.notificationsKey) private var notifiesNewMail = true
    @AppStorage(TaskNotificationKind.turnEndedKey) private var turnCompletionNotifications =
        TurnCompletionNotifications.whenNotShown.rawValue
    @AppStorage(NotificationSound.key) private var notificationSound = NotificationSound.standard
    @AppStorage(SendShortcut.preferenceKey) private var sendShortcut = SendShortcut.return
    @AppStorage(MemorySaverPreference.key) private var savesMemory = true
    @AppStorage(MemorySaverPreference.levelKey) private var memorySaverLevel = BrowserMemorySaver.Level.balanced
    @AppStorage(LidClosedWorkPreference.key) private var keepsWorkingWithLidClosed = false
    @State private var language = AppLanguagePreference.stored()
    @State private var followedRequest: SettingsWindowRequest?
    @Environment(\.yardletRelaunch) private var relaunch
    @Environment(\.yardletSparkle) private var sparkle

    let size: CGSize

    static let preferredSize = CGSize(width: 820, height: 620)

    static func fittingSize(in window: CGSize, margin: CGFloat = 24) -> CGSize {
        guard window.width > 0, window.height > 0 else { return preferredSize }
        return CGSize(width: max(560, min(preferredSize.width, window.width - margin * 2)),
                      height: max(440, min(preferredSize.height, window.height - margin * 2)))
    }

    init(
        size: CGSize = SettingsCenterView.preferredSize,
        initialSection: String? = nil,
        destination: SettingsDestination? = nil,
        notificationCenter: any SystemNotificationCenter = LocalSystemNotificationCenter(),
        connectors: ConnectorCenter? = nil,
        vault: VaultCenter? = nil,
        accounts: SettingsAccountsContext? = nil,
        remote: RemoteControlService? = nil,
        cliUpdates: CLIUpdateCenter? = nil,
        instructions: YardletInstructionsStore? = nil,
        evaluation: RoutingEvaluationStore? = nil,
        usage: SettingsUsageContext? = nil,
        lidHelper: LidSleepHelper? = nil,
        launchAtLogin: LaunchAtLogin? = nil,
        remoteHost: RemoteHostModel? = nil,
        externalAgents: ExternalAgentBridge? = nil,
        themeDraft: AppearanceThemeDraft? = nil,
        shortcutEditor: ShortcutEditor? = nil,
        windowRoute: SettingsWindowRoute? = nil
    ) {
        _shortcutEditor = State(initialValue: shortcutEditor ?? ShortcutEditor())
        _themeDraft = State(initialValue: themeDraft ?? AppearanceThemeDraft())
        self.size = size
        self.connectors = connectors
        self.vault = vault
        self.accounts = accounts
        self.remote = remote
        self.cliUpdates = cliUpdates
        self.instructions = instructions
        self.evaluation = evaluation
        self.usage = usage
        self.lidHelper = lidHelper
        self.launchAtLogin = launchAtLogin
        self.remoteHost = remoteHost
        self.externalAgents = externalAgents
        self.windowRoute = windowRoute
        let requestedSection = destination?.section.rawValue ?? initialSection
        let initialSection = windowRoute == nil ? requestedSection : SettingsWindowMemory.initialSection(
            requested: requestedSection, remote: remoteHost != nil, in: .yardlet)
        self.initialSectionRawValue = initialSection
        self.notificationCenter = notificationCenter
        _notifications = State(initialValue: SystemNotificationSettingsModel(center: notificationCenter))
        let available = remoteHost.map { RemoteHostSettingsProjection.availableSections($0.hostSettings, offersAccounts: $0.offersHostAccounts) }
            ?? SettingsSection.available(
                hasAccounts: accounts != nil, hasConnectors: connectors != nil, hasVault: vault != nil,
                hasRemote: remote != nil, hasYardletAccount: remote?.relayURL != nil, hasCLIUpdates: cliUpdates != nil,
                hasInstructions: instructions != nil, hasUsage: usage != nil)
        let resolvedSection = SettingsSection.initial(initialSection, available: available)
        _section = State(initialValue: resolvedSection)
        opensAddingAccount = resolvedSection == .accounts && (accounts?.startsAddingAccount ?? false)
        _addingAccount = State(initialValue: opensAddingAccount)
        _visit = State(initialValue: destination?.anchor.map(SettingsVisit.init))
        if let query = destination?.shortcutQuery { _shortcutEditor.wrappedValue.query = query }
        _accountCenter = State(initialValue: AccountCenterModel(
            connections: accounts?.connections ?? ProviderConnectionStore(),
            codexEnvironmentManager: accounts?.codexEnvironmentManager))
    }

    private var isRemoteWritable: Bool {
        guard let remoteHost else { return true }
        return remoteHost.hostSettings?.writable == true
    }

    var body: some View {
        if let windowRoute {
            settingsBehavior(windowLayout(windowRoute))
                .settingsWindowFollowing(windowRoute, section: section,
                                         remembersSection: remoteHost == nil || appliedInitialRemoteSection,
                                         isBusy: accountCenter.loginController.isRunning, onRequest: follow)
        } else {
            settingsBehavior(legacyLayout)
        }
    }

    private var legacyLayout: some View {
        VStack(spacing: 0) {
            HStack(spacing: ParitySpace.s12) {
                Text(L10n.string("Settings"))
                    .font(.parity(.control, weight: .semibold, scale: 1))
                Spacer()
                Button(L10n.string("Done")) { dismiss() }
                    .disabled(accountCenter.loginController.isRunning)
                    .help(accountCenter.loginController.isRunning ? L10n.string("Finish or cancel the sign-in first") : "")
                    .controlSize(.small)
            }
            .padding(.horizontal, ParitySpace.s16)
            .frame(height: ParityTheme.toolbarHeight)

            Rectangle().fill(ParityTheme.separator).frame(height: 1)

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    searchField
                        .padding(.horizontal, SettingsMetrics.listInset)
                        .padding(.top, SettingsMetrics.listInset)
                    if isSearching {
                        searchResultList
                    } else {
                        sectionList
                    }
                }
                .disabled(accountCenter.loginController.isRunning)
                .frame(width: Self.sidebarWidth)
                .background(ParityTheme.sidebar)

                Rectangle()
                    .fill(ParityTheme.separator)
                    .frame(width: 1)

                Group {
                    if section == .keyboardShortcuts {
                        VStack(alignment: .leading, spacing: SettingsMetrics.headerSpacing) {
                            detailHeader
                            KeyboardShortcutsSettings(editor: shortcutEditor)
                        }
                        .padding(SettingsMetrics.pageInset)
                    } else if section.isConnectionSection, let accounts {
                        VStack(alignment: .leading, spacing: 0) {
                            detailHeader.padding(.horizontal, SettingsMetrics.pageInset).padding(.top, SettingsMetrics.pageInset)
                            connectionContent(accounts)
                        }
                    } else if section.isConnectionSection, let remoteHost {
                        VStack(alignment: .leading, spacing: 0) {
                            detailHeader.padding(.horizontal, SettingsMetrics.pageInset).padding(.top, SettingsMetrics.pageInset)
                            if section == .harnesses {
                                remoteHost.harnessesSettingsSectionView()
                            } else {
                                remoteHost.accountsSettingsSectionView()
                            }
                        }
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(alignment: .leading, spacing: SettingsMetrics.headerSpacing) {
                                    detailHeader
                                    if let remoteHost, let hostSettings = remoteHost.hostSettings, !hostSettings.writable {
                                        Text(RemoteHostSettingsProjection.permissionNote(hostName: remoteHost.name))
                                            .font(SettingsMetrics.detailFont)
                                            .foregroundStyle(.secondaryText)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    if let error = remoteHost?.commandError {
                                        Text(error)
                                            .font(SettingsMetrics.detailFont)
                                            .foregroundStyle(ParityTheme.warningText)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    detail
                                }
                                .padding(SettingsMetrics.pageInset)
                                .padding(.bottom, SettingsMetrics.pageBottomInset)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .task(id: visit) {
                                guard let anchor = visit?.anchor else { return }
                                try? await Task.sleep(for: .milliseconds(60))
                                withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
                                    proxy.scrollTo(anchor, anchor: .center)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .environment(\.settingsHighlight, highlightedAnchor)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(ParityTheme.canvas)
    }

    private func settingsBehavior<Content: View>(_ content: Content) -> some View {
        content
            .modalKeyboardScope(isBusy: accountCenter.loginController.isRunning, back: {
                if !searchText.isEmpty {
                    searchText = ""
                    return true
                }
                guard addingAccount, !accountCenter.loginController.isRunning else { return false }
                addingAccount = false
                setupExpanded = false
                return true
            }, dismiss: { closeSettings() })
            .modalShortcut(MacShortcut.conversationFind.binding) { isSearchFocused = true }
            .modalInitialFocus(opensAddingAccount ? $isSectionListFocused : $isSearchFocused)
            .task { focusedSection = section }
            .task(id: visit) {
                guard let anchor = visit?.anchor else { return }
                try? await Task.sleep(for: .milliseconds(60))
                highlightedAnchor = anchor
                try? await Task.sleep(for: .seconds(1.6))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { highlightedAnchor = nil }
            }
            .onChange(of: searchText) { _, _ in selectedResultID = nil }
            .task(id: section) {
                if section == .notifications { await notifications.refresh() }
                if section == .appearance, codeFontFamilies.isEmpty { codeFontFamilies = YardletCodeFont.installedFamilies() }
            }
            .onChange(of: section, initial: true) { _, value in
                focusedSection = value
                if value.isConnectionSection { hasShownConnectionSection = true }
                if value != .accounts { addingAccount = false; setupExpanded = false }
                if !accountCenter.loginController.isRunning { accountCenter.closeConsole() }
            }
            .onChange(of: remoteHost?.hostSettings != nil, initial: true) { _, hasSettings in
                guard hasSettings, !appliedInitialRemoteSection else { return }
                appliedInitialRemoteSection = true
                let requested = remoteHost?.requestedSettingsSection ?? initialSectionRawValue
                if let requested, let target = SettingsSection(rawValue: requested), sections.contains(target) {
                    section = target
                    focusedSection = target
                }
            }
            .alert(
                pendingRemoteConfirmation?.title ?? "",
                isPresented: Binding(
                    get: { pendingRemoteConfirmation != nil },
                    set: { if !$0 { pendingRemoteConfirmation = nil } }
                ),
                presenting: pendingRemoteConfirmation
            ) { confirmation in
                Button(L10n.string("Cancel"), role: .cancel) {
                    pendingRemoteConfirmation = nil
                }
                Button(L10n.string("Change")) {
                    pendingRemoteConfirmation = nil
                    guard let remoteHost else { return }
                    Task { await remoteHost.setHostSetting(confirmation.settingID, value: confirmation.value, confirmed: true) }
                }
            } message: { confirmation in
                Text(confirmation.message)
            }
            .background {
                if let accounts {
                    Color.clear.modifier(ConnectionCenterLifecycle(
                        model: accountCenter,
                        connections: accounts.connections,
                        runtimeSelections: accounts.runtimeSelections,
                        isActive: hasShownConnectionSection,
                        initialHarness: accounts.initialHarness,
                        fixtureSnapshots: accounts.fixtureSnapshots,
                        fixtureLogin: accounts.fixtureLogin
                    ))
                }
            }
    }

    private func windowLayout(_ route: SettingsWindowRoute) -> some View {
        SettingsWindowLayout(title: section.title, subtitle: route.hostName) {
            windowSearchField
                .padding(.horizontal, SettingsWindowMetrics.sidebarInset)
                .padding(.bottom, SettingsWindowMetrics.sidebarInset)
            Group {
                if isSearching {
                    searchResultList
                } else {
                    sectionList
                }
            }
            .disabled(accountCenter.loginController.isRunning)
        } detail: {
            windowDetail
        }
    }

    private var windowSearchField: some View {
        DesignField(label: L10n.string("Search settings"), text: $searchText, prompt: L10n.string("Search"),
                    kind: .search, focus: $isSearchFocused)
            .onMacKeyPress(.nextItem) {
                moveSearchSelection(by: 1)
                return .handled
            }
            .onMacKeyPress(.previousItem) {
                moveSearchSelection(by: -1)
                return .handled
            }
            .onMacShortcutSubmit(.chooseItem) { openResult(selectedResult ?? searchResults.first) }
            .focusEffectDisabled()
            .disabled(accountCenter.loginController.isRunning)
    }

    private var windowDetail: some View {
        Group {
            if section == .keyboardShortcuts {
                KeyboardShortcutsSettings(editor: shortcutEditor)
                    .padding(.horizontal, SettingsWindowMetrics.pageInset)
                    .padding(.top, SettingsWindowMetrics.pageTopInset)
                    .padding(.bottom, SettingsMetrics.pageBottomInset)
            } else if section.isConnectionSection, let accounts {
                connectionContent(accounts)
            } else if section.isConnectionSection, let remoteHost {
                if section == .harnesses {
                    remoteHost.harnessesSettingsSectionView()
                } else {
                    remoteHost.accountsSettingsSectionView()
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: SettingsWindowMetrics.groupSpacing) {
                            remoteNotes
                            detail
                        }
                        .padding(.horizontal, SettingsWindowMetrics.pageInset)
                        .padding(.top, SettingsWindowMetrics.pageTopInset)
                        .padding(.bottom, ParitySpace.s32)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .task(id: visit) {
                        guard let anchor = visit?.anchor else { return }
                        try? await Task.sleep(for: .milliseconds(60))
                        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
                            proxy.scrollTo(anchor, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.settingsHighlight, highlightedAnchor)
    }

    @ViewBuilder private var remoteNotes: some View {
        if let remoteHost, let hostSettings = remoteHost.hostSettings, !hostSettings.writable {
            Text(RemoteHostSettingsProjection.permissionNote(hostName: remoteHost.name))
                .font(SettingsMetrics.detailFont)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let error = remoteHost?.commandError {
            Text(error)
                .font(SettingsMetrics.detailFont)
                .foregroundStyle(ParityTheme.statusBad)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func closeSettings() {
        if let windowRoute { windowRoute.close() } else { dismiss() }
    }

    private func follow(_ request: SettingsWindowRequest) {
        guard sections.contains(request.destination.section), !accountCenter.loginController.isRunning else { return }
        searchText = ""
        followedRequest = request
        open(request.destination)
        if request.destination.section == .accounts { addingAccount = request.startsAddingAccount }
    }

    private var accountsNeedAttention: Bool {
        let remoteStore = remoteHost.flatMap { $0.offersHostAccounts ? $0.remoteConnections : nil }
        guard let store = accounts?.connections ?? remoteStore else { return false }
        return SettingsSectionStatus.needsAttention(store.connections.compactMap { store.snapshots[$0.id]?.state })
    }

    @ViewBuilder private func sectionRow(_ item: SettingsSection) -> some View {
        if windowRoute != nil {
            SettingsWindowSectionRow(systemName: item.systemName, title: item.title, isSelected: item == section,
                                     needsAttention: item == .accounts && accountsNeedAttention) { choose(item) }
        } else {
            SettingsSectionRow(item: item, isSelected: item == section) { choose(item) }
        }
    }

    @ViewBuilder private func resultRow(_ item: SettingsSearchItem) -> some View {
        if windowRoute != nil {
            SettingsWindowResultRow(item: item, isSelected: item.id == selectedResultID) { openResult(item) }
        } else {
            SettingsSearchResultRow(item: item, isSelected: item.id == selectedResultID) { openResult(item) }
        }
    }

    @ViewBuilder private func accountRow(_ remote: RemoteControlService) -> some View {
        let summary = YardletAccountSettingsView.summary(remote)
        if windowRoute != nil {
            SettingsWindowAccountRow(summary: summary, isSelected: section == .yardletAccount) { choose(.yardletAccount) }
        } else {
            SettingsAccountSectionRow(summary: summary, isSelected: section == .yardletAccount) { choose(.yardletAccount) }
        }
    }

    private var listInsets: EdgeInsets {
        guard windowRoute != nil else {
            return EdgeInsets(top: SettingsMetrics.listInset, leading: SettingsMetrics.listInset,
                              bottom: SettingsMetrics.listInset, trailing: SettingsMetrics.listInset)
        }
        return EdgeInsets(top: 0, leading: SettingsWindowMetrics.sidebarInset,
                          bottom: SettingsWindowMetrics.sidebarInset, trailing: SettingsWindowMetrics.sidebarInset)
    }

    private var sections: [SettingsSection] {
        if let remoteHost {
            return RemoteHostSettingsProjection.availableSections(remoteHost.hostSettings, offersAccounts: remoteHost.offersHostAccounts)
        }
        return SettingsSection.available(hasAccounts: accounts != nil, hasConnectors: connectors != nil, hasVault: vault != nil,
                                         hasRemote: remote != nil, hasYardletAccount: remote?.relayURL != nil,
                                         hasCLIUpdates: cliUpdates != nil, hasInstructions: instructions != nil,
                                         hasUsage: usage != nil)
    }

    static let sidebarWidth: CGFloat = 220

    private var sectionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                let sections = sections
                if sections.contains(.yardletAccount), let remote {
                    accountRow(remote)
                }
                ForEach(SettingsSection.Group.allCases, id: \.self) { group in
                    let members = sections.filter { $0.group == group }
                    if !members.isEmpty {
                        if windowRoute != nil {
                            SettingsWindowGroupHeading(title: group.title)
                        } else {
                            Text(group.title)
                                .font(.parity(.caption, weight: .semibold, scale: 1))
                                .foregroundStyle(.secondaryText)
                                .padding(.horizontal, SettingsMetrics.listRowInset)
                                .padding(.top, ParitySpace.s12)
                                .padding(.bottom, ParitySpace.s4)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(members) { item in
                            sectionRow(item)
                        }
                    }
                }
            }
            .padding(listInsets)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isSectionListFocused)
        .accessibilityLabel(L10n.string("Settings sections"))
        .accessibilityValue(section.title)
        .onMacKeyPress(.nextItem) {
            moveSection(by: 1)
            return .handled
        }
        .onMacKeyPress(.previousItem) {
            moveSection(by: -1)
            return .handled
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondaryText)
                .accessibilityHidden(true)
            TextField(designPrompt: L10n.string("Search"), text: $searchText)
                .textFieldStyle(.plain)
                .font(.parity(.control, scale: 1))
                .focused($isSearchFocused)
                .accessibilityLabel(L10n.string("Search settings"))
                .onMacKeyPress(.nextItem) {
                    moveSearchSelection(by: 1)
                    return .handled
                }
                .onMacKeyPress(.previousItem) {
                    moveSearchSelection(by: -1)
                    return .handled
                }
                .onMacShortcutSubmit(.chooseItem) { openResult(selectedResult ?? searchResults.first) }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondaryText)
                .parityPointer()
                .accessibilityLabel(L10n.string("Clear search"))
            }
        }
        .padding(.horizontal, SettingsMetrics.listRowInset)
        .frame(height: 28)
        .background(ParityTheme.input, in: RoundedRectangle(cornerRadius: ParityRadius.control))
        .overlay { RoundedRectangle(cornerRadius: ParityRadius.control).stroke(ParityTheme.separator) }
        .focusEffectDisabled()
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchResults: [SettingsSearchItem] {
        SettingsSearch.listed(searchText, in: searchItems)
    }

    private var selectedResult: SettingsSearchItem? {
        selectedResultID.flatMap { id in searchResults.first { $0.id == id } }
    }

    private var searchResultList: some View {
        let results = searchResults
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if results.isEmpty {
                        Text(L10n.string("No matching settings"))
                            .font(SettingsMetrics.detailFont)
                            .foregroundStyle(.secondaryText)
                            .padding(.horizontal, SettingsMetrics.listRowInset)
                            .padding(.top, ParitySpace.s8)
                    }
                    ForEach(results) { item in
                        resultRow(item)
                            .id(item.id)
                    }
                }
                .padding(listInsets)
            }
            .onChange(of: selectedResultID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Search results"))
    }

    private var searchItems: [SettingsSearchItem] {
        let settings: [(setting: YardletSetting, target: YardletSetting)]
        if let remoteHost {
            let values = remoteHost.hostSettings?.values ?? [:]
            settings = YardletSettingCatalog.all.compactMap { setting in
                guard values[setting.id] != nil else { return nil }
                let parent = setting.shownWhileOn.flatMap(YardletSettingCatalog.setting)
                return (setting, parent?.section == setting.section ? parent! : setting)
            }
        } else {
            let context = settingsContext
            settings = YardletSettingCatalog.all.compactMap { setting in setting.target(in: context).map { (setting, $0) } }
        }
        return SettingsSearch.items(sections: sections, settings: settings, pageItems: SettingsSearch.pageItems,
                                    commands: remoteHost == nil ? KeyboardShortcutsSettings.searchItems : [])
    }

    private func moveSearchSelection(by offset: Int) {
        guard isSearching else {
            moveSection(by: offset)
            return
        }
        let results = searchResults
        guard !results.isEmpty else { return }
        let current = selectedResultID.flatMap { id in results.firstIndex { $0.id == id } }
        let next = current.map { min(max($0 + offset, 0), results.count - 1) } ?? (offset > 0 ? 0 : results.count - 1)
        openResult(results[next])
    }

    private func openResult(_ item: SettingsSearchItem?) {
        guard let item else { return }
        selectedResultID = item.id
        open(item.destination)
    }

    private func open(_ destination: SettingsDestination) {
        guard sections.contains(destination.section), !accountCenter.loginController.isRunning else { return }
        keepNavigatedRemoteSection()
        section = destination.section
        focusedSection = destination.section
        if let query = destination.shortcutQuery { shortcutEditor.query = query }
        visit = destination.anchor.map(SettingsVisit.init)
    }

    private var effectiveUsage: SettingsUsageContext? {
        if let usage { return usage }
        guard let remoteHost, let remoteUsage = remoteHost.hostSettings?.usage else { return nil }
        return SettingsUsageContext(
            overview: { RemoteHostSettingsProjection.tokenUsageOverview(remoteHost.hostSettings?.usage ?? remoteUsage) },
            isCounting: { (remoteHost.hostSettings?.usage ?? remoteUsage).isCounting },
            limitsCheckedAt: { (remoteHost.hostSettings?.usage ?? remoteUsage).limitsCheckedAt.map(RemoteHostSettingsProjection.date) }
        )
    }

    private func connectionContent(_ accounts: SettingsAccountsContext) -> some View {
        ConnectionCenterContent(
            tab: section == .harnesses ? .harnesses : .accounts,
            model: accountCenter,
            runtimeSelections: accounts.runtimeSelections,
            connections: accounts.connections,
            harnessUsage: accounts.harnessUsage,
            initialHarness: followedRequest == nil ? accounts.initialHarness : followedRequest?.harness,
            addingAccount: $addingAccount,
            setupExpanded: $setupExpanded,
            isFixture: accounts.fixtureSnapshots != nil,
            localSessionUsage: accounts.localSessionUsage,
            tasksUsingAccount: accounts.tasksUsingAccount,
            moveTasks: accounts.moveTasks,
            onFinish: {}
        )
        .id(ConnectionContentID(section: section, request: followedRequest?.id))
    }

    private func choose(_ item: SettingsSection) {
        guard !accountCenter.loginController.isRunning else { return }
        keepNavigatedRemoteSection()
        section = item
        isSectionListFocused = true
    }

    private func keepNavigatedRemoteSection() {
        if windowRoute != nil, remoteHost != nil { appliedInitialRemoteSection = true }
    }

    private func moveSection(by offset: Int) {
        guard let targetID = SettingsSectionNavigationProjection.targetSectionID(
            in: sections.map(\.rawValue),
            focusedID: focusedSection?.rawValue,
            offset: offset
        ), let target = SettingsSection(rawValue: targetID),
              !accountCenter.loginController.isRunning else { return }
        keepNavigatedRemoteSection()
        section = target
        focusedSection = target
    }

    private var detailHeader: some View {
        Text(section.title)
            .font(.parity(.section, scale: 1))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var detail: some View {
        if let remoteHost, remoteHost.hostSettings == nil {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            switch section {
            case .yardletAccount:
                if let remote { YardletAccountSettingsView(service: remote) }
            case .general:
                let rows = catalogRows(in: .general)
                VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
                    ForEach(GeneralSettingsGroup.allCases, id: \.self) { group in
                        let members = rows.filter { $0.generalGroup == group }
                        if !members.isEmpty {
                            SettingsGroup(title: group.title) {
                                ForEach(Array(members.enumerated()), id: \.element.id) { index, setting in
                                    if index > 0 { Divider() }
                                    generalRow(setting)
                                }
                            }
                        }
                    }
                }
                .disabled(!isRemoteWritable)
            case .browser:
                let rows = catalogRows(in: .browser)
                VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
                    SettingsGroup {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, setting in
                            if index > 0 { Divider() }
                            generalRow(setting)
                        }
                    }
                    .disabled(!isRemoteWritable)
                    if remoteHost == nil, MacBrowserHost.isAvailable { BrowserProfilesSettings() }
                }
            case .keyboardShortcuts:
                EmptyView()
            case .appearance:
                appearanceDetail
            case .notifications:
                notificationDetail
            case .instructions:
                if let instructions {
                    YardletInstructionsSettingsView(store: instructions, evaluation: evaluation)
                } else if let remoteHost, let remoteInstructions = remoteHost.hostSettings?.instructions {
                    YardletInstructionsSettingsView(remote: .init(
                        state: remoteInstructions,
                        isEnabled: remoteHost.hostSettingValue(.yardletInstructions) == YardletSetting.on,
                        isEvaluationEnabled: remoteHost.hostSettingValue(.dailyEvaluation) == YardletSetting.on,
                        onSetEnabled: { requestRemoteSettingChange(.yardletInstructions, to: $0 ? YardletSetting.on : YardletSetting.off) },
                        onChangeText: { remoteHost.scheduleHostInstructionsSave($0) },
                        onSetEvaluationEnabled: { requestRemoteSettingChange(.dailyEvaluation, to: $0 ? YardletSetting.on : YardletSetting.off) },
                        awayNote: remoteHost.awayInstructionsNote
                    ))
                    .disabled(!isRemoteWritable)
                }
            case .connectors:
                if let connectors {
                    VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
                        ConnectorSettingsView(center: connectors)
                        if let externalAgents { ExternalAgentBridgeSettings(bridge: externalAgents) }
                    }
                } else if let remoteHost {
                    remoteHost.connectorsSettingsSectionView()
                }
            case .vault:
                if let vault { VaultSettingsView(vault: vault) }
            case .remote:
                if let remote { RemoteSettingsView(service: remote) }
            case .cliUpdates:
                if let cliUpdates {
                    CLIUpdateSettingsView(center: cliUpdates, runtimes: accounts?.runtimeSelections)
                } else if let remoteHost, let remoteCLI = remoteHost.hostSettings?.cliUpdates {
                    CLIUpdateSettingsView(remote: .init(
                        state: remoteCLI,
                        isAutoUpdateEnabled: remoteHost.hostSettingValue(.cliAutomaticUpdates) == YardletSetting.on,
                        onSetAutoUpdate: { requestRemoteSettingChange(.cliAutomaticUpdates, to: $0 ? YardletSetting.on : YardletSetting.off) },
                        onCheck: { harness in Task { await remoteHost.performHostCLIUpdate(action: "check", harness: harness.rawValue) } },
                        onUseNewest: { harness in Task { await remoteHost.performHostCLIUpdate(action: "useNewest", harness: harness.rawValue) } }
                    ))
                    .disabled(!isRemoteWritable)
                }
            case .usage:
                if let usage = effectiveUsage {
                    let rows = remoteHost != nil
                        ? RemoteHostSettingsProjection.usageRows(remoteHost?.hostSettings)
                        : YardletSettingCatalog.rows(in: .usage, context: settingsContext)
                    TokenUsagePage(
                        overview: usage.overview, isCounting: usage.isCounting, limitsCheckedAt: usage.limitsCheckedAt,
                        switchRow: AnyView(VStack(spacing: 0) {
                            Divider()
                            ForEach(rows) { setting in
                                preferenceRow(setting)
                            }
                        }.disabled(!isRemoteWritable)))
                }
            case .accounts, .harnesses:
                EmptyView()
            }
        }
    }

    private func catalogRows(in section: SettingsSection) -> [YardletSetting] {
        remoteHost != nil
            ? RemoteHostSettingsProjection.rows(in: section, remoteHost?.hostSettings)
            : YardletSettingCatalog.rows(in: section, context: settingsContext)
    }

    private var settingsContext: YardletSettingsContext {
        YardletSettingsContext(
            vault: vault, remote: remote, cliUpdates: cliUpdates, instructions: instructions, evaluation: evaluation,
            connections: accounts?.connections, hasConnectors: connectors != nil, hasUsage: usage != nil,
            lidHelper: lidHelper,
            updateChecks: sparkle.map { sparkle in
                YardletSettingSwitch(get: { sparkle.checksAutomatically }, set: { sparkle.checksAutomatically = $0 })
            },
            launchAtLogin: launchAtLogin)
    }

    private func requestRemoteSettingChange(_ setting: YardletSetting, to value: String) {
        guard let remoteHost, remoteHost.hostSettings?.writable == true else { return }
        let current = remoteHost.hostSettingValue(setting)
        guard current != value else { return }
        remoteHost.commandError = nil
        if let confirmation = RemoteHostSettingsProjection.confirmation(for: setting, from: current, to: value) {
            pendingRemoteConfirmation = confirmation
        } else {
            Task { await remoteHost.setHostSetting(setting.id, value: value, confirmed: false) }
        }
    }

    @ViewBuilder
    private func preferenceRow(_ setting: YardletSetting) -> some View {
        let hint = setting.hint(keys: sendShortcut)
        if let remoteHost {
            SettingsPreferenceRow(
                setting: setting,
                hint: hint,
                remoteValue: remoteHost.hostSettingValue(setting),
                onSelectRemote: { requestRemoteSettingChange(setting, to: $0) }
            )
        } else {
            SettingsPreferenceRow(setting: setting, hint: hint, context: settingsContext)
        }
    }

    @ViewBuilder
    private func generalRow(_ setting: YardletSetting) -> some View {
        switch setting.id {
        case YardletSetting.language.id:
            languageRow(setting)
        case YardletSetting.hideKeysAndTokens.id:
            if let vault {
                CredentialHidingRow(vault: vault, setting: setting)
            } else if let remoteHost {
                let isAllowedBuild = remoteHost.hostSettings?.credentialHidingAllowedBuild ?? false
                CredentialHidingContentRow(
                    setting: setting,
                    hidesCredentials: remoteHost.hostSettingValue(setting) == YardletSetting.on,
                    isAllowedBuild: isAllowedBuild,
                    fixedNote: RemoteHostSettings.keyHidingNote(remoteHost.hostSettings),
                    onToggle: { hides in
                        requestRemoteSettingChange(setting, to: hides ? YardletSetting.on : YardletSetting.off)
                    }
                )
            }
        case YardletSetting.launchAtLogin.id:
            if let launchAtLogin { launchAtLoginRow(launchAtLogin, setting: setting) }
        case YardletSetting.keepWorkingWithLidClosed.id:
            if let lidHelper {
                lidClosedWorkRow(lidHelper, setting: setting)
            } else if let remoteHost {
                remoteLidClosedWorkRow(remoteHost, setting: setting)
            }
        case YardletSetting.memorySaver.id:
            memorySaverRow(setting)
        case YardletSetting.checkForUpdates.id:
            if let sparkle { updateChecksRow(sparkle, setting: setting) }
        default:
            preferenceRow(setting)
        }
    }

    private func languageRow(_ setting: YardletSetting) -> some View {
        SettingsRow(setting: setting) {
            HStack(spacing: ParitySpace.s8) {
                if let relaunch, language.changesShownLanguage() {
                    Button(L10n.string("Relaunch")) {
                        closeSettings()
                        relaunch()
                    }
                    .controlSize(.small)
                }
                let selection = Binding(get: { language }, set: { language = $0; AppLanguagePreference.store($0) })
                SettingsChoice(label: setting.title, options: AppLanguagePreference.availableCases,
                               selection: selection, title: \.title) {
                    Picker(setting.title, selection: selection) {
                        ForEach(AppLanguagePreference.availableCases) { preference in
                            Text(preference.title).tag(preference)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .controlSize(.small)
                }
            }
        }
    }

    private func updateChecksRow(_ sparkle: YardletSparkle, setting: YardletSetting) -> some View {
        SettingsRow(setting: setting) {
            Toggle(setting.title, isOn: Binding(
                get: { sparkle.checksAutomatically },
                set: { sparkle.checksAutomatically = $0 }))
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
        }
    }

    private var appearanceDetail: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
            if windowRoute != nil { SettingsThemeSwatches(model: themeDraft) }
            SettingsGroup {
                SettingsRow(setting: .theme) {
                    SettingsChoice(label: YardletSetting.theme.title,
                                   options: YardletAppearancePreference.allCases.map(\.rawValue),
                                   selection: $appearanceRawValue, prefersSegments: true,
                                   title: { YardletAppearancePreference(rawValue: $0)?.title ?? $0 }) {
                        Picker(YardletSetting.theme.title, selection: $appearanceRawValue) {
                            ForEach(YardletAppearancePreference.allCases) { preference in
                                Text(preference.title).tag(preference.rawValue)
                            }
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                }
                Divider()
                SettingsRow(setting: .interfaceSize) {
                    SettingsChoice(label: YardletSetting.interfaceSize.title,
                                   options: YardletInterfaceSizePreference.allCases.map(\.rawValue),
                                   selection: $interfaceSizeRawValue,
                                   title: { YardletInterfaceSizePreference(rawValue: $0)?.title ?? $0 }) {
                        Picker(YardletSetting.interfaceSize.title, selection: $interfaceSizeRawValue) {
                            ForEach(YardletInterfaceSizePreference.allCases) { preference in
                                Text(preference.title).tag(preference.rawValue)
                            }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
            }
            AppearanceThemeEditor(model: themeDraft)
            SettingsGroup { codeFontDetail }
        }
    }

    private var codeFontDetail: some View {
        let setting = YardletSetting.codeFontSize
        let codeFont = YardletCodeFont(name: codeFontFamilies.contains(codeFontName) ? codeFontName : "",
                                       points: CodeFontPreference.size(codeFontSize))
        return VStack(alignment: .leading, spacing: 0) {
            SettingsRow(title: L10n.string("Code font"), detail: setting.detail, anchor: setting.id) {
                HStack(spacing: ParitySpace.s8) {
                    let family = Binding(get: { codeFont.name }, set: { codeFontName = $0 })
                    SettingsChoice(label: L10n.string("Code font"), options: [""] + codeFontFamilies, selection: family,
                                   title: { $0.isEmpty ? L10n.string("System") : $0 }) {
                        Picker(L10n.string("Code font"), selection: family) {
                            Text(L10n.string("System")).tag("")
                            if !codeFontFamilies.isEmpty { Divider() }
                            ForEach(codeFontFamilies, id: \.self) { family in
                                Text(family).tag(family)
                            }
                        }
                        .labelsHidden().fixedSize()
                    }
                    let points = Binding(get: { String(codeFont.points) }, set: { codeFontSize = $0 })
                    SettingsChoice(label: setting.title, options: setting.choices.map(\.value), selection: points,
                                   title: { value in setting.choices.first { $0.value == value }?.title ?? value }) {
                        Picker(setting.title, selection: points) {
                            ForEach(setting.choices, id: \.value) { choice in
                                Text(choice.title).tag(choice.value)
                            }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
            }
            Text(TranscriptCodeBlock.highlighted(Self.codeFontSample, language: "swift", isDark: colorScheme == .dark))
                .font(codeFont.font(ofSize: codeFont.size(12.5, scale: interfaceScale))).fontDesign(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(ParitySpace.s12)
                .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: ParityRadius.row))
                .padding(.bottom, SettingsMetrics.rowVerticalPadding)
                .accessibilityHidden(true)
        }
    }

    private static let codeFontSample = """
        func greet(_ name: String) -> String {
            return "Hello, \\(name)!"
        }
        """

    private var savesMemoryBinding: Binding<Bool> {
        guard let remoteHost else { return $savesMemory }
        return Binding(
            get: { remoteHost.hostSettingValue(.memorySaver) == YardletSetting.on },
            set: { requestRemoteSettingChange(.memorySaver, to: $0 ? YardletSetting.on : YardletSetting.off) }
        )
    }

    private var memorySaverLevelBinding: Binding<BrowserMemorySaver.Level> {
        guard let remoteHost else { return $memorySaverLevel }
        return Binding(
            get: {
                BrowserMemorySaver.Level(rawValue: remoteHost.hostSettingValue(.memorySaverLevel)) ?? .balanced
            },
            set: { requestRemoteSettingChange(.memorySaverLevel, to: $0.rawValue) }
        )
    }

    private func memorySaverRow(_ setting: YardletSetting) -> some View {
        let isOn = savesMemoryBinding.wrappedValue
        return VStack(alignment: .leading, spacing: 0) {
            SettingsRow(setting: setting) {
                Toggle(setting.title, isOn: savesMemoryBinding)
                    .labelsHidden()
                    .toggleStyle(.paritySwitch)
                    .controlSize(.small)
            }
            if isOn {
                Picker(YardletSetting.memorySaverLevel.title, selection: memorySaverLevelBinding) {
                    ForEach(BrowserMemorySaver.Level.allCases) { level in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(level.title).font(SettingsMetrics.titleFont)
                            Text(level.detail)
                                .font(SettingsMetrics.detailFont)
                                .foregroundStyle(.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.bottom, ParitySpace.s8)
                        .tag(level)
                    }
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                .padding(.bottom, SettingsMetrics.rowVerticalPadding)
            }
        }
    }

    private func lidClosedWorkRow(_ helper: LidSleepHelper, setting: YardletSetting) -> some View {
        let note: String? = switch (helper.hasLoadedStatus, keepsWorkingWithLidClosed, helper.status) {
        case (true, true, .needsApproval): L10n.string("Allow Yardlet in the background in System Settings")
        case (true, true, .off): L10n.string("macOS did not add Yardlet's helper")
        case (true, true, .unavailable): L10n.string("Not available in this copy of Yardlet")
        default: nil
        }
        return SettingsRow(title: setting.title, detail: note, anchor: setting.id) {
            if helper.hasLoadedStatus, keepsWorkingWithLidClosed,
               helper.status == .needsApproval || helper.status == .off {
                Button(L10n.string("Open System Settings")) { helper.openSystemSettings() }
                    .controlSize(.small)
            }
            Toggle(setting.title, isOn: $keepsWorkingWithLidClosed)
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
        }
    }

    private func launchAtLoginRow(_ item: LaunchAtLogin, setting: YardletSetting) -> some View {
        SettingsRow(title: setting.title,
                    detail: item.status == .needsApproval ? L10n.string("Allow Yardlet in Login Items in System Settings") : nil,
                    anchor: setting.id) {
            if item.status == .needsApproval {
                Button(L10n.string("Open System Settings")) { item.openSystemSettings() }
                    .controlSize(.small)
            }
            Toggle(setting.title, isOn: Binding(get: { item.isOn == true }, set: { _ = item.set($0) }))
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
        }
        .onAppear { item.refresh() }
    }

    private func remoteLidClosedWorkRow(_ remoteHost: RemoteHostModel, setting: YardletSetting) -> some View {
        let isOn = remoteHost.hostSettingValue(setting) == YardletSetting.on
        let status = remoteHost.hostSettings?.lidHelperStatus
        let note: String? = switch (isOn, status) {
        case (true, "needsApproval"?): L10n.string("Allow Yardlet in the background in System Settings")
        case (true, "off"?): L10n.string("macOS did not add Yardlet's helper")
        case (true, "unavailable"?): L10n.string("Not available in this copy of Yardlet")
        default: nil
        }
        return SettingsRow(title: setting.title, detail: note, anchor: setting.id) {
            Toggle(setting.title, isOn: Binding(
                get: { isOn },
                set: { requestRemoteSettingChange(setting, to: $0 ? YardletSetting.on : YardletSetting.off) }
            ))
            .labelsHidden()
            .toggleStyle(.paritySwitch)
            .controlSize(.small)
        }
    }

    private var notificationDetail: some View {
        SettingsGroup {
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
            Divider()
            notificationMenuRow(.turnCompletionNotifications, selection: $turnCompletionNotifications)
            Divider()
            notificationSwitchRow(.approvalNotifications)
            Divider()
            notificationSwitchRow(.questionNotifications)
            Divider()
            notificationMenuRow(.notificationSound, selection: Binding(
                get: { NotificationSound.offered(notificationSound) },
                set: { sound in
                    notificationSound = sound
                    NotificationSoundPreview.play(sound)
                }))
            Divider()
            SettingsRow(setting: .personalAgentMessages) {
                Toggle(YardletSetting.personalAgentMessages.title, isOn: $notifiesPersonalAgentMessages)
                    .labelsHidden()
                    .toggleStyle(.paritySwitch)
                    .controlSize(.small)
            }
            if NewDesign.isOn ? YardletSetting.newMail.isShown(in: settingsContext) : showsMailbox {
                Divider()
                SettingsRow(setting: .newMail) {
                    Toggle(YardletSetting.newMail.title, isOn: $notifiesNewMail)
                        .labelsHidden()
                        .toggleStyle(.paritySwitch)
                        .controlSize(.small)
                }
            }
        }
    }

    private func notificationMenuRow(_ setting: YardletSetting, selection: Binding<String>) -> some View {
        SettingsRow(setting: setting) {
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

    private func notificationSwitchRow(_ setting: YardletSetting) -> some View {
        SettingsRow(setting: setting) {
            if case let .flag(key, defaultValue) = setting.storage {
                PreferenceSwitch(setting.title, key: key, defaultValue: defaultValue)
            }
        }
    }
}

private struct ConnectionContentID: Hashable {
    let section: SettingsSection
    let request: UUID?
}

private struct SettingsSectionRow: View {
    let item: SettingsSection
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: ParitySpace.s8) {
                Image(systemName: item.systemName)
                    .font(.parity(.control, scale: 1))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : .secondaryText)
                    .frame(width: 18)
                Text(item.title)
                    .font(.parity(.control, weight: isSelected ? .medium : .regular, scale: 1))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SettingsMetrics.listRowInset)
            .frame(height: 30)
            .background(isSelected ? ParityTheme.selectedFill : (isHovering ? ParityTheme.hoverFill : .clear),
                        in: RoundedRectangle(cornerRadius: ParityRadius.row))
            .contentShape(RoundedRectangle(cornerRadius: ParityRadius.row))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SettingsSearchResultRow: View {
    let item: SettingsSearchItem
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: ParitySpace.s8) {
                Image(systemName: item.section.systemName)
                    .font(.parity(.control, scale: 1))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : .secondaryText)
                    .frame(width: 18)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.parity(.control, weight: isSelected ? .medium : .regular, scale: 1))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if item.kind != .section {
                        Text(item.section.title)
                            .font(SettingsMetrics.detailFont)
                            .foregroundStyle(.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SettingsMetrics.listRowInset)
            .padding(.vertical, ParitySpace.s8)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(isSelected ? ParityTheme.selectedFill : (isHovering ? ParityTheme.hoverFill : .clear),
                        in: RoundedRectangle(cornerRadius: ParityRadius.row))
            .contentShape(RoundedRectangle(cornerRadius: ParityRadius.row))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.kind == .section ? "" : item.section.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct SettingsAccountSectionRow: View {
    let summary: String
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: ParitySpace.s8) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(.secondaryText)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(SettingsSection.yardletAccount.title)
                        .font(SettingsMetrics.titleFont)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(summary)
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, ParitySpace.s4)
            .frame(height: 46)
            .background(isSelected ? ParityTheme.selectedFill : (isHovering ? ParityTheme.hoverFill : .clear),
                        in: RoundedRectangle(cornerRadius: ParityRadius.row))
            .contentShape(RoundedRectangle(cornerRadius: ParityRadius.row))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SettingsSection.yardletAccount.title)
        .accessibilityValue(summary)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct CredentialHidingRow: View {
    @ObservedObject var vault: VaultCenter
    let setting: YardletSetting
    @State private var refusal: String?

    var body: some View {
        CredentialHidingContentRow(
            setting: setting,
            hidesCredentials: vault.hidesCredentials,
            isAllowedBuild: vault.isAllowedBuild,
            refusal: refusal,
            onToggle: { hides in Task { refusal = await vault.setHidesCredentials(hides) } }
        )
    }
}

private struct CredentialHidingContentRow: View {
    let setting: YardletSetting
    let hidesCredentials: Bool
    let isAllowedBuild: Bool
    var fixedNote = HostWords.keyHidingFixed
    var refusal: String?
    let onToggle: (Bool) -> Void

    var body: some View {
        SettingsRow(title: setting.title, detail: setting.detail,
                    notes: isAllowedBuild ? [refusal].compactMap(\.self) : [fixedNote],
                    anchor: setting.id, isProblem: isAllowedBuild && refusal != nil) {
            Toggle(setting.title, isOn: Binding(get: { hidesCredentials }, set: { onToggle($0) }))
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
                .disabled(!isAllowedBuild)
        }
    }
}

enum SettingsMetrics {
    static let titleFont = Font.parity(.control, weight: .medium, scale: 1)
    static let detailFont = Font.parity(.caption, scale: 1)
    static let groupTitleFont = Font.parity(.control, weight: .semibold, scale: 1)
    static let rowVerticalPadding = ParitySpace.s12
    static let groupHorizontalPadding = ParitySpace.s16
    static let groupTitleSpacing = ParitySpace.s8
    static let groupSpacing = ParitySpace.s24
    static let headerSpacing = ParitySpace.s16
    static let pageInset = ParitySpace.s20
    static let pageBottomInset = ParitySpace.s20
    static let listInset = ParitySpace.s12
    static let listRowInset = ParitySpace.s8
}

struct SettingsRowText: View {
    let setting: YardletSetting

    var body: some View {
        SettingsRowWords(title: setting.title, detail: setting.detail)
    }
}

struct SettingsRowWords: View {
    let title: String
    var detail: String?
    var notes: [String] = []
    var isProblem = false
    @Environment(\.settingsWindowStyle) private var isWindowStyle

    var body: some View {
        if isWindowStyle {
            SettingsWindowWords(title: title, detail: detail, notes: notes, isProblem: isProblem)
        } else {
            legacyBody
        }
    }

    private var legacyBody: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(SettingsMetrics.titleFont)
            ForEach(Array(([detail].compactMap { $0 } + notes).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    var notes: [String] = []
    var anchor: String?
    var isProblem = false
    @ViewBuilder let control: () -> Control
    @Environment(\.settingsWindowStyle) private var isWindowStyle

    init(title: String, detail: String? = nil, notes: [String] = [], anchor: String? = nil, isProblem: Bool = false,
         @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.detail = detail
        self.notes = notes
        self.anchor = anchor
        self.isProblem = isProblem
        self.control = control
    }

    init(setting: YardletSetting, notes: [String] = [], @ViewBuilder control: @escaping () -> Control) {
        self.init(title: setting.title, detail: setting.detail, notes: notes, anchor: setting.id, control: control)
    }

    var body: some View {
        if isWindowStyle {
            SettingsWindowRow {
                SettingsWindowWords(title: title, detail: detail, notes: notes, isProblem: isProblem)
            } control: {
                control()
            }
            .settingsAnchor(anchor)
        } else {
            legacyBody
        }
    }

    private var legacyBody: some View {
        HStack(alignment: .center, spacing: ParitySpace.s12) {
            SettingsRowWords(title: title, detail: detail, notes: notes)
            Spacer(minLength: ParitySpace.s12)
            HStack(spacing: ParitySpace.s8) { control() }
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .settingsAnchor(anchor)
    }
}

private struct SettingsHighlightKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension YardletSetting {
    func choiceTitle(_ value: String) -> String {
        choices.first { $0.value == value }?.title ?? value
    }
}

extension EnvironmentValues {
    var settingsHighlight: String? {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }
}

struct SettingsVisit: Equatable {
    let anchor: String
    let id = UUID()

    init(anchor: String) { self.anchor = anchor }
}

extension View {
    @ViewBuilder func settingsAnchor(_ anchor: String?) -> some View {
        if let anchor { modifier(SettingsAnchorModifier(anchor: anchor)) } else { self }
    }
}

private struct SettingsAnchorModifier: ViewModifier {
    let anchor: String
    @Environment(\.settingsHighlight) private var highlight

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: ParityRadius.row)
                    .fill(ParityTheme.accent.opacity(highlight == anchor ? 0.14 : 0))
                    .padding(.horizontal, -ParitySpace.s8)
                    .allowsHitTesting(false)
            }
            .id(anchor)
    }
}

struct SettingsGroup<Content: View>: View {
    var title: String?
    @ViewBuilder let content: () -> Content
    @Environment(\.settingsWindowStyle) private var isWindowStyle

    init(title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        if isWindowStyle {
            SettingsWindowGroup(title: title) { content() }
        } else {
            legacyBody
        }
    }

    private var legacyBody: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.groupTitleSpacing) {
            if let title {
                Text(title)
                    .font(SettingsMetrics.groupTitleFont)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, SettingsMetrics.groupHorizontalPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .parityCard()
        }
    }
}

private struct SettingsPreferenceRow: View {
    let setting: YardletSetting
    let hint: String?
    var remoteValue: String? = nil
    var onSelectRemote: ((String) -> Void)? = nil
    var context = YardletSettingsContext()

    var body: some View {
        SettingsRow(setting: setting) {
            control.modifier(SettingsHint(hint: hint))
        }
    }

    @ViewBuilder private var control: some View {
        if let remoteValue, let onSelectRemote {
            let label = setting.controlLabel ?? setting.title
            switch setting.storage {
            case .app where !setting.isSwitch:
                EmptyView()
            case .flag, .app:
                Toggle(label, isOn: Binding(
                    get: { remoteValue == YardletSetting.on },
                    set: { onSelectRemote($0 ? YardletSetting.on : YardletSetting.off) }
                ))
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
            case .choice:
                let selection = Binding(get: { remoteValue }, set: { onSelectRemote($0) })
                SettingsChoice(label: label, options: setting.choices.map(\.value), selection: selection,
                               prefersSegments: true, title: setting.choiceTitle) {
                    Picker(label, selection: selection) {
                        ForEach(setting.choices, id: \.value) { choice in
                            Text(choice.title).tag(choice.value)
                        }
                    }
                    .labelsHidden()
                    .settingsChoiceStyle(count: setting.choices.count)
                    .fixedSize()
                    .controlSize(.small)
                }
            }
        } else {
            switch setting.storage {
            case let .flag(key, defaultValue):
                PreferenceSwitch(setting.controlLabel ?? setting.title, key: key, defaultValue: defaultValue)
            case let .choice(key, defaultValue):
                PreferenceSegments(setting.controlLabel ?? setting.title, key: key, defaultValue: defaultValue,
                                   choices: setting.choices)
            case .app where setting.isSwitch:
                AppSettingSwitch(setting: setting, context: context)
            case .app:
                EmptyView()
            }
        }
    }
}

private struct AppSettingSwitch: View {
    let setting: YardletSetting
    let context: YardletSettingsContext
    @State private var isOn: Bool
    @State private var failure: String?

    init(setting: YardletSetting, context: YardletSettingsContext) {
        self.setting = setting
        self.context = context
        _isOn = State(initialValue: setting.value(in: context) == YardletSetting.on)
    }

    var body: some View {
        Toggle(setting.controlLabel ?? setting.title, isOn: Binding(get: { isOn }, set: { change($0) }))
            .labelsHidden()
            .toggleStyle(.paritySwitch)
            .controlSize(.small)
            .help(failure ?? "")
            .onReceive(NotificationCenter.default.publisher(for: AntigravityLiveSteer.didChangeNotification)) { _ in
                isOn = setting.value(in: context) == YardletSetting.on
            }
    }

    private func change(_ on: Bool) {
        Task { @MainActor in
            let failure = await setting.set(on ? YardletSetting.on : YardletSetting.off, in: context)
            self.failure = failure
            if failure == nil { isOn = on }
        }
    }
}

private struct SettingsHint: ViewModifier {
    let hint: String?

    func body(content: Content) -> some View {
        if let hint {
            content.help(hint).accessibilityHint(hint)
        } else {
            content
        }
    }
}

private struct PreferenceSwitch: View {
    let label: String
    @AppStorage private var isOn: Bool

    init(_ label: String, key: String, defaultValue: Bool) {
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

private struct PreferenceSegments: View {
    let label: String
    let choices: [YardletSetting.Choice]
    @AppStorage private var value: String

    init(_ label: String, key: String, defaultValue: String, choices: [YardletSetting.Choice]) {
        self.label = label
        self.choices = choices
        _value = AppStorage(wrappedValue: defaultValue, key)
    }

    var body: some View {
        SettingsChoice(label: label, options: choices.map(\.value), selection: $value, prefersSegments: true,
                       title: { value in choices.first { $0.value == value }?.title ?? value }) {
            Picker(label, selection: $value) {
                ForEach(choices, id: \.value) { choice in
                    Text(choice.title).tag(choice.value)
                }
            }
            .labelsHidden()
            .settingsChoiceStyle(count: choices.count)
            .fixedSize()
            .controlSize(.small)
        }
    }
}

private extension View {
    @ViewBuilder func settingsChoiceStyle(count: Int) -> some View {
        if count > 3 { pickerStyle(.menu) } else { pickerStyle(.segmented) }
    }
}

@MainActor
enum NotificationSoundPreview {
    private static var playing: NSSound?

    static func play(_ choice: String) {
        playing?.stop()
        playing = NotificationSound.systemSounds.contains(choice) ? NSSound(named: NSSound.Name(choice)) : nil
        playing?.play()
    }
}
