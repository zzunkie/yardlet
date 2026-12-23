import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class OtherAppImportPane {
    var onOpenTask: (() -> Void)?

    private let model: AppModel
    private let log: QAEventLog
    private let stack = StackPanel()
    private let all = CheckBox()
    private let pickers = StackPanel()
    private let scroller = ScrollViewer()
    private let list = StackPanel()
    private let errors = StackPanel()
    private let status = OtherAppImportPane.detail("")
    private var dialog: ContentDialog?
    private var listing = OtherAppConversations()
    private var rows: [Row] = []
    private var drawn = 0
    private var boxes: [String: CheckBox] = [:]
    private var selection: Set<String> = []
    private var importable: [String] = []
    private var failures: [String: String] = [:]
    private var progress: (done: Int, total: Int)?
    private var isLoading = false
    private var generation = 0
    private var accounts: [HarnessKind: String] = [:]
    private static let step = 80
    private static let withAccounts: [HarnessKind] = [.claudeCode, .codex]

    private enum Row {
        case heading(String)
        case conversation(ImportableConversation)
    }

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        make()
    }

    private func make() {
        stack.spacing = 12
        stack.width = 660
        let words = Self.text(L10n.string("Conversations from the Claude and Codex apps, Claude Code and Codex run elsewhere, and Antigravity CLI. Their history stays where it is."))
        words.foreground = WindowsTheme.secondaryText.brush
        stack.children.append(words)

        let top = Grid()
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto])
        all.content = L10n.string("Select All")
        all.minWidth = 0
        all.click.addHandler { [weak self] sender, _ in self?.chooseAll((sender as? CheckBox)?.isChecked == true) }
        top.children.append(all)
        pickers.orientation = .horizontal
        pickers.spacing = 12
        try? Grid.setColumn(pickers, 1)
        top.children.append(pickers)
        stack.children.append(top)

        list.spacing = 2
        list.margin = Thickness(left: 4, top: 4, right: 14, bottom: 4)
        scroller.height = 360
        scroller.content = list
        scroller.background = WindowsTheme.subtleFill.brush
        scroller.cornerRadius = ConversationStyle.corners(8)
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.drawMoreIfNeeded() }
        try? AutomationProperties.setName(scroller, L10n.string("Import Conversations from Other Apps"))
        stack.children.append(scroller)
        errors.spacing = 4
        stack.children.append(errors)
        stack.children.append(status)
    }

    func present(over owner: FrameworkElement) {
        guard dialog == nil, let root = owner.xamlRoot else { return }
        let dialog = ContentDialog()
        dialog.title = L10n.string("Import Conversations from Other Apps")
        dialog.primaryButtonText = L10n.string("Import")
        dialog.closeButtonText = L10n.string("Done")
        dialog.defaultButton = .primary
        dialog.xamlRoot = root
        dialog.requestedTheme = owner.actualTheme
        scroller.height = min(360, max(160, Double(root.size.height) - 330))
        _ = dialog.resources?.insert("ContentDialogMaxWidth", 760.0)
        dialog.content = stack
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            self?.importSelection()
        }
        dialog.closing.addHandler { [weak self] _, args in
            if self?.progress != nil { args?.cancel = true }
        }
        dialog.closed.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.dialog?.content = nil
            self.dialog = nil
            self.generation += 1
            self.log.write("app import closed")
        }
        self.dialog = dialog
        for harness in Self.withAccounts {
            accounts[harness] = model.connections.defaultImportChoice(for: harness)?.id
        }
        selection = []
        failures = [:]
        listing = OtherAppConversations()
        load()
        Task { _ = try? await dialog.showAsync()?.get() }
        Task { [weak self] in
            await self?.model.connections.findUnsavedAccountHomes()
            self?.showPickers()
        }
        log.write("app import opened")
    }

    private func connection(for harness: HarnessKind) -> ProviderConnection? {
        guard Self.withAccounts.contains(harness) else { return nil }
        let choices = model.connections.importChoices(for: harness)
        return (choices.first { $0.id == accounts[harness] } ?? choices.first)?.connection
    }

    private func existingTask(for conversation: ImportableConversation) -> SessionRecord? {
        model.existingTask(for: conversation, connection: connection(for: conversation.harness))
    }

    private func findImportable() {
        let known = Set(model.store.sessions.compactMap { $0.providerSessionID?.lowercased() })
        importable = listing.all.filter {
            !known.contains($0.providerSessionID.lowercased()) || existingTask(for: $0) == nil
        }.map(\.id)
    }

    private func load() {
        generation += 1
        let current = generation
        isLoading = true
        showPickers()
        showList()
        let claude = connection(for: .claudeCode), codex = connection(for: .codex)
        Task { [weak self] in
            guard let found = await self?.model.otherAppConversations(claudeConnection: claude, codexConnection: codex),
                  let self, self.generation == current else { return }
            self.isLoading = false
            self.listing = found
            self.selection.formIntersection(found.all.map(\.id))
            self.log.write("app import: \(found.claude.count) Claude, \(found.codex.count) Codex, "
                + "\(found.antigravity.count) Antigravity")
            self.showList()
        }
    }

    private func showPickers() {
        pickers.children.clear()
        let names = [L10n.string("Claude account"), L10n.string("Codex account")]
        for (harness, name) in zip(Self.withAccounts, names) {
            let choices = model.connections.importChoices(for: harness)
            guard choices.count > 1 else { continue }
            let control = SettingsGroup.choice(named: name, options: choices.map { ($0.id, $0.title) },
                                               selected: accounts[harness] ?? "") {
                [weak self] id in self?.choose(account: id, for: harness)
            }
            control.isEnabled = progress == nil
            pickers.children.append(control)
        }
    }

    private func choose(account id: String, for harness: HarnessKind) {
        accounts[harness] = id
        load()
    }

    private func showList() {
        findImportable()
        rows = OtherAppImportGroup.groups(listing.all, destinations: model.importDestinations(for: listing.all)).flatMap { group in
            [Row.heading(group.destination.name)] + group.conversations.map(Row.conversation)
        }
        list.children.clear()
        boxes = [:]
        drawn = 0
        if rows.isEmpty {
            let words = Self.detail(isLoading ? L10n.string("Loading…")
                : L10n.string("No conversations are open in the Claude or Codex app or Antigravity CLI."))
            words.margin = Thickness(left: 12, top: 24, right: 12, bottom: 24)
            words.horizontalAlignment = .center
            list.children.append(words)
        }
        drawMore()
        errors.children.clear()
        for error in [listing.codexError, listing.antigravityError].compactMap({ $0 }) {
            let line = Self.detail(error)
            line.foreground = ComposerParts.orange.brush
            errors.children.append(line)
        }
        errors.visibility = errors.children.size == 0 ? .collapsed : .visible
        showState()
    }

    private func drawMoreIfNeeded() {
        guard drawn < rows.count, scroller.verticalOffset > scroller.scrollableHeight - 600 else { return }
        drawMore()
    }

    private func drawMore() {
        let now = Date()
        for row in rows[drawn..<min(rows.count, drawn + Self.step)] {
            switch row {
            case let .heading(name):
                let words = Self.detail(name)
                words.fontWeight = UWP.FontWeight(weight: 600)
                words.margin = Thickness(left: 8, top: 10, right: 8, bottom: 2)
                try? AutomationProperties.setHeadingLevel(words, .level2)
                list.children.append(words)
            case let .conversation(conversation):
                list.children.append(line(conversation, now: now))
            }
        }
        drawn = min(rows.count, drawn + Self.step)
    }

    private func line(_ conversation: ImportableConversation, now: Date) -> UIElement {
        let id = conversation.id, existing = existingTask(for: conversation)
        let updated = conversation.updatedAt == .distantPast ? nil
            : now.timeIntervalSince(conversation.updatedAt) < 60 ? RelativeTime.now()
            : RelativeTime.ago(conversation.updatedAt, relativeTo: now)
        let place = [ProjectSidebarPresentation.abbreviatedPath(for: conversation.workspaceURL), updated]
            .compactMap { $0 }.joined(separator: " · ")
        let words = StackPanel()
        words.spacing = 2
        words.children.append(ComposerParts.label(conversation.title, size: 13, color: WindowsTheme.text, weight: 500))
        words.children.append(ComposerParts.label(place, size: 11, color: WindowsTheme.secondaryText))
        if let failure = failures[id] {
            let line = Self.detail(failure)
            line.foreground = ComposerParts.orange.brush
            words.children.append(line)
        }
        let box = CheckBox()
        box.minWidth = 0
        box.isChecked = existing != nil || selection.contains(id)
        box.isEnabled = existing == nil && progress == nil
        let summary: [String?] = [conversation.title, conversation.harness.displayName, place,
                                  existing != nil ? L10n.string("Already in Yardlet")
                                      : conversation.isOpenElsewhere ? L10n.string("Open in another app") : nil, failures[id]]
        try? AutomationProperties.setName(box, summary.compactMap { $0 }.joined(separator: ", "))
        box.click.addHandler { [weak self] sender, _ in self?.choose(id, (sender as? CheckBox)?.isChecked == true) }
        if existing == nil { boxes[id] = box }
        let row = Grid()
        row.columnSpacing = 10
        row.padding = Thickness(left: 8, top: 5, right: 8, bottom: 5)
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        var parts: [FrameworkElement?] = [box, HarnessIcon.element(for: conversation.harness, size: 16), words, nil]
        if let existing {
            let open = ComposerParts.control(title: L10n.string("Open in Yardlet"), name: L10n.string("Open in Yardlet"))
            open.click.addHandler { [weak self] _, _ in self?.open(existing.id) }
            open.isEnabled = progress == nil
            parts[3] = open
        } else if conversation.isOpenElsewhere {
            parts[3] = Self.detail(L10n.string("Open in another app"))
        }
        for (column, part) in parts.enumerated() {
            guard let part else { continue }
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            row.children.append(part)
        }
        try? ToolTipService.setToolTip(words, conversation.title)
        return row
    }

    private func open(_ id: UUID) {
        model.revealTask(id)
        try? dialog?.hide()
        onOpenTask?()
    }

    private func choose(_ id: String, _ isChosen: Bool) {
        if isChosen { selection.insert(id) } else { selection.remove(id) }
        showState()
    }

    private func chooseAll(_ isChosen: Bool) {
        selection = isChosen ? Set(importable) : []
        for (id, box) in boxes { box.isChecked = selection.contains(id) }
        showState()
    }

    private func showState() {
        all.isEnabled = !importable.isEmpty && progress == nil
        all.isChecked = !importable.isEmpty && importable.allSatisfy(selection.contains)
        dialog?.isPrimaryButtonEnabled = !selection.isEmpty && progress == nil && !isLoading
        if let progress {
            status.text = L10n.format("Importing %lld of %lld", Int64(progress.done), Int64(progress.total))
        } else if !failures.isEmpty {
            status.text = L10n.format("%lld could not be imported", Int64(failures.count))
        } else {
            status.text = L10n.format("%lld selected", Int64(selection.count))
        }
    }

    private func importSelection() {
        guard progress == nil, !isLoading else { return }
        let chosen = rows.compactMap { row -> ImportableConversation? in
            guard case let .conversation(conversation) = row, selection.contains(conversation.id) else { return nil }
            return existingTask(for: conversation) == nil ? conversation : nil
        }
        guard !chosen.isEmpty else { return }
        failures = [:]
        progress = (0, chosen.count)
        showPickers()
        showList()
        Task {
            let found = await model.importConversations(chosen, claudeConnection: connection(for: .claudeCode),
                                                        codexConnection: connection(for: .codex)) { _ in
                progress = progress.map { ($0.done + 1, $0.total) }
                showState()
            }
            progress = nil
            failures = found
            selection = Set(found.keys)
            log.write("app import: \(chosen.count - found.count) in, \(found.count) failed")
            if found.isEmpty { try? dialog?.hide() }
            showPickers()
            showList()
        }
    }

    private static func text(_ words: String) -> TextBlock {
        let block = TextBlock()
        block.text = words
        block.textWrapping = .wrap
        return block
    }

    private static func detail(_ words: String) -> TextBlock {
        let block = text(words)
        block.fontSize = 12
        block.foreground = WindowsTheme.secondaryText.brush
        return block
    }
}
