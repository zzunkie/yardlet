import Foundation
import UWP
import WinUI

@MainActor
enum ConversationNotices {

    static func compaction(_ compaction: HarnessContextCompaction) -> UIElement {
        let failed = compaction.phase == .failed
        let tone: ConversationStyle.Tone = .secondary
        func words(_ text: String, centered: Bool = false) -> TextBlock {
            let block = ConversationStyle.text(text, size: ConversationStyle.captionSize, tone: tone)
            if failed { block.foreground = ConversationStyle.orange.solid.brush }
            if centered { block.textAlignment = .center }
            return block
        }
        let mark: UIElement
        if compaction.phase == .started {
            mark = ConversationStyle.spinner(size: 10)
        } else {
            mark = ConversationStyle.icon(failed ? ConversationStyle.Glyph.warning : ConversationStyle.Glyph.compact,
                                          size: 12, brush: failed ? ConversationStyle.orange.solid.brush
                                              : WindowsTheme.secondaryText.brush)
        }
        let title = words(ProviderNoticeText.compaction(compaction))
        title.verticalAlignment = .center
        let middle = ConversationStyle.row([mark, title], spacing: 6)
        middle.verticalAlignment = .center
        middle.margin = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        let line = Grid()
        for width in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto),
                      GridLength(value: 1, gridUnitType: .star)] {
            let column = ColumnDefinition()
            column.width = width
            line.columnDefinitions.append(column)
        }
        let leading = rule(), trailing = rule()
        try? Grid.setColumn(middle, 1)
        try? Grid.setColumn(trailing, 2)
        line.children.append(leading)
        line.children.append(middle)
        line.children.append(trailing)
        line.sizeChanged.addHandler { _, change in
            if let width = change.map({ Double($0.newSize.width) }) { title.maxWidth = max(80, width - 90) }
        }
        let stack = StackPanel()
        stack.spacing = 4
        stack.children.append(line)
        if failed, let message = compaction.message, !message.isEmpty { stack.children.append(words(message, centered: true)) }
        if let note = ProviderNoticeText.idleCompactionNote(compaction) { stack.children.append(words(note, centered: true)) }
        try? AutomationProperties.setName(stack, title.text)
        return stack
    }

    static func provider(_ notice: CodexNoticeItem) -> UIElement {
        let isReroute = notice.kind == .modelRerouted
        let details = isReroute
            ? notice.reason == "highRiskCyberActivity"
                ? L10n.string("Heads up, your request was re-routed to reduce cyber-abuse risk.") : nil
            : notice.details
        let words = StackPanel()
        words.spacing = 2
        words.children.append(ConversationStyle.text(notice.displayMessage, size: ConversationStyle.captionSize, tone: .secondary))
        if let details, !details.allSatisfy(\.isWhitespace) {
            words.children.append(ConversationStyle.text(details, size: ConversationStyle.captionSize, tone: .tertiary))
        }
        let mark = isReroute ? ConversationStyle.icon(ConversationStyle.Glyph.branch, size: 11)
            : ConversationStyle.icon(ConversationStyle.Glyph.warning, size: 11, brush: ConversationStyle.orange.solid.brush)
        mark.verticalAlignment = .top
        mark.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0)
        let row = Grid()
        row.columnSpacing = 6
        for width in [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 1, gridUnitType: .star)] {
            let column = ColumnDefinition()
            column.width = width
            row.columnDefinitions.append(column)
        }
        try? Grid.setColumn(words, 1)
        row.children.append(mark)
        row.children.append(words)
        if let path = notice.path, !path.isEmpty { try? ToolTipService.setToolTip(row, path) }
        try? AutomationProperties.setName(row, L10n.string("Notice"))
        return row
    }

    private static func rule() -> Border {
        let rule = Border()
        rule.height = 1
        rule.verticalAlignment = .center
        rule.background = WindowsTheme.separator.brush
        return rule
    }

    static func limitCard(_ limit: HarnessRateLimit, entryID: UUID, isLatest: Bool, notices: TaskProviderNotices?,
                          chooseAccount: (@MainActor () -> Void)?, now: Date = Date()) -> (card: UIElement, resetsAt: Date?, resets: [UsageResetButton]) {
        let offersActions = isLatest && notices?.canContinue == true
        let isArmed = isLatest && UsageLimitAutoContinue.isSameReset(notices?.autoContinueResetsAt, limit.resetsAt)
        let detail: String?
        if isArmed, let resetsAt = limit.resetsAt, resetsAt > now {
            detail = L10n.format("Auto-resuming at %@", ProviderNoticeText.resetTime(resetsAt, now: now))
        } else {
            detail = ProviderNoticeText.limitReset(limit, now: now) ?? limit.message
        }
        let words = StackPanel()
        words.spacing = 5
        words.children.append(ConversationStyle.text(ProviderNoticeText.limitHeadline(limit),
                                                     size: ConversationStyle.calloutSize, semibold: true))
        if let detail, !detail.isEmpty {
            words.children.append(ConversationStyle.text(detail, size: ConversationStyle.calloutSize, tone: .secondary))
        }
        let windows = AccountLimitWindow.windows(reportedBy: limit)
        if !windows.isEmpty {
            let bars = AccountLimits.bars(windows.map { ($0, $0.accountRemainingText) })
            bars.horizontalAlignment = .left
            bars.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0)
            words.children.append(bars)
        }
        let mark = ConversationStyle.icon(ConversationStyle.Glyph.gauge, size: 15, brush: ConversationStyle.orange.solid.brush)
        let stack = StackPanel()
        stack.spacing = 10
        stack.children.append(ConversationStyle.marked(mark, words))
        var waitsForReset: Date?
        var resets: [UsageResetButton] = []
        if offersActions, let notices {
            if let reset = notices.usageReset() {
                resets.append(UsageResetButton(.account(reset.choice, reset.context), placement: .limitCard))
            }
            if let load = notices.hostUsageReset {
                resets.append(UsageResetButton(.host(load: load, use: notices.useHostUsageReset), placement: .limitCard))
            }
            var actions: [FrameworkElement] = resets.map(\.view)
            if let chooseAccount, notices.accounts()?.others.isEmpty == false {
                actions.append(accountButton(notices, choose: chooseAccount))
            } else if let hostAccounts = notices.hostAccounts {
                actions.append(hostAccountMenu(load: hostAccounts, choose: notices.continueWithHostAccount))
            }
            if let resetsAt = limit.resetsAt, resetsAt > now {
                actions.append(autoContinueSwitch(isOn: isArmed) { notices.setAutoContinue($0, resetsAt) })
                waitsForReset = resetsAt
            } else if limit.resetsAt != nil, let resume = notices.continueAfterReset {
                actions.append(resumeButton { resume(entryID) })
            }
            if !actions.isEmpty {
                let row = WrappingRow(spacing: 14, actions).view
                row.margin = Thickness(left: 25, top: 0, right: 0, bottom: 0)
                stack.children.append(row)
            }
            if let error = notices.switchError, !error.isEmpty {
                let words = ConversationStyle.text(error, size: ConversationStyle.captionSize)
                words.foreground = ConversationStyle.orange.solid.brush
                words.margin = Thickness(left: 25, top: 0, right: 0, bottom: 0)
                stack.children.append(words)
            }
        }
        let frame = Border()
        frame.padding = Thickness(left: 14, top: 14, right: 14, bottom: 14)
        frame.cornerRadius = ConversationStyle.corners(11)
        frame.background = ConversationStyle.orange.opacity(0.04).brush
        frame.borderBrush = ConversationStyle.orange.opacity(0.2).brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.child = stack
        try? AutomationProperties.setName(frame, ProviderNoticeText.limitHeadline(limit))
        return (frame, waitsForReset, resets)
    }

    private static func accountButton(_ notices: TaskProviderNotices, choose: @escaping @MainActor () -> Void) -> Button {
        Task { await notices.refreshAccounts() }
        let title = L10n.string("Continue with another account")
        return ConversationStyle.plainButton(
            ConversationStyle.text(title, size: ConversationStyle.calloutSize, selectable: false, wraps: false),
            name: title, action: choose)
    }

    private static func menuButton(_ menu: MenuFlyout) -> Button {
        let title = ConversationStyle.text(L10n.string("Continue with another account"), size: ConversationStyle.calloutSize,
                                           selectable: false, wraps: false)
        let caret = ConversationStyle.icon(ConversationStyle.Glyph.chevronDown, size: 8)
        let button = ConversationStyle.plainButton(ConversationStyle.row([title, caret], shortening: 0, spacing: 4),
                                                   name: L10n.string("Continue with another account")) {}
        button.flyout = menu
        return button
    }

    private static func hostAccountMenu(load: @escaping @MainActor () async -> [UsageLimitHostAccount],
                                        choose: @escaping @MainActor (String) -> Void) -> Button {
        let menu = MenuFlyout()
        menu.items.append(disabledItem(L10n.string("Loading…")))
        Task { @MainActor in
            let accounts = await load()
            menu.items.clear()
            for account in accounts {
                let item = MenuFlyoutItem()
                item.text = [account.name, account.detail].compactMap { $0 }.joined(separator: " · ")
                let id = account.id
                item.click.addHandler { _, _ in choose(id) }
                menu.items.append(item)
            }
            if accounts.isEmpty { menu.items.append(disabledItem(L10n.string("No other account can continue this task."))) }
        }
        return menuButton(menu)
    }

    private static func disabledItem(_ text: String) -> MenuFlyoutItem {
        let item = MenuFlyoutItem()
        item.text = text
        item.isEnabled = false
        return item
    }

    private static func autoContinueSwitch(isOn: Bool, set: @escaping @MainActor (Bool) -> Void) -> Grid {
        let state = SwitchState(isOn: isOn)
        let toggle = ToggleSwitch()
        toggle.isOn = isOn
        toggle.onContent = nil
        toggle.offContent = nil
        toggle.minWidth = 0
        toggle.verticalAlignment = .center
        toggle.toggled.addHandler { _, _ in
            state.isOn.toggle()
            set(state.isOn)
        }
        try? AutomationProperties.setName(toggle, L10n.string("Auto-continue when limits reset"))
        let words = ConversationStyle.text(L10n.string("Auto-continue when limits reset"),
                                           size: ConversationStyle.calloutSize, selectable: false)
        words.verticalAlignment = .center
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        try? Grid.setColumn(toggle, 1)
        row.children.append(words)
        row.children.append(toggle)
        return row
    }

    private final class SwitchState {
        var isOn: Bool
        init(isOn: Bool) { self.isOn = isOn }
    }

    private static func resumeButton(_ resume: @escaping @MainActor () -> Void) -> Button {
        let words = ConversationStyle.text(L10n.string("Resume"), size: ConversationStyle.calloutSize, selectable: false,
                                           wraps: false)
        words.foreground = WindowsTheme.accentText.brush
        return ConversationStyle.plainButton(words, name: L10n.string("Resume"), action: resume)
    }
}
