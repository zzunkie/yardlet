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
    static let rowPadding: Double = 8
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
    var renews = false
    var showsRenewal = false
    var loginActions: [DefaultLoginAction] = []
    var shares = false
    var removes = false
    var deletes = false

    var isExcluded: Bool { assignment == false && choice.snapshot?.state == .signedIn }

    var isSigningIn: Bool { phase?.isRunning == true }

    var moveLine: String? {
        guard let move else { return nil }
        if let failure = move.failure { return failure }
        let target = moveTarget ?? move.target.name
        return move.waiting == 0 ? L10n.format("Moving its tasks to %@…", target)
            : L10n.format("%lld tasks move to %@ when their turns end", Int64(move.waiting), target)
    }

    var signInNote: String? { phase?.note(for: choice.harness) }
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
                        phases: [String: HarnessSignIn.Phase] = [:],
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
    case renew
    case cancelSignIn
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
    private var titleLine: (block: TextBlock, leading: Double)?
    private var trailingColumn: StackPanel?
    private var summaries: [UIElement] = []
    private var ideal: (account: Double, trailing: Double, least: Double, rest: Double)?

    init(_ entry: AccountListEntry, resetContext: UsageResetContext?, isStacked: Bool,
         onClosed: @escaping @MainActor () -> Void,
         perform: @escaping @MainActor (AccountRowAction, AccountChoice) -> Void) {
        self.resetContext = resetContext
        self.isStacked = isStacked
        self.onClosed = onClosed
        view.columnSpacing = AccountListStyle.columnSpacing
        view.minHeight = AccountListStyle.rowHeight - 2 * AccountListStyle.rowPadding
        view.background = SidebarStyle.clear
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto])
        if isStacked {
            for _ in 0..<2 {
                let height = RowDefinition()
                height.height = SidebarStyle.auto
                view.rowDefinitions.append(height)
            }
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

    func focus(_ index: Int) {
        guard let control = controls.indices.contains(index) ? controls[index] : controls.last else { return }
        _ = try? control.focus(.programmatic)
    }

    private func fit() {
        guard view.actualWidth > 0, let title = titleLine, let trailing = trailingColumn else { return }
        func width(_ element: UIElement) -> Double {
            try? element.measure(.init(width: .infinity, height: .infinity))
            return Double(element.desiredSize.width)
        }
        if ideal == nil {
            var rest = 0.0
            for index in 2..<max(2, view.children.size) {
                guard let element = view.children.getAt(index) else { continue }
                rest += width(element) + view.columnSpacing
            }
            let whole = width(trailing)
            let least = summaries.map { width($0) + 2 * Self.usageInset }.max() ?? whole
            ideal = (title.leading + width(title.block) + Self.usageInset, whole, min(least, whole), rest)
        }
        guard let ideal else { return }
        let room = max(0, view.actualWidth - view.columnSpacing - ideal.rest)
        let account = max(room - ideal.trailing, min(ideal.account, room - ideal.least))
        view.columnDefinitions.getAt(1)?.width = SidebarStyle.pixels(min(ideal.trailing, max(0, room - account)).rounded(.up))
    }

    private static let usageInset: Double = 6

    private func place(_ element: FrameworkElement, column: Int32) {
        element.verticalAlignment = .center
        try? Grid.setColumn(element, column)
        view.children.append(element)
    }

    private func placeUsage(_ usage: StackPanel, leading: Double) {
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
                           organization: state.organization)
        if state.showsRenewal, !state.isSigningIn {
            let renew = button(L10n.string("Renew sign-in")) { perform(.renew, choice) }
            renew.horizontalAlignment = .right
            end.children.append(renew)
        }
        placeUsage(end, leading: AccountListStyle.markWidth + AccountListStyle.columnSpacing)

        if state.phase == .browser {
            place(button(L10n.string("Cancel")) { perform(.cancelSignIn, choice) }, column: 2)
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
        }

        guard let menu = menu(state, perform: perform) else { return }
        let more = ComposerParts.iconButton("\u{E712}", name: L10n.format("More for %@", state.title), size: 14,
                                            foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        more.flyout = menu
        controls.append(more)
        place(more, column: 3)
        view.contextFlyout = self.menu(state, perform: perform)
    }

    private func button(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = ConversationStyle.grayButton(title, action: action)
        controls.append(button)
        return button
    }

    private func identity(_ state: AccountRowState, choose: @escaping @MainActor () -> Void) -> Button {
        let choice = state.choice
        let grid = Grid()
        grid.columnSpacing = AccountListStyle.columnSpacing
        let wordsColumn: Int32 = state.showsHarness ? 2 : 1
        SidebarStyle.columns(grid, [SidebarStyle.pixels(AccountListStyle.markWidth)]
            + (state.showsHarness ? [SidebarStyle.pixels(AccountListStyle.logoSize)] : []) + [SidebarStyle.star])
        let mark = Self.mark(isSelected: state.isSelected)
        mark.opacity = state.isSelected || state.canChoose ? 1 : 0.5
        grid.children.append(mark)
        if state.showsHarness, let logo = HarnessIcon.element(for: choice.harness, size: AccountListStyle.logoSize) {
            logo.verticalAlignment = .center
            try? Grid.setColumn(logo, 1)
            grid.children.append(logo)
        }

        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        let title = Self.title(state.title, organization: state.organization, weight: 500)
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
        ComposerParts.styleFlat(button, radius: SettingsStyle.rowCornerRadius)
        button.content = grid
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: 0, top: 2, right: 6, bottom: 2)
        button.isEnabled = state.canChoose
        button.click.addHandler { _, _ in choose() }
        try? AutomationProperties.setName(button, ([state.title, state.organization, state.line].compactMap { $0 } + notes)
            .joined(separator: ", "))
        try? AutomationProperties.setItemStatus(button, state.isSelected ? state.selectedValue : choice.status)
        try? ToolTipService.setToolTip(button, choice.snapshot?.detail ?? choice.status)
        controls.append(button)
        return button
    }

    private func menu(_ state: AccountRowState,
                      perform: @escaping @MainActor (AccountRowAction, AccountChoice) -> Void) -> MenuFlyout? {
        let choice = state.choice
        let menu = MenuFlyout()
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
        if menu.items.size > 0, signsOut || state.removes { menu.items.append(MenuFlyoutSeparator()) }
        if signsOut {
            add(L10n.string(AccountConnectionPresentation.usesProviderLanguage(choice.harness)
                ? "Disconnect Provider…" : "Sign Out…"), .login(.signOut))
        }
        if state.removes { add(L10n.string("Remove from List…"), .remove(.fromList)) }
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
                          title: String, organization: String?) -> StackPanel {
        let column = StackPanel()
        column.spacing = 6
        if !isStacked {
            column.maxWidth = showsBars ? AccountListStyle.barsWidth : AccountListStyle.trailingWidth
            column.horizontalAlignment = .right
        }
        trailingColumn = column
        guard !usage.isEmpty else {
            guard !status.isEmpty else { return column }
            let words = Self.detail(status)
            words.textAlignment = isStacked ? .left : .right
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
        ComposerParts.styleFlat(button)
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
                + block.metrics.map { "\($0.label): \($0.detail)" } + [resets].compactMap { $0 }).joined(separator: ", "))
        }
        if let checkedAt = block.checkedAt { try? ToolTipService.setToolTip(button, AccountLimits.checked(checkedAt)) }
        column.children.append(button)
        return column
    }

    private func bars(_ block: AccountUsageBlock) -> UIElement {
        let shown = MenuBarMenuProjection.summaryMetrics(block.metrics).prefix(2).map(\.metric)
        let end = StackPanel()
        end.spacing = 5
        end.verticalAlignment = .center
        end.children.append(ComposerParts.glyph(ComposerParts.Glyph.chevronDown, size: 8))
        if block.metrics.count > shown.count { end.children.append(Self.note("+\(block.metrics.count - shown.count)")) }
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
        for (index, part) in parts.enumerated() {
            if index > 0 { summary.inlines.append(Self.run(" · ", WindowsTheme.secondaryText)) }
            summary.inlines.append(Self.run(part.text, part.window.isNearlySpent ? ComposerParts.orange
                : WindowsTheme.secondaryText))
        }
        var pieces: [UIElement] = [summary]
        if block.metrics.count > parts.count {
            let more = Self.note("+\(block.metrics.count - parts.count)")
            more.verticalAlignment = .center
            pieces.append(more)
        }
        pieces.append(ComposerParts.glyph(ComposerParts.Glyph.chevronDown, size: 8))

        let resets = Self.note("")
        resets.textAlignment = .right
        let lines = StackPanel()
        lines.spacing = 2
        let first = ConversationStyle.row(pieces, spacing: 6)
        first.horizontalAlignment = .right
        summaries.append(first)
        lines.children.append(first)
        lines.children.append(resets)
        ticks.append { now in
            let text = MenuBarMenuProjection.windowResetSummary(block.metrics, now: now)
            resets.text = text ?? ""
            resets.visibility = text == nil ? .collapsed : .visible
        }
        return lines
    }

    private func addFreshness(_ freshness: AccountFreshness, to words: StackPanel) {
        guard freshness.checkedAt != nil else { return }
        let line = Self.note("", color: freshness.status == .checkFailed && !freshness.isChecking
            ? ComposerParts.orange : WindowsTheme.secondaryText)
        line.verticalAlignment = .center
        ticks.append { now in line.text = AccountFreshnessProjection.text(freshness, now: now) ?? "" }
        guard freshness.isChecking else {
            words.children.append(line)
            return
        }
        words.children.append(ConversationStyle.row([ConversationStyle.spinner(size: 10), line], spacing: 5))
    }

    private static func run(_ words: String, _ color: ThemeColor) -> Run {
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

    static func title(_ title: String, organization: String?, weight: UInt16) -> TextBlock {
        let block = SidebarStyle.label("", size: SettingsStyle.controlFontSize, color: WindowsTheme.text)
        block.fontWeight = UWP.FontWeight(weight: weight)
        block.inlines.append(run(title, WindowsTheme.text))
        if let organization { block.inlines.append(run(" (\(organization))", WindowsTheme.secondaryText)) }
        return block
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
        view.unloaded.addHandler { [weak self] _, _ in self?.clock?.cancel() }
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

    func focusFirstChoice() {
        let slot = slots.first {
            if case let .row(state) = $0.entry { state.canChoose } else { false }
        }
        slot?.row.focus(0)
    }

    func show(_ sections: [[AccountListEntry]]) {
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
            let rows = entries.map(makeRow)
            let holders = style == .settings ? group(rows, places) : cards(rows, places)
            slots = entries.indices.map {
                Slot(place: places[$0], entry: entries[$0], holder: holders[$0], row: rows[$0])
            }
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
            if let focused {
                try? view.updateLayout()
                row.focus(focused)
            }
            changed = true
        }
        if changed { onDrawn(entries) }
    }

    private func makeRow(_ entry: AccountListEntry) -> AccountEntryView {
        AccountEntryView(entry, resetContext: resetContext, isStacked: style == .narrowCards, onClosed: onClosed,
                         perform: perform)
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
            holder.padding = Thickness(left: 12, top: 10, right: 12, bottom: 10)
            holder.child = row.view
            card.children.append(holder)
            return holder
        }
    }
}

@MainActor
enum AccountLimits {
    private static let width: Double = 420

    static func checked(_ date: Date) -> String {
        L10n.format("Last checked: %@", date.formatted(date: .abbreviated, time: .shortened))
    }

    static func view(title: String, block: AccountUsageBlock) -> StackPanel {
        let column = StackPanel()
        column.width = width
        column.spacing = 12
        let heading = SettingsGroup.text(L10n.string("Account limits"), isTitle: true)
        heading.fontWeight = UWP.FontWeight(weight: 600)
        column.children.append(heading)
        let name = SettingsGroup.text(title)
        name.isTextSelectionEnabled = true
        column.children.append(name)
        let rows = StackPanel()
        rows.spacing = 10
        for metric in block.metrics { rows.children.append(row(metric)) }
        let scroller = ScrollViewer()
        scroller.content = rows
        scroller.maxHeight = 390
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        column.children.append(scroller)
        if let checkedAt = block.checkedAt { column.children.append(SettingsGroup.text(checked(checkedAt))) }
        return column
    }

    private static func row(_ metric: AccountUsageMetric) -> UIElement {
        let window = AccountLimitWindow(metric: metric)
        let tint = window.isNearlySpent ? ComposerParts.orange : WindowsTheme.text
        let names = Grid()
        names.columnSpacing = 12
        SidebarStyle.columns(names, [SidebarStyle.star, SidebarStyle.auto])
        let name = SidebarStyle.label(window.name, size: SettingsStyle.detailFontSize)
        names.children.append(name)
        let value = SidebarStyle.label(metric.detail, size: SettingsStyle.detailFontSize, color: tint)
        try? Grid.setColumn(value, 1)
        names.children.append(value)

        let row = StackPanel()
        row.spacing = 4
        row.children.append(names)
        if let percent = window.remainingPercent { row.children.append(LimitBar.make(percent / 100, tint: tint)) }
        var words = [window.name, metric.detail]
        if let date = window.resetsAt {
            let reset = L10n.format("Resets %@", date.formatted(date: .abbreviated, time: .shortened))
            words.append(reset)
            let line = SettingsGroup.text(reset)
            line.fontSize = AccountListStyle.detailSize
            row.children.append(line)
        }
        try? AutomationProperties.setName(row, words.joined(separator: ", "))
        return row
    }

    static func total(_ metric: AccountUsageMetric) -> UIElement {
        let names = Grid()
        names.columnSpacing = 8
        SidebarStyle.columns(names, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let size = SettingsStyle.detailFontSize
        let parts = [SidebarStyle.label(metric.label, size: size, color: WindowsTheme.text),
                     SidebarStyle.label(metric.evidence.displayName, size: size, color: WindowsTheme.tertiaryText),
                     SidebarStyle.label(metric.detail, size: size)]
        for (column, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(column))
            names.children.append(part)
        }
        let row = StackPanel()
        row.spacing = 4
        row.children.append(names)
        if let used = metric.usedFraction {
            row.children.append(LimitBar.make(1 - used, tint: used >= 0.9 ? ComposerParts.orange : WindowsTheme.accent))
            if let date = metric.resetsAt {
                let line = SettingsGroup.text(L10n.format("Resets %@", date.formatted(date: .abbreviated, time: .shortened)))
                line.fontSize = AccountListStyle.detailSize
                row.children.append(line)
            }
        }
        try? AutomationProperties.setName(row, metric.label + ", " + AccountUsageAccessibilityProjection.value(for: metric))
        return row
    }

    static func bars(_ metrics: [AccountUsageMetric]) -> Grid {
        bars(metrics.map { metric in
            let window = AccountLimitWindow(metric: metric)
            return (window, metric.detail.isEmpty ? window.accountRemainingText : metric.detail)
        })
    }

    static func pace(_ window: AccountLimitWindow, runsOutAt: Date) -> String {
        [L10n.format("At the last hour's pace this limit runs out %@.", ProviderNoticeText.resetTime(runsOutAt)),
         window.resetsAt.map { L10n.format("Resets %@", ProviderNoticeText.resetTime($0)) }]
            .compactMap { $0 }.joined(separator: "\n")
    }

    static func bars(_ windows: [(window: AccountLimitWindow, value: String)], runsOutAt: [String: Date] = [:],
                     now: Date = Date()) -> Grid {
        let grid = Grid()
        grid.columnSpacing = 10
        grid.rowSpacing = 4
        SidebarStyle.columns(grid, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        for (index, entry) in windows.enumerated() {
            let height = RowDefinition()
            height.height = SidebarStyle.auto
            grid.rowDefinitions.append(height)
            let window = entry.window
            let tint = window.isNearlySpent ? ComposerParts.orange : WindowsTheme.secondaryText
            func place(_ element: FrameworkElement, _ column: Int32) {
                element.verticalAlignment = .center
                try? Grid.setColumn(element, column)
                try? Grid.setRow(element, Int32(index))
                grid.children.append(element)
            }
            func words(_ text: String, _ color: ThemeColor) -> TextBlock {
                SidebarStyle.label(text, size: AccountListStyle.detailSize, color: color)
            }
            let name = words(window.name, WindowsTheme.secondaryText)
            name.maxWidth = AccountListStyle.detailSize * 6
            place(name, 0)
            if let percent = window.remainingPercent {
                let level = LimitBar.make(percent / 100, tint: window.isNearlySpent ? tint : WindowsTheme.text)
                level.minWidth = 56
                place(level, 1)
            }
            place(words(entry.value, tint), 2)
            if let date = runsOutAt[window.id] {
                let warning = words(L10n.format("runs out in %@ at this pace",
                                                TokenUsageFormat.duration(date.timeIntervalSince(now))), ComposerParts.orange)
                try? ToolTipService.setToolTip(warning, pace(window, runsOutAt: date))
                place(warning, 3)
            } else if let date = window.resetsAt {
                place(words(L10n.format("Resets %@", ProviderNoticeText.resetTime(date)), WindowsTheme.secondaryText), 3)
            }
        }
        return grid
    }
}
