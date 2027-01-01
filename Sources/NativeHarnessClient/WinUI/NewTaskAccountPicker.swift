import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class NewTaskAccountPicker {
    struct State {
        var automatic: Bool?
        var sections: [[AccountListEntry]] = []
        var empty: String?
        var problem: String?
        var isChecking = false
    }

    struct Source {
        var harness: HarnessKind
        var resetContext: UsageResetContext?
        var read: @MainActor (_ isRefreshing: Bool) -> State
        var check: @MainActor (AccountCheckPolicy) async -> Void
        var chooseAutomatic: @MainActor () -> Void
        var perform: @MainActor (AccountRowAction, AccountChoice, XamlRoot?) -> Void
        var add: (@MainActor () -> Void)?
        var manage: (@MainActor () -> Void)?
        var leave: (@MainActor () -> Void)?
        var tell: @MainActor (_ ids: [String], _ place: FrameworkElement) -> Void = { _, _ in }
    }

    private static let width: Double = 420
    private static let maxListHeight: Double = 330
    private let button: Button
    private let flyout = Flyout()
    private let source: Source
    private let log: QAEventLog
    private let content = StackPanel()
    private let refresh = ComposerParts.iconButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh usage"), size: 13,
                                                   foreground: WindowsTheme.text, fill: nil, radius: 6)
    private let problem = SettingsGroup.prose()
    private lazy var report = FeedbackDialog.link { [weak self] _ in self?.reportProblem() }
    private let empty = SettingsGroup.text("")
    private let automatic = Border()
    private var automaticButton: Button?
    private var shownAutomatic: Bool?
    private lazy var list = AccountListRows(.narrowCards, resetContext: source.resetContext,
                                            onClosed: { [weak self] in self?.follow() },
                                            onDrawn: { _ in },
                                            perform: { [weak self] in self?.perform($0, on: $1) })
    private var isOpen = false
    private var isRefreshing = false
    private var chosenAt = Date.distantPast
    private var generation = 0

    init(_ button: Button, _ source: Source, log: QAEventLog) {
        self.button = button
        self.source = source
        self.log = log
        InterfaceFonts.shared.fill(flyout, with: content)
        flyout.placement = .top
        flyout.opening.addHandler { [weak self] _, _ in self?.open() }
        flyout.opened.addHandler { [weak self] _, _ in self?.focus() }
        flyout.closed.addHandler { [weak self] _, _ in
            self?.isOpen = false
            self?.generation += 1
        }
        button.flyout = flyout
    }

    var keepsFocus: Bool { button.focusState != .unfocused || Date().timeIntervalSince(chosenAt) < 2 }

    func takeFocus() {
        try? button.updateLayout()
        WindowKeyboard.give(to: button)
    }

    private func open() {
        if content.children.size == 0 { build() }
        isOpen = true
        follow()
        log.write("new task accounts: shown")
        Task { [source] in await source.check(.ifStale) }
    }

    private func focus() {
        guard let automaticButton else {
            list.focusFirstChoice()
            return
        }
        _ = try? automaticButton.focus(.programmatic)
    }

    private func build() {
        content.width = Self.width
        content.spacing = 12
        content.xyFocusKeyboardNavigation = .enabled
        content.children.append(header())
        problem.foreground = ComposerParts.orange.brush
        content.children.append(problem)
        content.children.append(report)
        content.children.append(empty)
        automatic.visibility = .collapsed
        let rows = StackPanel()
        rows.spacing = 8
        ListKeys.moveRows(in: rows)
        rows.children.append(automatic)
        rows.children.append(list.view)
        let scroller = ScrollViewer()
        scroller.content = rows
        scroller.maxHeight = Self.maxListHeight
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        content.children.append(scroller)
        guard source.add != nil || source.manage != nil else { return }
        content.children.append(CalendarParts.rule())
        content.children.append(footer())
    }

    private func header() -> Grid {
        let header = Grid()
        header.columnSpacing = 8
        SidebarStyle.columns(header, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        if let icon = HarnessIcon.element(for: source.harness) {
            icon.verticalAlignment = .center
            header.children.append(icon)
        }
        let name = SettingsGroup.text(source.harness.displayName, isTitle: true)
        name.verticalAlignment = .center
        try? Grid.setColumn(name, 1)
        header.children.append(name)
        refresh.click.addHandler { [weak self] _, _ in self?.refreshUsage() }
        try? Grid.setColumn(refresh, 2)
        header.children.append(refresh)
        return header
    }

    private func footer() -> Grid {
        let footer = Grid()
        SidebarStyle.columns(footer, [SidebarStyle.star, SidebarStyle.auto])
        if let add = source.add {
            let button = leaving(L10n.string("Add another account"), add)
            button.horizontalAlignment = .left
            footer.children.append(button)
        }
        if let manage = source.manage {
            let button = leaving(L10n.string("Manage accounts"), manage)
            try? Grid.setColumn(button, 1)
            footer.children.append(button)
        }
        return footer
    }

    private func leaving(_ title: String, _ action: @escaping @MainActor () -> Void) -> Button {
        ConversationStyle.grayButton(title) { [weak self] in
            try? self?.flyout.hide()
            action()
        }
    }

    private func follow() {
        guard isOpen else { return }
        generation += 1
        let current = generation
        let state = withObservationTracking { source.read(isRefreshing) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        PressUnderWay.show(state.isChecking || isRefreshing, on: refresh)
        Self.show(state.problem, in: problem)
        report.visibility = problem.visibility
        Self.show(state.empty, in: empty)
        showAutomatic(state.automatic)
        list.show(state.sections)
        source.tell(state.sections.flatMap { $0.map(\.id) }, refresh)
    }

    private static func show(_ words: String?, in block: TextBlock) {
        WholeWords.show(words ?? "", in: block)
        block.visibility = words == nil ? .collapsed : .visible
    }

    private func reportProblem() {
        let message = WholeWords.plain(problem.text)
        try? flyout.hide()
        source.leave?()
        FeedbackDialog.open(.problem(surface: .home, harness: nil, failure: .init(kind: "accountCheck"), message: message),
                            from: button)
    }

    private func refreshUsage() {
        guard !isRefreshing, !PressUnderWay.isUnderWay(refresh) else { return }
        isRefreshing = true
        follow()
        log.write("new task accounts: refresh")
        Task {
            await source.check(.refresh)
            isRefreshing = false
            follow()
        }
    }

    private func perform(_ action: AccountRowAction, on choice: AccountChoice) {
        if action == .choose {
            log.write("new task account: chosen")
            chosenAt = Date()
            try? flyout.hide()
        } else if action == .signIn(.showDetails) {
            try? flyout.hide()
        }
        source.perform(action, choice, button.xamlRoot)
    }

    private func showAutomatic(_ isSelected: Bool?) {
        automatic.visibility = isSelected == nil ? .collapsed : .visible
        guard isSelected != shownAutomatic else { return }
        shownAutomatic = isSelected
        automaticButton = isSelected.map(automaticRow)
        automatic.background = (isSelected == true ? WindowsTheme.selectedFill : WindowsTheme.subtleFill).brush
        automatic.cornerRadius = ConversationStyle.corners(10)
        automatic.child = automaticButton
    }

    private func automaticRow(isSelected: Bool) -> Button {
        let grid = Grid()
        grid.columnSpacing = AccountListStyle.columnSpacing
        SidebarStyle.columns(grid, [SidebarStyle.pixels(AccountListStyle.markWidth), SidebarStyle.star])
        let mark = AccountEntryView.mark(isSelected: isSelected)
        grid.children.append(mark)
        let title = L10n.string("Automatic")
        let explanation = L10n.string("Each new task starts on the account with the most room left in its limits")
        let words = StackPanel()
        words.spacing = 3
        words.children.append(AccountEntryView.title(title, organization: nil, weight: 500))
        words.children.append(AccountEntryView.detail(explanation))
        try? Grid.setColumn(words, 1)
        grid.children.append(words)
        let button = Button()
        ComposerParts.styleFlat(button, radius: 10)
        button.content = grid
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        try? AutomationProperties.setName(button, title + ", " + explanation)
        if isSelected { try? AutomationProperties.setItemStatus(button, L10n.string("Selected for new tasks")) }
        button.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.log.write("new task account: automatic")
            self.chosenAt = Date()
            try? self.flyout.hide()
            self.source.chooseAutomatic()
        }
        return button
    }
}

@MainActor
extension NewTaskAccountPicker.Source {
    static func local(_ model: AppModel, signIn: HarnessSignIn, harness: HarnessKind,
                      chosen: @escaping @MainActor () -> Void,
                      manage: @escaping @MainActor (_ adding: Bool) -> Void) -> Self {
        let store = model.connections, mode = AccountListMode.newTask(harness)
        var add: (@MainActor () -> Void)?
        if HarnessConnectionCapabilities.capabilities(for: harness).supportsSeparateHome { add = { manage(true) } }
        return .init(
            harness: harness, resetContext: model.usageResetContext,
            read: { _ in
                let choices = AccountListProjection.choices(mode, store: store)
                return .init(
                    automatic: store.offersAutomaticNewTaskAccount(for: harness)
                        ? store.startsNewTasksAutomatically(for: harness) : nil,
                    sections: AccountListProjection.groups(choices).map {
                        AccountListEntry.entries($0, mode: mode, store: store, phases: signIn.shownPhases)
                    },
                    empty: AccountListProjection.emptyText(mode, choices: choices), problem: store.errorMessage,
                    isChecking: store.isChecking(anyOf: [harness]))
            },
            check: { policy in
                await store.checkList(mode, choices: AccountListProjection.choices(mode, store: store), policy: policy,
                                      rechecksSubscription: policy == .refresh, runtimeSelections: model.runtimeSelections)
            },
            chooseAutomatic: {
                store.chooseAutomaticNewTaskAccount(for: harness)
                chosen()
            },
            perform: { action, choice, root in
                switch action {
                case .choose:
                    store.choose(choice)
                    chosen()
                case let .connect(provider):
                    signIn.start(choice, email: choice.signInEmail, provider: provider, then: .uses, in: root)
                case .cancelSignIn: signIn.cancel(choice)
                case let .signIn(step): signIn.perform(step, for: choice, in: root)
                default: break
                }
            },
            add: add, manage: { manage(false) }, tell: { signIn.tell($0, from: $1) })
    }

    static func host(_ form: RemoteNewTaskForm, harness: HarnessKind, manage: @escaping @MainActor () -> Void) -> Self {
        let model = form.model, offersSettings = TaskSource.remote(model).showsAccountSettings
        return .init(
            harness: harness, resetContext: nil,
            read: { isRefreshing in
                .host(form.options?.accounts ?? [], chosen: form.accountID, harness: harness, isChecking: isRefreshing)
            },
            check: { policy in
                if policy == .refresh, model.offersHostAccounts {
                    await model.loadHostAccounts(refreshHarnesses: [harness.rawValue])
                }
                await form.readOptions()
            },
            chooseAutomatic: { form.chooseAccount(AppModelRemoteBridge.automaticAccountID) },
            perform: { action, choice, _ in
                guard action == .choose, let id = choice.snapshot?.id else { return }
                form.chooseAccount(id)
            },
            add: nil, manage: offersSettings ? manage : nil)
    }
}

@MainActor
extension NewTaskAccountPicker.State {
    static func host(_ accounts: [RemoteAccount], chosen: String?, harness: HarnessKind, isChecking: Bool) -> Self {
        let chosen = chosen ?? accounts.first { $0.current == true }?.id
        let isAutomatic: (RemoteAccount) -> Bool = { $0.id == AppModelRemoteBridge.automaticAccountID }
        return .init(automatic: accounts.first(where: isAutomatic).map { $0.id == chosen },
                     sections: accounts.filter { !isAutomatic($0) }.map {
                         [AccountListEntry.entry($0, harness: harness, isSelected: $0.id == chosen, isChecking: isChecking)]
                     })
    }
}
