import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ImportConversationPane {
    var onImported: (() -> Void)?

    private let model: AppModel
    private let log: QAEventLog
    private let windowHandle: () -> UInt64
    private let stack = StackPanel()
    private let segments = Border()
    private let pickers = StackPanel()
    private let searchRow = Grid()
    private let searchField = TextBox()
    private let searchButton = ConversationStyle.compactButton(L10n.string("Search"))
    private let list = StackPanel()
    private let scroller = ScrollViewer()
    private let loadMoreButton = ConversationStyle.compactButton(L10n.string("Load more history"))
    private let status = ImportListParts.warning("")
    private let openNote = ImportListParts.detail(L10n.string(
        "A conversation still open in another app can be read here, and continues here once you close it there."))
    private let arrival: ListArrival
    private var pickerButtons: [String: (button: Button, shown: Int)] = [:]
    private var pickersShown = 0
    private var dialog: ContentDialog?

    private var harnesses: [HarnessKind] = []
    private var harness = HarnessKind.claudeCode
    private var folders: [Folder] = []
    private var folderKey: String?
    private var chosenFolder: URL?
    private var accounts: [AccountChoice] = []
    private var accountID = ""
    private var proposedAccountID = ""
    private var page = ImportableConversationPage(conversations: [])
    private var isLoading = false
    private var isLoadingMore = false
    private var importingID: String?
    private var listGeneration = 0
    private var lookedForRuntimes = false
    private var search = ""
    private var place = NewPlace()
    private var rows: [String: Row] = [:]
    private var drawn: [UIElement] = []
    private var steps = ListRowSteps()
    private var growing: Task<Void, Never>?
    private static let rowsAtOnce = 25

    private struct Row {
        let button: Button
        let content: Grid
    }

    private struct Folder {
        let name: String
        let url: URL
        var key: String { ProjectSidebarPresentation.folderKey(for: url) }
    }

    init(model: AppModel, log: QAEventLog, windowHandle: @escaping () -> UInt64) {
        self.model = model
        self.log = log
        self.windowHandle = windowHandle
        arrival = ListArrival(of: list, in: stack)
        make()
    }

    private var account: AccountChoice? { accounts.first { $0.id == accountID } ?? accounts.first }

    private var folder: Folder? { folders.first { $0.key == folderKey } }

    private func make() {
        stack.spacing = 14
        stack.children.append(ImportListParts.introduction(L10n.string(
            "Continue a conversation started in another app or CLI. Its history stays where it is.")))
        segments.background = WindowsTheme.subtleFill.brush
        segments.cornerRadius = ComposerParts.corners(8)
        segments.padding = Thickness(left: 2, top: 2, right: 2, bottom: 2)
        stack.children.append(segments)

        pickers.orientation = .horizontal
        pickers.spacing = 24
        stack.children.append(pickers)
        makeSearch()

        ImportListParts.place(list, in: scroller, named: L10n.string("Import conversation"), height: 300, search: searchField)
        stack.children.append(scroller)
        loadMoreButton.horizontalAlignment = .center
        loadMoreButton.margin = Thickness(left: 0, top: 10, right: 0, bottom: 10)
        loadMoreButton.click.addHandler { [weak self] _, _ in self?.loadMore() }
        scroller.viewChanged.addHandler { [weak self] _, _ in self?.showMoreAtEnd() }
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.showMoreAtEnd() }
        showProblem(nil)
        stack.children.append(status)
        stack.children.append(openNote)
    }

    private var searches: Bool { CodexHistorySearchProjection.searches(harness) }

    private var typedSearch: String { searchField.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func makeSearch() {
        searchRow.columnSpacing = 8
        SidebarStyle.columns(searchRow, [SidebarStyle.star, SidebarStyle.auto])
        let field = SearchRow.style(searchField, words: L10n.string("Search Codex history"))
        try? AutomationProperties.setHelpText(searchField, L10n.string("Searches Codex history when submitted."))
        searchField.textChanged.addHandler { [weak self] _, _ in self?.showSearchable() }
        searchField.keyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            switch args.key {
            case .enter:
                args.handled = true
                self.submitSearch()
            case .escape where !self.searchField.text.isEmpty || !self.search.isEmpty:
                args.handled = true
                self.searchField.text = ""
                self.submitSearch()
            default: break
            }
        }
        searchButton.click.addHandler { [weak self] _, _ in self?.submitSearch() }
        try? Grid.setColumn(searchButton, 1)
        searchRow.children.append(field)
        searchRow.children.append(searchButton)
        stack.children.append(searchRow)
        showSearchable()
    }

    private func showSearchable() {
        searchRow.visibility = searches ? .visible : .collapsed
        searchButton.isEnabled = typedSearch != search
    }

    private func clearSearch() {
        search = ""
        searchField.text = ""
        showSearchable()
    }

    private func submitSearch() {
        guard typedSearch != search else { return }
        search = typedSearch
        log.write("import search: \(search.isEmpty ? "all" : "\(search.count) characters")")
        showSearchable()
        load()
    }

    func present(over root: XamlRoot?) {
        guard dialog == nil, let root else { return }
        let dialog = ContentDialog()
        dialog.title = L10n.string("Import conversation")
        dialog.closeButtonText = L10n.string("Done")
        dialog.place(over: root)
        stack.width = ContentDialog.width(612, over: root)
        scroller.height = min(300, max(140, Double(root.size.height) - 420))
        _ = dialog.resources?.insert("ContentDialogMaxWidth", 700.0)
        dialog.content = stack
        dialog.closing.addHandler { [weak self] _, args in
            if self?.importingID != nil { args?.cancel = true }
        }
        dialog.closed.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.dialog?.content = nil
            self.dialog = nil
            self.growing?.cancel()
            self.growing = nil
            self.log.write("import closed")
        }
        self.dialog = dialog
        arrival.start(in: dialog)
        show()
        Task {
            _ = try? await dialog.showAsync()?.get()
            if self.dialog === dialog {
                dialog.content = nil
                self.dialog = nil
            }
        }
        log.write("import opened")
    }

    func show() {
        harnesses = [.claudeCode, .codex, .antigravityCLI] + HarnessCatalog.builtIns.map(\.id).filter {
            ACPSessionHistory.reads($0) && model.runtimeSelections.knownURL(for: $0) != nil
        }
        if !harnesses.contains(harness) { harness = .claudeCode }
        showHarnesses()
        log.write("import harnesses: \(harnesses.map(\.displayName).joined(separator: ", "))")
        showFolders(choosing: folderKey ?? model.composerDrafts.home.workspaceURL.map(ProjectSidebarPresentation.folderKey(for:)))
        selectAccount()
        showPickers()
        load()
        checkAccounts()
        guard model.runtimeSelections.connectedDescriptors.isEmpty, !lookedForRuntimes else { return }
        lookedForRuntimes = true
        Task {
            await model.runtimeSelections.findNewest()
            if dialog != nil, importingID == nil, !model.runtimeSelections.connectedDescriptors.isEmpty { show() }
        }
    }

    private func showHarnesses() {
        let isLong = harnesses.count > 3
        let choices = harnesses.map { kind -> Button in
            let chosen = kind == harness
            let button = Button()
            ComposerParts.styleFlat(button, rest: chosen ? WindowsTheme.elevated.brush : nil,
                                    pointerOver: chosen ? WindowsTheme.elevated.brush : nil, radius: 6)
            button.padding = Thickness(left: 14, top: 4, right: 14, bottom: 4)
            let row = StackPanel()
            row.orientation = .horizontal
            row.spacing = 6
            if let icon = HarnessIcon.element(for: kind, size: 14) {
                icon.verticalAlignment = .center
                row.children.append(icon)
            }
            row.children.append(ComposerParts.label(isLong ? kind.shortDisplayName : kind.displayName, size: 13,
                                                    color: chosen ? WindowsTheme.text : WindowsTheme.secondaryText,
                                                    weight: chosen ? 600 : 400))
            button.content = row
            try? AutomationProperties.setName(button, kind.displayName)
            if chosen { try? AutomationProperties.setItemStatus(button, L10n.string("Selected")) }
            button.click.addHandler { [weak self] _, _ in self?.choose(kind) }
            return button
        }
        segments.horizontalAlignment = isLong ? .stretch : .left
        let held = KeptKeyboard(in: segments)
        segments.child = isLong ? WrappingRow(spacing: 2, choices).view : ConversationStyle.row(choices, spacing: 2)
        held?.restore(in: segments)
        ConnectorSetupParts.show(openNote, when: ImportableConversation.canBeOpenElsewhere(harness))
    }

    private func choose(_ kind: HarnessKind) {
        log.write("import harness: \(kind.displayName)")
        guard kind != harness else { return }
        harness = kind
        clearSearch()
        showHarnesses()
        selectAccount()
        showPickers()
        load()
        checkAccounts()
    }

    private func showFolders(choosing key: String?) {
        var seen = Set<String>()
        folders = model.projects.visibleGroups(sessions: model.store.sessions).compactMap(\.project).flatMap { project in
            project.roots.map { root in
                Folder(name: project.roots.count > 1 ? "\(project.name) · \(root.lastPathComponent)" : project.name, url: root)
            }
        }.filter { seen.insert($0.key).inserted }
        if let chosenFolder, !seen.contains(ProjectSidebarPresentation.folderKey(for: chosenFolder)) {
            folders.append(Folder(name: chosenFolder.lastPathComponent, url: chosenFolder))
        }
        folderKey = (folders.first { $0.key == key } ?? folders.first)?.key
        showPickers()
    }

    private func chooseFolder() {
        Task {
            guard let chosen = await WindowsFolderPicker.chooseFolder(window: windowHandle(), title: L10n.string("Choose project")),
                  dialog != nil else { return }
            chosenFolder = chosen
            showFolders(choosing: ProjectSidebarPresentation.folderKey(for: chosen))
            log.write("import folder: \(QAEventLog.masked(folder?.name ?? chosen.lastPathComponent))")
            load()
        }
    }

    private func selectAccount() {
        accounts = model.connections.importChoices(for: harness)
        let selected = model.connections.selection[harness]
        accountID = accounts.first { $0.connection?.id == selected }?.id ?? accounts.first?.id ?? ""
        proposedAccountID = accountID
    }

    private func showPickers() {
        let held = pickerButtons.first { $0.value.button.focusState != .unfocused }?.key
        pickers.children.clear()
        pickerButtons = [:]
        let projectMenu = MenuFlyout()
        for (index, folder) in folders.enumerated() {
            let item = RadioMenuFlyoutItem()
            item.text = folder.name
            item.groupName = "folder"
            item.isChecked = folder.key == folderKey
            item.click.addHandler { [weak self] _, _ in
                guard let self, self.folders.indices.contains(index), self.folders[index].key != self.folderKey else { return }
                self.folderKey = self.folders[index].key
                self.log.write("import folder: \(QAEventLog.masked(self.folders[index].name))")
                self.showPickers()
                self.load()
            }
            projectMenu.items.append(item)
        }
        if !folders.isEmpty { projectMenu.items.append(MenuFlyoutSeparator()) }
        projectMenu.items.append(ComposerParts.menuItem(L10n.string("Choose folder…")) { [weak self] in
            self?.chooseFolder()
        })
        pickers.children.append(picker(L10n.string("Project"), value: folder?.name ?? L10n.string("Choose project"),
                                       menu: projectMenu, id: "ImportProject"))
        showAccounts(model.connections.importChoices(for: harness))
        if let button = held.flatMap({ pickerButtons[$0]?.button }) { WindowKeyboard.give(to: button) }
    }

    private func showAccounts(_ choices: [AccountChoice]) {
        accounts = choices
        if pickers.children.size > 1 { pickers.children.removeAt(1) }
        pickerButtons["ImportAccount"] = nil
        if accounts.count > 1 {
            let accountMenu = MenuFlyout()
            for choice in accounts {
                let item = RadioMenuFlyoutItem()
                item.text = choice.title
                item.groupName = "account"
                item.isChecked = choice.id == accountID
                item.click.addHandler { [weak self] _, _ in
                    guard let self, choice.id != self.accountID else { return }
                    self.accountID = choice.id
                    self.showPickers()
                    self.load()
                }
                accountMenu.items.append(item)
            }
            pickers.children.append(picker(L10n.string("Account"), value: account?.title ?? "", menu: accountMenu,
                                           id: "ImportAccount"))
        }
    }

    private func picker(_ label: String, value: String, menu: MenuFlyout, id: String) -> UIElement {
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 8
        row.children.append(ComposerParts.label(label, size: 13, color: WindowsTheme.text, weight: 400))
        let control = ComposerParts.control(title: value, chevron: true, tint: WindowsTheme.text, name: label)
        control.background = WindowsTheme.subtleFill.brush
        _ = control.resources?.insert("ButtonBackground", WindowsTheme.subtleFill.brush)
        control.flyout = menu
        pickersShown += 1
        let shown = pickersShown
        menu.closed.addHandler { [weak self] _, _ in
            guard let self, let current = self.pickerButtons[id], current.shown != shown else { return }
            WindowKeyboard.give(to: current.button)
        }
        pickerButtons[id] = (control, shown)
        try? AutomationProperties.setAutomationId(control, id)
        row.children.append(control)
        return row
    }

    private func checkAccounts() {
        let harness = self.harness
        Task {
            await model.connections.findUnsavedAccountHomes()
            await model.connections.check(defaultsOf: [harness], savedOf: [harness], runtimeSelections: model.runtimeSelections)
            guard harness == self.harness else { return }
            let before = accountID, shown = accounts
            let choices = model.connections.importChoices(for: harness)
            let isOwn = accountID == proposedAccountID && accountID == AccountChoice.nativeID(for: harness)
            if isOwn || !choices.contains(where: { $0.id == accountID }) {
                selectAccount()
            }
            let isShown = choices.map(\.id) == shown.map(\.id) && choices.map(\.title) == shown.map(\.title)
            if !isShown || accountID != before {
                let holdsKeyboard = pickerButtons["ImportAccount"].map { $0.button.focusState != .unfocused } == true
                showAccounts(choices)
                if holdsKeyboard, let button = pickerButtons["ImportAccount"]?.button { WindowKeyboard.give(to: button) }
            }
            if accountID != before { load() }
        }
    }

    private func load() {
        listGeneration += 1
        let generation = listGeneration
        isLoadingMore = false
        loadMoreButton.isEnabled = true
        arrival.startAgain()
        page = ImportableConversationPage(conversations: [])
        steps = ListRowSteps()
        showProblem(nil)
        guard let folder else {
            isLoading = false
            showRows()
            return
        }
        isLoading = true
        showRows()
        let harness = self.harness
        let connection = account?.connection
        Task {
            do {
                let found = try await model.importableConversations(harness: harness, workspaceURL: folder.url,
                                                                    connection: connection, searchTerm: search)
                guard generation == listGeneration else { return }
                page = found
                log.write("import conversations: \(QAEventLog.masked(found.conversations.map(\.title).joined(separator: " | ")))")
            } catch {
                guard generation == listGeneration else { return }
                showProblem(error.localizedDescription)
                log.write("import list failed: \(QAEventLog.masked(error))")
            }
            isLoading = false
            showRows()
            arrival.finish()
        }
    }

    private func loadMore() {
        guard let cursor = page.nextCursor, let folder, !isLoadingMore else { return }
        let generation = listGeneration
        isLoadingMore = true
        showProblem(nil)
        arrival.startInPlace()
        loadMoreButton.isEnabled = false
        let harness = self.harness
        let connection = account?.connection
        Task {
            defer {
                if generation == listGeneration {
                    isLoadingMore = false
                    loadMoreButton.isEnabled = true
                    arrival.finish()
                }
            }
            do {
                let next = try await model.importableConversations(harness: harness, workspaceURL: folder.url,
                                                                   connection: connection, searchTerm: search, cursor: cursor)
                guard generation == listGeneration else { return }
                page = page.appending(next)
                steps.reach(page.conversations.count - 1)
                showRows()
                place.appear()
            } catch {
                guard generation == listGeneration else { return }
                showProblem(error.localizedDescription)
            }
        }
    }

    private func showProblem(_ words: String?) {
        ConnectorSetupParts.show(words, in: status)
    }

    private func showRows() {
        var next: [UIElement] = []
        if isLoading {
            next.append(ImportListParts.loading())
        } else if folder != nil, page.conversations.isEmpty, status.text.isEmpty {
            next.append(ImportListParts.empty(L10n.string(search.isEmpty ? "No conversations in this folder."
                                                              : "No matching Codex history")))
        }
        let now = Date(), listed = page.conversations.prefix(steps.limit)
        let made = Set(steps.pass(listed.map(\.id), made: Set(rows.keys), atOnce: Self.rowsAtOnce))
        var kept: [String: Row] = [:]
        for conversation in listed where made.contains(conversation.id) && kept[conversation.id] == nil {
            let row = rows[conversation.id] ?? row(conversation, now: now)
            if row.button.isEnabled != (importingID == nil) { row.button.isEnabled = importingID == nil }
            kept[conversation.id] = row
            next.append(row.button)
        }
        rows = kept
        let isWhole = listed.allSatisfy { made.contains($0.id) }
        if page.nextCursor != nil, !isLoading, isWhole, listed.count == page.conversations.count { next.append(loadMoreButton) }
        list.keepChildren(next, shown: drawn)
        drawn = next
        growSoon(isDone: isWhole)
    }

    private func growSoon(isDone: Bool) {
        growing?.cancel()
        growing = isDone ? nil : Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self else { return }
            self.growing = nil
            self.showRows()
            guard self.growing == nil else { return }
            try? self.scroller.updateLayout()
            self.showMoreAtEnd()
        }
    }

    private func showMoreAtEnd() {
        guard growing == nil, steps.hidesSome(of: page.conversations.count), scroller.actualHeight > 0,
              scroller.verticalOffset >= scroller.scrollableHeight - 240 else { return }
        steps.showMore()
        showRows()
    }

    private func showMark(on conversation: ImportableConversation) {
        guard let content = rows[conversation.id]?.content else { return }
        while content.children.size > 1 { content.children.removeAtEnd() }
        guard let mark = mark(on: conversation) else { return }
        try? Grid.setColumn(mark, 1)
        content.children.append(mark)
    }

    private func row(_ conversation: ImportableConversation, now: Date) -> Row {
        let words = StackPanel()
        words.spacing = 2
        words.children.append(ComposerParts.label(conversation.title, color: WindowsTheme.text))
        if let snippet = conversation.snippet, !snippet.isEmpty, snippet != conversation.title {
            words.children.append(highlighted(snippet))
        }
        let updated = conversation.updatedAt == .distantPast ? ""
            : now.timeIntervalSince(conversation.updatedAt) < 60 ? RelativeTime.now()
            : RelativeTime.ago(conversation.updatedAt, relativeTo: now)
        if !updated.isEmpty { words.children.append(ComposerParts.label(updated, size: 11, weight: 400)) }
        let content = Grid()
        content.columnSpacing = 12
        SidebarStyle.columns(content, [SidebarStyle.star, SidebarStyle.auto])
        content.children.append(words)
        if let mark = mark(on: conversation) {
            try? Grid.setColumn(mark, 1)
            content.children.append(mark)
        }
        let button = Button()
        ComposerParts.styleFlat(button, radius: 8)
        button.content = content
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.padding = Thickness(left: 12, top: 8, right: 12, bottom: 8)
        button.isEnabled = importingID == nil
        try? AutomationProperties.setName(button, CodexHistorySearchProjection.accessibleSummary(
            title: conversation.title, snippet: conversation.snippet, updatedLabel: updated))
        try? ToolTipService.setToolTip(button, conversation.title)
        button.click.addHandler { [weak self] _, _ in self?.importConversation(conversation) }
        return Row(button: button, content: content)
    }

    private func mark(on conversation: ImportableConversation) -> FrameworkElement? {
        guard importingID != conversation.id else { return ConversationStyle.spinner(size: 16) }
        let isImported = model.existingTask(for: conversation, connection: account?.connection) != nil
        guard isImported || conversation.isOpenElsewhere else { return nil }
        return ComposerParts.label(L10n.string(isImported ? "Open" : "Open in another app"), size: 11, weight: 400)
    }

    private func highlighted(_ snippet: String) -> TextBlock {
        let block = ImportListParts.detail("")
        block.maxLines = 2
        block.textTrimming = .characterEllipsis
        WholeWords.fill(block, with: CodexHistorySearchProjection.segments(snippet, query: search).map { segment in
            let run = Run()
            run.text = segment.text
            if segment.isMatch {
                run.foreground = WindowsTheme.accentText.brush
                run.fontWeight = UWP.FontWeight(weight: 700)
            }
            return run
        })
        return block
    }

    private func importConversation(_ conversation: ImportableConversation) {
        guard importingID == nil, place.takesPress else { return }
        importingID = conversation.id
        arrival.startInPlace()
        showProblem(nil)
        showMark(on: conversation)
        showRows()
        let connection = account?.connection
        let selection = search.isEmpty ? nil : CodexHistorySearchSelection(
            query: search, snippet: conversation.snippet, threadID: conversation.providerSessionID)
        Task {
            let task = await model.importConversation(conversation, connection: connection, historySelection: selection)
            importingID = nil
            if let task {
                log.write("imported: \(QAEventLog.masked(task.title))")
                try? dialog?.hide()
                if selection != nil { ConversationPlaces.shared.seekMatch(in: task.id.uuidString) }
                onImported?()
            } else {
                let failure = model.bootstrapError ?? L10n.string("The conversation could not be imported.")
                showProblem(failure)
                log.write("import failed: \(QAEventLog.masked(failure))")
            }
            showMark(on: conversation)
            showRows()
            arrival.finish()
        }
    }
}
