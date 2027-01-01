import Foundation
import UWP
import WinUI
import YardletRemote

enum AccountListStyle {
    static let markWidth: Double = 16
    static let logoSize: Double = 24
    static let columnSpacing: Double = 10
    static let textLeading: Double = markWidth + logoSize + 2 * columnSpacing
    static let rowHeight: Double = 54
    static let rowPadding: Double = 6
    static let cardRowHeight: Double = 68
    static let cardPadding: Double = 12
    static let detailSize: Double = 11
    static let noteSize: Double = 10.5
    static let trailingWidth: Double = 280
    static let barsWidth: Double = 340
}

struct AccountRowState: Equatable {
    var choice: AccountChoice
    var title: String
    var organization: String?
    var line: String
    var isSelected: Bool
    var selectedValue = L10n.string("Selected for new tasks")
    var showsHarness = true
    var canChoose: Bool
    var freshness: AccountFreshness?
    var usage: [AccountUsageBlock]
    var resets: [String: AccountChoice] = [:]
    var showsBars = false
    var status: String
    var assignment: Bool?
    var canAssign = false
    var move: AccountTaskMove?
    var moveTarget: String?
    var phase: HarnessSignIn.Phase?
    var connects = false
    var offersUse = false
    var renews = false
    var showsRenewal = false
    var loginActions: [DefaultLoginAction] = []
    var shares = false
    var removes = false
    var deletes = false
    var isDeleting = false

    var isExcluded: Bool { assignment == false && choice.snapshot?.state == .signedIn }

    var whileDeleting: AccountRowState {
        var row = self
        row.isDeleting = true
        row.canChoose = false
        row.canAssign = false
        row.connects = false
        row.offersUse = false
        row.resets = [:]
        return row
    }

    var isSigningIn: Bool { phase?.isRunning == true }

    var moveLine: String? {
        guard let move else { return nil }
        if let failure = move.failure { return failure }
        let target = moveTarget ?? move.target.name
        return move.waiting == 0 ? L10n.format("Moving its tasks to %@…", target)
            : L10n.counted(move.waiting, "%lld task moves to %@ when its turn ends", "%lld tasks move to %@ when their turns end", target)
    }

    var help: String { choice.snapshot?.detail ?? choice.status }

    var signInNote: String? { phase?.note(for: choice.harness) }

    var signInOffers: SignInOffers? { phase?.offers.flatMap { $0.hasSteps ? $0 : nil } }
}

struct AccountHeaderState: Equatable {
    var id: String
    var title: String
    var organization: String?
    var line: String
    var freshness: AccountFreshness
    var usage: [AccountUsageBlock]
    var resets: [String: AccountChoice] = [:]
    var showsBars = false
    var status: String
}

enum AccountListAccess { case manages, chooses, looks }

enum AccountListEntry: Equatable {
    case header(AccountHeaderState)
    case row(AccountRowState)

    var id: String {
        switch self {
        case let .header(state): "group:" + state.id
        case let .row(state): state.choice.id
        }
    }
}

extension AccountListEntry {
    @MainActor
    static func entries(_ group: AccountGroup, mode: AccountListMode, store: ProviderConnectionStore,
                        phases: [String: HarnessSignIn.Phase] = [:], offered: Set<String> = [],
                        access: AccountListAccess = .manages) -> [AccountListEntry] {
        let freshness = AccountFreshnessProjection.freshness(of: group.choices, status: store.readingStatus(for:),
                                                             isChecking: store.isChecking)
        let isShared = group.choices.count > 1
        let isManaged = mode == .manage
        let resets = Dictionary(uniqueKeysWithValues: group.usageBlocks.compactMap { block in
            group.resetChoice(for: block).map { (block.id, $0) }
        })
        let rows = group.choices.map { choice in
            var row = AccountRowState(
                choice: choice, title: isShared ? group.memberTitle(choice) : choice.title,
                organization: isShared ? nil : choice.organizationTitle,
                line: isShared ? group.memberLine(choice) : AccountListProjection.accountLine(choice),
                isSelected: AccountListProjection.isSelected(choice, mode: mode, store: store),
                showsHarness: isManaged,
                canChoose: access != .looks && AccountListProjection.canChoose(choice, mode: mode),
                freshness: isShared ? nil : freshness,
                usage: isShared ? [] : group.usageBlocks, resets: isShared ? [:] : resets, showsBars: !isManaged,
                status: isShared || choice.duplicateOf != nil ? choice.status : group.usageUnavailableText)
            if mode.session != nil { row.selectedValue = L10n.string("Current account") }
            if access == .manages {
                row.phase = phases[choice.id]
                row.connects = AccountListProjection.offersConnect(choice, mode: mode)
            }
            guard isManaged else { return AccountListEntry.row(row) }
            if choice.duplicateOf == nil, ProviderConnectionStore.allowsAutomaticAssignment(choice.harness) {
                row.assignment = store.isInAutomaticAssignment(choice)
                row.canAssign = access != .looks
            }
            row.move = choice.connection.flatMap { store.taskMoves[$0.id] }
            row.moveTarget = row.move.map { store.displayName(of: $0.target) }
            guard access == .manages else { return .row(row) }
            if choice.connection.map(store.deletions.contains) == true { return .row(row.whileDeleting) }
            row.offersUse = offered.contains(choice.id) && row.canChoose && !row.isSelected
                && choice.snapshot?.state == .signedIn && !store.startsNewTasksAutomatically(for: choice.harness)
            row.renews = AccountListProjection.offersRenewal(choice, mode: mode)
            row.showsRenewal = AccountListProjection.offersRenewalOnRow(choice, mode: mode)
            row.loginActions = AccountListProjection.defaultLoginActions(choice, mode: mode)
            row.shares = store.canOfferSharing(choice)
            row.removes = choice.connection != nil
            row.deletes = choice.connection.map(store.canSignOutAndDelete) ?? false
            return .row(row)
        }
        guard isShared else { return rows }
        return [.header(AccountHeaderState(
            id: group.id, title: group.identity.displayLabel,
            organization: group.choices.lazy.compactMap(\.organizationTitle).first,
            line: AccountListProjection.groupLine(group), freshness: freshness, usage: group.usageBlocks,
            resets: resets, showsBars: !isManaged, status: group.usageUnavailableText))] + rows
    }

    @MainActor
    static func entry(_ account: RemoteAccount, harness: HarnessKind, isSelected: Bool? = nil,
                      isChecking: Bool = false) -> AccountListEntry {
        let choice = account.choice(harness: harness)
        let group = AccountGroupProjection.groups(from: [choice]).first
        return .row(AccountRowState(
            choice: choice, title: choice.title, organization: choice.organizationTitle,
            line: account.detail ?? AccountListProjection.accountLine(choice),
            isSelected: isSelected ?? (account.current == true),
            selectedValue: L10n.string(isSelected == nil ? "Current account" : "Selected for new tasks"),
            showsHarness: false, canChoose: account.canChooseForTask,
            freshness: account.checkedAt.map {
                AccountFreshness(checkedAt: Date(timeIntervalSince1970: Double($0) / 1000), status: nil, isChecking: isChecking)
            },
            usage: group?.usageBlocks ?? [], showsBars: true, status: group?.usageUnavailableText ?? choice.status))
    }
}

enum AccountRowAction: Equatable {
    case choose
    case connect(provider: String? = nil)
    case use
    case renew
    case cancelSignIn
    case signIn(SignInStep)
    case assign(Bool)
    case login(DefaultLoginAction)
    case share
    case remove(AccountRemoval)
}

@MainActor
final class AccountEntryView {
    let view = Grid()
    private(set) var isOpen = false
    private let onClosed: @MainActor () -> Void
    private var ticks: [@MainActor (Date) -> Void] = []
    private var controls: [Button] = []
    private var resetButtons: [UsageResetButton] = []
    private let resetContext: UsageResetContext?
    private let isStacked: Bool
    private var titleLine: (block: FrameworkElement, leading: Double)?
    private var trailingColumn: StackPanel?
    private var trailingLeading = 0.0
    private var isTrailingBelow = false
    private var steps: FrameworkElement?
    private var ring: ProgressRing?
    private var late: LateSign?
    private var summaries: [UIElement] = []
    private var ideal: (account: Double, trailing: Double, least: Double, rest: Double)?

    init(_ entry: AccountListEntry, resetContext: UsageResetContext?, isStacked: Bool, height: Double,
         onClosed: @escaping @MainActor () -> Void,
         perform: @escaping @MainActor (AccountRowAction, AccountChoice) -> Void) {
        self.resetContext = resetContext
        self.isStacked = isStacked
        self.onClosed = onClosed
        view.columnSpacing = AccountListStyle.columnSpacing
        view.minHeight = height
        view.background = SidebarStyle.clear
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto])
        if isStacked {
            addRows()
        } else {
            view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        }
        switch entry {
        case let .header(state): draw(state)
        case let .row(state): draw(state, perform: perform)
        }
        tick(Date())
    }

    func tick(_ now: Date) {
        for update in ticks { update(now) }
    }

    var focused: Int? { controls.firstIndex { $0.focusState != .unfocused } }

    var isPressed: Bool { controls.contains { $0.isPressed } }

    @discardableResult
    func focus(_ index: Int) -> Bool {
        guard let control = controls.indices.contains(index) ? controls[index] : controls.last else { return false }
        return (try? control.focus(.programmatic)) == true
    }

    func focusEnd() -> Bool { focus(controls.count - 1) }

    private func fit() {
        guard view.actualWidth > 0, let title = titleLine, let trailing = trailingColumn else { return }
        func width(_ element: UIElement) -> Double {
            try? element.measure(.init(width: .infinity, height: .infinity))
            return Double(element.desiredSize.width)
        }
        if ideal == nil {
            var rest = 0.0
            for index in 2..<max(2, view.children.size - (steps == nil ? 0 : 1)) {
                guard let element = view.children.getAt(index) else { continue }
                rest += width(element) + view.columnSpacing
            }
            let whole = width(trailing)
            let least = summaries.map { width($0) + 2 * Self.usageInset }.max() ?? whole
            ideal = (title.leading + width(title.block) + Self.usageInset, whole, min(least, whole), rest)
        }
        guard let ideal else { return }
        let room = max(0, view.actualWidth - view.columnSpacing - ideal.rest)
        put(trailing, below: room - ideal.least < min(ideal.account, title.leading + Self.leastWords))
        guard !isTrailingBelow else { return }
        let account = max(room - ideal.trailing, min(ideal.account, room - ideal.least))
        view.columnDefinitions.getAt(1)?.width = SidebarStyle.pixels(min(ideal.trailing, max(0, room - account)).rounded(.up))
    }

    private func put(_ trailing: StackPanel, below: Bool) {
        guard below != isTrailingBelow else { return }
        isTrailingBelow = below
        view.rowDefinitions.clear()
        if below || steps != nil { addRows() }
        view.columnDefinitions.getAt(1)?.width = SidebarStyle.auto
        trailing.margin = Thickness(left: below ? trailingLeading : 0, top: below ? 4 : 0, right: 0, bottom: 0)
        try? Grid.setRow(trailing, below ? 1 : 0)
        try? Grid.setColumn(trailing, below ? 0 : 1)
        try? Grid.setColumnSpan(trailing, below ? 4 : 1)
    }

    private func addRows() {
        for _ in 0..<(steps == nil ? 2 : 3) {
            let height = RowDefinition()
            height.height = SidebarStyle.auto
            view.rowDefinitions.append(height)
        }
    }

    private static let usageInset: Double = 6
    private static let longestOrganization: Double = 160
    private static let leastTitle: Double = 72
    private static let leastWords: Double = 120

    private func place(_ element: FrameworkElement, column: Int32) {
        element.verticalAlignment = .center
        try? Grid.setColumn(element, column)
        view.children.append(element)
    }

    private func placeUsage(_ usage: StackPanel, leading: Double) {
        trailingLeading = leading
        guard isStacked else { return place(usage, column: 1) }
        guard usage.children.size > 0 else { return }
        usage.margin = Thickness(left: leading, top: 4, right: 0, bottom: 0)
        try? Grid.setRow(usage, 1)
        try? Grid.setColumnSpan(usage, 4)
        view.children.append(usage)
    }

    private func draw(_ state: AccountHeaderState) {
        let words = StackPanel()
        words.spacing = 2
        let title = Self.title(state.title, organization: state.organization, weight: 600)
        titleLine = (title, 0)
        words.children.append(title)
        words.children.append(Self.detail(state.line))
        addFreshness(state.freshness, to: words)
        try? AutomationProperties.setHeadingLevel(words, .level3)
        try? AutomationProperties.setName(words, [state.title, state.organization, state.line].compactMap { $0 }
            .joined(separator: ", "))
        place(words, column: 0)
        placeUsage(trailing(usage: state.usage, resets: state.resets, showsBars: state.showsBars, status: state.status,
                            title: state.title, organization: state.organization), leading: 0)
    }

    private func draw(_ state: AccountRowState, perform: @escaping @MainActor (AccountRowAction, AccountChoice) -> Void) {
        let choice = state.choice
        place(identity(state) { perform(.choose, choice) }, column: 0)

        let end = trailing(usage: state.usage, resets: state.resets, showsBars: state.showsBars,
                           status: state.status == state.title ? "" : state.status, title: state.title,
                           organization: state.organization, help: state.help)
        if state.showsRenewal, !state.isSigningIn {
            let renew = button(L10n.string("Renew sign-in")) { perform(.renew, choice) }
            renew.horizontalAlignment = .right
            end.children.append(renew)
        }
        placeUsage(end, leading: AccountListStyle.markWidth + AccountListStyle.columnSpacing)

        if let phase = state.phase, phase.canCancel || phase.isBeingCancelled {
            let cancel = button(L10n.string("Cancel")) { if phase.canCancel { perform(.cancelSignIn, choice) } }
            PressUnderWay.show(phase.isBeingCancelled, on: cancel)
            place(cancel, column: 2)
        } else if state.connects, !state.isSigningIn {
            let title = choice.needsProvider ? "Choose provider"
                : AccountConnectionPresentation.usesProviderLanguage(choice.harness) ? "Connect" : "Sign in"
            let providers = AccountAddition.providers(toConnect: choice)
            let connect = button(L10n.string(title)) { if providers.isEmpty { perform(.connect(), choice) } }
            if !providers.isEmpty {
                let menu = ProviderMenu.make(providers, chosen: choice.snapshot?.providerID) {
                    perform(.connect(provider: $0), choice)
                }
                follow(menu)
                connect.flyout = menu
            }
            try? AutomationProperties.setName(connect, L10n.format("Sign in with %@", choice.harness.displayName))
            place(connect, column: 2)
        } else if state.offersUse, !state.isSigningIn {
            place(button(L10n.string("Use this account")) { perform(.use, choice) }, column: 2)
        }

        defer { placeSteps(of: state, perform: perform) }
        if state.isDeleting { return place(deletingRing(state), column: 3) }
        guard let menu = menu(state, perform: perform) else { return }
        let more = ComposerParts.iconButton("\u{E712}", name: L10n.format("More for %@", state.title), size: 14,
                                            foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        more.flyout = menu
        controls.append(more)
        place(more, column: 3)
        view.contextFlyout = self.menu(state, perform: perform)
    }

    private func deletingRing(_ state: AccountRowState) -> FrameworkElement {
        let holder = Border()
        holder.width = ComposerParts.buttonSize
        holder.height = ComposerParts.buttonSize
        let ring = ConnectorSetupParts.ring(12)
        ring.opacity = 0
        try? AutomationProperties.setName(ring, L10n.string("Signing out…"))
        holder.child = ring
        let late = LateSign { [weak self] in self?.ring?.opacity = $0 ? 1 : 0 }
        self.ring = ring
        self.late = late
        late.show(true)
        return holder
    }

    private func placeSteps(of state: AccountRowState, perform: @escaping @MainActor (AccountRowAction, AccountChoice) -> Void) {
        guard let offers = state.signInOffers else { return }
        let shown = SignInOffersView(offers) { perform(.signIn($0), state.choice) }
        shown.view.margin = Thickness(left: titleLine?.leading ?? 0, top: 4, right: 0, bottom: 6)
        steps = shown.view
        controls += shown.buttons
        view.rowDefinitions.clear()
        addRows()
        try? Grid.setRow(shown.view, 2)
        try? Grid.setColumnSpan(shown.view, 4)
        view.children.append(shown.view)
    }

    private func button(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = ConversationStyle.grayButton(title, action: action)
        controls.append(button)
        return button
    }

    private func identity(_ state: AccountRowState, choose: @escaping @MainActor () -> Void) -> Border {
        let choice = state.choice
        let grid = Grid()
        grid.columnSpacing = AccountListStyle.columnSpacing
        let wordsColumn: Int32 = state.showsHarness ? 2 : 1
        SidebarStyle.columns(grid, [SidebarStyle.pixels(AccountListStyle.markWidth)]
            + (state.showsHarness ? [SidebarStyle.pixels(AccountListStyle.logoSize)] : []) + [SidebarStyle.star])
        let mark = Self.mark(isSelected: state.isSelected)
        mark.opacity = state.isSelected || state.canChoose ? 1 : 0.5
        grid.children.append(mark)
        if state.showsHarness {
            let logo = HarnessIcon.tile(for: choice.harness, size: AccountListStyle.logoSize)
            try? Grid.setColumn(logo, 1)
            grid.children.append(logo)
        }

        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        let title = Self.title(state.title, organization: state.organization, weight: 500, offersWhole: false)
        titleLine = (title, state.showsHarness ? AccountListStyle.textLeading
            : AccountListStyle.markWidth + AccountListStyle.columnSpacing)
        words.children.append(title)
        words.children.append(Self.detail(state.line))
        var notes: [String] = []
        if choice.duplicateOf != nil { notes.append(AccountChoice.duplicateGuidance) }
        else if let warning = choice.snapshot?.expiryWarning() { notes.append(warning) }
        for note in notes { words.children.append(Self.note(note)) }
        if let freshness = state.freshness { addFreshness(freshness, to: words) }
        if state.isExcluded {
            notes.append(L10n.string("Excluded from automatic assignment"))
            words.children.append(Self.note(notes[notes.count - 1]))
        }
        if let line = state.moveLine {
            notes.append(line)
            words.children.append(Self.note(line, color: state.move?.failure == nil ? WindowsTheme.secondaryText
                : ComposerParts.orange))
        }
        if let line = state.signInNote {
            notes.append(line)
            words.children.append(Self.note(line))
        }
        try? Grid.setColumn(words, wordsColumn)
        grid.children.append(words)

        let button = Button()
        ComposerParts.styleFlat(button, pointerOver: SidebarStyle.clear, pressed: SidebarStyle.clear,
                                radius: SettingsStyle.rowCornerRadius)
        button.content = grid
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: 0, top: 2, right: 6, bottom: 2)
        button.isEnabled = state.canChoose
        button.click.addHandler { _, _ in choose() }
        try? AutomationProperties.setName(button, ([state.title, state.organization, state.line].compactMap { $0 } + notes)
            .joined(separator: ", "))
        try? AutomationProperties.setItemStatus(button, state.isSelected ? state.selectedValue : choice.status)
        controls.append(button)
        let holder = Border()
        holder.background = SidebarStyle.clear
        holder.child = button
        try? ToolTipService.setToolTip(holder, state.help)
        try? ToolTipService.setToolTip(button, state.help)
        if state.help != choice.status || state.isSelected { try? AutomationProperties.setHelpText(button, state.help) }
        return holder
    }

    private func menu(_ state: AccountRowState,
                      perform: @escaping @MainActor (AccountRowAction, AccountChoice) -> Void) -> MenuFlyout? {
        let choice = state.choice
        let menu = DesignMenus.menu(of: .settingsLook)
        func add(_ title: String, _ action: AccountRowAction) {
            menu.items.append(ComposerParts.menuItem(title) { perform(action, choice) })
        }
        if let assignment = state.assignment, state.canAssign {
            let item = ToggleMenuFlyoutItem()
            item.text = L10n.string("Include in Automatic Assignment")
            item.isChecked = assignment
            item.click.addHandler { sender, _ in
                (sender as? ToggleMenuFlyoutItem)?.isChecked = assignment
                perform(.assign(!assignment), choice)
            }
            menu.items.append(item)
        }
        if state.shares { add(L10n.string("Share With the Default Folder…"), .share) }
        if !state.isSigningIn {
            if state.renews { add(L10n.string("Sign In Again…"), .renew) }
            if state.loginActions.contains(.signInWithAnotherAccount) {
                add(L10n.string("Sign In With Another Account…"), .login(.signInWithAnotherAccount))
            }
        }
        let signsOut = state.loginActions.contains(.signOut) && !state.isSigningIn
        let removes = state.removes && !state.isSigningIn
        if menu.items.size > 0, signsOut || removes { menu.items.append(MenuFlyoutSeparator()) }
        if signsOut {
            add(L10n.string(AccountConnectionPresentation.usesProviderLanguage(choice.harness)
                ? "Disconnect Provider…" : "Sign Out…"), .login(.signOut))
        }
        if removes { add(L10n.string("Remove from List…"), .remove(.fromList)) }
        if state.deletes, !state.isSigningIn { add(L10n.string("Sign Out and Delete…"), .remove(.signOutAndDelete)) }
        guard menu.items.size > 0 else { return nil }
        follow(menu)
        return menu
    }

    private func follow(_ flyout: FlyoutBase) {
        flyout.opened.addHandler { [weak self] _, _ in self?.isOpen = true }
        flyout.closed.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.isOpen = false
            self.onClosed()
        }
    }

    private func trailing(usage: [AccountUsageBlock], resets: [String: AccountChoice], showsBars: Bool, status: String,
                          title: String, organization: String?, help: String? = nil) -> StackPanel {
        let column = StackPanel()
        column.spacing = 8
        if !isStacked {
            column.maxWidth = showsBars ? AccountListStyle.barsWidth : AccountListStyle.trailingWidth
            column.horizontalAlignment = .right
        }
        trailingColumn = column
        guard !usage.isEmpty else {
            guard !status.isEmpty else { return column }
            let words = Self.detail(status)
            words.textAlignment = isStacked ? .left : .right
            if let help { HoverHint.show(help, on: words) }
            column.children.append(words)
            return column
        }
        let name = organization.map { "\(title) (\($0))" } ?? title
        for block in usage {
            let lines = self.usage(block, title: name, showsBars: showsBars)
            if let choice = resets[block.id], let resetContext {
                let reset = UsageResetButton(.account(choice, resetContext), placement: .accountLimits)
                follow(reset.flyout)
                resetButtons.append(reset)
                lines.children.append(reset.view)
            }
            column.children.append(lines)
        }
        return column
    }

    private func usage(_ block: AccountUsageBlock, title: String, showsBars: Bool) -> StackPanel {
        let column = StackPanel()
        column.spacing = 2
        if let name = block.title {
            let words = Self.note(name)
            words.textAlignment = isStacked ? .left : .right
            column.children.append(words)
        }
        let button = Button()
        ComposerParts.styleFlat(button, pointerOver: SidebarStyle.clear, pressed: SidebarStyle.clear)
        button.content = showsBars ? bars(block) : summary(block)
        button.horizontalAlignment = isStacked ? .stretch : .right
        button.horizontalContentAlignment = isStacked ? .stretch : .right
        button.padding = Thickness(left: Self.usageInset, top: 2, right: Self.usageInset, bottom: 2)
        button.margin = Thickness(left: isStacked ? -Self.usageInset : 0, top: 0, right: -Self.usageInset, bottom: 0)
        let flyout = Flyout()
        InterfaceFonts.shared.fill(flyout, with: AccountLimits.view(title: title, block: block))
        follow(flyout)
        button.flyout = flyout
        controls.append(button)
        ticks.append { now in
            let resets = showsBars ? nil : MenuBarMenuProjection.windowResetSummary(block.metrics, now: now)
            try? AutomationProperties.setName(button, ([L10n.string("View all limits")]
                + block.metrics.map { "\($0.label): \($0.shownDetail)" } + [resets].compactMap { $0 }).joined(separator: ", "))
        }
        if let checkedAt = block.checkedAt {
            let checked = AccountLimits.checked(checkedAt)
            HoverHint.show(checked, on: button)
        }
        column.children.append(button)
        return column
    }

    private func bars(_ block: AccountUsageBlock) -> UIElement {
        let shown = MenuBarMenuProjection.summaryMetrics(block.metrics).prefix(2).map(\.metric)
        let end = StackPanel()
        end.spacing = 5
        end.verticalAlignment = .center
        end.children.append(ComposerParts.glyph(ComposerParts.Glyph.chevronDown, size: 10))
        if block.metrics.count > shown.count {
            end.children.append(ConversationStyle.steady(Self.note("+\(block.metrics.count - shown.count)")))
        }
        let row = Grid()
        row.columnSpacing = 10
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        row.children.append(AccountLimits.bars(shown))
        try? Grid.setColumn(end, 1)
        row.children.append(end)
        summaries.append(row)
        return row
    }

    private func summary(_ block: AccountUsageBlock) -> UIElement {
        let parts = MenuBarMenuProjection.windowSummary(block.metrics)
        let summary = TextBlock()
        summary.fontSize = AccountListStyle.detailSize
        summary.verticalAlignment = .center
        ConversationStyle.steadyDigits(summary)
        for (index, part) in parts.enumerated() {
            if index > 0 { summary.inlines.append(Self.run(" · ", WindowsTheme.secondaryText)) }
            summary.inlines.append(Self.run(part.text, part.window.isLow ? ComposerParts.orange
                : WindowsTheme.secondaryText))
        }
        var pieces: [UIElement] = [summary]
        if block.metrics.count > parts.count {
            let more = ConversationStyle.steady(Self.note("+\(block.metrics.count - parts.count)"))
            more.verticalAlignment = .center
            pieces.append(more)
        }
        pieces.append(ComposerParts.glyph(ComposerParts.Glyph.chevronDown, size: 10))

        let resets = Self.note("")
        resets.textAlignment = .right
        ConversationStyle.steadyDigits(resets)
        let lines = StackPanel()
        lines.spacing = 2
        let first = ConversationStyle.row(pieces, spacing: 6)
        first.horizontalAlignment = .right
        summaries.append(first)
        lines.children.append(first)
        lines.children.append(resets)
        ticks.append { now in
            let text = MenuBarMenuProjection.windowResetSummary(block.metrics, now: now)
            WholeWords.show(text ?? "", in: resets)
            resets.visibility = text == nil ? .collapsed : .visible
        }
        return lines
    }

    private func addFreshness(_ freshness: AccountFreshness, to words: StackPanel) {
        guard freshness.checkedAt != nil else { return }
        let line = Self.note("", color: freshness.status == .checkFailed && !freshness.isChecking
            ? ComposerParts.orange : WindowsTheme.secondaryText)
        line.verticalAlignment = .center
        ticks.append { now in WholeWords.show(AccountFreshnessProjection.text(freshness, now: now) ?? "", in: line) }
        guard freshness.isChecking else {
            words.children.append(line)
            return
        }
        words.children.append(ConversationStyle.row([ConversationStyle.spinner(size: 10), line], spacing: 5))
    }

    static func run(_ words: String, _ color: ThemeColor) -> Run {
        let run = Run()
        run.text = words
        run.foreground = color.brush
        return run
    }

    static func mark(isSelected: Bool) -> FontIcon {
        let mark = SidebarStyle.glyph(isSelected ? "\u{EC61}" : "\u{EA3A}", size: 15,
                                      color: isSelected ? WindowsTheme.accent : WindowsTheme.tertiaryText)
        mark.verticalAlignment = .center
        return mark
    }

    static func title(_ title: String, organization: String?, weight: UInt16, offersWhole: Bool = true) -> FrameworkElement {
        let size = SettingsStyle.controlFontSize
        guard let organization else {
            return ComposerParts.label(title, size: size, color: WindowsTheme.text, weight: weight)
        }
        let line = Grid(), place = ComposerParts.label("(\(organization))", size: size, weight: weight)
        let name = MiddleLabel(title, size: size, color: WindowsTheme.text, weight: weight, offersWhole: offersWhole).view
        place.margin = Thickness(left: 4, top: 0, right: 0, bottom: 0)
        SidebarStyle.columns(line, [1000, 1_000_000, 1].map { GridLength(value: $0, gridUnitType: .star) })
        try? Grid.setColumn(place, 1)
        line.children.append(name)
        line.children.append(place)
        shareRoom(of: line)
        line.loaded.addHandler { sender, _ in
            if let line = sender as? Grid { shareRoom(of: line) }
        }
        return line
    }

    private static func shareRoom(of line: Grid) {
        guard let name = line.children.getAt(0), let place = line.children.getAt(1), let columns = line.columnDefinitions,
              let first = columns.getAt(0), let second = columns.getAt(1) else { return }
        let whole = HomeRows.width(name)
        first.minWidth = min(leastTitle, whole)
        first.maxWidth = whole + 1
        second.maxWidth = min(longestOrganization + 4, HomeRows.width(place)) + 1
    }

    static func detail(_ words: String) -> TextBlock {
        let block = SettingsGroup.text(words)
        block.fontSize = AccountListStyle.detailSize
        block.textTrimming = .characterEllipsis
        block.maxLines = 2
        return block
    }

    static func note(_ words: String, color: ThemeColor = WindowsTheme.secondaryText) -> TextBlock {
        let block = SettingsGroup.text(words)
        block.fontSize = AccountListStyle.noteSize
        block.foreground = color.brush
        return block
    }
}

@MainActor
final class AccountListRows {
    enum Style { case settings, cards, narrowCards }

    let view = Border()
    private let style: Style
    private let resetContext: UsageResetContext?
    private let onClosed: @MainActor () -> Void
    private let onDrawn: @MainActor ([AccountListEntry]) -> Void
    private let perform: @MainActor (AccountRowAction, AccountChoice) -> Void
    private var slots: [Slot] = []
    private var clock: Task<Void, Never>?
    private var release: Task<Void, Never>?

    private struct Place: Equatable {
        var id: String
        var separator: Double?
        var startsSection: Bool
    }

    private struct Slot {
        var place: Place
        var entry: AccountListEntry
        var holder: Border
        var row: AccountEntryView
    }

    init(_ style: Style, resetContext: UsageResetContext?, onClosed: @escaping @MainActor () -> Void,
         onDrawn: @escaping @MainActor ([AccountListEntry]) -> Void,
         perform: @escaping @MainActor (AccountRowAction, AccountChoice) -> Void) {
        self.style = style
        self.resetContext = resetContext
        self.onClosed = onClosed
        self.onDrawn = onDrawn
        self.perform = perform
        view.visibility = .collapsed
        view.loaded.addHandler { [weak self] _, _ in self?.startClock() }
        view.onLeavingPage { [weak self] in self?.clock?.cancel() }
    }

    private func startClock() {
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                let now = Date()
                for slot in self.slots { slot.row.tick(now) }
            }
        }
    }

    private func drawAfterRelease() {
        guard release == nil else { return }
        release = Task { [weak self] in
            while self?.slots.contains(where: { $0.row.isPressed }) == true { try? await Task.sleep(for: .milliseconds(50)) }
            self?.release = nil
            self?.onClosed()
        }
    }

    @discardableResult
    func focusFirstChoice() -> Bool {
        let slot = slots.first {
            if case let .row(state) = $0.entry { state.canChoose } else { false }
        }
        guard let slot else { return false }
        try? view.updateLayout()
        slot.row.focus(0)
        return true
    }

    func moveByKeys() {
        view.keyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .up || args.key == .down else { return }
            args.handled = self.move(by: args.key == .up ? -1 : 1)
        }
    }

    private func move(by offset: Int) -> Bool {
        let ids = slots.compactMap { slot -> String? in
            if case let .row(state) = slot.entry, state.canChoose { slot.place.id } else { nil }
        }
        let held = slots.first { $0.row.focused != nil }?.place.id
        guard let id = ListKeyboardNavigation.target(in: ids, from: held, by: offset) else { return false }
        slots.first { $0.place.id == id }?.row.focus(0)
        return true
    }

    func show(_ sections: [[AccountListEntry]]) {
        guard !slots.contains(where: { $0.row.isPressed }) else { return drawAfterRelease() }
        var places: [Place] = []
        for (index, section) in sections.enumerated() {
            let bordersShared = index > 0 && (section.count > 1 || sections[index - 1].count > 1)
            for (row, entry) in section.enumerated() {
                let separator: Double? = row > 0 ? AccountListStyle.textLeading
                    : index == 0 ? nil : bordersShared ? 0 : AccountListStyle.textLeading
                places.append(Place(id: entry.id, separator: separator, startsSection: row == 0))
            }
        }
        let entries = sections.flatMap { $0 }
        view.visibility = entries.isEmpty ? .collapsed : .visible
        guard places == slots.map(\.place) else {
            let old = slots.firstIndex { $0.row.focused != nil }
            let held = old.flatMap { index in slots[index].row.focused.map { (id: slots[index].place.id, control: $0) } }
            let rows = entries.map(makeRow)
            let holders = style == .settings ? group(rows, places) : cards(rows, places)
            slots = entries.indices.map {
                Slot(place: places[$0], entry: entries[$0], holder: holders[$0], row: rows[$0])
            }
            slots.forEach(showSelection)
            if let old, let held { giveKeyboard(to: held.id, held.control, or: old) }
            onDrawn(entries)
            return
        }
        var changed = false
        for index in slots.indices where slots[index].entry != entries[index] && !slots[index].row.isOpen {
            let focused = slots[index].row.focused
            let row = makeRow(entries[index])
            slots[index].entry = entries[index]
            slots[index].row = row
            slots[index].holder.child = row.view
            showSelection(slots[index])
            if let focused {
                try? view.updateLayout()
                let id = slots[index].place.id
                if !WindowKeyboard.waits(for: view, { [weak self] in self?.giveKeyboard(to: id, focused, or: index) }),
                   !row.focus(focused) { focusNeighbour(of: index) }
            }
            changed = true
        }
        if changed { onDrawn(entries) }
    }

    private func giveKeyboard(to id: String, _ control: Int, or old: Int) {
        guard !WindowKeyboard.waits(for: view, { [weak self] in self?.giveKeyboard(to: id, control, or: old) }) else { return }
        try? view.updateLayout()
        let new = slots.firstIndex { $0.place.id == id }
        if let new, slots[new].row.focus(control) { return }
        let start = new ?? min(old, slots.count)
        _ = (slots[start...] + slots[..<start].reversed()).first { $0.row.focusEnd() }
    }

    private func focusNeighbour(of index: Int) {
        _ = (slots[(index + 1)...] + slots[..<index].reversed()).first { $0.row.focusEnd() }
    }

    private func showSelection(_ slot: Slot) {
        guard style != .settings else { return }
        let isSelected = if case let .row(state) = slot.entry { state.isSelected } else { false }
        slot.holder.background = (isSelected ? WindowsTheme.selectedFill : ConversationStyle.clear).brush
    }

    private func makeRow(_ entry: AccountListEntry) -> AccountEntryView {
        AccountEntryView(entry, resetContext: resetContext, isStacked: style == .narrowCards,
                         height: style == .settings ? AccountListStyle.rowHeight - 2 * AccountListStyle.rowPadding
                            : AccountListStyle.cardRowHeight - 2 * AccountListStyle.cardPadding,
                         onClosed: onClosed, perform: perform)
    }

    private func group(_ rows: [AccountEntryView], _ places: [Place]) -> [Border] {
        let group = SettingsGroup()
        view.child = group.view
        return zip(rows, places).map { row, place in
            group.append(row.view, padding: AccountListStyle.rowPadding, separatorInset: place.separator ?? 0)
        }
    }

    private func cards(_ rows: [AccountEntryView], _ places: [Place]) -> [Border] {
        let column = StackPanel()
        column.spacing = 8
        view.child = column
        var card = StackPanel()
        return zip(rows, places).map { row, place in
            if place.startsSection {
                card = StackPanel()
                let frame = Border()
                frame.background = WindowsTheme.subtleFill.brush
                frame.cornerRadius = ConversationStyle.corners(10)
                frame.child = card
                column.children.append(frame)
            }
            let holder = Border()
            let padding = AccountListStyle.cardPadding
            holder.padding = Thickness(left: padding, top: padding, right: padding, bottom: padding)
            holder.cornerRadius = ConversationStyle.corners(10)
            holder.child = row.view
            card.children.append(holder)
            return holder
        }
    }
}
