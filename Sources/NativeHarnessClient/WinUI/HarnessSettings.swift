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
    private static let detailLogoSize: Double = 42
    private static let rowHeight: Double = 44
    private let connections: ProviderConnectionStore
    private let runtimeSelections: RuntimeSelectionStore
    private let computer: Computer?
    private let host: RemoteHostModel?
    private let log: QAEventLog
    private let note = SettingsGroup.text("")
    private let listPage = StackPanel()
    private let detailPage = StackPanel()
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
        var installer: HarnessInstaller
        var windowHandle: @MainActor () -> UInt64
    }

    private struct Row: Equatable {
        var harness: HarnessKind
        var isInstalled: Bool
        var phase: HarnessInstaller.Phase?
        var isInstallable = false

        var canInstall: Bool { isInstallable && !isInstalled && phase != .installing }

        var status: String {
            switch phase {
            case .installing: L10n.string("Installing…")
            case .failed where !isInstalled: L10n.string("Installation could not be completed")
            default: L10n.string(isInstalled ? "Installed" : "Not installed")
            }
        }
    }

    private struct Version: Equatable {
        var text: String
        var isVerified: Bool
    }

    private struct Detail: Equatable {
        var row: Row
        var runtime: String?
        var version: Version?
        var accounts: [String]
        var reading: [String]
        var choices: [RemoteHarnessRuntime.Choice] = []
        var canChoose = true
    }

    private struct State: Equatable {
        var note: String?
        var rows: [Row]
        var detail: Detail?
    }

    convenience init(model: AppModel, log: QAEventLog, windowHandle: @escaping @MainActor () -> UInt64) {
        self.init(connections: model.connections, runtimeSelections: model.runtimeSelections,
                  computer: Computer(model: model, installer: HarnessInstaller(model: model, log: log), windowHandle: windowHandle),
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
        detailPage.spacing = 12
        view.children.append(listPage)
        view.children.append(detailPage)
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
        Row(harness: harness, isInstalled: runtimeSelections.knownURL(for: harness) != nil,
            phase: computer?.installer.phases[harness],
            isInstallable: computer != nil && HarnessCatalog.descriptor(for: harness)?.isLegacy == false)
    }

    private func state() -> State {
        let harnesses = HarnessCenterListingProjection.installs(
            query: search.text, filter: filter, withTasks: host?.remoteAccountHarnessUsage.withTasks ?? withTasks,
            store: connections, runtimeSelections: runtimeSelections)
        return State(note: host.flatMap { $0.hostAccountsState == nil ? nil : $0.remoteHarnessesNote },
                     rows: harnesses.map { row($0.id) }, detail: opened.map(detail))
    }

    private func detail(_ harness: HarnessKind) -> Detail {
        let snapshot = connections.defaultSnapshots[harness]
        let saved = connections.choices(for: [harness])
        let accounts = saved.contains { $0.connection != nil } ? saved.map(\.title)
            : snapshot.map { [$0.state == .signedIn ? $0.accountLabel : nil, $0.detail].compactMap(\.self) } ?? []
        var reading: [String] = []
        if let snapshot {
            if !snapshot.credentialOwner.isEmpty { reading.append(L10n.format("Stored by: %@", snapshot.credentialOwner)) }
            if snapshot.checkedAt != .distantPast {
                reading.append(L10n.format("Last checked: %@",
                                           snapshot.checkedAt.formatted(date: .abbreviated, time: .shortened)))
            }
        }
        var detail = Detail(row: row(harness), accounts: accounts.filter { !$0.isEmpty }, reading: reading)
        if let host {
            let runtime = runtimeSelections.remoteRuntimes?[harness]
            detail.runtime = runtime?.label
            detail.version = runtime?.versionNote.map { Version(text: $0, isVerified: runtime?.versionVerified != false) }
            detail.choices = runtime?.choices ?? []
            detail.canChoose = host.canEditHostSettings && !detail.choices.isEmpty
        } else if let url = runtimeSelections.knownURL(for: harness) {
            detail.runtime = ExecutableLookup.current.nativePath(url)
            detail.version = versions[url].map { Version(text: $0.text, isVerified: $0.standing == .verified) }
        }
        return detail
    }

    private func open(_ harness: HarnessKind?) {
        opened = harness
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
        let shows = state.detail == nil
        listPage.visibility = shows ? .visible : .collapsed
        detailPage.visibility = shows ? .collapsed : .visible
        if let detail = state.detail { return draw(detail) }
        detailPage.children.clear()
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
        if row.canInstall {
            let install = installButton(harness)
            try? Grid.setColumn(install, 1)
            grid.children.append(install)
        }
        return grid
    }

    private static func status(_ row: Row) -> StackPanel {
        let words = SettingsGroup.text(row.status)
        words.textWrapping = .noWrap
        if row.phase == .failed, !row.isInstalled { words.foreground = ComposerParts.orange.brush }
        let mark: FrameworkElement = row.phase == .installing ? ConversationStyle.spinner()
            : SidebarStyle.glyph(row.isInstalled ? "\u{E930}" : "\u{E738}", size: 12, color: WindowsTheme.secondaryText)
        let status = ConversationStyle.row([mark, words], spacing: 5)
        status.verticalAlignment = .center
        return status
    }

    private func installButton(_ harness: HarnessKind) -> Button {
        let button = ConversationStyle.grayButton(L10n.string("Install…")) { [weak self] in self?.install(harness) }
        button.fontSize = SettingsStyle.detailFontSize
        button.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        button.verticalAlignment = .center
        try? AutomationProperties.setName(button, L10n.format("Install %@", harness.displayName))
        return button
    }

    private func install(_ harness: HarnessKind) {
        guard let descriptor = HarnessCatalog.descriptor(for: harness) else { return }
        let options = CLIInstallCatalog.options(for: harness)
        log.write("install: shown \(harness.rawValue) \(options.map(\.recipe.tool).joined(separator: ", "))")
        HarnessInstallDialog.show(descriptor, options: options, in: view) { [weak self] in self?.computer?.installer.install($0) }
    }

    private func draw(_ detail: Detail) {
        let harness = detail.row.harness
        detailPage.children.clear()
        let back = ConversationStyle.grayButton(L10n.string("Back")) { [weak self] in self?.open(nil) }
        back.horizontalAlignment = .left
        detailPage.children.append(back)
        detailPage.children.append(SettingsGroup([heading(detail)]).view)

        let choose = host == nil ? SettingsGroup.button(L10n.string("Choose…")) { [weak self] in self?.choose(harness) }
            : choiceButton(detail)
        choose.isEnabled = detail.canChoose
        try? AutomationProperties.setName(choose, L10n.string("Select runtime"))
        let controls = ConversationStyle.row((detail.row.canInstall ? [installButton(harness)] : []) + [choose], spacing: 8)
        let runtime = StackPanel()
        runtime.spacing = 6
        runtime.children.append(SettingsGroup.row(title: L10n.string("Runtime"), control: controls).row)
        runtime.children.append(Self.status(detail.row))
        if let words = detail.runtime {
            let path = SettingsGroup.text(words)
            path.fontFamily = ConversationStyle.codeFont()
            path.isTextSelectionEnabled = true
            runtime.children.append(path)
        }
        if let version = detail.version {
            let words = SettingsGroup.text(version.text)
            if !version.isVerified { words.foreground = ComposerParts.orange.brush }
            runtime.children.append(words)
        }
        if detail.row.phase == .failed, !detail.row.isInstalled, let site = HarnessCatalog.descriptor(for: harness)?.websiteURL {
            let guide = SettingsGroup.button(L10n.string("Installation guide")) { _ = WindowsBrowser.open(site) }
            runtime.children.append(guide)
        }
        let group = SettingsGroup([runtime])
        if !detail.reading.isEmpty { group.append(SettingsGroup.text(detail.reading.joined(separator: "\n"))) }
        detailPage.children.append(group.view)
    }

    private func heading(_ detail: Detail) -> Grid {
        let harness = detail.row.harness
        let grid = Grid()
        grid.columnSpacing = 12
        SidebarStyle.columns(grid, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        if let logo = HarnessIcon.element(for: harness, size: Self.detailLogoSize) {
            logo.verticalAlignment = .top
            grid.children.append(logo)
        }
        let words = StackPanel()
        words.spacing = 4
        words.verticalAlignment = .center
        let name = SettingsGroup.text(harness.displayName, isTitle: true)
        name.fontSize = 15
        name.fontWeight = UWP.FontWeight(weight: 600)
        try? AutomationProperties.setHeadingLevel(name, .level2)
        words.children.append(name)
        for account in detail.accounts { words.children.append(SettingsGroup.text(account)) }
        try? Grid.setColumn(words, 1)
        grid.children.append(words)
        let accounts = SettingsGroup.button(SettingsSection.accounts.title) { [weak self] in self?.onShowAccounts(harness) }
        accounts.verticalAlignment = .top
        try? Grid.setColumn(accounts, 2)
        grid.children.append(accounts)
        return grid
    }

    private func choiceButton(_ detail: Detail) -> Button {
        let harness = detail.row.harness
        let menu = MenuFlyout()
        for choice in detail.choices {
            let item = ToggleMenuFlyoutItem()
            item.text = choice.label
            item.isChecked = choice.selected
            item.click.addHandler { [weak self] _, _ in
                self?.runtimeSelections.onSelectRemoteRuntime?(harness, choice.id)
                self?.log.write("settings harness runtime chosen: \(harness.rawValue)")
            }
            menu.items.append(item)
        }
        let button = SettingsGroup.button(L10n.string("Choose…")) {}
        button.flyout = menu
        return button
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
