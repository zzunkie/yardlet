import Foundation
import UWP
import WinUI

struct RailValueLimits: Equatable, Sendable {
    private static let alone: Double = 138
    private static let together: Double = 196
    private static let leastDetail: Double = 40

    let title: Double
    let detail: Double?

    init(title: Double, detail: Double?, in room: Double) {
        let room = max(0, min(room, detail == nil ? Self.alone : Self.together))
        self.title = min(title.rounded(.up), room)
        let rest = room - self.title
        self.detail = detail.flatMap { $0 <= rest || rest >= Self.leastDetail ? min($0.rounded(.up), rest) : nil }
    }
}

@MainActor
struct RailCards {
    struct MenuEntry {
        let title: String
        let action: @MainActor () -> Void

        init(_ title: String, _ action: @escaping @MainActor () -> Void) {
            self.title = title
            self.action = action
        }
    }

    static let textSize: Double = 12
    static var iconWidth: Double { TextScale.shared.value.room(16, holding: 12) }
    static let narrowest: Double = 228
    private static let instructionSourceLimit = 6

    enum Glyph {
        static let computer = "\u{E7F8}"
        static let branch = "\u{F003}"
        static let folder = "\u{E8B7}"
        static let moreFolders = "\u{E8F4}"
        static let pullRequest = "\u{E71B}"
        static let changes = "\u{E8A5}"
    }

    let reading: RailFeed.Reading
    var actions: RailActions
    var ticks: RailTicks
    let showsAll: Bool
    var showAll: @MainActor (Bool) -> Void = { _ in }
    var requestCards: RailRequestCards?
    var browserPicture: RailBrowserPicture?
    var computerPicture: RailComputerPicture?
    var pullRequestParts: RailPullRequestGroup?

    static func isSame(_ kind: SessionRailCardKind, _ a: RailFeed.Reading, _ b: RailFeed.Reading) -> Bool {
        let (left, right) = (a.content, b.content)
        return switch kind {
        case .environment: left.environment == right.environment
        case .settings: left.settings == right.settings
        case .context:
            left.context == right.context && left.contextUsage == right.contextUsage
                && left.usageBreakdowns == right.usageBreakdowns && left.contextLimit == right.contextLimit
                && a.isAttached == b.isAttached && a.session.status == b.session.status && a.isEditing == b.isEditing
        case .usage: left.usage == right.usage
        case .connectors: left.connectors == right.connectors
        case .progress: left.progress == right.progress
        case .outputs: left.outputs == right.outputs
        case .changes: RailPullRequestParts.drawn(left.changes) == RailPullRequestParts.drawn(right.changes)
        case .suggestions: left.suggestions == right.suggestions && a.suggestionProgress == b.suggestionProgress
        case .agents:
            left.agents == right.agents && a.isAttached == b.isAttached && a.stopping == b.stopping
                && a.modelNames == b.modelNames && a.editing == b.editing
        case .backgroundTasks:
            left.backgroundTasks == right.backgroundTasks && left.backgroundTerminals == right.backgroundTerminals
                && left.sessionJobs == right.sessionJobs && left.schedules == right.schedules
                && a.isAttached == b.isAttached && a.stopping == b.stopping && a.modelNames == b.modelNames
        case .preview: left.preview == right.preview
        case .goal, .servers: true
        }
    }

    func element(_ kind: SessionRailCardKind) -> UIElement? {
        let content = reading.content
        return switch kind {
        case .environment: environment(content.environment)
        case .settings: content.settings.map { settings($0) }
        case .context: content.context.map { context($0) }
        case .usage: content.usage.map { usage($0) }
        case .connectors: content.connectors.map { connectors($0) }
        case .progress: content.progress.map { progress($0) }
        case .outputs: outputs(content.outputs)
        case .changes: content.changes.map { changes($0) }
        case .suggestions: suggestions(content.suggestions)
        case .agents: content.agents.map { agents($0) }
        case .backgroundTasks: background(content)
        case .preview: content.preview.flatMap { preview($0) }
        case .goal, .servers: nil
        }
    }

    static func words(_ words: String, color: ThemeColor = WindowsTheme.text, weight: UInt16 = 400) -> TextBlock {
        ComposerParts.label(words, size: textSize, color: color, weight: weight)
    }

    static func middle(_ words: String, color: ThemeColor = WindowsTheme.text, ending: MiddleLabel.Ending = .automatic,
                       offersWhole: Bool = true) -> Grid {
        MiddleLabel(words, size: textSize, color: color, weight: 400, ending: ending, offersWhole: offersWhole).view
    }

    static func row(_ glyph: String?, _ title: FrameworkElement, trailing: [FrameworkElement] = [],
                    minHeight: Double = 24) -> Grid {
        let line = Grid()
        line.minHeight = minHeight
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star] + trailing.map { _ in SidebarStyle.auto })
        if let glyph {
            line.children.append(icon(glyph))
        }
        title.verticalAlignment = .center
        for (index, element) in ([title] + trailing).enumerated() {
            element.verticalAlignment = .center
            try? Grid.setColumn(element, Int32(index + 1))
            line.children.append(element)
        }
        return line
    }

    static func icon(_ glyph: String) -> FontIcon {
        let icon = ComposerParts.glyph(glyph, size: 12)
        icon.minWidth = 16
        return icon
    }

    static func named(_ marks: [FrameworkElement], _ name: TextBlock, model: TextBlock?,
                      trailing: FrameworkElement? = nil) -> Grid {
        let line = HomeRows.line(leading: marks, title: name, place: model, trailing: trailing, spacing: 8)
        line.minHeight = 24
        return line
    }

    static func row(_ glyph: String?, _ title: String, trailing: [FrameworkElement] = [], offersWhole: Bool = true) -> Grid {
        row(glyph, middle(title, offersWhole: offersWhole), trailing: trailing)
    }

    static func button(_ content: UIElement, name: String, help: String? = nil,
                       action: @escaping @MainActor () -> Void) -> Button {
        let button = ConversationStyle.plainButton(content, name: name, action: action)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.margin = Thickness(left: -4, top: 0, right: -4, bottom: 0)
        button.padding = Thickness(left: 4, top: 0, right: 4, bottom: 0)
        if let help { HoverHint.show(help, on: button) }
        return button
    }

    static func textButton(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = ConversationStyle.plainButton(words(title, color: WindowsTheme.secondaryText), name: title, action: action)
        button.margin = Thickness(left: -2, top: 2, right: 0, bottom: 0)
        return button
    }

    static func iconButton(_ glyph: String, name: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = ComposerParts.iconButton(glyph, name: name, size: 11, foreground: WindowsTheme.secondaryText,
                                              fill: nil, radius: 6, side: 22)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func stack(_ children: [UIElement] = [], spacing: Double = 2) -> StackPanel {
        let stack = StackPanel()
        stack.spacing = spacing
        for child in children { stack.children.append(child) }
        return stack
    }

    static func menu(_ items: [MenuEntry]) -> MenuFlyout {
        let menu = DesignMenus.menu(of: .rail)
        for item in items { menu.items.append(ComposerParts.menuItem(item.title, action: item.action)) }
        return menu
    }

    func limited<Item>(_ items: [Item], to limit: Int, row: (Item) -> UIElement) -> StackPanel {
        let list = Self.stack((showsAll ? items : Array(items.prefix(limit))).map(row))
        if !showsAll, items.count > limit {
            let showAll = showAll
            list.children.append(Self.textButton(L10n.format("Show %lld more", Int64(items.count - limit))) { showAll(true) })
        }
        return list
    }

    private func environment(_ environment: SessionRailContent.Environment) -> UIElement {
        let list = Self.stack()
        list.children.append(Self.row(environment.worktreeName == nil ? Glyph.computer : Glyph.branch,
                                      environment.locationTitle, trailing: environment.worktreeName.map { name in
            let label = Self.middle(name, color: WindowsTheme.secondaryText)
            label.maxWidth = 130 * TextScale.shared.value.ratio(Self.textSize)
            return [label]
        } ?? []))
        let folder = Self.row(Glyph.folder, environment.folderName,
                              offersWhole: environment.folderURL == nil || actions.reveal == nil)
        if let url = environment.folderURL, let reveal = actions.reveal {
            let path = ProjectSidebarPresentation.displayPath(for: url)
            let button = Self.button(folder, name: environment.folderName, help: path) { reveal(url) }
            HoverHint.show(path, on: button, after: L10n.string("Show in File Explorer"))
            button.contextFlyout = Self.menu([MenuEntry(L10n.string("Show in File Explorer")) { reveal(url) },
                                              MenuEntry(L10n.string("Copy path")) { ConversationStyle.copy(path) }])
            list.children.append(button)
        } else {
            list.children.append(folder)
        }
        if !environment.additionalRoots.isEmpty {
            let count = Self.words(String(environment.additionalRoots.count), color: WindowsTheme.secondaryText)
            let row = Self.row(Glyph.moreFolders, L10n.string("Additional folders"), trailing: [count])
            let folders = environment.additionalRoots.map { actions.isOnHost ? $0 : PathRules.current.nativePath($0) }
            HoverHint.show(folders.joined(separator: "\n"), on: count, over: row)
            list.children.append(row)
        }
        if let branch = environment.branch { list.children.append(self.branch(branch, environment.branchURL)) }
        if !environment.instructionSources.isEmpty {
            list.children.append(instructions(environment.instructionSources))
        }
        let harness = Self.row(nil, Self.words(environment.harness.displayName, color: WindowsTheme.secondaryText),
                               minHeight: 15)
        harness.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        if let icon = HarnessIcon.element(for: environment.harness, size: 14) {
            icon.width = 16
            harness.columnDefinitions.getAt(0)?.minWidth = Self.iconWidth
            harness.children.append(icon)
        }
        list.children.append(harness)
        return list
    }

    private func branch(_ name: String, _ url: URL?) -> UIElement {
        let copy: @MainActor () -> Void = { ConversationStyle.copy(name) }
        let openURL = actions.openURL
        var open: (@MainActor () -> Void)?
        if let url { open = { openURL(url) } }
        let openTitle = L10n.string("Open branch on GitHub"), copyTitle = L10n.string("Copy branch name")
        let button = Self.button(Self.row(Glyph.branch, name, offersWhole: false), name: name, help: open == nil ? copyTitle : openTitle,
                                 action: open ?? copy)
        button.contextFlyout = Self.menu((open.map { [MenuEntry(openTitle, $0)] } ?? []) + [MenuEntry(copyTitle, copy)])
        return button
    }

    private func instructions(_ sources: TaskInstructionSources) -> UIElement {
        let list = Self.stack([Self.words(
            L10n.string(sources.origin == .provider ? "Applied instruction files" : "Instruction files present"),
            color: WindowsTheme.secondaryText)])
        list.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        for path in sources.paths.prefix(Self.instructionSourceLimit) {
            let label = Self.middle(actions.isOnHost ? path : ProjectSidebarPresentation.displayPath(for: URL(filePath: path)),
                                    offersWhole: false)
            try? ToolTipService.setToolTip(label, actions.isOnHost ? path : PathRules.current.nativePath(path))
            list.children.append(label)
        }
        if sources.paths.count > Self.instructionSourceLimit {
            list.children.append(Self.words(L10n.format("%lld more", sources.paths.count - Self.instructionSourceLimit),
                                            color: WindowsTheme.secondaryText))
        }
        return list
    }

    private func settings(_ settings: SessionRailContent.Settings) -> UIElement {
        let list = Self.stack(spacing: 4)
        let options = reading.options
        func add(_ title: String, _ control: FrameworkElement?) {
            guard let control else { return }
            control.horizontalAlignment = .right
            let name = Self.words(title, color: WindowsTheme.secondaryText)
            Self.fit(control, in: Self.narrowest - HomeRows.width(name) - 8)
            let line = Grid()
            line.minHeight = 28
            line.columnSpacing = 8
            SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
            line.children.append(name)
            control.verticalAlignment = .center
            try? Grid.setColumn(control, 1)
            line.children.append(control)
            list.children.append(line)
        }
        if settings.model != nil { add(L10n.string("Model"), actions.chips.trailing(options).first as? FrameworkElement) }
        if case let .selector(selector, _, _)? = settings.mode { add(selector.name, actions.chips.modeControl(options)) }
        if settings.permission != nil { add(L10n.string("Permissions"), actions.chips.permissionControl(options)) }
        if let account = settings.accountName {
            if let choose = actions.chooseAccount {
                let control = ComposerParts.control(title: account, chevron: true, name: L10n.string("Account"))
                control.click.addHandler { _, _ in choose() }
                try? ToolTipService.setToolTip(control, account)
                add(L10n.string("Account"), control)
            } else {
                add(L10n.string("Account"), Self.middle(account, color: WindowsTheme.secondaryText))
            }
        }
        return list
    }

    private static func fit(_ control: FrameworkElement, in room: Double) {
        guard let button = control as? Button, let row = button.content as? StackPanel else { return }
        var labels: [TextBlock] = []
        var others = button.padding.left + button.padding.right + row.spacing * Double(max(0, Int(row.children.size) - 1))
        for child in row.children {
            if let label = child as? TextBlock {
                label.maxWidth = .infinity
                labels.append(label)
            } else if let child {
                others += HomeRows.width(child)
            }
        }
        guard let title = labels.first else { return }
        let detail = labels.count > 1 && !labels[1].text.isEmpty ? labels[1] : nil
        let limits = RailValueLimits(title: HomeRows.width(title), detail: detail.map(HomeRows.width), in: room - others)
        title.maxWidth = limits.title
        detail?.maxWidth = limits.detail ?? 0
        detail?.visibility = limits.detail == nil ? .collapsed : .visible
    }

    private func context(_ summary: ComposerContextSummary) -> UIElement {
        let content = reading.content
        let slot = content.contextLimit
        let choose = actions.chooseOption
        return ContextUsageDetails(summary: summary, usage: content.contextUsage, breakdowns: content.usageBreakdowns,
                                   compact: actions.compact, limit: slot, chooseLimit: { value in
            if let slot { choose(slot.selector.id, value, .providerOption) }
        }).element()
    }

    private func usage(_ account: SessionRailAccount) -> UIElement {
        let list = Self.stack([Self.middle(account.name, color: WindowsTheme.secondaryText)], spacing: 8)
        for window in account.windows {
            let share = Self.words(window.remainingText,
                                   color: window.isLow ? ComposerParts.orange : WindowsTheme.text)
            ConversationStyle.steadyDigits(share)
            let part = Self.stack([
                ContextUsageDetails.ends(Self.words(window.name, color: WindowsTheme.secondaryText), share),
                RailMeter.element(window.remainingFraction ?? 0,
                                  tint: window.isLow ? ComposerParts.orange : WindowsTheme.secondaryText)
            ], spacing: 4)
            if let resetsAt = window.resetsAt {
                part.children.append(Self.words(L10n.format("Resets %@", ProviderNoticeText.resetTime(resetsAt)),
                                                color: WindowsTheme.tertiaryText))
            }
            list.children.append(part)
        }
        if let checkedAt = account.checkedAt {
            let label = Self.words("", color: WindowsTheme.tertiaryText)
            let update = { label.text = L10n.format("Checked %@", RelativeTime.ago(checkedAt, relativeTo: Date(), named: true)) }
            update()
            ticks.add(eachSecond: false, update)
            list.children.append(label)
            followResets(of: account)
        }
        return list
    }

    func followResets(of account: SessionRailAccount) {
        guard let checkedAt = account.checkedAt, let checkUsage = actions.checkUsage else { return }
        var askedAt = Date.distantPast
        ticks.add(eachSecond: false) {
            guard Date().timeIntervalSince(askedAt) >= TokenUsagePace.span,
                  account.windows.contains(where: { $0.hasReset(since: checkedAt) }) else { return }
            askedAt = Date()
            checkUsage()
        }
    }

    func connectors(_ connectors: ComposerConnectorList) -> UIElement {
        let list = limited(connectors.rows, to: 3) { connector($0) }
        for note in connectors.footnotes(switches: true) { list.children.append(ContextUsageDetails.note(note)) }
        if let manage = actions.manageConnectors {
            let ends = WrappingRow(spacing: 16, [Self.textButton(L10n.string("Add connectors")) { manage(true) },
                                                 Self.textButton(L10n.string("Manage connectors")) { manage(false) }])
            ends.view.spacing = 4
            list.children.append(ends.view)
        }
        return list
    }

    private func connector(_ row: ComposerConnectorList.Row) -> UIElement {
        let words = Self.stack([Self.words(row.name), Self.words(
            row.statusText, color: row.state == .failed ? SidebarStyle.red
                : row.needsAttention ? ComposerParts.orange : WindowsTheme.secondaryText)], spacing: 1)
        if let failure = row.failure { HoverHint.show(failure, on: words) }
        let named = ConnectorIcon.leading(ConnectorIcon.element(row.name, presetID: row.presetID, sources: row.icons, size: 20),
                                          words, spacing: 8)
        var trailing: [FrameworkElement] = []
        if row.canReconnect, let id = row.connectorID, let signIn = actions.signInConnector {
            let button = ConversationStyle.grayButton(row.reconnectTitle) { signIn(id) }
            KeptKeyboard.name(button, "sign in \(id)")
            Self.shrink(button)
            trailing.append(button)
        } else if row.isSwitchable, let id = row.connectorID {
            let toggle = SettingsGroup.toggle(named: row.name)
            toggle.isOn = row.isOn
            let wasOn = row.isOn, set = actions.setConnector
            toggle.toggled.addHandler { sender, _ in
                guard let toggle = sender as? ToggleSwitch, toggle.isOn != wasOn else { return }
                set(id, toggle.isOn)
            }
            trailing.append(toggle)
        }
        let line = ContextUsageDetails.ends(named, trailing.first)
        line.minHeight = 34
        return line
    }

    static func shrink(_ button: Button) {
        button.fontSize = textSize
        button.minWidth = 0
        button.minHeight = 0
        button.padding = Thickness(left: 8, top: 2, right: 8, bottom: 3)
    }

    private func progress(_ progress: SessionRailContent.Progress) -> UIElement {
        let list = Self.stack(spacing: 4)
        if let explanation = progress.plan.explanation, !explanation.isEmpty {
            let words = ConversationStyle.prose(explanation, size: Self.textSize, tone: .secondary)
            words.maxLines = 3
            words.textTrimming = .characterEllipsis
            list.children.append(words)
        }
        let current = progress.currentStepID
        for step in progress.plan.steps {
            let isCurrent = step.id == current
            let glyph = switch step.status {
            case .completed: ConversationStyle.Glyph.check
            case .inProgress: ConversationStyle.Glyph.circleFill
            case .pending, .unknown: ConversationStyle.Glyph.circle
            }
            let isDone = step.status == .completed
            let mark = ConversationStyle.icon(glyph, size: 10, brush: (isCurrent ? WindowsTheme.accent
                : isDone ? SidebarStyle.green : WindowsTheme.secondaryText).brush)
            mark.minWidth = 13
            mark.verticalAlignment = .top
            mark.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0)
            let words = ConversationStyle.prose(step.text, size: Self.textSize, tone: isDone ? .secondary : .primary,
                                                semibold: isCurrent)
            if isDone { words.textDecorations = .strikethrough }
            let line = Grid()
            line.columnSpacing = 8
            SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
            line.children.append(mark)
            try? Grid.setColumn(words, 1)
            line.children.append(words)
            let state = isCurrent ? "In progress" : isDone ? "Completed" : "Pending"
            try? AutomationProperties.setName(line, "\(step.text), \(L10n.string(state))")
            list.children.append(line)
        }
        return list
    }

    private func outputs(_ outputs: [SessionRailContent.Output]) -> UIElement {
        limited(outputs, to: 5) { output in
            let date = output.writtenAt.map { _ in Self.words("", color: WindowsTheme.tertiaryText) }
            let openFile = actions.openFile, path = self.path(of: output)
            let button = Self.button(Self.row(Self.glyph(output.url), output.name, trailing: date.map { [$0] } ?? [],
                                              offersWhole: false),
                                     name: output.name, help: path) { openFile(output.url) }
            if let date, let writtenAt = output.writtenAt {
                let update = {
                    date.text = RelativeTime.ago(writtenAt, relativeTo: Date(), named: true)
                    try? AutomationProperties.setItemStatus(button, date.text)
                }
                update()
                ticks.add(eachSecond: false, update)
            }
            button.contextFlyout = menu(of: output)
            return button
        }
    }

    func path(of output: SessionRailContent.Output) -> String {
        actions.isOnHost ? RemoteFileReference.location(output.url)?.relativePath ?? "" : output.url.nativePath
    }

    func menu(of output: SessionRailContent.Output) -> MenuFlyout {
        let openInItsApp = actions.openInItsApp, path = path(of: output)
        var items = [MenuEntry(L10n.string("Open in its app")) { openInItsApp(output.url) }]
        if let reveal = actions.reveal { items.append(MenuEntry(L10n.string("Show in File Explorer")) { reveal(output.url) }) }
        items.append(MenuEntry(L10n.string("Copy path")) { ConversationStyle.copy(path) })
        return Self.menu(items)
    }

    static func glyph(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "heic": "\u{E8B9}"
        case "mp4", "mov", "webm": "\u{E714}"
        case "mp3", "wav", "m4a": "\u{E8D6}"
        case "pdf": "\u{EA90}"
        case "csv", "tsv", "xls", "xlsx", "numbers": "\u{E80A}"
        case "zip": "\u{F012}"
        case "html", "htm": "\u{E774}"
        case let kind where codeKinds.contains(kind): "\u{E943}"
        default: "\u{E8A5}"
        }
    }

    private static let codeKinds: Set<String> = [
        "bash", "bat", "c", "cc", "cmd", "cpp", "cs", "css", "cxx", "go", "h", "hpp", "java", "js", "jsx", "kt", "lua", "m",
        "mjs", "mm", "php", "pl", "ps1", "py", "rb", "rs", "scss", "sh", "sql", "swift", "ts", "tsx", "vue", "zsh"
    ]

    private func changes(_ changes: SessionRailContent.Changes) -> UIElement {
        let list = Self.stack(spacing: 8)
        if let summary = changes.summary, !summary.isEmpty {
            let count = summary.fileCount == 1 ? L10n.string("1 file") : L10n.format("%lld files", Int64(summary.fileCount))
            let open = actions.openChanges
            let caret = ConversationStyle.caret(isOpen: false)
            let line = Self.row(Glyph.changes, count, trailing: [
                SidePanelParts.counts(added: summary.additions, removed: summary.deletions)
            ] + (open == nil ? [] : [caret]))
            if let open {
                let button = Self.button(line, name: L10n.string("Review changes"), help: L10n.string("Review changes"), action: open)
                try? AutomationProperties.setItemStatus(button, count)
                list.children.append(button)
            } else {
                list.children.append(line)
            }
        }
        if let current = current(changes) { list.children.append(current) }
        for other in changes.otherPullRequests {
            guard let element = self.other(other) else { continue }
            list.children.append(ContextUsageDetails.divider())
            list.children.append(element)
        }
        return list
    }

    func current(_ changes: SessionRailContent.Changes) -> UIElement? {
        guard let pullRequest = changes.pullRequest, let pullRequestActions = actions.pullRequest,
              let pullRequestParts else { return nil }
        return RailPullRequest(
            pullRequest: pullRequest, state: changes.pullRequestState, record: changes.autoFix,
            asksAboutAutoFix: changes.asksAboutAutoFix, actions: pullRequestActions, openURL: actions.openURL,
            parts: pullRequestParts.parts(of: pullRequest.url), ticks: ticks).element()
    }

    func other(_ other: SessionRailContent.OtherPullRequest) -> UIElement? {
        guard let parts = pullRequestParts?.parts(of: other.pullRequest.url) else { return nil }
        if let settled = other.settled {
            return RailPullRequest.settled(settled, title: other.state?.detail?.title ?? other.pullRequest.title,
                                           parts: parts, openURL: actions.openURL)
        }
        guard let act = actions.otherPullRequest?(other.pullRequest) else { return nil }
        return RailPullRequest(pullRequest: other.pullRequest, state: other.state, record: other.autoFix,
                               asksAboutAutoFix: false, actions: act, openURL: actions.openURL,
                               parts: parts, ticks: ticks).element()
    }
}
