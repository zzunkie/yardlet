import Foundation
import UWP
import WinUI

struct RailPullRequestActions {
    var refresh: @MainActor () -> Void
    var loadLog: @MainActor (PullRequestDetail.Check) -> Void
    var closeLog: @MainActor (PullRequestDetail.Check) -> Void
    var rerunFailed: @MainActor ([PullRequestDetail.Check]) -> Void
    var requestMerge: @MainActor (PullRequestMergeRequest.Kind) -> Void
    var setAutoFix: @MainActor (Bool) -> Void
    var draftFix: @MainActor (String) -> Void

    func only(while isShown: @escaping @MainActor () -> Bool) -> Self {
        var next = self
        next.loadLog = { [loadLog] in if isShown() { loadLog($0) } }
        next.closeLog = { [closeLog] in if isShown() { closeLog($0) } }
        next.rerunFailed = { [rerunFailed] in if isShown() { rerunFailed($0) } }
        next.requestMerge = { [requestMerge] in if isShown() { requestMerge($0) } }
        next.setAutoFix = { [setAutoFix] in if isShown() { setAutoFix($0) } }
        return next
    }
}

@MainActor
struct RailPullRequest {
    enum Glyph {
        static let passed = "\u{E73E}"
        static let failed = "\u{E711}"
        static let warning = "\u{E7BA}"
        static let skipped = "\u{E738}"
        static let refresh = "\u{E72C}"
        static let person = "\u{E77B}"
        static let merge = "\u{E8EB}"
        static let more = "\u{E712}"
    }

    let pullRequest: TaskPullRequest
    let state: PullRequestDetailCenter.TaskState?
    let record: PullRequestAutoFixRecord?
    let asksAboutAutoFix: Bool
    let actions: RailPullRequestActions
    let openURL: @MainActor (URL) -> Void
    let parts: RailPullRequestParts
    let ticks: RailTicks

    private static let lineHeight: Double = 16
    private var isBusy: Bool { state?.runningAction != nil }
    private var isAsked: Bool { state?.runningAction == RemoteRailProjection.askedAction }

    func element() -> UIElement {
        let list = RailCards.stack([header()], spacing: 8)
        if let detail = state?.detail {
            if let text = detail.mergeStateText { list.children.append(mergeState(detail, text: text)) }
            if let method = detail.autoMerge, detail.isOpen { list.children.append(autoMerge(method)) }
            if !detail.checks.isEmpty { list.children.append(checks(detail)) }
            if let reviews = reviews(detail) { list.children.append(reviews) }
            if detail.isOpen {
                list.children.append(actionRow(detail))
                list.children.append(autoFix())
            }
        } else if let problem = state?.problem {
            list.children.append(wrapped(problem.message))
        } else if state?.isLoading == true {
            list.children.append(RailPullRequestParts.ring())
        }
        if let error = state?.actionError {
            let label = wrapped(error, color: SidebarStyle.red)
            label.isTextSelectionEnabled = true
            WindowsTheme.dressSelection(of: label)
            WholeWords.offerCopy(on: label)
            list.children.append(label)
        }
        return list
    }

    static func settled(_ pullRequest: TaskPullRequest, title: String?, parts: RailPullRequestParts,
                        openURL: @escaping @MainActor (URL) -> Void) -> UIElement {
        let link = parts.link(TaskPullRequestBadge(pullRequest), open: openURL), url = pullRequest.url
        link.horizontalAlignment = .left
        let list = RailCards.stack([link], spacing: 4)
        list.background = SidebarStyle.clear
        list.contextFlyout = RailCards.menu([
            RailCards.MenuEntry(L10n.string("Copy link")) { ConversationStyle.copy(url.absoluteString) }
        ])
        if let title, !title.isEmpty { list.children.append(named(title)) }
        return list
    }

    private static func named(_ title: String) -> TextBlock {
        let label = wrapped(title, color: WindowsTheme.text)
        label.maxLines = 2
        label.textTrimming = .characterEllipsis
        try? ToolTipService.setToolTip(label, title)
        return label
    }

    private func header() -> UIElement {
        let detail = state?.detail
        let badge = TaskPullRequestBadge(detail?.summary ?? pullRequest), url = badge.url
        let link = parts.link(badge, open: openURL)
        link.horizontalAlignment = .left
        var copies = [RailCards.MenuEntry(L10n.string("Copy link")) { ConversationStyle.copy(url.absoluteString) }]
        if let head = detail?.headBranch {
            copies.append(RailCards.MenuEntry(L10n.string("Copy branch name")) { ConversationStyle.copy(head) })
        }
        let trailing = parts.refresh(Glyph.refresh, action: actions.refresh)
        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        line.children.append(link)
        trailing.verticalAlignment = .center
        try? Grid.setColumn(trailing, 1)
        line.children.append(trailing)
        let list = RailCards.stack([line], spacing: 4)
        list.background = SidebarStyle.clear
        list.contextFlyout = RailCards.menu(copies)
        if let title = detail?.title ?? pullRequest.title, !title.isEmpty { list.children.append(Self.named(title)) }
        if let head = detail?.headBranch {
            let branches = [head, detail?.baseBranch].compactMap { $0 }.joined(separator: " → ")
            let label = RailCards.middle(branches, color: WindowsTheme.secondaryText,
                                         ending: detail?.baseBranch == nil ? .automatic : .from(" → "))
            list.children.append(label)
        }
        return list
    }

    private func mergeState(_ detail: PullRequestDetail, text: String) -> UIElement {
        let (glyph, color): (String, ThemeColor) = if detail.hasConflicts {
            (Glyph.warning, SidebarStyle.red)
        } else {
            switch detail.mergeState {
            case .clean, .hasHooks: (Glyph.passed, SidebarStyle.green)
            case .unstable: (Glyph.warning, ComposerParts.orange)
            default: (ConversationStyle.Glyph.clock, ComposerParts.orange)
            }
        }
        return line(glyph, color, text)
    }

    private func autoMerge(_ method: PullRequestDetail.MergeMethod) -> UIElement {
        let request = actions.requestMerge, isBusy = isBusy
        let off = parts.keep(RailCards.textButton(L10n.string("Turn off")) { if !isBusy { request(.disableAuto) } }, at: .autoMerge)
        PressUnderWay.show(isBusy, on: off)
        off.margin.top = 0
        return RailCards.row(Glyph.merge, RailCards.words(L10n.format("Auto-merge on · %@", method.title),
                                                        color: WindowsTheme.secondaryText), trailing: [off],
                             minHeight: Self.lineHeight)
    }

    private func checks(_ detail: PullRequestDetail) -> UIElement {
        let list = RailCards.stack(spacing: 4)
        if let summary = detail.checksSummaryText { list.children.append(wrapped(L10n.format("Checks: %@", summary))) }
        let parts = parts, showsPassing = parts.showsPassing
        let shown = detail.checks.filter { showsPassing || $0.bucket == .failing || $0.bucket == .pending }
        for check in shown { list.children.append(row(check)) }
        let hidden = detail.checks.count - shown.count
        if hidden > 0 {
            let show = RailCards.textButton(L10n.format("Show %lld passing checks", Int64(hidden))) { parts.showPassing(true) }
            list.children.append(parts.keep(show, at: .passing))
        } else if showsPassing {
            let hide = RailCards.textButton(L10n.string("Hide passing checks")) { parts.showPassing(false) }
            list.children.append(parts.keep(hide, at: .passing))
        }
        return list
    }

    private func row(_ check: PullRequestDetail.Check) -> UIElement {
        let (glyph, color): (String, ThemeColor) = switch check.bucket {
        case .failing: (Glyph.failed, SidebarStyle.red)
        case .pending: (ConversationStyle.Glyph.clock, ComposerParts.orange)
        case .passing: (Glyph.passed, SidebarStyle.green)
        case .skipped: (Glyph.skipped, WindowsTheme.secondaryText)
        }
        let log = state?.logs[check.id]
        let load = actions.loadLog, close = actions.closeLog
        let hasLog = check.bucket == .failing && check.runID != nil
        let toggleLog: @MainActor () -> Void = { if log == nil { load(check) } else { close(check) } }
        let duration = check.duration.map {
            BackgroundTasksProjection.elapsedText(since: Date(timeIntervalSince1970: 0), now: Date(timeIntervalSince1970: $0))
        }
        let facts = [check.workflow, duration].compactMap { $0 }.joined(separator: " · ")
        let name = RailCards.middle(check.name, ending: .words)
        let words = RailCards.stack([name] + (facts.isEmpty ? [] : [RailCards.words(facts, color: WindowsTheme.secondaryText)]),
                                    spacing: 0)
        var entries: [RailCards.MenuEntry] = []
        if hasLog {
            let title = L10n.string(log == nil ? "Show failure details" : "Hide failure details")
            entries.append(RailCards.MenuEntry(title, toggleLog))
        }
        if let link = check.link {
            let openURL = openURL
            entries.append(RailCards.MenuEntry(L10n.string("Open logs on GitHub")) { openURL(link) })
        }
        var trailing: [FrameworkElement] = []
        if !entries.isEmpty {
            let more = RailCards.iconButton(Glyph.more, name: L10n.format("%@ actions", check.name), action: {})
            more.flyout = RailCards.menu(entries)
            trailing.append(parts.keep(more, at: .check(check.id)))
        }
        let line = RailCards.row(glyph, words, trailing: trailing, minHeight: Self.lineHeight)
        if let icon = line.children.first as? FontIcon {
            icon.foreground = color.brush
            if !facts.isEmpty {
                icon.verticalAlignment = .top
                icon.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
            }
        }
        try? AutomationProperties.setName(line, "\(check.name), \(check.state)")
        if hasLog {
            line.background = SidebarStyle.clear
            line.tapped.addHandler { _, args in
                guard args?.handled != true else { return }
                toggleLog()
            }
        }
        guard let log else { return line }
        let list = RailCards.stack([line], spacing: 4)
        placeLog(log, of: check, in: list)
        return list
    }

    private func placeLog(_ log: PullRequestDetailCenter.TaskState.Log, of check: PullRequestDetail.Check, in list: StackPanel) {
        switch log {
        case .loading:
            let ring = RailPullRequestParts.ring()
            ring.margin = Thickness(left: 24, top: 0, right: 0, bottom: 0)
            list.children.append(ring)
        case let .failed(message):
            let label = wrapped(message)
            label.margin = Thickness(left: 24, top: 0, right: 0, bottom: 0)
            list.children.append(label)
        case let .loaded(text):
            parts.placeLog(text, of: check.id, in: list) {
                let words = RailCards.words(text.isEmpty ? L10n.string("No failed steps were logged.") : text)
                words.textWrapping = .wrap
                words.maxLines = 0
                words.fontFamily = ConversationStyle.codeFont()
                words.fontSize = ConversationStyle.smallCodeSize
                words.isTextSelectionEnabled = true
                WindowsTheme.dressSelection(of: words)
                words.margin = Thickness(left: 8, top: 8, right: 8, bottom: 8)
                let scroller = ScrollViewer()
                scroller.maxHeight = 160
                scroller.verticalScrollBarVisibility = .auto
                scroller.content = words
                return (filled(scroller, radius: 6), scroller)
            }
        }
    }

    private func reviews(_ detail: PullRequestDetail) -> UIElement? {
        let decided = detail.standingReviews.compactMap { review in
            Self.reviewLine(review.decision).map { line($0.glyph, $0.color, L10n.format($0.text, review.author)) }
        }
        if !decided.isEmpty { return RailCards.stack(decided) }
        guard detail.state == .open, detail.review == nil else { return nil }
        return line(Glyph.person, WindowsTheme.secondaryText, L10n.string("Waiting for review"))
    }

    private static func reviewLine(
        _ decision: PullRequestDetail.Review.Decision
    ) -> (text: String, glyph: String, color: ThemeColor)? {
        switch decision {
        case .approved: ("Approved by %@", Glyph.passed, SidebarStyle.green)
        case .changesRequested: ("Changes requested by %@", Glyph.failed, SidebarStyle.red)
        case .awaitingReview: ("Waiting for %@ to review again", Glyph.person, WindowsTheme.secondaryText)
        case .commented, .dismissed, .pending: nil
        }
    }

    private func actionRow(_ detail: PullRequestDetail) -> UIElement {
        let failed = detail.failedChecks, actions = actions
        var buttons: [FrameworkElement] = []
        if !failed.isEmpty, record?.isOn != true {
            let logs = (state?.logs ?? [:]).compactMapValues { log in
                if case let .loaded(text) = log { text } else { nil }
            }
            let fix = ConversationStyle.grayButton(L10n.string("Fix CI")) {
                actions.draftFix(PullRequestAutoFixPolicy.draft(for: detail, logs: logs))
            }
            RailCards.shrink(fix)
            PressUnderWay.show(isAsked, on: fix)
            HoverHint.show(L10n.string("Put a request to fix the failing checks in the composer"), on: fix)
            buttons.append(parts.keep(fix, at: .fix))
        }
        if failed.contains(where: { $0.runID != nil }) {
            let rerun = ConversationStyle.grayButton(L10n.string("Re-run failed")) { actions.rerunFailed(failed) }
            RailCards.shrink(rerun)
            PressUnderWay.show(isBusy, on: rerun)
            try? ToolTipService.setToolTip(rerun, L10n.string("Re-run failed checks"))
            buttons.append(parts.keep(rerun, at: .rerun))
        }
        let merge = parts.keep(ComposerParts.control(title: L10n.string("Merge"), chevron: true), at: .merge)
        merge.flyout = isBusy ? nil : mergeMenu(detail)
        PressUnderWay.show(isBusy, on: merge)
        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        let row = WrappingRow(spacing: 8, buttons).view
        row.verticalAlignment = .center
        line.children.append(row)
        merge.verticalAlignment = .top
        try? Grid.setColumn(merge, 1)
        line.children.append(merge)
        return line
    }

    private func mergeMenu(_ detail: PullRequestDetail) -> MenuFlyout {
        let methods = (state?.mergeMethods ?? .all).allowed, request = actions.requestMerge
        let menu = DesignMenus.menu(of: .rail)
        for method in methods {
            let item = ComposerParts.menuItem(method.title) { request(.merge(method)) }
            item.isEnabled = detail.state != .draft && !detail.hasConflicts
            menu.items.append(item)
        }
        menu.items.append(MenuFlyoutSeparator())
        if detail.autoMerge == nil {
            for method in methods {
                menu.items.append(ComposerParts.menuItem(L10n.format("Merge when ready · %@", method.title)) {
                    request(.enableAuto(method))
                })
            }
        } else {
            menu.items.append(ComposerParts.menuItem(L10n.string("Cancel auto-merge")) { request(.disableAuto) })
        }
        return menu
    }

    private func autoFix() -> UIElement {
        let set = actions.setAutoFix
        if asksAboutAutoFix {
            let question = wrapped(L10n.string("When this pull request's checks fail, send the task a message to fix them?"),
                                   color: WindowsTheme.text)
            let isAsked = isAsked, isDesign = NewDesign.shows(.rail), title = L10n.string("Turn on auto-fix")
            let turnOn: @MainActor () -> Void = { if !isAsked { set(true) } }
            let buttons = [
                parts.keep(isDesign ? DesignParts.button(title, as: .primary, size: .small, action: turnOn)
                    : ConversationStyle.prominentButton(title, action: turnOn), at: .autoFix),
                parts.keep(ConversationStyle.grayButton(L10n.string("Not now")) { if !isAsked { set(false) } }, at: .notNow)
            ]
            for (index, button) in buttons.enumerated() {
                if index > 0 || !isDesign { RailCards.shrink(button) }
                PressUnderWay.show(isAsked, on: button)
            }
            let list = RailCards.stack([question, WrappingRow(spacing: 8, buttons).view], spacing: 8)
            list.margin = Thickness(left: 8, top: 8, right: 8, bottom: 8)
            return filled(list, radius: 8)
        }
        let isOn = record?.isOn == true
        let title = L10n.string("Auto-fix CI")
        let toggle = SettingsGroup.toggle(named: title)
        toggle.isOn = isOn
        PressUnderWay.show(isAsked, on: toggle)
        toggle.toggled.addHandler { [isAsked] sender, _ in
            guard let toggle = sender as? ToggleSwitch, toggle.isOn != isOn else { return }
            guard !isAsked else { return toggle.isOn = isOn }
            set(toggle.isOn)
        }
        toggle.verticalAlignment = .center
        let line = ConversationStyle.row([RailCards.words(title), parts.keep(toggle, at: .autoFix)], spacing: 8)
        line.background = SidebarStyle.clear
        HoverHint.show(
            L10n.string("Sends the task a message to fix the checks when they fail, once per failure, while Yardlet is open."),
            on: toggle, over: line)
        let list = RailCards.stack([line])
        if isOn, let sent = record?.lastSentAt {
            let label = RailCards.words("", color: WindowsTheme.tertiaryText)
            let update = { label.text = L10n.format("Last sent %@", RelativeTime.ago(sent, relativeTo: Date(), named: true)) }
            update()
            ticks.add(eachSecond: false, update)
            list.children.append(label)
        }
        return list
    }

    static func question(_ kind: PullRequestMergeRequest.Kind, number: Int) -> (title: String, confirm: String) {
        let number = String(number)
        return switch kind {
        case let .merge(method): (L10n.format("Merge #%@ (%@)?", number, method.title), L10n.string("Merge"))
        case let .enableAuto(method):
            (L10n.format("Merge #%@ when ready (%@)?", number, method.title), L10n.string("Turn on auto-merge"))
        case .disableAuto: (L10n.format("Turn off auto-merge for #%@?", number), L10n.string("Turn off auto-merge"))
        }
    }

    private func line(_ glyph: String, _ color: ThemeColor, _ text: String) -> UIElement {
        let line = RailCards.row(glyph, RailCards.words(text, color: WindowsTheme.secondaryText), minHeight: Self.lineHeight)
        if let icon = line.children.first as? FontIcon { icon.foreground = color.brush }
        return line
    }

    private func wrapped(_ words: String, color: ThemeColor = WindowsTheme.secondaryText) -> TextBlock {
        Self.wrapped(words, color: color)
    }

    private static func wrapped(_ words: String, color: ThemeColor) -> TextBlock {
        let label = RailCards.words(words, color: color)
        WholeWords.wrap(label)
        return label
    }

    private func filled(_ child: UIElement, radius: Double) -> Border {
        let box = Border()
        box.background = WindowsTheme.subtleFill.brush
        box.cornerRadius = ConversationStyle.corners(radius)
        box.child = child
        return box
    }
}
