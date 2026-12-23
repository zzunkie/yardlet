import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class HarnessAccountSettings {
    let view = StackPanel()
    private let model: AppModel
    private let signIn: HarnessSignIn
    private let chosenHarness: @MainActor () -> HarnessKind?
    private let windowHandle: @MainActor () -> UInt64
    private let log: QAEventLog
    private let search = TextBox()
    private let refresh = ComposerParts.iconButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh usage"), size: 13,
                                                   foreground: WindowsTheme.text, fill: nil, radius: 6)
    private lazy var add = SettingsGroup.button(L10n.string("Add account")) { [weak self] in self?.addAccount() }
    private let filters = WrappingRow(spacing: 4)
    private let problem = SettingsGroup.text("")
    private let empty = SettingsGroup.text("")
    private let listHolder = Border()
    private let foundHolder = Border()
    private let settings: CatalogSettingRows
    private var filter = AccountHarnessScope.Filter.inUse
    private var usage = AccountHarnessScope.Usage(withTasks: [])
    private var generation = 0
    private var isShown = false
    private var visit = 0
    private var clock: Task<Void, Never>?
    private var drawnFilters: FilterState?
    private var drawnFound: [DiscoveredAccountHome] = []
    private var addsOnAppearance = false
    private var slots: [Slot] = []

    private struct FilterState: Equatable {
        var harnesses: [HarnessKind]
        var chosen: AccountHarnessScope.Filter
    }

    private struct State {
        var filters: FilterState
        var sections: [[AccountListEntry]]
        var found: [DiscoveredAccountHome]
        var empty: String?
        var problem: String?
        var isChecking: Bool
    }

    private struct Slot {
        var place: Place
        var entry: AccountListEntry
        var holder: Border
        var row: AccountEntryView
    }

    private struct Place: Equatable {
        var id: String
        var separator: Double?
    }

    init(model: AppModel, signIn: HarnessSignIn, log: QAEventLog, chosenHarness: @escaping @MainActor () -> HarnessKind?,
         windowHandle: @escaping @MainActor () -> UInt64) {
        self.model = model
        self.signIn = signIn
        self.log = log
        self.chosenHarness = chosenHarness
        self.windowHandle = windowHandle
        settings = CatalogSettingRows([.newTaskAccountAutomatically, .continueAtUsageLimit, .moveTasksToAccountsWithRoom],
                                      log: log) { model.settingsContext }
        view.spacing = 12
        view.children.append(makeHeader())
        view.children.append(filters.view)
        problem.foreground = ComposerParts.orange.brush
        for element in [problem, empty, listHolder, foundHolder] as [UIElement] {
            element.visibility = .collapsed
            view.children.append(element)
        }
        let switches = Border()
        switches.margin = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        switches.child = settings.view
        view.children.append(switches)
        view.loaded.addHandler { [weak self] _, _ in self?.appear() }
        view.unloaded.addHandler { [weak self] _, _ in self?.disappear() }
    }

    var places: [String: FrameworkElement] {
        settings.places.merging([SettingsSearch.Anchor.addAccount: add]) { first, _ in first }
    }

    private func makeHeader() -> Grid {
        let header = Grid()
        header.columnSpacing = 8
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        search.placeholderText = L10n.string("Search accounts")
        try? AutomationProperties.setName(search, L10n.string("Search accounts"))
        search.fontSize = SettingsStyle.controlFontSize
        search.minHeight = SettingsStyle.searchHeight
        search.padding = Thickness(left: 10, top: 4, right: 6, bottom: 4)
        SidebarStyle.styleSearch(search, cornerRadius: SettingsStyle.searchCornerRadius, fill: WindowsTheme.input)
        search.textChanged.addHandler { [weak self] _, _ in self?.follow() }
        header.children.append(search)
        refresh.click.addHandler { [weak self] _, _ in self?.check(.refresh) }
        try? Grid.setColumn(refresh, 1)
        header.children.append(refresh)
        add.fontSize = SettingsStyle.controlFontSize
        try? Grid.setColumn(add, 2)
        header.children.append(add)
        return header
    }

    func reveal(_ harness: HarnessKind?, adding: Bool) {
        if let harness { choose(.harness(harness)) }
        guard adding else { return }
        if view.isLoaded { return addAccount() }
        addsOnAppearance = true
    }

    private func appear() {
        guard !isShown else { return }
        isShown = true
        visit += 1
        let current = visit
        usage = AccountHarnessScope.Usage(
            withTasks: Set(model.store.sessions.map(\.harness)), chosenForNewTask: chosenHarness(),
            withSubagents: AccountHarnessScope.SubagentUse.harnesses(in: model.preferences))
        follow()
        if addsOnAppearance {
            addsOnAppearance = false
            addAccount()
        }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                let now = Date()
                for slot in self.slots { slot.row.tick(now) }
            }
        }
        Task {
            let connections = model.connections
            await connections.findUnsavedAccountHomes()
            for harness in Set(connections.connections.map(\.harness)) {
                await connections.inspectRegistrations(for: harness, runtimeSelections: model.runtimeSelections)
            }
            await connections.checkList(.manage, choices: [], manageHarnesses: available,
                                        runtimeSelections: model.runtimeSelections)
            guard isShown, visit == current else { return }
            await connections.startLiveUpdates(runtimeSelections: model.runtimeSelections)
            if !isShown || visit != current { await connections.stopLiveUpdates() } else { followsLiveUpdates = true }
        }
    }

    private var followsLiveUpdates = false

    private func disappear() {
        isShown = false
        generation += 1
        clock?.cancel()
        clock = nil
        guard followsLiveUpdates else { return }
        followsLiveUpdates = false
        Task { await model.connections.stopLiveUpdates() }
    }

    private var available: [HarnessKind] {
        AccountHarnessScope.available(store: model.connections, runtimeSelections: model.runtimeSelections)
    }

    private var harnesses: [HarnessKind] {
        let available = available
        return AccountHarnessScope.harnesses(for: filter, available: available, inUse: AccountHarnessScope.inUse(
            available: available, usage: usage, store: model.connections))
    }

    private func check(_ policy: AccountCheckPolicy) {
        let harnesses = harnesses
        Task {
            await model.connections.checkList(.manage, choices: [], manageHarnesses: harnesses, policy: policy,
                                              rechecksSubscription: policy == .refresh,
                                              runtimeSelections: model.runtimeSelections)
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
        draw(state)
    }

    private func state() -> State {
        let store = model.connections
        let harnesses = harnesses
        let choices = AccountListProjection.choices(.manage, store: store, manageHarnesses: harnesses, search: search.text)
        return State(filters: FilterState(harnesses: available, chosen: filter),
                     sections: AccountListProjection.groups(choices).map(entries),
                     found: store.foundAccounts(harnesses: harnesses, search: search.text),
                     empty: AccountListProjection.emptyText(.manage, choices: choices, search: search.text),
                     problem: store.errorMessage,
                     isChecking: store.isChecking(anyOf: harnesses))
    }

    private func entries(_ group: AccountGroup) -> [AccountListEntry] {
        let store = model.connections
        let freshness = AccountFreshnessProjection.freshness(of: group.choices, status: store.readingStatus(for:),
                                                             isChecking: store.isChecking)
        let isShared = group.choices.count > 1
        let rows = group.choices.map { choice in
            let move = choice.connection.flatMap { store.taskMoves[$0.id] }
            let assigns = choice.duplicateOf == nil && ProviderConnectionStore.allowsAutomaticAssignment(choice.harness)
            return AccountListEntry.row(AccountRowState(
                choice: choice, title: isShared ? group.memberTitle(choice) : choice.title,
                organization: isShared ? nil : choice.organizationTitle,
                line: isShared ? group.memberLine(choice) : AccountListProjection.accountLine(choice),
                isSelected: AccountListProjection.isSelected(choice, mode: .manage, store: store),
                canChoose: AccountListProjection.canChoose(choice, mode: .manage),
                freshness: isShared ? nil : freshness,
                usage: isShared ? [] : group.usageBlocks,
                status: isShared || choice.duplicateOf != nil ? choice.status : group.usageUnavailableText,
                assignment: assigns ? store.isInAutomaticAssignment(choice) : nil,
                move: move, moveTarget: move.map { store.displayName(of: $0.target) },
                phase: signIn.phases[choice.id],
                connects: AccountListProjection.offersConnect(choice, mode: .manage),
                renews: AccountListProjection.offersRenewal(choice, mode: .manage),
                showsRenewal: AccountListProjection.offersRenewalOnRow(choice, mode: .manage),
                loginActions: AccountListProjection.defaultLoginActions(choice, mode: .manage),
                shares: store.canOfferSharing(choice),
                deletes: choice.connection.map(store.canSignOutAndDelete) ?? false))
        }
        guard isShared else { return rows }
        return [.header(AccountHeaderState(
            id: group.id, title: group.identity.displayLabel,
            organization: group.choices.lazy.compactMap(\.organizationTitle).first,
            line: AccountListProjection.groupLine(group), freshness: freshness, usage: group.usageBlocks,
            status: group.usageUnavailableText))] + rows
    }

    private func draw(_ state: State) {
        drawFilters(state.filters)
        refresh.isEnabled = !state.isChecking
        add.isEnabled = canAdd
        Self.show(state.problem, in: problem)
        Self.show(state.empty, in: empty)
        drawList(state.sections)
        drawFound(state.found)
        settings.refresh()
        let isClaudeCode = filter.harness.map { $0 == .claudeCode } ?? true
        let context = model.settingsContext
        settings.places[YardletSetting.continueAtUsageLimit.id]?.visibility = isClaudeCode ? .visible : .collapsed
        settings.places[YardletSetting.moveTasksToAccountsWithRoom.id]?.visibility =
            isClaudeCode && YardletSetting.moveTasksToAccountsWithRoom.isShown(in: context) ? .visible : .collapsed
    }

    private static func show(_ words: String?, in block: TextBlock) {
        block.text = words ?? ""
        block.visibility = words == nil ? .collapsed : .visible
    }

    private func drawFilters(_ state: FilterState) {
        guard state != drawnFilters else { return }
        drawnFilters = state
        var chips = [chip(L10n.string("In use"), .inUse), chip(L10n.string("All"), .all)]
        let extra = state.chosen.harness.map { state.harnesses.contains($0) ? [] : [$0] } ?? []
        for harness in state.harnesses + extra { chips.append(chip(harness.displayName, .harness(harness))) }
        filters.fill(chips)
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

    private func drawList(_ sections: [[AccountListEntry]]) {
        var places: [Place] = []
        var entries: [AccountListEntry] = []
        for (index, section) in sections.enumerated() {
            let bordersShared = index > 0 && (section.count > 1 || sections[index - 1].count > 1)
            for (row, entry) in section.enumerated() {
                let separator: Double? = row > 0 ? AccountListStyle.textLeading
                    : index == 0 ? nil : bordersShared ? 0 : AccountListStyle.textLeading
                places.append(Place(id: entry.id, separator: separator))
                entries.append(entry)
            }
        }
        listHolder.visibility = entries.isEmpty ? .collapsed : .visible
        guard places == slots.map(\.place) else {
            let group = SettingsGroup()
            slots = zip(places, entries).map { place, entry in
                let row = makeRow(entry)
                let holder = group.append(row.view, padding: AccountListStyle.rowPadding, separatorInset: place.separator ?? 0)
                return Slot(place: place, entry: entry, holder: holder, row: row)
            }
            listHolder.child = group.view
            writeList(entries)
            return
        }
        var changed = false
        for index in slots.indices where slots[index].entry != entries[index] && !slots[index].row.isOpen {
            let focused = slots[index].row.focused
            let row = makeRow(entries[index])
            slots[index].entry = entries[index]
            slots[index].row = row
            slots[index].holder.child = row.view
            if let focused {
                try? view.updateLayout()
                row.focus(focused)
            }
            changed = true
        }
        if changed { writeList(entries) }
    }

    private func writeList(_ entries: [AccountListEntry]) {
        log.write("settings accounts: " + entries.map { entry in
            switch entry {
            case let .header(state): "group \(state.line)"
            case let .row(state): "\(state.choice.harness.rawValue) \(state.choice.status)\(state.isSelected ? " selected" : "")"
            }
        }.joined(separator: ", "))
    }

    private func makeRow(_ entry: AccountListEntry) -> AccountEntryView {
        AccountEntryView(entry, onClosed: { [weak self] in self?.follow() }) { [weak self] action, choice in
            self?.perform(action, on: choice)
        }
    }

    private func perform(_ action: AccountRowAction, on choice: AccountChoice) {
        switch action {
        case .choose: model.connections.choose(choice)
        case .connect: signIn.start(choice, email: choice.signInEmail)
        case .renew: signIn.start(choice, email: choice.snapshot?.accountLabel)
        case .cancelSignIn: signIn.cancel(choice)
        case let .assign(included): model.connections.setInAutomaticAssignment(included, for: choice)
        case let .login(action): confirmSignOut(choice, signsInAfter: action == .signInWithAnotherAccount)
        case .share:
            if let sharing = choice.connection.flatMap(model.connections.sharing(of:)) { ask(sharing) }
        case let .remove(kind):
            if let connection = choice.connection { confirmRemoval(connection, kind) }
        }
    }

    private var canAdd: Bool {
        let harnesses = AccountAddition.harnesses(runtimeSelections: model.runtimeSelections)
        return filter.harness.map(harnesses.contains) ?? !harnesses.isEmpty
    }

    private func addAccount() {
        guard canAdd else { return }
        AddAccountDialog(model: model, harness: filter.harness, log: log, windowHandle: windowHandle).show(in: view) {
            [weak self] connection in
            guard let self else { return }
            self.signIn.start(self.model.connections.choice(for: connection.harness, connection: connection))
        } onAdded: { [weak self] connection in
            guard let self else { return }
            Task {
                guard await AccountAddition.select(connection, in: self.model.connections,
                                                   runtimeSelections: self.model.runtimeSelections) else { return }
                await self.recheck(connection)
            }
        }
    }

    private func recheck(_ connection: ProviderConnection, policy: AccountCheckPolicy = .ifStale) async {
        await model.connections.check(defaultsOf: [], savedOf: [connection.harness], connectionIDs: [connection.id],
                                      policy: policy, runtimeSelections: model.runtimeSelections)
    }

    private func addFound(_ found: DiscoveredAccountHome) {
        if let sharing = model.connections.sharingChoice(for: found) {
            ask(sharing)
        } else {
            finish(AccountHomeSharing(connection: found.connection, found: found, plan: ClaudeAccountHome.Plan()), links: false)
        }
    }

    private func ask(_ sharing: AccountHomeSharing) {
        AccountShareDialog.show(sharing, defaultFolder: model.connections.claudeDefaultHome, in: view) { [weak self] links in
            self?.finish(sharing, links: links)
        }
    }

    private func finish(_ sharing: AccountHomeSharing, links: Bool) {
        do {
            try model.connections.finish(sharing, links: links)
            log.write("settings accounts: \(sharing.found == nil ? "shared" : "added")\(links ? " with links" : "")")
        } catch {
            log.write("settings accounts: sharing failed: \(error)")
            AccountDialogs.note(error.localizedDescription, in: view)
        }
        Task { await recheck(sharing.connection, policy: .restart) }
    }

    private func confirm(_ words: AccountConfirmation, then: @escaping @MainActor () -> Void) {
        let dialog = AccountDialogs.dialog(title: words.title, in: view)
        dialog.content = AccountDialogs.words(words.message)
        dialog.primaryButtonText = words.action
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            then()
        }
    }

    private func confirmSignOut(_ choice: AccountChoice, signsInAfter: Bool) {
        confirm(.signOut(of: choice.harness, signsInAfter: signsInAfter)) { [weak self] in
            self?.signIn.signOut(choice, signsInAfter: signsInAfter)
        }
    }

    private func confirmRemoval(_ connection: ProviderConnection, _ kind: AccountRemoval) {
        let store = model.connections
        let tasks = model.accountTasks(on: connection)
        let targets = store.taskMoveTargets(for: connection)
        guard kind == .fromList, tasks.total > 0, !targets.isEmpty else {
            confirm(.removal(kind, of: connection, tasks: tasks.total, store: store)) { [weak self] in
                guard let self else { return }
                self.remove(connection, AccountConfirmation.performed(kind, tasks: self.model.accountTasks(on: connection).total))
            }
            return
        }
        AccountDialogs.removal(of: connection, name: store.displayName(of: connection), tasks: tasks,
                               targets: targets.map { ($0, store.displayName(of: $0)) }, in: view) { [weak self] target in
            guard let self else { return }
            guard let target else { return self.remove(connection, .fromList) }
            Task { await self.model.moveTasks(from: connection, to: target) }
        }
    }

    private func remove(_ connection: ProviderConnection, _ kind: AccountRemoval) {
        let connections = model.connections, runtimeSelections = model.runtimeSelections
        Task {
            do {
                switch kind {
                case .fromList: try await connections.remove(connection, runtimeSelections: runtimeSelections)
                case .signOutAndDelete:
                    await connections.inspectRegistrations(for: connection.harness, runtimeSelections: runtimeSelections)
                    try await connections.signOutAndDelete(connection,
                        executableURL: runtimeSelections.selectedURL(for: connection.harness))
                }
                log.write("settings accounts: \(kind == .fromList ? "removed" : "deleted") \(connection.harness.rawValue)")
            } catch {
                log.write("settings accounts: removal failed: \(error)")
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
        dialog.xamlRoot = view.xamlRoot
        dialog.requestedTheme = view.actualTheme
        return dialog
    }

    static func words(_ text: String) -> TextBlock {
        let block = TextBlock()
        block.text = text
        block.textWrapping = .wrap
        return block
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
            ? L10n.format("%lld tasks use this account. The login and its folder stay.", Int64(tasks.total))
            : L10n.format("%lld tasks use this account, %lld of them archived. The login and its folder stay.",
                          Int64(tasks.total), Int64(tasks.archived))))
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
        target.margin = Thickness(left: 28, top: 0, right: 0, bottom: 0)
        let picker = ComboBox()
        picker.header = L10n.string("Move to")
        for item in targets { picker.items.append(item.title) }
        picker.selectedIndex = 0
        target.children.append(picker)
        if tasks.working > 0 {
            target.children.append(SettingsGroup.text(L10n.format(
                "%lld tasks are working now. They move when their turns end, and the account leaves the list once every task has moved.",
                Int64(tasks.working))))
        }
        for element in [moves, target, stays] as [UIElement] { content.children.append(element) }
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
    private let spacing: Double
    private var items: [FrameworkElement] = []
    private var lines: [Range<Int>] = []

    init(spacing: Double) {
        self.spacing = spacing
        view.spacing = spacing
        view.sizeChanged.addHandler { [weak self] _, _ in self?.arrange() }
    }

    func fill(_ items: [FrameworkElement]) {
        self.items = items
        lines = []
        place([items.indices])
        arrange()
    }

    private func arrange() {
        let width = view.actualWidth
        guard width > 0, !items.isEmpty else { return }
        var lines: [Range<Int>] = []
        var start = 0
        var used = 0.0
        for (index, item) in items.enumerated() {
            try? item.measure(.init(width: .infinity, height: .infinity))
            let next = Double(item.desiredSize.width)
            if index > start, used + spacing + next > width {
                lines.append(start..<index)
                start = index
                used = next
            } else {
                used += (index > start ? spacing : 0) + next
            }
        }
        lines.append(start..<items.count)
        place(lines)
    }

    private func place(_ lines: [Range<Int>]) {
        guard lines != self.lines else { return }
        self.lines = lines
        for index in 0..<view.children.size { (view.children.getAt(index) as? StackPanel)?.children.clear() }
        view.children.clear()
        for line in lines { view.children.append(ConversationStyle.row(Array(items[line]), spacing: spacing)) }
    }
}
