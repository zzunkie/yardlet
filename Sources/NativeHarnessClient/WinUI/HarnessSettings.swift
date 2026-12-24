import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class HarnessSettings {
    let view = StackPanel()
    var onShowAccounts: (HarnessKind) -> Void = { _ in }
    private static let rowLogoSize: Double = 28
    private static let rowHeight: Double = 44
    private let connections: ProviderConnectionStore
    private let runtimeSelections: RuntimeSelectionStore
    private let computer: Computer?
    private let host: RemoteHostModel?
    private let log: QAEventLog
    private let note = SettingsGroup.text("")
    private let listPage = StackPanel()
    private lazy var page = HarnessPage { [weak self] in self?.perform($0) }
    private let search = TextBox()
    private let filters = WrappingRow(spacing: 4)
    private let refresh = ComposerParts.iconButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh"), size: 13,
                                                   foreground: WindowsTheme.text, fill: nil, radius: 6)
    private let rows = StackPanel()
    private var filter = HarnessCenterFilter.all
    private var opened: HarnessKind?
    private var withTasks: Set<HarnessKind> = []
    private var versions: [URL: HarnessRuntimeVersionNote] = [:]
    private var isRefreshing = false
    private var isShown = false
    private var generation = 0
    private var drawn: State?

    private struct Computer {
        var model: AppModel
        var signIn: HarnessSignIn
        var installer: HarnessInstaller
        var windowHandle: @MainActor () -> UInt64
    }

    struct Row: Equatable {
        var harness: HarnessKind
        var isInstalled: Bool
        var phase: HarnessInstaller.Phase?
        var isInstallable = false
        var offersSignIn = false

        var canInstall: Bool { isInstallable && !isInstalled && phase != .installing }

        var status: String {
            switch phase {
            case .installing: L10n.string("Installing…")
            case .failed where !isInstalled: L10n.string("Installation could not be completed")
            default: L10n.string(isInstalled ? "Installed" : "Not installed")
            }
        }
    }

    private struct State: Equatable {
        var note: String?
        var rows: [Row]
        var page: HarnessPage.State?
    }

    convenience init(model: AppModel, signIn: HarnessSignIn, log: QAEventLog,
                     windowHandle: @escaping @MainActor () -> UInt64) {
        self.init(connections: model.connections, runtimeSelections: model.runtimeSelections,
                  computer: Computer(model: model, signIn: signIn, installer: HarnessInstaller(model: model, log: log),
                                     windowHandle: windowHandle),
                  host: nil, log: log)
    }

    convenience init(host: RemoteHostModel, log: QAEventLog) {
        self.init(connections: host.remoteConnections, runtimeSelections: host.remoteRuntimeSelections, computer: nil,
                  host: host, log: log)
    }

    private init(connections: ProviderConnectionStore, runtimeSelections: RuntimeSelectionStore, computer: Computer?,
                 host: RemoteHostModel?, log: QAEventLog) {
        self.connections = connections
        self.runtimeSelections = runtimeSelections
        self.computer = computer
        self.host = host
        self.log = log
        note.visibility = .collapsed
        view.spacing = 12
        view.children.append(note)
        listPage.spacing = 12
        listPage.children.append(makeHeader())
        listPage.children.append(filters.view)
        listPage.children.append(rows)
        view.children.append(listPage)
        view.children.append(page.view)
        drawFilters()
        view.loaded.addHandler { [weak self] _, _ in self?.appear() }
        view.unloaded.addHandler { [weak self] _, _ in self?.disappear() }
    }

    private func makeHeader() -> Grid {
        let header = Grid()
        header.columnSpacing = 8
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        search.placeholderText = L10n.string("Search harnesses")
        try? AutomationProperties.setName(search, L10n.string("Search harnesses"))
        search.fontSize = SettingsStyle.controlFontSize
        search.minHeight = SettingsStyle.searchHeight
        search.padding = Thickness(left: 10, top: 4, right: 6, bottom: 4)
        SidebarStyle.styleSearch(search, cornerRadius: SettingsStyle.searchCornerRadius, fill: WindowsTheme.input)
        search.textChanged.addHandler { [weak self] _, _ in self?.follow() }
        header.children.append(search)
        refresh.click.addHandler { [weak self] _, _ in self?.lookAgain() }
        try? Grid.setColumn(refresh, 1)
        header.children.append(refresh)
        return header
    }

    private func drawFilters() {
        filters.fill(HarnessCenterFilter.allCases.map { option in
            AccountChip.button(option.installTitle, harness: nil, showsTitle: true, isChosen: filter == option) { [weak self] in
                guard let self, self.filter != option else { return }
                self.filter = option
                self.drawFilters()
                self.follow()
            }
        })
    }

    private func appear() {
        guard !isShown else { return }
        isShown = true
        if let computer { withTasks = Set(computer.model.store.sessions.map(\.harness)) }
        follow()
        guard host == nil else { return }
        Task { await runtimeSelections.findNewest() }
    }

    private func disappear() {
        isShown = false
        generation += 1
        opened = nil
        drawn = nil
        page.close()
    }

    private func lookAgain() {
        guard !isRefreshing else { return }
        isRefreshing = true
        refresh.isEnabled = false
        Task {
            if host == nil { await runtimeSelections.findNewest() }
            await connections.check(savedOf: [], policy: .refresh, rechecksSubscription: true,
                                    runtimeSelections: runtimeSelections)
            isRefreshing = false
            refresh.isEnabled = true
        }
    }

    private func follow() {
        guard isShown else { return }
        generation += 1
        let current = generation
        let state = withObservationTracking { self.state() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        guard state != drawn else { return }
        drawn = state
        draw(state)
    }

    private func row(_ harness: HarnessKind) -> Row {
        let phase = computer?.installer.phases[harness]
        return Row(harness: harness, isInstalled: runtimeSelections.knownURL(for: harness) != nil, phase: phase,
                   isInstallable: computer != nil && HarnessCatalog.descriptor(for: harness)?.isLegacy == false,
                   offersSignIn: HarnessInstaller.offersSignIn(phase, connections.defaultSnapshots[harness]))
    }

    private func state() -> State {
        let harnesses = HarnessCenterListingProjection.installs(
            query: search.text, filter: filter, withTasks: host?.remoteAccountHarnessUsage.withTasks ?? withTasks,
            store: connections, runtimeSelections: runtimeSelections)
        return State(note: host.flatMap { $0.hostAccountsState == nil ? nil : $0.remoteHarnessesNote },
                     rows: harnesses.map { row($0.id) }, page: opened.map(pageState))
    }

    private func pageState(_ harness: HarnessKind) -> HarnessPage.State {
        let snapshot = connections.defaultSnapshots[harness]
        let model = computer?.model
        return HarnessPage.State(
            harness: harness, heading: heading(harness, snapshot), isReady: runtimeSelections.knownURL(for: harness) != nil,
            provider: provider(harness, snapshot), runtime: runtime(harness, snapshot),
            usage: snapshot.flatMap { $0.usage.isEmpty ? nil : usage(harness, $0) },
            thread: LocalSessionUsageProjection.overview(for: harness, session: model?.store.selectedSession) {
                model?.codexPresentationBySessionID[$0]
            })
    }

    private func signInPhase(_ harness: HarnessKind) -> HarnessSignIn.Phase? {
        computer?.signIn.phases[AccountChoice.nativeID(for: harness)]
    }

    private func heading(_ harness: HarnessKind, _ snapshot: HarnessAccountSnapshot?) -> HarnessPage.Heading {
        let accounts = connections.choices(for: [harness])
        let hasSaved = accounts.contains { $0.connection != nil }
        let isChecking = snapshot == nil && connections.isCheckingDefault(harness)
        var heading = HarnessPage.Heading(accounts: [])
        if hasSaved {
            heading.accounts = accounts.map(\.title)
            heading.state = AccountConnectionPresentation.state(of: accounts)
            heading.status = AccountConnectionPresentation.status(of: accounts)
            heading.defaultLogin = snapshot.map {
                L10n.string("Default login") + " · " + AccountConnectionPresentation.status(for: $0)
            }
        } else if let snapshot {
            heading.accounts = [snapshot.state == .signedIn ? snapshot.accountLabel : nil, snapshot.detail].compactMap(\.self)
            heading.state = snapshot.state
            heading.status = AccountConnectionPresentation.status(for: snapshot)
        } else {
            heading.accounts = [L10n.string(isChecking ? "Checking account status…" : "Unknown")]
            heading.isChecking = isChecking
        }
        heading.accounts.removeAll(where: \.isEmpty)
        guard computer != nil, !AccountConnectionPresentation.usesProviderLanguage(harness) else { return heading }
        let phase = signInPhase(harness)
        heading.button = HarnessPage.SignInButton.offered(for: snapshot, phase: phase)
        heading.note = phase?.note(for: harness)
        return heading
    }

    private func provider(_ harness: HarnessKind, _ snapshot: HarnessAccountSnapshot?) -> HarnessPage.Provider? {
        guard AccountConnectionPresentation.usesProviderLanguage(harness) else { return nil }
        guard computer != nil else { return HarnessPage.Provider() }
        let phase = signInPhase(harness)
        return HarnessPage.Provider(connects: snapshot?.canLogin == true && phase?.isRunning != true,
                                    disconnects: snapshot?.canLogout == true && phase?.isRunning != true,
                                    choices: AccountAddition.providers(toConnect: defaultLogin(harness)),
                                    chosen: snapshot?.providerID,
                                    note: phase?.note(for: harness))
    }

    private func usage(_ harness: HarnessKind, _ snapshot: HarnessAccountSnapshot) -> HarnessPage.Usage {
        let account = snapshot.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return HarnessPage.Usage(
            account: account.isEmpty ? nil : account,
            freshness: AccountFreshnessProjection.text(
                checkedAt: snapshot.checkedAt,
                status: connections.readingStatus[AccountSnapshotCache.defaultKey(for: harness)],
                isChecking: connections.isCheckingDefault(harness)),
            quotas: snapshot.quotas, totals: snapshot.usageTotals)
    }

    private func runtime(_ harness: HarnessKind, _ snapshot: HarnessAccountSnapshot?) -> HarnessPage.Runtime {
        var reading: [String] = []
        if let snapshot {
            if !snapshot.credentialOwner.isEmpty { reading.append(L10n.format("Stored by: %@", snapshot.credentialOwner)) }
            if snapshot.checkedAt != .distantPast { reading.append(AccountLimits.checked(snapshot.checkedAt)) }
        }
        var state = HarnessPage.Runtime(row: row(harness), reading: reading)
        if let host {
            let runtime = runtimeSelections.remoteRuntimes?[harness]
            state.path = runtime?.label
            state.version = runtime?.versionNote.map { .init(text: $0, isVerified: runtime?.versionVerified != false) }
            state.choices = runtime?.choices ?? []
            state.canChoose = host.canEditHostSettings && !state.choices.isEmpty
            state.isOnHost = true
        } else if let url = runtimeSelections.knownURL(for: harness) {
            state.path = ExecutableLookup.current.nativePath(url)
            state.version = versions[url].map { .init(text: $0.text, isVerified: $0.standing == .verified) }
        }
        return state
    }

    private func open(_ harness: HarnessKind?) {
        opened = harness
        page.close()
        log.write("settings harness: \(harness?.rawValue ?? "list")")
        follow()
        if let harness { readVersion(harness) }
    }

    private func readVersion(_ harness: HarnessKind) {
        guard host == nil, let runtime = runtimeSelections.knownURL(for: harness), versions[runtime] == nil,
              let compatibility = HarnessRuntimeVersionNote.compatibility(for: harness) else { return }
        Task {
            let note = await Task.detached(priority: .utility) {
                HarnessRuntimeVersionNote.read(executableURL: runtime, compatibility: compatibility)
            }.value
            guard let note else { return }
            versions[runtime] = note
            follow()
        }
    }

    private func draw(_ state: State) {
        note.text = state.note ?? ""
        note.visibility = state.note == nil ? .collapsed : .visible
        listPage.visibility = state.page == nil ? .visible : .collapsed
        page.view.visibility = state.page == nil ? .collapsed : .visible
        if let shown = state.page {
            page.show(shown)
            log.write("settings harness page: \(shown.harness.rawValue) \(shown.heading.state?.rawValue ?? "none") "
                + "quotas \(shown.usage?.quotas.count ?? 0) totals \(shown.usage?.totals.count ?? 0)")
            return
        }
        page.close()
        rows.children.clear()
        if state.rows.isEmpty {
            rows.children.append(noMatch())
        } else {
            let group = SettingsGroup()
            for row in state.rows {
                group.append(draw(row), padding: 4, separatorInset: Self.rowLogoSize + 12)
            }
            rows.children.append(group.view)
        }
        log.write("settings harnesses: " + state.rows.map {
            "\($0.harness.rawValue) \($0.phase == .installing ? "installing" : $0.isInstalled ? "installed" : "missing")"
        }.joined(separator: ", "))
    }

    private func noMatch() -> UIElement {
        let empty = StackPanel()
        empty.spacing = 10
        empty.padding = Thickness(left: 16, top: 24, right: 16, bottom: 24)
        let words = SettingsGroup.text(L10n.string("No matching harnesses"), isTitle: true)
        words.horizontalAlignment = .center
        empty.children.append(words)
        let all = SettingsGroup.button(L10n.string("Show all harnesses")) { [weak self] in
            guard let self else { return }
            self.filter = .all
            self.drawFilters()
            self.search.text = ""
            self.follow()
        }
        all.horizontalAlignment = .center
        empty.children.append(all)
        return empty
    }

    private func draw(_ row: Row) -> UIElement {
        let harness = row.harness
        let grid = Grid()
        grid.columnSpacing = 8
        SidebarStyle.columns(grid, [SidebarStyle.star, SidebarStyle.auto])
        let content = Grid()
        content.columnSpacing = 12
        SidebarStyle.columns(content, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        if let logo = HarnessIcon.element(for: harness, size: Self.rowLogoSize) { content.children.append(logo) }
        let name = SettingsGroup.text(harness.displayName, isTitle: true)
        name.verticalAlignment = .center
        try? Grid.setColumn(name, 1)
        content.children.append(name)
        let status = Self.status(row)
        try? Grid.setColumn(status, 2)
        content.children.append(status)
        let chevron = SidebarStyle.glyph("\u{E76C}", size: 9, color: WindowsTheme.secondaryText)
        try? Grid.setColumn(chevron, 3)
        content.children.append(chevron)
        let button = ConversationStyle.plainButton(content, name: harness.displayName) { [weak self] in self?.open(harness) }
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.minHeight = Self.rowHeight
        button.padding = Thickness(left: 4, top: 4, right: 8, bottom: 4)
        button.cornerRadius = ConversationStyle.corners(SettingsStyle.rowCornerRadius)
        try? AutomationProperties.setItemStatus(button, row.status)
        grid.children.append(button)
        let action = row.canInstall ? Self.installButton(harness) { [weak self] in self?.install(harness) }
            : row.offersSignIn ? signInButton(harness) : nil
        if let action {
            try? Grid.setColumn(action, 1)
            grid.children.append(action)
        }
        return grid
    }

    static func status(_ row: Row) -> StackPanel {
        let words = SettingsGroup.text(row.status)
        words.textWrapping = .noWrap
        if row.phase == .failed, !row.isInstalled { words.foreground = ComposerParts.orange.brush }
        let mark: FrameworkElement = row.phase == .installing ? ConversationStyle.spinner()
            : SidebarStyle.glyph(row.isInstalled ? "\u{E930}" : "\u{E738}", size: 12, color: WindowsTheme.secondaryText)
        let status = ConversationStyle.row([mark, words], spacing: 5)
        status.verticalAlignment = .center
        return status
    }

    static func installButton(_ harness: HarnessKind, action: @escaping @MainActor () -> Void) -> Button {
        smallButton(L10n.string("Install…"), name: L10n.format("Install %@", harness.displayName), action: action)
    }

    private func signInButton(_ harness: HarnessKind) -> Button {
        Self.smallButton(AccountConnectionPresentation.connectAction(for: harness),
                         name: L10n.format("Sign in with %@", harness.displayName)) { [weak self] in
            self?.open(harness)
            if !AccountConnectionPresentation.usesProviderLanguage(harness) { self?.signIn(harness) }
        }
    }

    private static func smallButton(_ title: String, name: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = ConversationStyle.grayButton(title, action: action)
        button.fontSize = SettingsStyle.detailFontSize
        button.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        button.verticalAlignment = .center
        try? AutomationProperties.setName(button, name)
        return button
    }

    private func install(_ harness: HarnessKind) {
        guard let descriptor = HarnessCatalog.descriptor(for: harness) else { return }
        let options = CLIInstallCatalog.options(for: harness)
        log.write("install: shown \(harness.rawValue) \(options.map(\.recipe.tool).joined(separator: ", "))")
        HarnessInstallDialog.show(descriptor, options: options, in: view) { [weak self] in self?.computer?.installer.install($0) }
    }

    private func perform(_ action: HarnessPage.Action) {
        guard let harness = opened else { return }
        switch action {
        case .back: open(nil)
        case .accounts: onShowAccounts(harness)
        case .install: install(harness)
        case .chooseRuntime: choose(harness)
        case let .chooseHostRuntime(id):
            runtimeSelections.onSelectRemoteRuntime?(harness, id)
            log.write("settings harness runtime chosen: \(harness.rawValue)")
        case let .signIn(provider): signIn(harness, provider: provider)
        case .cancelSignIn: computer?.signIn.cancel(defaultLogin(harness))
        case .signOut: confirmSignOut(harness)
        }
    }

    private func defaultLogin(_ harness: HarnessKind) -> AccountChoice {
        connections.choice(for: harness, connection: nil)
    }

    private func signIn(_ harness: HarnessKind, provider: String? = nil) {
        let choice = defaultLogin(harness)
        computer?.signIn.start(choice, email: choice.signInEmail, provider: provider)
    }

    private func confirmSignOut(_ harness: HarnessKind) {
        AccountDialogs.confirm(.signOut(of: harness, signsInAfter: false), in: view) { [weak self] in
            guard let self else { return }
            self.computer?.signIn.signOut(self.defaultLogin(harness))
        }
    }

    private func choose(_ harness: HarnessKind) {
        guard let computer, let url = WindowsFolderPicker.chooseFile(window: computer.windowHandle(),
                                                                     title: L10n.string("Select runtime")) else { return }
        runtimeSelections.select(url, for: harness)
        log.write("settings harness runtime chosen: \(harness.rawValue)")
        readVersion(harness)
        Task {
            await connections.check(defaultsOf: [harness], savedOf: [harness], policy: .restart,
                                    runtimeSelections: runtimeSelections)
        }
    }
}
