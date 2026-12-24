import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class DiffReviewPane {
    enum Source {
        case local(workspace: URL, additionalRoots: [URL])
        case remote(RemoteHostModel, taskID: String)
    }

    struct Context {
        var review = DiffReviewPreferences()
        var keep: @MainActor (DiffReviewPreferences) -> Void = { _ in }
        var lastTurn: (@MainActor () -> ReviewLastTurn)?
        var openFile: (@MainActor (URL) -> Void)?
        var openHostFile: (@MainActor (WorkspaceFileLocation) -> Void)?
        var notes: DiffLinesView.Notes?
        var openPage: (@MainActor (URL) -> Void)?
        var fileTasks: FileTaskServices?
        var codexChanges: (@MainActor () -> [CodexChangeHandoff])?
    }

    private struct Shown {
        let scope: GitDiffScope
        let repository: URL?
        let root: URL?
        var target: GitDiffTarget?
        var turn: String?
    }

    static let listWidth: Double = 201
    static let besideWidth: Double = 620

    let view = Grid()
    private let source: Source
    private let context: Context
    private let log: QAEventLog
    private let reading: any GitDiffReading
    private let remoteReading: RemoteGitDiffReading?
    private let status = ComposerParts.label("", size: 12, weight: 400)
    private let bar = Grid()
    private let pickers = Grid()
    private let changes = StackPanel()
    private lazy var repositoryPicker = PanelPicker(L10n.string("Repository"), limit: 120) { [weak self] in
        self?.repositoryChoices ?? []
    }
    private lazy var scopePicker = PanelPicker(L10n.string("Review scope")) { [weak self] in self?.scopeChoices ?? [] }
    private lazy var commitPicker = PanelPicker(L10n.string("Commit"), limit: 320) { [weak self] in self?.commitChoices ?? [] }
    private let stage = ConversationStyle.grayButton(L10n.string("Stage all")) {}
    private let discard = ConversationStyle.grayButton(L10n.string("Discard changes")) {}
    private let unstage = ConversationStyle.grayButton(L10n.string("Unstage all")) {}
    private let problem = Border()
    private let codexChanges: CodexChangesRow
    private let fileList = StackPanel()
    private let fileScroller = ScrollViewer()
    private let rule = SidePanelParts.rule()
    private let fileArea = Grid()
    private let fileTop = StackPanel()
    private let fileHead = Grid()
    private let fileTasks: FileTasksRow
    private let fileNote = Border()
    private let diffSlot = Border()
    private let limited = SidePanelParts.notice(L10n.string("Preview limited. Some changes are not shown."))
    private let body = Grid()
    private let message = Border()
    private let refresh = SidePanelParts.headerButton(ConversationStyle.Glyph.sync, "Refresh")
    private var lines: DiffLinesView?
    private var markdownTask: Task<Void, Never>?
    private var shownMarkdown: String?
    private var showsLines = false
    private var asked: String?
    private var review: DiffReviewPreferences { didSet { if review != oldValue { context.keep(review) } } }
    private var snapshot = DiffSnapshot(lines: [], isTruncated: false)
    private var shown: Shown?
    private var repositories: [URL] = []
    private var commits: [GitCommitSummary] = []
    private var workspace: URL?
    private var remoteLastTurn: ReviewLastTurn?
    private var isLoading = false
    private var isMutating = false
    private var isStopped = false
    private var isBeside: Bool?
    private var loadTask: Task<Void, Never>?
    private var ticket = 0
    private var generation = 0
    private var connected: Bool?

    init(source: Source, context: Context, log: QAEventLog) {
        self.source = source
        self.context = context
        self.log = log
        review = context.review
        fileTasks = FileTasksRow(context.fileTasks, log: log)
        codexChanges = CodexChangesRow(context.openFile == nil ? nil : context.codexChanges, log: log) { context.openFile?($0) }
        switch source {
        case let .local(workspace, _):
            reading = GitDiffService()
            remoteReading = nil
            self.workspace = workspace
        case let .remote(model, taskID):
            let remote = RemoteGitDiffReading(model: model, taskID: taskID)
            reading = remote
            remoteReading = remote
        }
        make()
        if case .remote = source { followConnection() } else { load() }
    }

    func stop() {
        isStopped = true
        generation += 1
        ticket += 1
        loadTask?.cancel()
        loadTask = nil
        fileTasks.show(nil)
        codexChanges.stop()
        forgetLines()
    }

    private func forgetLines() {
        lines?.stop()
        lines = nil
        leaveMarkdown()
        showsLines = false
        diffSlot.child = nil
    }

    var headerActions: [FrameworkElement] { [status, refresh] }

    private func make() {
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        refresh.click.addHandler { [weak self] _, _ in self?.load() }
        makeBar()
        problem.background = WindowsTheme.subtleFill.brush
        problem.visibility = .collapsed
        try? Grid.setRow(problem, 2)
        view.children.append(problem)
        try? Grid.setRow(codexChanges.view, 3)
        view.children.append(codexChanges.view)
        makeBody()
        try? Grid.setRow(message, 4)
        view.children.append(message)
        try? AutomationProperties.setName(view, L10n.string("Review"))
        drawBar()
    }

    private func makeBar() {
        SidebarStyle.columns(bar, [SidebarStyle.star, SidebarStyle.auto])
        for _ in 0..<2 {
            let row = RowDefinition()
            row.height = SidebarStyle.auto
            bar.rowDefinitions.append(row)
        }
        bar.padding = Thickness(left: 8, top: 5, right: 8, bottom: 5)
        bar.borderBrush = WindowsTheme.separator.brush
        bar.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        SidebarStyle.columns(pickers, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        pickers.columnSpacing = 2
        for (column, picker) in [repositoryPicker, scopePicker, commitPicker].enumerated() {
            picker.button.horizontalAlignment = .left
            try? Grid.setColumn(picker.button, Int32(column))
            pickers.children.append(picker.button)
        }
        bar.children.append(pickers)
        changes.orientation = .horizontal
        changes.spacing = 6
        changes.horizontalAlignment = .right
        for button in [stage, discard, unstage] {
            button.fontSize = 12
            changes.children.append(button)
        }
        stage.click.addHandler { [weak self] _, _ in self?.perform(.stage) }
        unstage.click.addHandler { [weak self] _, _ in self?.perform(.unstage) }
        discard.click.addHandler { [weak self] _, _ in self?.askToDiscard() }
        try? Grid.setColumn(changes, 1)
        bar.children.append(changes)
        for element in [bar, pickers, changes] as [FrameworkElement] {
            element.sizeChanged.addHandler { [weak self] _, _ in self?.fitBar() }
        }
        try? Grid.setRow(bar, 1)
        view.children.append(bar)
    }

    private func fitBar() {
        guard changes.visibility == .visible, bar.actualWidth > 0 else { return }
        let picked = [repositoryPicker, scopePicker, commitPicker].map(\.button).filter { $0.visibility == .visible }
            .reduce(0) { $0 + $1.actualWidth + 2 }
        let isBelow = picked + changes.actualWidth + 28 > bar.actualWidth
        try? Grid.setRow(changes, isBelow ? 1 : 0)
        try? Grid.setColumn(changes, isBelow ? 0 : 1)
        try? Grid.setColumnSpan(changes, isBelow ? 2 : 1)
    }

    private func makeBody() {
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto] {
            let row = RowDefinition()
            row.height = height
            body.rowDefinitions.append(row)
        }
        SidebarStyle.columns(body, [SidebarStyle.star, SidebarStyle.pixels(0)])
        fileScroller.content = fileList
        fileScroller.verticalScrollBarVisibility = .auto
        fileScroller.horizontalScrollBarVisibility = .disabled
        fileList.padding = Thickness(left: 6, top: 4, right: 6, bottom: 6)
        limited.visibility = .collapsed
        try? Grid.setRow(limited, 3)
        try? Grid.setColumnSpan(limited, 2)
        makeFileArea()
        for element in [fileScroller, rule, fileArea, limited] as [UIElement] { body.children.append(element) }
        arrange(beside: false)
        body.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.arrange(beside: self.body.actualWidth >= Self.besideWidth)
        }
        try? Grid.setRow(body, 4)
        view.children.append(body)
    }

    private func makeFileArea() {
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            fileArea.rowDefinitions.append(row)
        }
        SidebarStyle.columns(fileHead, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        fileHead.columnSpacing = 10
        fileHead.padding = Thickness(left: 12, top: 6, right: 8, bottom: 6)
        fileTasks.view.padding = Thickness(left: 12, top: 0, right: 8, bottom: 6)
        fileTasks.onChange = { [weak self] in self?.fitTop() }
        fileTop.borderBrush = WindowsTheme.separator.brush
        fileTop.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        for element in [fileHead, fileTasks.view] as [UIElement] { fileTop.children.append(element) }
        fileNote.background = WindowsTheme.subtleFill.brush
        fileNote.visibility = .collapsed
        for (row, element) in ([fileTop, fileNote, diffSlot] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(element, Int32(row))
            fileArea.children.append(element)
        }
    }

    private func arrange(beside: Bool) {
        guard beside != isBeside else { return }
        isBeside = beside
        body.columnDefinitions.getAt(0)?.width = beside ? SidebarStyle.pixels(Self.listWidth) : SidebarStyle.star
        body.columnDefinitions.getAt(1)?.width = beside ? SidebarStyle.star : SidebarStyle.pixels(0)
        fileScroller.maxHeight = beside ? .infinity : 196
        rule.width = beside ? 1 : .nan
        rule.height = beside ? .nan : 1
        rule.horizontalAlignment = beside ? .right : .stretch
        for element in [fileScroller, rule] as [FrameworkElement] { try? Grid.setRowSpan(element, beside ? 3 : 1) }
        try? Grid.setRow(rule, beside ? 0 : 1)
        try? Grid.setRow(fileArea, beside ? 0 : 2)
        try? Grid.setRowSpan(fileArea, beside ? 3 : 1)
        try? Grid.setColumn(fileArea, beside ? 1 : 0)
        if let file = chosenFile { drawHead(file) }
    }

    private var lastTurn: ReviewLastTurn { remoteLastTurn ?? context.lastTurn?() ?? .notOffered }

    private var scopeChoices: [PanelPicker.Choice] {
        GitDiffScope.offered(includingLastTurn: lastTurn.isOffered).map { scope in
            PanelPicker.Choice(title: scope.displayName, isOn: scope == review.scope) { [weak self] in
                self?.choose { $0.scope = scope }
            }
        }
    }

    private var repositoryChoices: [PanelPicker.Choice] {
        let chosen = chosenRepository
        return repositories.map { repository in
            PanelPicker.Choice(title: repository.lastPathComponent, isOn: repository == chosen) { [weak self] in
                self?.choose { $0.repositoryPath = repository.path(percentEncoded: false) }
            }
        }
    }

    private var commitChoices: [PanelPicker.Choice] {
        let chosen = chosenCommit?.id
        return commits.map { commit in
            PanelPicker.Choice(title: Self.title(of: commit), isOn: commit.id == chosen) { [weak self] in
                self?.choose { $0.commit = commit.id }
            }
        }
    }

    private static func title(of commit: GitCommitSummary) -> String {
        "\(commit.shortID)  \(commit.subject)  ·  " + commit.date.formatted(date: .abbreviated, time: .omitted)
    }

    private var chosenRepository: URL? {
        guard repositories.count > 1, let workspace else { return nil }
        var preferences = review
        return preferences.resolveRepository(among: repositories, workspaceURL: workspace)
    }

    private var chosenCommit: GitCommitSummary? {
        var preferences = review
        return preferences.resolveCommit(among: commits)
    }

    private func choose(_ change: (inout DiffReviewPreferences) -> Void) {
        var next = review
        change(&next)
        guard next != review else { return drawBar() }
        review = next
        shown = nil
        snapshot = DiffSnapshot(lines: [], isTruncated: false)
        forgetLines()
        load()
    }

    private func drawBar() {
        let isLastTurn = review.scope == .lastTurn
        let repository = isLastTurn ? nil : chosenRepository
        repositoryPicker.show(repository?.lastPathComponent, help: repository?.path(percentEncoded: false))
        scopePicker.show(review.scope.displayName)
        let commit = review.scope == .commit ? chosenCommit : nil
        commitPicker.show(commit.map(Self.title), help: commit?.subject)
        let isCurrent = shown?.scope == review.scope && shown?.repository != nil
        let offersChange = isCurrent && !snapshot.isEmpty && !snapshot.isTruncated
        for button in [stage, discard] { button.visibility = offersChange && review.scope == .unstaged ? .visible : .collapsed }
        unstage.visibility = offersChange && review.scope == .staged ? .visible : .collapsed
        let reason = reading.mutationUnavailableReason
        for button in [stage, discard, unstage] {
            button.isEnabled = !isLoading && !isMutating && reason == nil
            if let reason { try? ToolTipService.setToolTip(button, reason) }
        }
        changes.visibility = offersChange && (review.scope == .unstaged || review.scope == .staged) ? .visible : .collapsed
        status.text = isLoading ? L10n.string("Loading") : shown == nil ? "" : snapshot.countsTitle
        fitBar()
    }

    private func showProblem(_ words: String?) {
        problem.child = words.map { SidePanelParts.notice($0) }
        problem.visibility = words == nil ? .collapsed : .visible
    }

    private func followConnection() {
        guard case let .remote(model, _) = source else { return }
        let current = generation
        let isConnected = withObservationTracking { model.isConnected } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.followConnection()
            }
        }
        guard isConnected != connected else { return }
        connected = isConnected
        bar.visibility = isConnected ? .visible : .collapsed
        if isConnected {
            load()
        } else {
            ticket += 1
            loadTask?.cancel()
            isLoading = false
            drawBar()
            showMessage(SidePanelParts.emptyState(title: L10n.string("Review"),
                                                  detail: L10n.string("Available when reconnected"), glyph: "\u{E8CD}"))
        }
    }

    private func load() {
        guard !isStopped else { return }
        if case .remote = source, connected != true { return }
        if remoteReading == nil, review.scope == .lastTurn {
            if lastTurn.isOffered { return readTurn() }
            review.scope = .unstaged
        }
        startLoading()
        let current = ticket
        loadTask = Task { [weak self] in await self?.read(current) }
    }

    private func startLoading() {
        ticket += 1
        loadTask?.cancel()
        isLoading = true
        showProblem(nil)
        if shown == nil { showMessage(SidePanelParts.loading(L10n.string("Loading diff…"))) }
        drawBar()
    }

    private func readTurn() {
        startLoading()
        followTurn()
    }

    private func followTurn() {
        let current = ticket
        let last = withObservationTracking { lastTurn } onChange: { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, self.ticket == current else { return }
                self.followTurn()
            }
        }
        let turn = last.diff?.revision ?? ""
        guard isLoading || shown?.turn != turn else { return }
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            let read = await DiffReviewReading.lastTurn(last.diff)
            guard let self, self.ticket == current, !Task.isCancelled else { return }
            self.show(read, as: Shown(scope: .lastTurn, repository: nil, root: self.workspace, turn: turn))
        }
    }

    private func read(_ current: Int) async {
        do {
            if let remoteReading {
                let last = try await remoteReading.lastTurn()
                guard ticket == current else { return }
                remoteLastTurn = last
                if review.scope == .lastTurn, !lastTurn.isOffered { review.scope = .unstaged }
            }
            if review.scope == .lastTurn {
                let read = await DiffReviewReading.lastTurn(lastTurn.diff)
                guard ticket == current else { return }
                return show(read, as: Shown(scope: .lastTurn, repository: nil, root: nil))
            }
            let (workspace, roots) = try await workspaceFolders()
            let found = roots.isEmpty ? [] : try await reading.repositories(containing: [workspace] + roots)
            guard ticket == current, !Task.isCancelled else { return }
            self.workspace = workspace
            repositories = found
            var next = review
            let repository = next.resolveRepository(among: found, workspaceURL: workspace)
            let read = try await DiffReviewReading.read(next, in: repository, using: reading) { listed in
                guard ticket == current else { return }
                commits = listed
                drawBar()
            }
            guard ticket == current else { return }
            next.commit = read.commit
            review.repositoryPath = next.repositoryPath
            review.commit = next.commit
            show(read, as: Shown(scope: next.scope, repository: repository, root: read.root ?? repository, target: read.target))
        } catch is CancellationError {
            return
        } catch {
            guard ticket == current, !Task.isCancelled else { return }
            show(error)
        }
    }

    func select(_ path: String) {
        asked = path
        choose(path)
    }

    func select(_ path: String, insteadOf first: String, in repository: URL) {
        guard asked == first else { return }
        asked = nil
        let folder = repository.path(percentEncoded: false)
        guard repositories.count != 1, review.repositoryPath != folder else { return choose(path) }
        review.repositoryPath = folder
        review.selectedPath = path
        load()
    }

    private func choose(_ path: String) {
        review.selectedPath = path
        guard snapshot.files.contains(where: { $0.path == path }) else { return }
        drawFiles()
        drawDiff()
    }

    private func workspaceFolders() async throws -> (URL, [URL]) {
        if case let .local(workspace, roots) = source { return (workspace, roots) }
        guard let context = try await remoteReading?.context(), let workspace = context.workspace, !workspace.isEmpty
        else { throw RemoteError(.unavailable) }
        return (URL(filePath: workspace), (context.additionalRoots ?? []).map { URL(filePath: $0) })
    }

    private var changeHasKeyboard: Bool { [stage, discard, unstage].contains { $0.focusState != .unfocused } }

    private func perform(_ action: GitMutation, frozen: GitDiscardRequest? = nil, hadKeyboard: Bool = false) {
        guard reading.mutationUnavailableReason == nil, !isMutating,
              let root = frozen?.workspaceURL ?? shown?.repository else { return }
        let expected = frozen?.snapshot ?? snapshot
        if hadKeyboard || changeHasKeyboard { _ = try? refresh.focus(.programmatic) }
        isMutating = true
        showProblem(nil)
        drawBar()
        Task { [reading, log] in
            var words: String?
            do {
                try await reading.mutate(action, workspaceURL: root, expected: expected)
            } catch {
                words = error.localizedDescription
            }
            log.write("review: \(action) \(words ?? "done")")
            isMutating = false
            if let words {
                showProblem(words)
                drawBar()
            } else {
                load()
            }
        }
    }

    private func askToDiscard() {
        guard !isMutating, let root = shown?.repository else { return }
        let request = GitDiscardRequest(workspaceURL: root, snapshot: snapshot), hadKeyboard = changeHasKeyboard
        Task {
            guard await DiscardChangesDialog.confirms(request, over: view), !isStopped else { return }
            perform(.discard, frozen: request, hadKeyboard: hadKeyboard)
        }
    }

    private func show(_ error: any Error) {
        shown = nil
        snapshot = DiffSnapshot(lines: [], isTruncated: false)
        isLoading = false
        drawBar()
        if (error as? GitDiffServiceError) == .notARepository {
            log.write("review: not a repository")
            showMessage(SidePanelParts.emptyState(
                title: L10n.string("Changes need a Git repository"),
                detail: L10n.string("None was found for this task, or its folder couldn’t be reached."), glyph: "\u{E8B7}"))
            return
        }
        log.write("review: unavailable")
        status.text = L10n.string("Unavailable")
        let state = SidePanelParts.emptyState(title: L10n.string("Diff unavailable"), detail: error.localizedDescription,
                                              glyph: ConversationStyle.Glyph.warning)
        let retry = ConversationStyle.grayButton(L10n.string("Refresh")) { [weak self] in self?.load() }
        retry.horizontalAlignment = .center
        retry.fontSize = 12
        state.children.append(retry)
        showMessage(state)
    }

    private func showMessage(_ element: UIElement) {
        body.visibility = .collapsed
        message.child = element
        message.visibility = .visible
    }

    private func show(_ read: DiffReviewReading, as shown: Shown) {
        let isNew = isLoading
        self.shown = shown
        snapshot = read.snapshot
        isLoading = false
        log.write("review: \(snapshot.fileCount) files, \(shown.scope.rawValue)")
        drawBar()
        guard !snapshot.isEmpty else {
            showMessage(SidePanelParts.emptyState(title: read.emptyTitle ?? shown.scope.emptyTitle, detail: nil,
                                                  glyph: "\u{E73E}"))
            return
        }
        message.child = nil
        message.visibility = .collapsed
        body.visibility = .visible
        limited.visibility = snapshot.isTruncated ? .visible : .collapsed
        if !snapshot.files.contains(where: { $0.path == review.selectedPath }) {
            review.selectedPath = snapshot.files.first?.path
        }
        drawFiles()
        drawDiff(isNew: isNew)
    }

    private func drawFiles() {
        fileList.children.clear()
        for file in snapshot.files {
            fileList.children.append(fileRow(file, isSelected: file.path == review.selectedPath))
        }
    }

    private func fileRow(_ file: DiffFile, isSelected: Bool) -> UIElement {
        let grid = Grid()
        SidebarStyle.columns(grid, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        grid.columnSpacing = 8
        let badge = SidePanelParts.statusBadge(file)
        grid.children.append(badge)
        let path = SidePanelParts.path(file.path)
        try? Grid.setColumn(path, 1)
        grid.children.append(path)
        let counts = SidePanelParts.counts(added: file.additionCount, removed: file.deletionCount)
        try? Grid.setColumn(counts, 2)
        grid.children.append(counts)
        let name = L10n.format("%@, %@", file.path, file.status)
        let button = SidePanelParts.row(grid, name: name, isSelected: isSelected) { [weak self] in
            guard let self, self.review.selectedPath != file.path else { return }
            self.asked = nil
            self.review.selectedPath = file.path
            self.drawFiles()
            self.drawDiff()
        }
        SidePanelParts.offerMenu(on: button) { [weak self] in self?.fileMenu(file) }
        return button
    }

    private func fileMenu(_ file: DiffFile) -> MenuFlyout {
        let menu = MenuFlyout()
        menu.items.append(TaskActions.item(L10n.string("Copy path")) { ConversationStyle.copy(file.path) })
        menu.items.append(TaskActions.item(L10n.string("Copy diff")) { ConversationStyle.copy(file.diffText) })
        guard let url = localFile(file) else { return menu }
        menu.items.append(MenuFlyoutSeparator())
        if let openFile = context.openFile {
            menu.items.append(TaskActions.item(L10n.string("Open in Files")) { openFile(url) })
        }
        menu.items.append(TaskActions.item(L10n.string("Show in File Explorer")) { WindowsFileExplorer.reveal(url) })
        return menu
    }

    private func localFile(_ file: DiffFile) -> URL? {
        guard !reading.isRemote, let root = shown?.root ?? workspace else { return nil }
        return file.url(in: root)
    }

    private func tasksFile(_ file: DiffFile) -> URL? {
        guard !reading.isRemote, let root = shown?.root ?? workspace else { return nil }
        return PathRules.current.isRelative(file.path) ? root.appending(path: file.path) : URL(filePath: file.path)
    }

    private func fitTop() {
        let isAlone = fileHead.visibility == .collapsed
        fileTop.visibility = isAlone && !fileTasks.isShown ? .collapsed : .visible
        fileTasks.view.padding = Thickness(left: 12, top: isAlone ? 6 : 0, right: 8, bottom: 6)
    }

    private var chosenFile: DiffFile? { snapshot.files.first { $0.path == review.selectedPath } }

    private func drawDiff(isNew: Bool = false) {
        guard let file = chosenFile else {
            fileTasks.show(nil)
            return forgetLines()
        }
        fileTasks.show(tasksFile(file), refresh: isNew)
        drawHead(file)
        if review.rendersMarkdown == true, let place = markdownPlace(of: file) {
            showMarkdown(file, at: place)
        } else {
            leaveMarkdown()
            showLines(file)
        }
    }

    private func drawHead(_ file: DiffFile) {
        let offersMarkdown = markdownPlace(of: file) != nil
        fileHead.children.clear()
        fileHead.visibility = isBeside == true || offersMarkdown ? .visible : .collapsed
        fileHead.children.append(SidePanelParts.path(file.path))
        let counts = SidePanelParts.counts(added: file.additionCount, removed: file.deletionCount)
        try? Grid.setColumn(counts, 1)
        fileHead.children.append(counts)
        fitTop()
        guard offersMarkdown else { return }
        let isRendered = review.rendersMarkdown == true
        let toggle = SidePanelParts.segment(L10n.string("Rendered preview"), isOn: isRendered) { [weak self] in
            guard let self else { return }
            self.review.rendersMarkdown = self.review.rendersMarkdown == true ? nil : true
            self.drawDiff()
        }
        try? Grid.setColumn(toggle, 2)
        fileHead.children.append(toggle)
    }

    private func markdownPlace(of file: DiffFile) -> MarkdownReviewDiff.Place? {
        guard MarkdownReviewDiff.isMarkdown(file.path), !file.isBinary, let shown, let root = shown.root ?? workspace,
              shown.scope == .lastTurn || shown.target != nil else { return nil }
        return MarkdownReviewDiff.Place(scope: shown.scope, target: shown.target,
                                        repository: shown.repository ?? root, root: root)
    }

    private func showMarkdown(_ file: DiffFile, at place: MarkdownReviewDiff.Place) {
        let sections = snapshot.files.filter { $0.path == file.path }, id = place.loadID(of: file, sections: sections)
        guard shownMarkdown != id else { return }
        leaveMarkdown()
        shownMarkdown = id
        showsLines = false
        diffSlot.child = SidePanelParts.loading(L10n.string("Loading preview…"))
        let folder = (file.url(in: place.root) ?? place.root.appending(path: file.path)).deletingLastPathComponent()
        let links = reading.isRemote ? hostLinks(from: file, in: place.root)
            : ConversationLinks(workspace: folder, openFile: context.openFile, openInPanel: context.openPage)
        markdownTask = Task { [weak self, reading] in
            let outcome = await MarkdownReviewDiff.outcome(of: file, sections: sections, at: place, using: reading)
            guard let self, self.shownMarkdown == id, !Task.isCancelled else { return }
            switch outcome {
            case let .rows(rows):
                self.log.write("review markdown: \(rows.count) rows")
                self.diffSlot.child = MarkdownReviewPage.view(rows, name: file.path, links: links)
            case let .unavailable(words):
                self.log.write("review markdown: unavailable")
                self.fileNote.child = SidePanelParts.notice(words)
                self.fileNote.visibility = .visible
                self.showLines(file)
            }
        }
    }

    private func hostLinks(from file: DiffFile, in root: URL) -> ConversationLinks {
        guard case let .remote(model, taskID) = source, let open = context.openHostFile,
              let path = RemoteFileReference.hostPath(file.path, in: root) else { return ConversationLinks() }
        let shown = shownMarkdown
        return .onHost(RemoteMarkdownDocument(path: path, workspace: nil), open: open) { [weak self] picture in
            guard let self, self.shownMarkdown == shown,
                  !RemoteFileReference.isAbsolute(RemoteFileReference.path(picture, in: root)),
                  case let .success(copy) = await model.files.copy(taskID: taskID, path: picture),
                  WorkspaceFileMedia(copy)?.kind == .image else { return nil }
            return copy
        }
    }

    private func leaveMarkdown() {
        markdownTask?.cancel()
        shownMarkdown = nil
        fileNote.visibility = .collapsed
    }

    private func showLines(_ file: DiffFile) {
        let lines = lines ?? makeLines()
        lines.show(file, url: localFile(file), root: (shown?.root ?? workspace)?.standardizedFileURL.nativePath)
        guard !showsLines else { return }
        showsLines = true
        diffSlot.child = lines.headed
    }

    private func makeLines() -> DiffLinesView {
        let next = DiffLinesView(notes: context.notes, log: log)
        next.openFile = context.openFile
        lines = next
        return next
    }
}
