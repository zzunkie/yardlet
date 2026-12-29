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
    private var drawnPickers: [Picker]?
    private var pickerControls: [WinUI.Control] = []
    private let scroller = ScrollViewer()
    private let list = StackPanel()
    private let errors = StackPanel()
    private let bar = Border()
    private let status = ImportListParts.detail("")
    private let arrival: ListArrival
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
    private static let barWidth: Double = 160
    private static let withAccounts: [HarnessKind] = [.claudeCode, .codex]

    private struct Picker: Equatable {
        var harness: HarnessKind
        var ids: [String]
        var titles: [String]
    }

    private enum Row {
        case heading(String)
        case conversation(ImportableConversation)
    }

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        arrival = ListArrival(of: list, in: stack)
        make()
    }

    private func make() {
        stack.spacing = 12
        stack.children.append(ImportListParts.introduction(L10n.string(
            "Conversations from the Claude and Codex apps, Claude Code and Codex run elsewhere, and Antigravity CLI. Their history stays where it is.")))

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

        ImportListParts.place(list, in: scroller, named: L10n.string("Import Conversations from Other Apps"))
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.drawMoreIfNeeded() }
        stack.children.append(scroller)
        errors.spacing = 4
        stack.children.append(errors)
        bar.width = Self.barWidth
        bar.height = 4
        bar.cornerRadius = ConversationStyle.corners(2)
        bar.background = WindowsTheme.selectedFill.brush
        stack.children.append(ConnectorSetupParts.line(spacing: 10, [bar, status]))
    }

    func present(over owner: FrameworkElement) {
        guard dialog == nil, let root = owner.xamlRoot else { return }
        let dialog = ContentDialog()
        dialog.title = L10n.string("Import Conversations from Other Apps")
        dialog.primaryButtonText = L10n.string("Import")
        dialog.closeButtonText = L10n.string("Done")
        dialog.defaultButton = .primary
        dialog.place(over: root)
        stack.width = ContentDialog.width(660, over: root)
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
        arrival.start(in: dialog)
        for harness in Self.withAccounts {
            accounts[harness] = model.connections.defaultImportChoice(for: harness)?.id
        }
        selection = []
        failures = [:]
        listing = OtherAppConversations()
        drawnPickers = nil
        load()
        Task {
            _ = try? await dialog.showAsync()?.get()
            if self.dialog === dialog {
                dialog.content = nil
                self.dialog = nil
            }
        }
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
            self.arrival.finish()
        }
    }

    private func showPickers() {
        let names = [L10n.string("Claude account"), L10n.string("Codex account")]
        let shown = zip(Self.withAccounts, names).map { ($0, $1, model.connections.importChoices(for: $0)) }
            .filter { $0.2.count > 1 }
        let next = shown.map { Picker(harness: $0.0, ids: $0.2.map(\.id), titles: $0.2.map(\.title)) }
        if next != drawnPickers {
            drawnPickers = next
            pickers.children.clear()
            pickerControls = []
        }
        guard pickerControls.isEmpty else { return pickerControls.forEach { $0.isEnabled = progress == nil } }
        for (harness, name, choices) in shown {
            let control = SettingsGroup.picker(named: name, options: choices.map { ($0.id, $0.title) },
                                               selected: accounts[harness] ?? "", limit: shown.count > 1 ? 130 : 220) {
                [weak self] id in self?.choose(account: id, for: harness)
            }
            control.isEnabled = progress == nil
            pickerControls.append(control)
            pickers.children.append(ConnectorSetupParts.line([
                ComposerParts.label(name, color: WindowsTheme.text, weight: 400), control
            ]))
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
            list.children.append(isLoading ? ImportListParts.loading() : ImportListParts.empty(
                L10n.string("No conversations are open in the Claude or Codex app or Antigravity CLI.")))
        }
        drawMore()
        errors.children.clear()
        for error in [listing.codexError, listing.antigravityError].compactMap({ $0 }) {
            errors.children.append(ImportListParts.warning(error))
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
                list.children.append(ImportListParts.heading(name))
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
        let box = CheckBox()
        box.isChecked = existing != nil || selection.contains(id)
        box.isEnabled = existing == nil && progress == nil
        let summary: [String?] = [conversation.title, conversation.harness.displayName, place,
                                  existing != nil ? L10n.string("Already in Yardlet")
                                      : conversation.isOpenElsewhere ? L10n.string("Open in another app") : nil, failures[id]]
        try? AutomationProperties.setName(box, summary.compactMap { $0 }.joined(separator: ", "))
        box.click.addHandler { [weak self] sender, _ in self?.choose(id, (sender as? CheckBox)?.isChecked == true) }
        if existing == nil { boxes[id] = box }
        var trailing: FrameworkElement?
        if let existing {
            let open = ComposerParts.control(title: L10n.string("Open in Yardlet")) {
                $0.title.fontSize = 12
                $0.title.fontWeight = UWP.FontWeight(weight: 400)
            }
            open.click.addHandler { [weak self] _, _ in self?.open(existing.id) }
            open.isEnabled = progress == nil
            trailing = open
        } else if conversation.isOpenElsewhere {
            trailing = ImportListParts.detail(L10n.string("Open in another app"))
        }
        return ImportListParts.row(title: conversation.title, detail: place,
                                   notes: failures[id].map { [ImportListParts.warning($0)] } ?? [],
                                   harness: conversation.harness, box: box, trailing: trailing)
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
        status.foreground = (progress == nil && !failures.isEmpty ? ComposerParts.orange : WindowsTheme.secondaryText).brush
        ConnectorSetupParts.show(bar, when: progress != nil)
        if let progress {
            let done = Border()
            done.width = Self.barWidth * Double(progress.done) / Double(max(progress.total, 1))
            done.horizontalAlignment = .left
            done.cornerRadius = ConversationStyle.corners(2)
            done.background = WindowsTheme.accent.brush
            bar.child = done
            WholeWords.show(L10n.format("Importing %lld of %lld", Int64(progress.done), Int64(progress.total)), in: status)
        } else if !failures.isEmpty {
            WholeWords.show(L10n.format("%lld could not be imported", Int64(failures.count)), in: status)
        } else {
            WholeWords.show(L10n.format("%lld selected", Int64(selection.count)), in: status)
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
}
