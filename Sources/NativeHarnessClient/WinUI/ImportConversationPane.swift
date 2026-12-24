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
    private let harnessRow = StackPanel()
    private let pickers = StackPanel()
    private let searchRow = Grid()
    private let searchField = TextBox()
    private let searchButton = Button()
    private let list = StackPanel()
    private let loadMoreButton = Button()
    private let status = TextBlock()
    private var dialog: ContentDialog?

    private var harnesses: [HarnessKind] = []
    private var harness = HarnessKind.claudeCode
    private var folders: [Folder] = []
    private var folderKey: String?
    private var chosenFolder: URL?
    private var accounts: [AccountChoice] = []
    private var accountID = ""
    private var page = ImportableConversationPage(conversations: [])
    private var isLoading = false
    private var isLoadingMore = false
    private var importingID: String?
    private var listGeneration = 0
    private var lookedForRuntimes = false
    private var search = ""

    private struct Folder {
        let name: String
        let url: URL
        var key: String { ProjectSidebarPresentation.folderKey(for: url) }
    }

    init(model: AppModel, log: QAEventLog, windowHandle: @escaping () -> UInt64) {
        self.model = model
        self.log = log
        self.windowHandle = windowHandle
        make()
    }

    private var account: AccountChoice? { accounts.first { $0.id == accountID } ?? accounts.first }

    private var folder: Folder? { folders.first { $0.key == folderKey } }

    private func make() {
        stack.spacing = 14
        stack.width = 612
        let explanation = Self.text(L10n.string("Continue a conversation started in another app or CLI. Its history stays where it is."))
        explanation.foreground = WindowsTheme.secondaryText.brush
        stack.children.append(explanation)

        let segments = Border()
        segments.background = WindowsTheme.subtleFill.brush
        segments.cornerRadius = ComposerParts.corners(8)
        segments.padding = Thickness(left: 2, top: 2, right: 2, bottom: 2)
        segments.horizontalAlignment = .left
        harnessRow.orientation = .horizontal
        harnessRow.spacing = 2
        segments.child = harnessRow
        stack.children.append(segments)

        pickers.orientation = .horizontal
        pickers.spacing = 24
        stack.children.append(pickers)
        makeSearch()

        list.spacing = 2
        ListKeys.move(in: list, from: searchField)
        let scroll = ScrollViewer()
        scroll.height = 300
        scroll.content = list
        stack.children.append(scroll)
        loadMoreButton.content = L10n.string("Load more history")
        loadMoreButton.visibility = .collapsed
        loadMoreButton.click.addHandler { [weak self] _, _ in self?.loadMore() }
        stack.children.append(loadMoreButton)
        status.textWrapping = .wrap
        status.foreground = ComposerParts.red.brush
        stack.children.append(status)
        let note = Self.detail(L10n.string("A conversation still open in another app can be read here, and continues here once you close it there."))
        stack.children.append(note)
    }

    private var searches: Bool { CodexHistorySearchProjection.searches(harness) }

    private var typedSearch: String { searchField.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func makeSearch() {
        searchRow.columnSpacing = 8
        SidebarStyle.columns(searchRow, [SidebarStyle.star, SidebarStyle.auto])
        let name = L10n.string("Search Codex history")
        searchField.placeholderText = name
        try? AutomationProperties.setName(searchField, name)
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
        searchButton.content = L10n.string("Search")
        searchButton.click.addHandler { [weak self] _, _ in self?.submitSearch() }
        try? Grid.setColumn(searchButton, 1)
        searchRow.children.append(searchField)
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
        _ = dialog.resources?.insert("ContentDialogMaxWidth", 700.0)
        dialog.content = stack
        dialog.closed.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.dialog?.content = nil
            self.dialog = nil
            self.log.write("import closed")
        }
        self.dialog = dialog
        show()
        Task {
            _ = try? await dialog.showAsync()?.get()
        }
        log.write("import opened")
    }

    func show() {
        harnesses = [.claudeCode, .codex, .antigravityCLI] + HarnessCatalog.builtIns.map(\.id).filter {
            ACPSessionHistory.reads($0) && model.runtimeSelections.selectedURL(for: $0) != nil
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
            if !model.runtimeSelections.connectedDescriptors.isEmpty { show() }
        }
    }

    private func showHarnesses() {
        harnessRow.children.clear()
        for kind in harnesses {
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
            row.children.append(ComposerParts.label(kind.displayName, size: 13,
                                                    color: chosen ? WindowsTheme.text : WindowsTheme.secondaryText,
                                                    weight: chosen ? 600 : 400))
            button.content = row
            try? AutomationProperties.setName(button, kind.displayName)
            button.click.addHandler { [weak self] _, _ in self?.choose(kind) }
            harnessRow.children.append(button)
        }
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
        guard let chosen = WindowsFolderPicker.chooseFolder(window: windowHandle(), title: L10n.string("Choose project"))
        else { return }
        chosenFolder = chosen
        showFolders(choosing: ProjectSidebarPresentation.folderKey(for: chosen))
        log.write("import folder: \(folder?.name ?? chosen.lastPathComponent)")
        load()
    }

    private func selectAccount() {
        accounts = model.connections.importChoices(for: harness)
        let selected = model.connections.selection[harness]
        accountID = accounts.first { $0.connection?.id == selected }?.id ?? accounts.first?.id ?? ""
    }

    private func showPickers() {
        accounts = model.connections.importChoices(for: harness)
        pickers.children.clear()
        let projectMenu = MenuFlyout()
        for (index, folder) in folders.enumerated() {
            let item = RadioMenuFlyoutItem()
            item.text = folder.name
            item.groupName = "folder"
            item.isChecked = folder.key == folderKey
            item.click.addHandler { [weak self] _, _ in
                guard let self, self.folders.indices.contains(index), self.folders[index].key != self.folderKey else { return }
                self.folderKey = self.folders[index].key
                self.log.write("import folder: \(self.folders[index].name)")
                self.showPickers()
                self.load()
            }
            projectMenu.items.append(item)
        }
        if !folders.isEmpty { projectMenu.items.append(MenuFlyoutSeparator()) }
        projectMenu.items.append(ComposerParts.menuItem(L10n.string("Choose folder…")) { [weak self] in
            Task { @MainActor in self?.chooseFolder() }
        })
        pickers.children.append(picker(L10n.string("Project"), value: folder?.name ?? L10n.string("Choose project"),
                                       menu: projectMenu, id: "ImportProject"))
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
            let before = accountID
            let choices = model.connections.importChoices(for: harness)
            if !choices.contains(where: { $0.id == accountID }) || accountID == AccountChoice.nativeID(for: harness) {
                selectAccount()
            }
            showPickers()
            if accountID != before { load() }
        }
    }

    private func load() {
        listGeneration += 1
        let generation = listGeneration
        page = ImportableConversationPage(conversations: [])
        status.text = ""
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
                log.write("import conversations: \(found.conversations.map(\.title).joined(separator: " | "))")
            } catch {
                guard generation == listGeneration else { return }
                status.text = error.localizedDescription
                log.write("import list failed: \(error.localizedDescription)")
            }
            isLoading = false
            showRows()
        }
    }

    private func loadMore() {
        guard let cursor = page.nextCursor, let folder, !isLoadingMore else { return }
        let generation = listGeneration
        isLoadingMore = true
        loadMoreButton.isEnabled = false
        let harness = self.harness
        let connection = account?.connection
        Task {
            defer {
                isLoadingMore = false
                loadMoreButton.isEnabled = true
            }
            do {
                let next = try await model.importableConversations(harness: harness, workspaceURL: folder.url,
                                                                   connection: connection, searchTerm: search, cursor: cursor)
                guard generation == listGeneration else { return }
                page = page.appending(next)
                showRows()
            } catch {
                guard generation == listGeneration else { return }
                status.text = error.localizedDescription
            }
        }
    }

    private func showRows() {
        list.children.clear()
        if isLoading {
            list.children.append(Self.detail(L10n.string("Loading…")))
        } else if folder != nil, page.conversations.isEmpty, status.text.isEmpty {
            list.children.append(Self.detail(L10n.string(search.isEmpty ? "No conversations in this folder."
                                                            : "No matching Codex history")))
        }
        let now = Date()
        for conversation in page.conversations { list.children.append(row(conversation, now: now)) }
        loadMoreButton.visibility = page.nextCursor != nil && !isLoading ? .visible : .collapsed
    }

    private func row(_ conversation: ImportableConversation, now: Date) -> Button {
        let words = StackPanel()
        words.spacing = 2
        words.children.append(ComposerParts.label(conversation.title, size: 14, color: WindowsTheme.text))
        if let snippet = conversation.snippet, !snippet.isEmpty, snippet != conversation.title {
            words.children.append(highlighted(snippet))
        }
        let updated = conversation.updatedAt == .distantPast ? ""
            : now.timeIntervalSince(conversation.updatedAt) < 60 ? RelativeTime.now()
            : RelativeTime.ago(conversation.updatedAt, relativeTo: now)
        if !updated.isEmpty { words.children.append(Self.detail(updated)) }
        let content = Grid()
        content.columnSpacing = 12
        let wordsColumn = ColumnDefinition()
        wordsColumn.width = GridLength(value: 1, gridUnitType: .star)
        let markColumn = ColumnDefinition()
        markColumn.width = GridLength(value: 0, gridUnitType: .auto)
        content.columnDefinitions.append(wordsColumn)
        content.columnDefinitions.append(markColumn)
        content.children.append(words)
        let imported = model.existingTask(for: conversation, connection: account?.connection) != nil
        let mark = importingID == conversation.id ? L10n.string("Loading…")
            : imported ? L10n.string("Open")
            : conversation.isOpenElsewhere ? L10n.string("Open in another app") : nil
        if let mark {
            let text = Self.detail(mark)
            text.verticalAlignment = .center
            try? Grid.setColumn(text, 1)
            content.children.append(text)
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
        button.click.addHandler { [weak self] _, _ in self?.importConversation(conversation) }
        return button
    }

    private func highlighted(_ snippet: String) -> TextBlock {
        let block = Self.detail("")
        block.maxLines = 2
        block.textTrimming = .characterEllipsis
        for segment in CodexHistorySearchProjection.segments(snippet, query: search) {
            let run = Run()
            run.text = segment.text
            if segment.isMatch {
                run.foreground = WindowsTheme.accentText.brush
                run.fontWeight = UWP.FontWeight(weight: 700)
            }
            block.inlines.append(run)
        }
        return block
    }

    private func importConversation(_ conversation: ImportableConversation) {
        guard importingID == nil else { return }
        importingID = conversation.id
        status.text = ""
        showRows()
        let connection = account?.connection
        let selection = search.isEmpty ? nil : CodexHistorySearchSelection(
            query: search, snippet: conversation.snippet, threadID: conversation.providerSessionID)
        Task {
            let task = await model.importConversation(conversation, connection: connection, historySelection: selection)
            importingID = nil
            if let task {
                log.write("imported: \(task.title)")
                try? dialog?.hide()
                onImported?()
            } else {
                let failure = model.bootstrapError ?? L10n.string("The conversation could not be imported.")
                status.text = failure
                log.write("import failed: \(failure)")
            }
            showRows()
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
