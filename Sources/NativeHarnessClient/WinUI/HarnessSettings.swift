import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

extension ProviderConnectionStore {
    func checkNotSignedIn(runtimeSelections: RuntimeSelectionStore) async {
        let harnesses = HarnessCatalog.builtIns.map(\.id).filter { harness in
            runtimeSelections.knownURL(for: harness) != nil && defaultSnapshots[harness]?.state != .signedIn
        }
        guard !harnesses.isEmpty else { return }
        await check(defaultsOf: harnesses, savedOf: [], policy: .ifOlderThan(5), runtimeSelections: runtimeSelections)
    }
}

@MainActor
final class HarnessSettings {
    var page: SettingsPage { SettingsPage(body: view, head: head, lineBelowHead: line) }
    var onShowAccounts: (HarnessKind) -> Void = { _ in }
    private static let rowLogoSize: Double = 28
    private static let rowHeight: Double = 60
    private static let rowInset: Double = 12
    private let connections: ProviderConnectionStore
    private let runtimeSelections: RuntimeSelectionStore
    private let computer: Computer?
    private let host: RemoteHostModel?
    private let log: QAEventLog
    private let note = SettingsGroup.text("")
    private let view = StackPanel()
    private let head = StackPanel()
    private let controls = StackPanel()
    private let line = Border()
    private lazy var still = StillPlace([view, head])
    private lazy var detail = HarnessPage { [weak self] in self?.perform($0) }
    private let search = TextBox()
    private let filters = Border()
    private let refresh = ComposerParts.iconButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh"), size: 13,
                                                   foreground: WindowsTheme.text, fill: nil, radius: 6)
    private let rows = StackPanel()
    private var filter = HarnessCenterFilter.all
    private var opened: HarnessKind?
    private var withTasks: Set<HarnessKind> = []
    private var versions: [URL: HarnessRuntimeVersionNote] = [:]
    private var readRuntime: URL?
    private var isRefreshing = false
    private var isLooking = false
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
        var failure: String?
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
                  computer: Computer(model: model, signIn: signIn, installer: .shared(model: model, log: log),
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
        head.spacing = 12
        head.children.append(controls)
        head.children.append(note)
        controls.spacing = 12
        line.height = 1
        line.background = WindowsTheme.separator.brush
        line.margin = Thickness(left: 0, top: 16, right: 0, bottom: 0)
        rows.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        controls.children.append(SearchRow.style(search, words: L10n.string("Search harnesses"),
                                                 height: SettingsStyle.headControlHeight, cornerRadius: SettingsStyle.headSearchRadius))
        controls.children.append(ConversationStyle.row([filters, refresh], spacing: 12))
        search.textChanged.addHandler { [weak self] _, _ in self?.follow() }
        refresh.click.addHandler { [weak self] _, _ in self?.lookAgain() }
        view.children.append(rows)
        view.children.append(detail.view)
        drawFilters()
        view.loaded.addHandler { [weak self] _, _ in self?.appear() }
        view.onLeavingPage { [weak self] in self?.disappear() }
    }

    private func drawFilters() {
        filters.child = ChoiceSegments.make(named: L10n.string("Connection status"),
                                            options: HarnessCenterFilter.allCases.map { ($0.rawValue, $0.installTitle) },
                                            selected: filter.rawValue) { [weak self] value in
            guard let self, let option = HarnessCenterFilter(rawValue: value) else { return }
            self.filter = option
            self.follow()
        }
    }

    private func appear() {
        guard !isShown else { return }
        isShown = true
        if let computer { withTasks = Set(computer.model.store.sessions.map(\.harness)) }
        follow()
        guard host == nil else { return }
        Task { await runtimeSelections.findNewest() }
    }

    func windowBecameActive() {
        guard isShown, host == nil, !isRefreshing, !isLooking else { return }
        isLooking = true
        Task {
            await runtimeSelections.findNewest()
            await connections.checkNotSignedIn(runtimeSelections: runtimeSelections)
            isLooking = false
        }
    }

    private func disappear() {
        isShown = false
        generation += 1
        opened = nil
        readRuntime = nil
        drawn = nil
        detail.close()
    }

    private func lookAgain() {
        guard !isRefreshing else { return }
        isRefreshing = true
        PressUnderWay.show(true, on: refresh)
        Task {
            if host == nil { await runtimeSelections.findNewest() }
            await connections.check(savedOf: [], policy: .refresh, rechecksSubscription: true,
                                    runtimeSelections: runtimeSelections)
            isRefreshing = false
            PressUnderWay.show(false, on: refresh)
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
        readVersion()
        guard state != drawn else { return }
        drawn = state
        draw(state)
    }

    private func row(_ harness: HarnessKind) -> Row {
        let phase = computer?.installer.phases[harness]
        return Row(harness: harness, isInstalled: runtimeSelections.knownURL(for: harness) != nil, phase: phase,
                   failure: computer?.installer.failures[harness],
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
            sandbox: sandboxPhase(harness),
            usage: snapshot.flatMap { $0.usage.isEmpty ? nil : usage(harness, $0) },
            thread: LocalSessionUsageProjection.overview(for: harness, session: model?.store.selectedSession) {
                model?.codexPresentationBySessionID[$0]
            })
    }

    private func signInPhase(_ harness: HarnessKind) -> HarnessSignIn.Phase? {
        computer?.signIn.shownPhases[AccountChoice.nativeID(for: harness)]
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
        heading.offers = phase?.offers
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
                                    note: phase?.note(for: harness), offers: phase?.offers,
                                    canCancel: phase?.canCancel == true)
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
        } else {
            if let url = runtimeSelections.knownURL(for: harness) {
                state.path = ExecutableLookup.current.nativePath(url)
                state.version = versions[url].map { .init(text: $0.text, isVerified: $0.standing == .verified) }
            }
            state.bash = WindowsGitBash.need(of: harness)
        }
        return state
    }

    func open(_ harness: HarnessKind?) {
        still.appear()
        opened = harness
        detail.close()
        if case nil = harness { sandbox?.dismiss(connections.codexDefaultHome) }
        log.write("settings harness: \(harness?.rawValue ?? "list")")
        follow()
        lookAtSandbox()
        scrollToTop()
    }

    private func scrollToTop() {
        var place = view.parent as? FrameworkElement
        while let holder = place, !(holder is ScrollViewer) { place = holder.parent as? FrameworkElement }
        _ = try? (place as? ScrollViewer)?.changeView(nil, 0, nil, true)
    }

    private func readVersion() {
        let runtime = host == nil ? opened.flatMap { runtimeSelections.knownURL(for: $0) } : nil
        guard runtime != readRuntime else { return }
        readRuntime = runtime
        guard let runtime, let compatibility = opened.flatMap(HarnessRuntimeVersionNote.compatibility) else { return }
        Task {
            let note = await Task.detached(priority: .utility) {
                HarnessRuntimeVersionNote.read(executableURL: runtime, compatibility: compatibility)
            }.value
            versions[runtime] = note
            follow()
        }
    }

    private func draw(_ state: State) {
        WholeWords.show(state.note ?? "", in: note)
        note.visibility = state.note == nil ? .collapsed : .visible
        note.margin = Thickness(left: 0, top: 0, right: 0, bottom: state.page == nil ? 0 : 12)
        for part in [controls, line, rows] as [FrameworkElement] {
            part.visibility = state.page == nil ? .visible : .collapsed
        }
        detail.view.visibility = state.page == nil ? .collapsed : .visible
        if let shown = state.page {
            detail.show(shown)
            computer?.signIn.tell([AccountChoice.nativeID(for: shown.harness)], from: detail.back)
            log.write("settings harness page: \(shown.harness.rawValue) \(shown.heading.state?.rawValue ?? "none") "
                + "quotas \(shown.usage?.quotas.count ?? 0) totals \(shown.usage?.totals.count ?? 0)")
            return
        }
        detail.close()
        let held = KeptKeyboard(in: rows)
        rows.children.clear()
        if state.rows.isEmpty { rows.children.append(noMatch()) }
        for row in state.rows {
            if rows.children.size > 0 {
                let line = Border()
                line.height = 1
                line.background = WindowsTheme.separator.brush
                line.margin = Thickness(left: Self.rowInset + Self.rowLogoSize + 10, top: 0, right: Self.rowInset, bottom: 0)
                rows.children.append(line)
            }
            rows.children.append(draw(row))
        }
        held?.restore(in: rows)
        log.write("settings harnesses: " + state.rows.map {
            "\($0.harness.rawValue) \($0.phase == .installing ? "installing" : $0.isInstalled ? "installed" : "missing")"
        }.joined(separator: ", "))
    }

    private func noMatch() -> UIElement {
        let empty = StackPanel()
        empty.spacing = 12
        empty.padding = Thickness(left: 16, top: 48, right: 16, bottom: 48)
        let magnifier = SidebarStyle.glyph("\u{E721}", size: 18, color: WindowsTheme.secondaryText)
        magnifier.horizontalAlignment = .center
        empty.children.append(magnifier)
        let words = SettingsGroup.text(L10n.string("No matching harnesses"), isTitle: true)
        words.fontWeight = UWP.FontWeight(weight: 600)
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
        let action = row.canInstall ? Self.installButton(harness) { [weak self] in self?.install(harness) }
            : row.offersSignIn ? signInButton(harness) : nil
        let grid = Grid()
        grid.columnSpacing = 12
        SidebarStyle.columns(grid, [SidebarStyle.star] + Array(repeating: SidebarStyle.auto, count: action == nil ? 1 : 2))

        let whole = Button()
        ComposerParts.styleFlat(whole, radius: SettingsStyle.rowCornerRadius)
        whole.minHeight = Self.rowHeight
        whole.horizontalAlignment = .stretch
        whole.verticalAlignment = .stretch
        whole.click.addHandler { [weak self] _, _ in self?.open(harness) }
        try? AutomationProperties.setName(whole, harness.displayName)
        try? AutomationProperties.setItemStatus(whole, row.status)
        try? Grid.setColumnSpan(whole, action == nil ? 2 : 3)
        grid.children.append(whole)

        let content = Grid()
        content.isHitTestVisible = false
        content.columnSpacing = 12
        content.margin = Thickness(left: Self.rowInset, top: 8, right: 0, bottom: 8)
        content.verticalAlignment = .center
        SidebarStyle.columns(content, [SidebarStyle.auto, SidebarStyle.star])
        let name = SettingsGroup.text(harness.displayName, isTitle: true)
        try? AutomationProperties.setAccessibilityView(name, .raw)
        name.verticalAlignment = .center
        let words = Grid(), status = Self.status(row)
        words.columnSpacing = 12
        SidebarStyle.columns(words, [SidebarStyle.star, SidebarStyle.auto])
        try? Grid.setColumn(status, 1)
        words.children.append(name)
        words.children.append(status)
        SettingsGroup.wrapControl(of: words)
        let parts: [FrameworkElement] = [HarnessIcon.tile(for: harness, size: Self.rowLogoSize), words]
        for (column, part) in parts.enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            content.children.append(part)
        }
        grid.children.append(content)
        if let action {
            try? Grid.setColumn(action, 1)
            grid.children.append(action)
        }
        let chevron = SidebarStyle.glyph("\u{E76C}", size: 10, color: WindowsTheme.secondaryText)
        chevron.isHitTestVisible = false
        chevron.verticalAlignment = .center
        chevron.margin = Thickness(left: 0, top: 0, right: Self.rowInset, bottom: 0)
        try? Grid.setColumn(chevron, action == nil ? 1 : 2)
        grid.children.append(chevron)
        return grid
    }

    static func status(_ row: Row) -> StackPanel {
        let words = SettingsGroup.text(row.status)
        words.textWrapping = .noWrap
        if row.phase == .failed, !row.isInstalled { words.foreground = ComposerParts.orange.brush }
        let mark: FrameworkElement = row.phase == .installing ? ConversationStyle.spinner()
            : SidebarStyle.glyph(row.isInstalled ? "\u{E930}" : "\u{ECC9}", size: 12, color: WindowsTheme.secondaryText)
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
        case let .signInStep(step): computer?.signIn.perform(step, for: defaultLogin(harness), in: view.xamlRoot)
        case .signOut: confirmSignOut(harness)
        case let .setUpSandbox(mode): setUpSandbox(mode)
        }
    }

    private func sandboxPhase(_ harness: HarnessKind) -> CodexSandboxSetup.Phase? {
        guard case .codex = harness else { return nil }
        return sandbox?.phase(of: connections.codexDefaultHome)
    }

    private var sandbox: CodexSandboxSetup? {
        computer.flatMap { CodexSandboxSetup.shared(model: $0.model, log: log) }
    }

    private func lookAtSandbox() {
        guard opened == .codex, let sandbox, let place = computer?.model.codexSandboxPlace() else { return }
        Task { await sandbox.look(at: place) }
    }

    private func setUpSandbox(_ mode: CodexSandboxMode) {
        guard let sandbox, let place = computer?.model.codexSandboxPlace() else { return }
        Task { await sandbox.setUp(mode, at: place) }
    }

    private func defaultLogin(_ harness: HarnessKind) -> AccountChoice {
        connections.choice(for: harness, connection: nil)
    }

    private func signIn(_ harness: HarnessKind, provider: String? = nil) {
        let choice = defaultLogin(harness)
        computer?.signIn.start(choice, email: choice.signInEmail, provider: provider, in: view.xamlRoot)
    }

    private func confirmSignOut(_ harness: HarnessKind) {
        AccountDialogs.confirm(.signOut(of: harness, signsInAfter: false), in: view) { [weak self] in
            guard let self else { return }
            self.computer?.signIn.signOut(self.defaultLogin(harness), in: self.view.xamlRoot)
        }
    }

    private func choose(_ harness: HarnessKind) {
        guard let computer else { return }
        Task {
            guard let url = await WindowsFolderPicker.chooseFile(window: computer.windowHandle(),
                                                                 title: L10n.string("Select runtime")) else { return }
            runtimeSelections.select(url, for: harness)
            log.write("settings harness runtime chosen: \(harness.rawValue)")
            await connections.check(defaultsOf: [harness], savedOf: [harness], policy: .restart,
                                    runtimeSelections: runtimeSelections)
        }
    }
}
