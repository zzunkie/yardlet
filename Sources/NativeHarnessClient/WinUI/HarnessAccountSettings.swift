import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class HarnessAccountSettings {
    private let view = StackPanel()
    private let head = StackPanel()
    private let connections: ProviderConnectionStore
    private let runtimeSelections: RuntimeSelectionStore
    private let computer: Computer?
    private let host: RemoteHostModel?
    private let log: QAEventLog
    private let search = TextBox()
    private let refresh = SettingsGroup.glyphButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh usage"))
    private lazy var add = SettingsGroup.button(L10n.string("Add account")) { [weak self] in self?.addAccount(then: .offersUse) }
    private let filters = WrappingRow(spacing: 4)
    private let note = SettingsGroup.text("")
    private let problem = SettingsGroup.text("")
    private lazy var report = FeedbackDialog.link { [weak self] link in
        FeedbackDialog.open(.problem(surface: .settings, harness: nil, failure: .init(kind: "accountCheck"),
                                     message: (self?.problem.text).map(WholeWords.plain)), from: link)
    }
    private let empty = SettingsGroup.text("")
    private lazy var list = AccountListRows(.settings, resetContext: computer?.model.usageResetContext,
                                            onClosed: { [weak self] in self?.follow() },
                                            onDrawn: { [weak self] in self?.writeList($0) },
                                            perform: { [weak self] in self?.perform($0, on: $1) })
    private let foundHolder = Border()
    private let settings: CatalogSettingRows
    private var filter = AccountHarnessScope.Filter.inUse
    private var usage = AccountHarnessScope.Usage(withTasks: [])
    private var generation = 0
    private var isShown = false
    private var visit = 0
    private var drawnFilters: FilterState?
    private var drawnFound: [DiscoveredAccountHome] = []
    private var addsOnAppearance = false

    private struct Computer {
        var model: AppModel
        var signIn: HarnessSignIn
        var chosenHarness: @MainActor () -> HarnessKind?
        var windowHandle: @MainActor () -> UInt64
    }

    private struct FilterState: Equatable {
        var harnesses: [HarnessKind]
        var chosen: AccountHarnessScope.Filter
    }

    private struct State {
        var filters: FilterState
        var sections: [[AccountListEntry]]
        var found: [DiscoveredAccountHome]
        var note: String?
        var empty: String?
        var problem: String?
        var isChecking: Bool
    }

    convenience init(model: AppModel, signIn: HarnessSignIn, log: QAEventLog,
                     chosenHarness: @escaping @MainActor () -> HarnessKind?,
                     windowHandle: @escaping @MainActor () -> UInt64) {
        self.init(connections: model.connections, runtimeSelections: model.runtimeSelections,
                  computer: Computer(model: model, signIn: signIn, chosenHarness: chosenHarness, windowHandle: windowHandle),
                  host: nil, switches: .app { model.settingsContext }, log: log)
    }

    convenience init(host: RemoteHostModel, log: QAEventLog) {
        self.init(connections: host.remoteConnections, runtimeSelections: host.remoteRuntimeSelections, computer: nil,
                  host: host, switches: Self.switches(of: host), log: log)
    }

    private init(connections: ProviderConnectionStore, runtimeSelections: RuntimeSelectionStore, computer: Computer?,
                 host: RemoteHostModel?, switches: SettingRowSource, log: QAEventLog) {
        self.connections = connections
        self.runtimeSelections = runtimeSelections
        self.computer = computer
        self.host = host
        self.log = log
        settings = CatalogSettingRows([.newTaskAccountAutomatically, .continueAtUsageLimit, .moveTasksToAccountsWithRoom],
                                      log: log, group: SettingsGroup(isCard: SettingsStyle.look.isDesign), source: switches)
        head.spacing = 12
        head.children.append(makeHeader())
        head.children.append(filters.view)
        view.spacing = 12
        problem.foreground = ComposerParts.orange.brush
        for element in [note, problem, report, empty, list.view, foundHolder] as [UIElement] {
            element.visibility = .collapsed
            view.children.append(element)
        }
        foundHolder.margin = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        view.loaded.addHandler { [weak self] _, _ in self?.appear() }
        view.onLeavingPage { [weak self] in self?.disappear() }
    }

    private static func switches(of host: RemoteHostModel) -> SettingRowSource {
        SettingRowSource(value: { [weak host] setting in
            guard let state = host?.hostAccountsState else { return nil }
            let isOn = switch setting.id {
            case YardletSetting.newTaskAccountAutomatically.id: state.picksNewTaskAccount
            case YardletSetting.continueAtUsageLimit.id: state.continuesAtUsageLimit
            default: state.movesTasksToAccountWithRoom
            }
            return isOn ? YardletSetting.on : YardletSetting.off
        }, set: { [weak host] setting, value in
            guard let host, host.canEditHostSettings else { return "" }
            let isSet = await host.performHostAccountMutation(
                .setHostAccount(settingID: setting.id, enabled: value == YardletSetting.on))
            return isSet ? nil : RemoteHostSettingsPane.takeRefusal(of: host)
        }, isEditable: { [weak host] _ in host?.canEditHostSettings == true }, isReached: { [weak host] in host?.isConnected == true })
    }

    var page: SettingsPage {
        SettingsPage(body: view, head: head, headPlaces: [SettingsSearch.Anchor.addAccount], foot: settings.view,
                     footPlaces: Set(settings.places.keys))
    }

    var places: [String: FrameworkElement] {
        guard computer != nil else { return settings.places }
        return settings.places.merging([SettingsSearch.Anchor.addAccount: add]) { first, _ in first }
    }

    private func makeHeader() -> Grid {
        let header = Grid()
        header.columnSpacing = 12
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        header.children.append(SearchRow.style(search, words: L10n.string("Search accounts"),
                                               height: SettingsStyle.headControlHeight, cornerRadius: SettingsStyle.headSearchRadius))
        search.textChanged.addHandler { [weak self] _, _ in self?.follow() }
        refresh.click.addHandler { [weak self] _, _ in
            if let self, !PressUnderWay.isUnderWay(self.refresh) { self.check(.refresh) }
        }
        try? Grid.setColumn(refresh, 1)
        header.children.append(refresh)
        guard computer != nil else { return header }
        add.minHeight = SettingsStyle.headControlHeight
        try? Grid.setColumn(add, 2)
        header.children.append(add)
        return header
    }

    func reveal(_ harness: HarnessKind?, adding: Bool) {
        if let harness { choose(.harness(harness)) } else if adding { choose(.inUse) }
        guard adding else { return }
        if view.isLoaded { return addAccount(then: .uses) }
        addsOnAppearance = true
    }

    private func appear() {
        guard !isShown else { return }
        isShown = true
        visit += 1
        let current = visit
        if let computer {
            usage = AccountHarnessScope.Usage(
                withTasks: Set(computer.model.store.sessions.map(\.harness)), chosenForNewTask: computer.chosenHarness(),
                withSubagents: AccountHarnessScope.SubagentUse.harnesses(in: computer.model.preferences))
        }
        follow()
        if addsOnAppearance {
            addsOnAppearance = false
            addAccount(then: .uses)
        }
        guard host == nil else { return }
        Task {
            await connections.findUnsavedAccountHomes()
            for harness in Set(connections.connections.map(\.harness)) {
                await connections.inspectRegistrations(for: harness, runtimeSelections: runtimeSelections)
            }
            await connections.checkList(.manage, choices: [], manageHarnesses: available, runtimeSelections: runtimeSelections)
            guard isShown, visit == current else { return }
            await connections.startLiveUpdates(runtimeSelections: runtimeSelections)
            if !isShown || visit != current { await connections.stopLiveUpdates() } else { followsLiveUpdates = true }
        }
    }

    private var followsLiveUpdates = false
    private var isLooking = false

    func windowBecameActive() {
        guard isShown, host == nil, !isLooking else { return }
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
        computer?.signIn.withdrawOffers()
        guard followsLiveUpdates else { return }
        followsLiveUpdates = false
        Task { await connections.stopLiveUpdates() }
    }

    private var available: [HarnessKind] {
        AccountHarnessScope.available(store: connections, runtimeSelections: runtimeSelections)
    }

    private var harnesses: [HarnessKind] {
        let available = available
        return AccountHarnessScope.harnesses(for: filter, available: available, inUse: AccountHarnessScope.inUse(
            available: available, usage: host?.remoteAccountHarnessUsage ?? usage, store: connections))
    }

    private func check(_ policy: AccountCheckPolicy) {
        let harnesses = harnesses
        Task {
            await connections.checkList(.manage, choices: [], manageHarnesses: harnesses, policy: policy,
                                        rechecksSubscription: policy == .refresh, runtimeSelections: runtimeSelections)
        }
    }

    private func follow() {
        guard isShown else { return }
        generation += 1
        let current = generation
        let state = withObservationTracking {
            _ = host?.isConnected
            return self.state()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        draw(state)
    }

    private func state() -> State {
        let store = connections
        let harnesses = harnesses
        let isWaiting = host.map { $0.hostAccountsState == nil } ?? false
        let access: AccountListAccess = host.map { $0.canEditHostSettings ? .chooses : .looks } ?? .manages
        let choices = AccountListProjection.choices(.manage, store: store, manageHarnesses: harnesses, search: search.text)
        let found = host == nil ? store.foundAccounts(harnesses: harnesses, search: search.text) : []
        return State(filters: FilterState(harnesses: available, chosen: filter),
                     sections: AccountListProjection.groups(choices).map {
                         AccountListEntry.entries($0, mode: .manage, store: store, phases: computer?.signIn.shownPhases ?? [:],
                                                  offered: computer?.signIn.offered ?? [], access: access)
                     },
                     found: found,
                     note: isWaiting ? nil : host?.remoteAccountsNote,
                     empty: isWaiting ? nil : AccountListProjection.emptyText(.manage, choices: choices, search: search.text,
                                                                                findsAddable: !found.isEmpty),
                     problem: store.errorMessage,
                     isChecking: store.isChecking(anyOf: harnesses))
    }

    private func draw(_ state: State) {
        drawFilters(state.filters)
        PressUnderWay.show(state.isChecking, on: refresh)
        add.isEnabled = canAdd
        Self.show(state.note, in: note)
        Self.show(state.problem, in: problem)
        report.visibility = problem.visibility
        Self.show(state.empty, in: empty)
        list.show(state.sections)
        computer?.signIn.tell(state.sections.flatMap { $0.map(\.id) }, from: refresh)
        drawFound(state.found)
        refreshSwitches()
    }

    func refreshSwitches() {
        settings.refresh()
        showSwitches()
    }

    private func showSwitches() {
        let isClaudeCode = Self.includesClaudeCode(filter)
        settings.places[YardletSetting.continueAtUsageLimit.id]?.visibility = isClaudeCode ? .visible : .collapsed
        settings.places[YardletSetting.moveTasksToAccountsWithRoom.id]?.visibility =
            isClaudeCode && !connections.connections(for: .claudeCode).isEmpty ? .visible : .collapsed
    }

    private static func includesClaudeCode(_ filter: AccountHarnessScope.Filter) -> Bool {
        filter.harness.map { $0 == .claudeCode } ?? true
    }

    static func filter(showing anchor: String?, from filter: AccountHarnessScope.Filter) -> AccountHarnessScope.Filter {
        let onlyForClaudeCode = [YardletSetting.continueAtUsageLimit.id, YardletSetting.moveTasksToAccountsWithRoom.id]
        guard let anchor, onlyForClaudeCode.contains(anchor), !includesClaudeCode(filter) else { return filter }
        return .inUse
    }

    func makeVisible(_ anchor: String?) {
        choose(Self.filter(showing: anchor, from: filter))
        showSwitches()
    }

    private static func show(_ words: String?, in block: TextBlock) {
        WholeWords.show(words ?? "", in: block)
        block.visibility = words == nil ? .collapsed : .visible
    }

    private func drawFilters(_ state: FilterState) {
        guard state != drawnFilters else { return }
        drawnFilters = state
        var chips = [chip(L10n.string("In use"), .inUse), chip(L10n.string("All"), .all)]
        let extra = state.chosen.harness.map { state.harnesses.contains($0) ? [] : [$0] } ?? []
        for harness in state.harnesses + extra { chips.append(chip(harness.displayName, .harness(harness))) }
        let held = KeptKeyboard(in: filters.view)
        filters.fill(chips)
        held?.restore(in: filters.view)
        try? AutomationProperties.setName(filters.view, L10n.string("Harness"))
    }

    private func chip(_ title: String, _ option: AccountHarnessScope.Filter) -> Button {
        AccountChip.button(title, harness: option.harness, showsTitle: false, isChosen: filter == option) { [weak self] in
            self?.choose(option)
        }
    }

    private func choose(_ option: AccountHarnessScope.Filter) {
        guard option != filter else { return }
        filter = option
        log.write("settings accounts filter: \(option)")
        follow()
    }

    private func drawFound(_ homes: [DiscoveredAccountHome]) {
        guard homes != drawnFound else { return }
        drawnFound = homes
        foundHolder.visibility = homes.isEmpty ? .collapsed : .visible
        foundHolder.child = homes.isEmpty ? nil : FoundAccountRows.section(homes) { [weak self] in self?.addFound($0) }
        log.write("settings accounts found: " + homes.map(\.harness.rawValue).joined(separator: ", "))
    }

    private func writeList(_ entries: [AccountListEntry]) {
        log.write("settings accounts: " + entries.map { entry in
            switch entry {
            case let .header(state): "group \(QAEventLog.masked(state.line))"
            case let .row(state): "\(state.choice.harness.rawValue) \(state.choice.status)\(state.isSelected ? " selected" : "")"
            }
        }.joined(separator: ", "))
    }

    private func perform(_ action: AccountRowAction, on choice: AccountChoice) {
        switch action {
        case .choose: connections.choose(choice)
        case let .connect(provider):
            computer?.signIn.start(choice, email: choice.signInEmail, provider: provider, then: .offersUse, in: view.xamlRoot)
        case .use:
            guard let signIn = computer?.signIn else { return }
            Task { await signIn.use(choice) }
        case .renew:
            computer?.signIn.start(choice, email: choice.snapshot?.accountLabel, then: .offersUse, in: view.xamlRoot)
        case .cancelSignIn: computer?.signIn.cancel(choice)
        case let .signIn(step): computer?.signIn.perform(step, for: choice, in: view.xamlRoot)
        case let .assign(included): connections.setInAutomaticAssignment(included, for: choice)
        case let .login(action): confirmSignOut(choice, signsInAfter: action == .signInWithAnotherAccount)
        case .share:
            if let sharing = choice.connection.flatMap(connections.sharing(of:)) { ask(sharing) }
        case let .remove(kind):
            if let connection = choice.connection { confirmRemoval(connection, kind) }
        }
    }

    private var canAdd: Bool {
        guard computer != nil else { return false }
        let harnesses = AccountAddition.harnesses(runtimeSelections: runtimeSelections)
        return filter.harness.map(harnesses.contains) ?? !harnesses.isEmpty
    }

    private func addAccount(then next: HarnessSignIn.Next) {
        guard let computer, canAdd else { return }
        AddAccountDialog(model: computer.model, harness: filter.harness, log: log,
                         windowHandle: computer.windowHandle).show(in: view) { [weak self] connection in
            guard let self else { return }
            computer.signIn.start(self.connections.choice(for: connection.harness, connection: connection),
                                  then: next, in: self.view.xamlRoot)
        } onAdded: { [weak self] connection in
            guard let self else { return }
            Task {
                guard await AccountAddition.select(connection, in: self.connections,
                                                   runtimeSelections: self.runtimeSelections) else { return }
                await self.recheck(connection)
            }
        }
    }

    private func recheck(_ connection: ProviderConnection, policy: AccountCheckPolicy = .ifStale) async {
        await connections.check(defaultsOf: [], savedOf: [connection.harness], connectionIDs: [connection.id],
                                policy: policy, runtimeSelections: runtimeSelections)
    }

    private func addFound(_ found: DiscoveredAccountHome) {
        if let sharing = connections.sharingChoice(for: found) {
            ask(sharing)
        } else {
            finish(AccountHomeSharing(connection: found.connection, found: found, plan: ClaudeAccountHome.Plan()), links: false)
        }
    }

    private func ask(_ sharing: AccountHomeSharing) {
        AccountShareDialog.show(sharing, defaultFolder: connections.claudeDefaultHome, in: view) { [weak self] links in
            self?.finish(sharing, links: links)
        }
    }

    private func finish(_ sharing: AccountHomeSharing, links: Bool) {
        do {
            try connections.finish(sharing, links: links)
            log.write("settings accounts: \(sharing.found == nil ? "shared" : "added")\(links ? " with links" : "")")
        } catch {
            log.write("settings accounts: sharing failed: \(QAEventLog.masked(error))")
            AccountDialogs.note(error.localizedDescription, in: view)
        }
        Task { await recheck(sharing.connection, policy: .restart) }
    }

    private func confirmSignOut(_ choice: AccountChoice, signsInAfter: Bool) {
        AccountDialogs.confirm(.signOut(of: choice.harness, signsInAfter: signsInAfter), in: view) { [weak self] in
            guard let self else { return }
            self.computer?.signIn.signOut(choice, signsInAfter: signsInAfter, in: self.view.xamlRoot)
        }
    }

    private func confirmRemoval(_ connection: ProviderConnection, _ kind: AccountRemoval) {
        guard let model = computer?.model else { return }
        let store = connections
        let tasks = model.accountTasks(on: connection)
        let targets = store.taskMoveTargets(for: connection)
        guard kind == .fromList, tasks.total > 0, !targets.isEmpty else {
            AccountDialogs.confirm(.removal(kind, of: connection, tasks: tasks.total, store: store), in: view) { [weak self] in
                self?.remove(connection, AccountConfirmation.performed(kind, tasks: model.accountTasks(on: connection).total))
            }
            return
        }
        AccountDialogs.removal(of: connection, name: store.displayName(of: connection), tasks: tasks,
                               targets: targets.map { ($0, store.displayName(of: $0)) }, in: view) { [weak self] target in
            guard let self else { return }
            guard let target else { return self.remove(connection, .fromList) }
            Task { await model.moveTasks(from: connection, to: target) }
        }
    }

    private func remove(_ connection: ProviderConnection, _ kind: AccountRemoval) {
        guard !connections.deletions.contains(connection) else { return }
        Task {
            do {
                switch kind {
                case .fromList: try await connections.remove(connection, runtimeSelections: runtimeSelections)
                case .signOutAndDelete:
                    guard try await connections.signOutAndDeleteOnce(connection, runtimeSelections: runtimeSelections)
                    else { return }
                }
                log.write("settings accounts: \(kind == .fromList ? "removed" : "deleted") \(connection.harness.rawValue)")
            } catch {
                log.write("settings accounts: removal failed: \(QAEventLog.masked(error))")
                AccountDialogs.note(error.localizedDescription, in: view)
            }
            await connections.findUnsavedAccountHomes()
        }
    }
}

@MainActor
enum AccountDialogs {
    static func dialog(title: String, in view: FrameworkElement) -> ContentDialog {
        let dialog = ContentDialog()
        dialog.title = title
        dialog.place(over: view.xamlRoot)
        return dialog
    }

    static func words(_ text: String) -> TextBlock {
        let block = TextBlock()
        WholeWords.show(text, in: block)
        block.textWrapping = .wrap
        return block
    }

    static func confirm(_ words: AccountConfirmation, in view: FrameworkElement, then: @escaping @MainActor () -> Void) {
        let dialog = dialog(title: words.title, in: view)
        dialog.content = self.words(words.message)
        dialog.primaryButtonText = words.action
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            then()
        }
    }

    static func note(_ text: String, in view: FrameworkElement) {
        let dialog = dialog(title: L10n.string("Accounts"), in: view)
        dialog.content = words(text)
        dialog.closeButtonText = L10n.string("OK")
        Task { _ = try? await dialog.showAsync()?.get() }
    }

    static func removal(of connection: ProviderConnection, name: String, tasks: AccountTaskCount,
                        targets: [(connection: ProviderConnection, title: String)], in view: FrameworkElement,
                        perform: @escaping @MainActor (ProviderConnection?) -> Void) {
        let dialog = dialog(title: L10n.format("Remove %@ from the List?", name), in: view)
        let content = StackPanel()
        content.spacing = 12
        content.children.append(words(tasks.archived == 0
            ? L10n.counted(tasks.total, "%lld task uses this account. The login and its folder stay.",
                           "%lld tasks use this account. The login and its folder stay.")
            : L10n.counted(tasks.total, "%lld archived task uses this account. The login and its folder stay.",
                           "%lld tasks use this account, %lld of them archived. The login and its folder stay.", Int64(tasks.archived))))
        let copies = TaskAccountSwitch.copiesConversations(connection.harness)
        let moves = choice(L10n.string(copies ? "Move tasks to another account"
                                : "Move tasks to an account that shares their history"),
                           detail: L10n.string(copies
                                ? "Each conversation is copied to the selected account, and the task continues there. Archived tasks move too."
                                : "Tasks keep their conversations and continue under the selected account. Archived tasks move too."))
        let stays = choice(L10n.string("Leave the tasks in this folder"),
                           detail: L10n.string("They go on in that folder as before."))
        moves.isChecked = true

        let target = StackPanel()
        target.spacing = 8
        target.margin = Thickness(left: 20, top: 0, right: 0, bottom: 0)
        let picker = ComboBox()
        try? AutomationProperties.setName(picker, L10n.string("Move to"))
        for item in targets { picker.items.append(item.title) }
        picker.selectedIndex = 0
        let line = Grid()
        line.columnSpacing = 12
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
        let place: FrameworkElement = targets.count > 1 ? picker : words(targets.first?.title ?? "")
        for (column, part) in ([words(L10n.string("Move to")), place] as [FrameworkElement]).enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        target.children.append(line)
        if tasks.working > 0 {
            target.children.append(SettingsGroup.text(L10n.format(
                "%lld tasks are working now. They move when their turns end, and the account leaves the list once every task has moved.",
                Int64(tasks.working))))
        }
        for element in [moves, stays, target] as [UIElement] { content.children.append(element) }
        ChoiceRadios.takeKeys(of: [moves, stays], in: content)
        dialog.content = content
        dialog.primaryButtonText = L10n.string("Move and Remove")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        moves.checked.addHandler { _, _ in
            target.visibility = .visible
            dialog.primaryButtonText = L10n.string("Move and Remove")
        }
        stays.checked.addHandler { _, _ in
            target.visibility = .collapsed
            dialog.primaryButtonText = L10n.string("Remove from List")
        }
        Task {
            defer { dialog.content = nil }
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            guard moves.isChecked == true else { return perform(nil) }
            let index = Int(picker.selectedIndex)
            guard targets.indices.contains(index) else { return }
            perform(targets[index].connection)
        }
    }

    private static func choice(_ title: String, detail: String) -> RadioButton {
        let column = StackPanel()
        column.spacing = 2
        column.children.append(words(title))
        column.children.append(SettingsGroup.text(detail))
        let button = RadioButton()
        button.content = column
        button.groupName = "account-removal"
        button.verticalContentAlignment = .top
        try? AutomationProperties.setName(button, title + ", " + detail)
        return button
    }
}

@MainActor
final class WrappingRow {
    let view = StackPanel()
    private let lines: WrappedLines

    init(spacing: Double, alignment: HorizontalAlignment = .left, _ items: [FrameworkElement] = []) {
        lines = WrappedLines(spacing: spacing, alignment: alignment)
        view.spacing = spacing
        view.sizeChanged.addHandler { [lines] sender, _ in
            if let view = sender as? StackPanel { lines.arrange(in: view) }
        }
        if !items.isEmpty { fill(items) }
    }

    func fill(_ items: [FrameworkElement]) {
        lines.fill(items, in: view)
    }

    nonisolated static func lines(of widths: [Double], spacing: Double, in width: Double) -> [Range<Int>] {
        guard !widths.isEmpty else { return [] }
        var lines: [Range<Int>] = []
        var start = 0
        var used = 0.0
        for (index, next) in widths.enumerated() {
            let gap = used > 0 && next > 0 ? spacing : 0
            if used > 0, used + gap + next > width {
                lines.append(start..<index)
                start = index
                used = next
            } else {
                used += gap + next
            }
        }
        lines.append(start..<widths.count)
        return lines
    }
}

@MainActor
private final class WrappedLines {
    private let spacing: Double
    private let alignment: HorizontalAlignment
    private var items: [(element: FrameworkElement, widest: Double)] = []
    private var lines: [Range<Int>] = []

    init(spacing: Double, alignment: HorizontalAlignment) {
        self.spacing = spacing
        self.alignment = alignment
    }

    func fill(_ items: [FrameworkElement], in view: StackPanel) {
        for (item, widest) in self.items { item.maxWidth = widest }
        self.items = items.map { ($0, $0.maxWidth) }
        lines = []
        place([items.indices], in: view)
        arrange(in: view)
    }

    func arrange(in view: StackPanel) {
        let width = view.actualWidth
        guard width > 0, !items.isEmpty else { return }
        let widths = items.map { item, widest in
            item.maxWidth = min(widest, width)
            try? item.measure(.init(width: .infinity, height: .infinity))
            return Double(item.desiredSize.width)
        }
        place(WrappingRow.lines(of: widths, spacing: spacing, in: width), in: view)
    }

    private func place(_ lines: [Range<Int>], in view: StackPanel) {
        guard lines != self.lines else { return }
        self.lines = lines
        let held = HeldFocus(items.compactMap { $0.element as? Control })
        for index in 0..<view.children.size { (view.children.getAt(index) as? StackPanel)?.children.clear() }
        view.children.clear()
        for line in lines {
            let row = ConversationStyle.row(items[line].map(\.element), spacing: spacing)
            row.horizontalAlignment = alignment
            row.sizeChanged.addHandler { [weak self] sender, _ in
                if let view = (sender as? StackPanel)?.parent as? StackPanel { self?.arrange(in: view) }
            }
            view.children.append(row)
        }
        if let held { Task { held.restore() } }
    }
}
