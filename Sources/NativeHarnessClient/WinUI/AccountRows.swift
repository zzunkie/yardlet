import Foundation
import UWP
import WinUI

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
}

struct AccountRowState: Equatable {
    var choice: AccountChoice
    var title: String
    var organization: String?
    var line: String
    var isSelected: Bool
    var canChoose: Bool
    var freshness: AccountFreshness?
    var usage: [AccountUsageBlock]
    var status: String
    var assignment: Bool?
    var move: AccountTaskMove?
    var moveTarget: String?
    var phase: HarnessSignIn.Phase?
    var connects: Bool
    var renews: Bool
    var showsRenewal: Bool
    var loginActions: [DefaultLoginAction]
    var shares: Bool
    var deletes: Bool

    var isExcluded: Bool { assignment == false && choice.snapshot?.state == .signedIn }

    var isSigningIn: Bool { phase == .browser || phase == .console }

    var moveLine: String? {
        guard let move else { return nil }
        if let failure = move.failure { return failure }
        let target = moveTarget ?? move.target.name
        return move.waiting == 0 ? L10n.format("Moving its tasks to %@…", target)
            : L10n.format("%lld tasks move to %@ when their turns end", Int64(move.waiting), target)
    }

    var signInNote: String? {
        let name = choice.harness.displayName
        return switch phase {
        case .browser?: L10n.format("Finish signing in to %@ in your browser.", name)
        case .console?: L10n.format("Finish signing in to %@ in the window that opened.", name)
        case let .notSignedIn(reason)?: reason ?? L10n.format("%@ is still not signed in.", name)
        case .signedIn?, nil: nil
        }
    }
}

struct AccountHeaderState: Equatable {
    var id: String
    var title: String
    var organization: String?
    var line: String
    var freshness: AccountFreshness
    var usage: [AccountUsageBlock]
    var status: String
}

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

enum AccountRowAction: Equatable {
    case choose
    case connect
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
    private var titleLine: (block: TextBlock, leading: Double)?
    private var trailingColumn: StackPanel?
    private var summaries: [UIElement] = []
    private var ideal: (account: Double, trailing: Double, least: Double, rest: Double)?

    init(_ entry: AccountListEntry, onClosed: @escaping @MainActor () -> Void,
         perform: @escaping @MainActor (AccountRowAction, AccountChoice) -> Void) {
        self.onClosed = onClosed
        view.columnSpacing = AccountListStyle.columnSpacing
        view.minHeight = AccountListStyle.rowHeight - 2 * AccountListStyle.rowPadding
        view.background = SidebarStyle.clear
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto])
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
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
        place(trailing(usage: state.usage, status: state.status, title: state.title, organization: state.organization),
              column: 1)
    }

    private func draw(_ state: AccountRowState, perform: @escaping @MainActor (AccountRowAction, AccountChoice) -> Void) {
        let choice = state.choice
        place(identity(state) { perform(.choose, choice) }, column: 0)

        let end = trailing(usage: state.usage, status: state.status == state.title ? "" : state.status,
                           title: state.title, organization: state.organization)
        if state.showsRenewal, !state.isSigningIn {
            let renew = button(L10n.string("Renew sign-in")) { perform(.renew, choice) }
            renew.horizontalAlignment = .right
            end.children.append(renew)
        }
        place(end, column: 1)

        if state.phase == .browser {
            place(button(L10n.string("Cancel")) { perform(.cancelSignIn, choice) }, column: 2)
        } else if state.connects, !state.isSigningIn {
            let title = choice.needsProvider ? "Choose provider"
                : AccountConnectionPresentation.usesProviderLanguage(choice.harness) ? "Connect" : "Sign in"
            let connect = button(L10n.string(title)) { perform(.connect, choice) }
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
        button.fontSize = SettingsStyle.detailFontSize
        button.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        controls.append(button)
        return button
    }

    private func identity(_ state: AccountRowState, choose: @escaping @MainActor () -> Void) -> Button {
        let choice = state.choice
        let grid = Grid()
        grid.columnSpacing = AccountListStyle.columnSpacing
        SidebarStyle.columns(grid, [SidebarStyle.pixels(AccountListStyle.markWidth),
                                    SidebarStyle.pixels(AccountListStyle.logoSize), SidebarStyle.star])
        let mark = SidebarStyle.glyph(state.isSelected ? "\u{EC61}" : "\u{EA3A}", size: 15,
                                      color: state.isSelected ? WindowsTheme.accent : WindowsTheme.tertiaryText)
        mark.opacity = state.isSelected || state.canChoose ? 1 : 0.5
        mark.verticalAlignment = .center
        grid.children.append(mark)
        if let logo = HarnessIcon.element(for: choice.harness, size: AccountListStyle.logoSize) {
            logo.verticalAlignment = .center
            try? Grid.setColumn(logo, 1)
            grid.children.append(logo)
        }

        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        let title = Self.title(state.title, organization: state.organization, weight: 500)
        titleLine = (title, AccountListStyle.textLeading)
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
        try? Grid.setColumn(words, 2)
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
        try? AutomationProperties.setItemStatus(button, state.isSelected ? L10n.string("Selected for new tasks") : choice.status)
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
        if let assignment = state.assignment {
            let item = ToggleMenuFlyoutItem()
            item.text = L10n.string("Include in Automatic Assignment")
            item.isChecked = assignment
            item.click.addHandler { _, _ in perform(.assign(!assignment), choice) }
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
        if menu.items.size > 0, signsOut || choice.connection != nil { menu.items.append(MenuFlyoutSeparator()) }
        if signsOut {
            add(L10n.string(AccountConnectionPresentation.usesProviderLanguage(choice.harness)
                ? "Disconnect Provider…" : "Sign Out…"), .login(.signOut))
        }
        if choice.connection != nil { add(L10n.string("Remove from List…"), .remove(.fromList)) }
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

    private func trailing(usage: [AccountUsageBlock], status: String, title: String, organization: String?) -> StackPanel {
        let column = StackPanel()
        column.spacing = 6
        column.maxWidth = AccountListStyle.trailingWidth
        column.horizontalAlignment = .right
        trailingColumn = column
        guard !usage.isEmpty else {
            guard !status.isEmpty else { return column }
            let words = Self.detail(status)
            words.textAlignment = .right
            column.children.append(words)
            return column
        }
        let name = organization.map { "\(title) (\($0))" } ?? title
        for block in usage { column.children.append(self.usage(block, title: name)) }
        return column
    }

    private func usage(_ block: AccountUsageBlock, title: String) -> StackPanel {
        let column = StackPanel()
        column.spacing = 2
        if let name = block.title {
            let words = Self.note(name)
            words.textAlignment = .right
            column.children.append(words)
        }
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

        let button = Button()
        ComposerParts.styleFlat(button)
        button.content = lines
        button.horizontalAlignment = .right
        button.horizontalContentAlignment = .right
        button.padding = Thickness(left: Self.usageInset, top: 2, right: Self.usageInset, bottom: 2)
        button.margin = Thickness(left: 0, top: 0, right: -Self.usageInset, bottom: 0)
        let flyout = Flyout()
        flyout.content = AccountLimits.view(title: title, block: block)
        follow(flyout)
        button.flyout = flyout
        controls.append(button)
        ticks.append { now in
            let text = MenuBarMenuProjection.windowResetSummary(block.metrics, now: now)
            resets.text = text ?? ""
            resets.visibility = text == nil ? .collapsed : .visible
            try? AutomationProperties.setName(button, ([L10n.string("View all limits")]
                + block.metrics.map { "\($0.label): \($0.detail)" } + [text].compactMap { $0 }).joined(separator: ", "))
        }
        if let checkedAt = block.checkedAt { try? ToolTipService.setToolTip(button, AccountLimits.checked(checkedAt)) }
        column.children.append(button)
        return column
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
        if let percent = window.remainingPercent { row.children.append(bar(percent / 100, tint: tint)) }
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

    private static func bar(_ fraction: Double, tint: ThemeColor) -> Grid {
        let filled = min(max(fraction, 0), 1)
        let track = Grid()
        track.height = 5
        track.cornerRadius = ConversationStyle.corners(2.5)
        track.background = WindowsTheme.selectedFill.brush
        SidebarStyle.columns(track, [GridLength(value: filled, gridUnitType: .star),
                                     GridLength(value: 1 - filled, gridUnitType: .star)])
        let fill = Border()
        fill.background = tint.brush
        track.children.append(fill)
        return track
    }
}
