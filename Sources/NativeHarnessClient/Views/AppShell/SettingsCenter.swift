import SwiftUI
import YardletRemote

/// Where the window's account and harness entries open. Accounts and harnesses are Settings
/// sections; adding or connecting an account from a new task keeps its own sheet, which returns to
/// the task's draft when done.
enum ConnectionEntryRoute: Equatable {
    case settings(SettingsSection, harness: HarnessKind?)
    case accountSheet

    /// The sidebar's Connections entry and the account picker's Manage accounts.
    static func accounts(harness: HarnessKind? = nil, adds: Bool = false, connects: Bool = false) -> Self {
        adds || connects ? .accountSheet : .settings(.accounts, harness: harness)
    }

    static let harnesses = Self.settings(.harnesses, harness: nil)
}

/// What Settings › Usage draws: the overview the app reads anew in the page's body, whether counting is
/// on, and when the limits were last read.
struct SettingsUsageContext {
    var overview: () -> TokenUsageOverview
    var isCounting: () -> Bool
    var limitsCheckedAt: () -> Date?
}

/// What the Accounts and Harnesses sections need from the app.
struct SettingsAccountsContext {
    let runtimeSelections: RuntimeSelectionStore
    let connections: ProviderConnectionStore
    /// The harness the Accounts list opens filtered to.
    var initialHarness: HarnessKind? = nil
    /// Starts Settings › Harness Accounts in its Add Account step.
    var startsAddingAccount = false
    var harnessUsage: AccountHarnessScope.Usage? = nil
    var codexEnvironmentManager: CodexEnvironmentManager? = nil
    var localSessionUsage: LocalSessionUsageOverview? = nil
    /// The tasks on a saved account, archived ones included, so removing one keeps a folder they use.
    var tasksUsingAccount: ((ProviderConnection) -> AccountTaskCount)? = nil
    /// Moves a saved account's tasks to another folder of the same account, then removes it.
    var moveTasks: ((ProviderConnection, ProviderConnection) -> Void)? = nil
    var fixtureSnapshots: [HarnessAccountSnapshot]? = nil
    var fixtureLogin: (HarnessKind, AccountInteractiveCommand)? = nil
}

struct SettingsCenterView: View {
    @Environment(\.dismiss) private var dismiss
    let notificationCenter: any SystemNotificationCenter
    /// Nil where this build has no connectors; the section is then left out.
    let connectors: ConnectorCenter?
    /// Nil where the window has no vault for agents (tests, fixtures); the section is then left out.
    let vault: VaultCenter?
    /// Nil where the window has no account stores; Accounts and Harnesses are then left out.
    let accounts: SettingsAccountsContext?
    /// Nil where the app has no phone remote; Remote is then left out, and so is the Yardlet account, which
    /// also needs a Yardlet server to sign in to.
    let remote: RemoteControlService?
    /// Nil where the app does not check harness CLIs (tests, fixtures); CLI Updates is then left out.
    let cliUpdates: CLIUpdateCenter?
    /// Nil where the app has no Yardlet instructions (tests, fixtures); the section is then left out.
    let instructions: YardletInstructionsStore?
    /// The routing evaluation's switch, shown with Yardlet Instructions; nil leaves it out.
    let evaluation: RoutingEvaluationStore?
    /// Nil where the window does not count token usage (tests, fixtures); Usage is then left out.
    let usage: SettingsUsageContext?
    /// Yardlet's lid helper; nil where the app has none (tests, fixtures), and General leaves its
    /// switch out.
    let lidHelper: LidSleepHelper?
    /// Yardlet as a login item; nil where this copy cannot be one, and General leaves its switch out.
    let launchAtLogin: LaunchAtLogin?
    /// Non-nil when this sheet shows a remote Mac's Settings (§15.36).
    let remoteHost: RemoteHostModel?
    private let initialSectionRawValue: String?
    @State private var section: SettingsSection
    @State private var focusedSection: SettingsSection?
    /// Settings search (`SettingsSearch`): what the field at the top of the section list holds, and the result
    /// last opened from it.
    @State private var searchText = ""
    @State private var selectedResultID: String?
    @FocusState private var isSearchFocused: Bool
    /// The row a link or a search result landed on, scrolled to and highlighted for a moment; each visit is a new
    /// value, so landing on the same row again scrolls and highlights it again.
    @State private var visit: SettingsVisit?
    @State private var highlightedAnchor: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appliedInitialRemoteSection = false
    @State private var pendingRemoteConfirmation: RemoteHostSettingsProjection.Confirmation?
    /// The section list takes the keyboard when Settings opens, as the sidebar list it replaced did.
    @FocusState private var isSectionListFocused: Bool
    @State private var notifications: SystemNotificationSettingsModel
    /// One Account Center for both connection sections, so moving between them keeps its checks.
    @State private var accountCenter: AccountCenterModel
    @State private var hasShownConnectionSection = false
    @State private var addingAccount = false
    /// Settings opened on adding an account.
    private let opensAddingAccount: Bool
    @State private var setupExpanded = false
    @AppStorage(YardletPreferenceKeys.appearance) private var appearanceRawValue =
        YardletAppearancePreference.system.rawValue
    @State private var shortcutEditor: ShortcutEditor
    @State private var themeDraft: AppearanceThemeDraft
    @AppStorage(YardletPreferenceKeys.interfaceSize) private var interfaceSizeRawValue =
        YardletInterfaceSizePreference.standard.rawValue
    /// Read by each window as it changes (`YardletWindowPreferences`).
    @AppStorage(CodeFontPreference.nameKey) private var codeFontName = ""
    @AppStorage(CodeFontPreference.sizeKey) private var codeFontSize = String(CodeFontPreference.standardSize)
    /// The monospaced families installed, read when Appearance shows.
    @State private var codeFontFamilies: [String] = []
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(PersonalAgentNotificationPreference.key) private var notifiesPersonalAgentMessages = true
    /// Followed by the app's mailbox as it changes (`AppModel.followMailbox`); off by default.
    @AppStorage(MailboxPreference.key) private var showsMailbox = false
    @AppStorage(MailboxPreference.notificationsKey) private var notifiesNewMail = true
    /// Read by each notification as it goes (`TaskNotificationKind`, `NotificationSound`).
    @AppStorage(TaskNotificationKind.turnEndedKey) private var turnCompletionNotifications =
        TurnCompletionNotifications.whenNotShown.rawValue
    @AppStorage(NotificationSound.key) private var notificationSound = NotificationSound.standard
    /// The keys a row's tooltip names (`YardletSetting.keysHint`).
    @AppStorage(SendShortcut.preferenceKey) private var sendShortcut = SendShortcut.return
    /// Read by the browser host client as it changes and by each memory check (`MemorySaverPreference`).
    @AppStorage(MemorySaverPreference.key) private var savesMemory = true
    @AppStorage(MemorySaverPreference.levelKey) private var memorySaverLevel = BrowserMemorySaver.Level.balanced
    /// `RunningWorkActivity` registers or removes the lid helper as it changes.
    @AppStorage(LidClosedWorkPreference.key) private var keepsWorkingWithLidClosed = false
    /// Not `@AppStorage`: System must remove the app's own `AppleLanguages`, not store a value.
    @State private var language = AppLanguagePreference.stored()
    /// Quits and opens Yardlet again, for a language chosen since it opened; nil without an app (tests).
    @Environment(\.yardletRelaunch) private var relaunch
    /// Sparkle in a public build: General's automatic update check. Nil in a development build.
    @Environment(\.yardletSparkle) private var sparkle

    /// The sheet's size; it must fit inside the window it is shown on.
    let size: CGSize

    static let preferredSize = CGSize(width: 820, height: 620)

    /// The preferred size, made smaller to leave a margin inside a smaller window. The window's
    /// own minimum (760×560) still leaves a usable sheet.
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
        themeDraft: AppearanceThemeDraft? = nil,
        shortcutEditor: ShortcutEditor? = nil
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
        let initialSection = destination?.section.rawValue ?? initialSection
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
        VStack(spacing: 0) {
            HStack(spacing: ParitySpace.s12) {
                // The two apps' top row: the word alone, then the way out, as a window's title.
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
                // The two apps' settings lists: the chosen section on a light fill with its words in
                // the text colour. A sidebar `List` drew its selection in the shell's monochrome tint, a
                // black bar the words disappeared into (2026-10-22).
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
                        // These pages scroll their own lists under a fixed search and filter row.
                        VStack(alignment: .leading, spacing: 0) {
                            detailHeader.padding(.horizontal, SettingsMetrics.pageInset).padding(.top, SettingsMetrics.pageInset)
                            connectionContent(accounts)
                        }
                    } else if section.isConnectionSection, let remoteHost {
                        // Another Mac's Accounts and Harnesses, drawn by the same content from its values (§15.37).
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
                                            .foregroundStyle(.secondary)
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
                            // The page of a section just chosen lays out first, then its row comes into view.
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
        // Escape clears the search's words first, then leaves adding an account for the account list; a
        // sign-in in progress keeps Settings open.
        .modalKeyboardScope(isBusy: accountCenter.loginController.isRunning, back: {
            if !searchText.isEmpty {
                searchText = ""
                return true
            }
            guard addingAccount, !accountCenter.loginController.isRunning else { return false }
            addingAccount = false
            setupExpanded = false
            return true
        }, dismiss: { dismiss() })
        .modalShortcut(MacShortcut.conversationFind.binding) { isSearchFocused = true }
        // As macOS System Settings, Settings opens ready to search; with no words the arrow keys still move
        // between sections and Escape still closes it. Opened to add an account, the section list holds the
        // keyboard instead, so the field does not take the keys the page answers.
        .modalInitialFocus(opensAddingAccount ? $isSectionListFocused : $isSearchFocused)
        .task { focusedSection = section }
        .task(id: visit) {
            // The row a link landed on shows a light fill for a moment, then fades.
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
            // Adding an account is a step of the Accounts page; leaving the page ends it.
            if value != .accounts { addingAccount = false; setupExpanded = false }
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
            // The checks start when a connection section first shows and run while the window is
            // open, whichever section is selected.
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

    /// The sections under their headings: the Yardlet account above them, as both apps put the account first; then
    /// each heading over its sections, as the ChatGPT app's Personal, Integrations, Coding.
    private var sectionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                let sections = sections
                if sections.contains(.yardletAccount), let remote {
                    SettingsAccountSectionRow(summary: YardletAccountSettingsView.summary(remote),
                                              isSelected: section == .yardletAccount) { choose(.yardletAccount) }
                }
                ForEach(SettingsSection.Group.allCases, id: \.self) { group in
                    let members = sections.filter { $0.group == group }
                    if !members.isEmpty {
                        Text(group.title)
                            .font(.parity(.caption, weight: .semibold, scale: 1))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, SettingsMetrics.listRowInset)
                            .padding(.top, ParitySpace.s12)
                            .padding(.bottom, ParitySpace.s4)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(members) { item in
                            SettingsSectionRow(item: item, isSelected: item == section) { choose(item) }
                        }
                    }
                }
            }
            .padding(SettingsMetrics.listInset)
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

    /// The field at the top of the section list, as macOS System Settings has one: words find sections, settings
    /// and the parts of a page by their names and synonyms. With no words the arrow keys move between sections, as
    /// in the list; with words they move between results and open each, and Escape clears them.
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(L10n.string("Search"), text: $searchText)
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
                .foregroundStyle(.secondary)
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

    /// What the words find in this window, best first, with at most a few keyboard commands after the settings.
    private var searchResults: [SettingsSearchItem] {
        let found = SettingsSearch.results(searchText, in: searchItems)
        let commands = found.filter { $0.kind == .command }.prefix(Self.commandResultLimit)
        return found.filter { $0.kind != .command } + commands
    }

    private static let commandResultLimit = 6

    private var selectedResult: SettingsSearchItem? {
        selectedResultID.flatMap { id in searchResults.first { $0.id == id } }
    }

    /// The results in the section list's place: each with its section's symbol, its name and, under it, its section.
    private var searchResultList: some View {
        let results = searchResults
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if results.isEmpty {
                        Text(L10n.string("No matching settings"))
                            .font(SettingsMetrics.detailFont)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, SettingsMetrics.listRowInset)
                            .padding(.top, ParitySpace.s8)
                    }
                    ForEach(results) { item in
                        SettingsSearchResultRow(item: item, isSelected: item.id == selectedResultID) { openResult(item) }
                            .id(item.id)
                    }
                }
                .padding(SettingsMetrics.listInset)
            }
            .onChange(of: selectedResultID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Search results"))
    }

    /// Everything Settings search finds in this window (`SettingsSearch.items`): the sections it offers, the catalog's
    /// settings it shows, the parts of its pages, and on this Mac the commands whose keys Keyboard shortcuts changes.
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

    /// Shows a destination: its section, the Keyboard shortcuts page searched for its command, and its row scrolled
    /// to and highlighted.
    private func open(_ destination: SettingsDestination) {
        guard sections.contains(destination.section) else { return }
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
            initialHarness: accounts.initialHarness,
            addingAccount: $addingAccount,
            setupExpanded: $setupExpanded,
            isFixture: accounts.fixtureSnapshots != nil,
            localSessionUsage: accounts.localSessionUsage,
            tasksUsingAccount: accounts.tasksUsingAccount,
            moveTasks: accounts.moveTasks,
            // Settings stays open after an add or sign-in step; the list shows the result.
            onFinish: {}
        )
        .id(section)
    }

    /// A clicked section: the list takes the keyboard, so ↑ and ↓ go on from it.
    private func choose(_ item: SettingsSection) {
        section = item
        isSectionListFocused = true
    }

    private func moveSection(by offset: Int) {
        guard let targetID = SettingsSectionNavigationProjection.targetSectionID(
            in: sections.map(\.rawValue),
            focusedID: focusedSection?.rawValue,
            offset: offset
        ), let target = SettingsSection(rawValue: targetID) else { return }
        section = target
        focusedSection = target
    }

    /// The page's name as both apps title a settings page: words only; the list beside it carries the symbol.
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
                // The rows come from the settings catalog, which the agent's settings tools list too, under
                // their headings.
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
                SettingsGroup {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, setting in
                        if index > 0 { Divider() }
                        generalRow(setting)
                    }
                }
                .disabled(!isRemoteWritable)
            case .keyboardShortcuts:
                EmptyView() // Owns its search field above the scrolling list.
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
                        onSetEvaluationEnabled: { requestRemoteSettingChange(.dailyEvaluation, to: $0 ? YardletSetting.on : YardletSetting.off) }
                    ))
                    .disabled(!isRemoteWritable)
                }
            case .connectors:
                if let connectors {
                    ConnectorSettingsView(center: connectors)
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
                    // The page's counts, then its switch as the settings catalog draws it.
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

    /// A section's rows from the settings catalog: this Mac's, or the ones another Mac sent values for.
    private func catalogRows(in section: SettingsSection) -> [YardletSetting] {
        remoteHost != nil
            ? RemoteHostSettingsProjection.rows(in: section, remoteHost?.hostSettings)
            : YardletSettingCatalog.rows(in: section, context: settingsContext)
    }

    /// What the settings catalog reads its rows' presence from: the objects this window has.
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
        // A tooltip that names the composer's keys names this Mac's, which its composers follow.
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

    /// One General or Browser row: the catalog's row for a setting in Yardlet's defaults, or the row of a setting
    /// kept elsewhere. The Codex app's General rows (`settings.ide.language`, `settings.general.macMenuBar`) come
    /// first and in its order.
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
                // As System Settings offers for an app whose language it changed: the language applies as
                // Yardlet opens, so the row offers the relaunch rather than leaving the person to find Quit.
                if let relaunch, language.changesShownLanguage() {
                    Button(L10n.string("Relaunch")) {
                        dismiss()
                        relaunch()
                    }
                    .controlSize(.small)
                }
                Picker(setting.title, selection: Binding(
                    get: { language },
                    set: { language = $0; AppLanguagePreference.store($0) })) {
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

    /// Sparkle's own switch, in a public build.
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

    /// Theme, interface size and the code font as rows of one group, each control at the row's end.
    private var appearanceDetail: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
            SettingsGroup {
                SettingsRow(setting: .theme) {
                    Picker(YardletSetting.theme.title, selection: $appearanceRawValue) {
                        ForEach(YardletAppearancePreference.allCases) { preference in
                            Text(preference.title).tag(preference.rawValue)
                        }
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                Divider()
                SettingsRow(setting: .interfaceSize) {
                    Picker(YardletSetting.interfaceSize.title, selection: $interfaceSizeRawValue) {
                        ForEach(YardletInterfaceSizePreference.allCases) { preference in
                            Text(preference.title).tag(preference.rawValue)
                        }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            AppearanceThemeEditor(model: themeDraft)
            SettingsGroup { codeFontDetail }
        }
    }

    /// The code font and its size as one pair, as the Claude app's and the Codex app's Appearance offer them: the
    /// system's monospaced face or one installed, and a size, with a few lines drawn in them.
    private var codeFontDetail: some View {
        let setting = YardletSetting.codeFontSize
        let codeFont = YardletCodeFont(name: codeFontFamilies.contains(codeFontName) ? codeFontName : "",
                                       points: CodeFontPreference.size(codeFontSize))
        return VStack(alignment: .leading, spacing: 0) {
            SettingsRow(title: L10n.string("Code font"), detail: setting.detail, anchor: setting.id) {
                HStack(spacing: ParitySpace.s8) {
                    Picker(L10n.string("Code font"), selection: Binding(
                        get: { codeFont.name }, set: { codeFontName = $0 })) {
                        Text(L10n.string("System")).tag("")
                        if !codeFontFamilies.isEmpty { Divider() }
                        ForEach(codeFontFamilies, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                    .labelsHidden().fixedSize()
                    Picker(setting.title, selection: Binding(
                        get: { String(codeFont.points) }, set: { codeFontSize = $0 })) {
                        ForEach(setting.choices, id: \.value) { choice in
                            Text(choice.title).tag(choice.value)
                        }
                    }
                    .labelsHidden().fixedSize()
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

    /// "Memory saver", and while it is on Chrome's levels under it, each with its line, as Chrome's Memory page has them.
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
                                .foregroundStyle(.secondary)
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

    /// "Keep tasks working with the lid closed", with one line while it is on and macOS has not let
    /// the helper run yet.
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

    /// "Launch at login", with one line and System Settings while macOS keeps Yardlet's login item turned off.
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
        // The person may have changed it in System Settings since.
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

    /// macOS's permission for Yardlet's notifications, then the Codex app's four in its order (when a finished turn
    /// notifies, approvals, questions, the sound) and Yardlet's own, in one group as General's rows are.
    private var notificationDetail: some View {
        SettingsGroup {
            SettingsRow(title: L10n.string("macOS notifications"),
                        detail: L10n.string("Allow Yardlet's notifications in macOS for the settings below."),
                        anchor: SettingsSearch.Anchor.macOSNotifications) {
                if !notifications.statusLabel.isEmpty {
                    Text(notifications.statusLabel)
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondary)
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
            if showsMailbox {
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

    /// A notification setting with its choices in a menu.
    private func notificationMenuRow(_ setting: YardletSetting, selection: Binding<String>) -> some View {
        SettingsRow(setting: setting) {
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

    /// A notification setting's switch, on the key the notifications read.
    private func notificationSwitchRow(_ setting: YardletSetting) -> some View {
        SettingsRow(setting: setting) {
            if case let .flag(key, defaultValue) = setting.storage {
                PreferenceSwitch(setting.title, key: key, defaultValue: defaultValue)
            }
        }
    }
}

/// One section in Settings' list: its symbol and name, filled when chosen and lighter on hover, as
/// the sidebar's rows are.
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
                    .foregroundStyle(isSelected ? .primary : .secondary)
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

/// One Settings search result in the section list's place: its section's symbol, its name in up to two lines, and
/// its section under it, filled when it is the one shown, as a section row is.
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
                    .foregroundStyle(isSelected ? .primary : .secondary)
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
                            .foregroundStyle(.secondary)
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

/// The Yardlet account above the section list's headings, as macOS System Settings puts the Apple Account at
/// the top of its list: a person symbol, the section's name and the account or that nobody is signed in.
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
                    .foregroundStyle(.secondary)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(SettingsSection.yardletAccount.title)
                        .font(SettingsMetrics.titleFont)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(summary)
                        .font(SettingsMetrics.detailFont)
                        .foregroundStyle(.secondary)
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

/// General's switch for hiding keys and tokens from agents (`VaultCenter.hidesCredentials`), which follows the vault as
/// it changes; turning it off asks Touch ID or the login password.
private struct CredentialHidingRow: View {
    @ObservedObject var vault: VaultCenter
    let setting: YardletSetting

    var body: some View {
        CredentialHidingContentRow(
            setting: setting,
            hidesCredentials: vault.hidesCredentials,
            isAllowedBuild: vault.isAllowedBuild,
            onToggle: { hides in Task { await vault.setHidesCredentials(hides) } }
        )
    }
}

private struct CredentialHidingContentRow: View {
    let setting: YardletSetting
    let hidesCredentials: Bool
    let isAllowedBuild: Bool
    let onToggle: (Bool) -> Void

    var body: some View {
        SettingsRow(title: setting.title, detail: setting.detail,
                    notes: isAllowedBuild ? [] : [L10n.string("Always on in a build that is not team-signed.")],
                    anchor: setting.id) {
            Toggle(setting.title, isOn: Binding(get: { hidesCredentials }, set: { onToggle($0) }))
                .labelsHidden()
                .toggleStyle(.paritySwitch)
                .controlSize(.small)
                .disabled(!isAllowedBuild)
        }
    }
}

/// The sizes every settings page shares, as both apps set theirs, on the design tokens at the standard size (Settings
/// keeps its size under View › Zoom): a 13 pt title, a 12 pt line under it in the secondary colour, 12 pt above and
/// below, 16 pt inside a group's sides; a group's heading 8 pt over it and 24 pt between a page's groups, so a heading
/// reads with the rows under it; the page's 18 pt heading 16 pt over its content, inside a 20 pt margin, with 40 pt
/// under a scrolling page's end.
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
    /// Added under a scrolling page's last group, so scrolled to its end the group stands clear of the window's
    /// edge rather than running into it.
    static let pageBottomInset = ParitySpace.s20
    /// The section list's margin, and the inset of its rows' words.
    static let listInset = ParitySpace.s12
    static let listRowInset = ParitySpace.s8
}

/// A settings row's words: the setting's title, with its line under it where it has one.
struct SettingsRowText: View {
    let setting: YardletSetting

    var body: some View {
        SettingsRowWords(title: setting.title, detail: setting.detail)
    }
}

/// A title and the lines under it, in the row's sizes.
struct SettingsRowWords: View {
    let title: String
    var detail: String?
    var notes: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(SettingsMetrics.titleFont)
            ForEach(Array(([detail].compactMap { $0 } + notes).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(SettingsMetrics.detailFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One settings row as both apps draw it: the words on the left and the control at the trailing edge, with no
/// symbol of its own (the section list carries the symbols).
struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    var notes: [String] = []
    /// Where a link into Settings lands on this row (`SettingsDestination.anchor`): the setting's id for a setting.
    var anchor: String?
    @ViewBuilder let control: () -> Control

    init(title: String, detail: String? = nil, notes: [String] = [], anchor: String? = nil,
         @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.detail = detail
        self.notes = notes
        self.anchor = anchor
        self.control = control
    }

    init(setting: YardletSetting, notes: [String] = [], @ViewBuilder control: @escaping () -> Control) {
        self.init(title: setting.title, detail: setting.detail, notes: notes, anchor: setting.id, control: control)
    }

    var body: some View {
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

extension EnvironmentValues {
    /// The row a link into Settings just landed on, which shows a light fill for a moment.
    var settingsHighlight: String? {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }
}

/// A visit to a row from a link or a search result; each is new, so landing on the same row again scrolls again.
struct SettingsVisit: Equatable {
    let anchor: String
    let id = UUID()

    init(anchor: String) { self.anchor = anchor }
}

extension View {
    /// Marks where a link into Settings can land (`SettingsDestination.anchor`): the page scrolls it into view and
    /// gives it a light accent fill for a moment. Nil marks nothing.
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

/// Rows in one rounded group with dividers between them, under an optional heading, as General's groups are.
struct SettingsGroup<Content: View>: View {
    var title: String?
    @ViewBuilder let content: () -> Content

    init(title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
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

/// A General row for a setting kept in Yardlet's defaults: its words, and a switch, or segments for a choice, on
/// the key the rest of the app reads, so a change the agent's settings tools make shows here.
private struct SettingsPreferenceRow: View {
    let setting: YardletSetting
    let hint: String?
    var remoteValue: String? = nil
    var onSelectRemote: ((String) -> Void)? = nil
    /// What a switch the app keeps reads and changes its value through.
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
                Picker(label, selection: Binding(
                    get: { remoteValue },
                    set: { onSelectRemote($0) }
                )) {
                    ForEach(setting.choices, id: \.value) { choice in
                        Text(choice.title).tag(choice.value)
                    }
                }
                .labelsHidden()
                .settingsChoiceStyle(count: setting.choices.count)
                .fixedSize()
                .controlSize(.small)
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

/// A switch kept by the app rather than in Yardlet's defaults alone, changed through the setting's own call (the
/// one the agent's settings tool makes). A change it could not make leaves the switch as it was, with the reason.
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
            // Changed elsewhere: the agent's settings tool, or another device's Settings.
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

/// A control's tooltip and accessibility hint, where its setting has one.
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

private extension View {
    /// Segments for up to three choices; a menu for more, as each segment is as wide as the longest one.
    @ViewBuilder func settingsChoiceStyle(count: Int) -> some View {
        if count > 3 { pickerStyle(.menu) } else { pickerStyle(.segmented) }
    }
}

/// Plays a sound chosen in Settings › Notifications once, as the Codex app plays a sound picked from its list. The
/// standard notification sound and none have nothing to play here.
@MainActor
enum NotificationSoundPreview {
    private static var playing: NSSound?

    static func play(_ choice: String) {
        playing?.stop()
        playing = NotificationSound.systemSounds.contains(choice) ? NSSound(named: NSSound.Name(choice)) : nil
        playing?.play()
    }
}
