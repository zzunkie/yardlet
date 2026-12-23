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
    }

    private struct Shown {
        let scope: GitDiffScope
        let repository: URL?
        let root: URL?
        var turn: String?
    }

    static let shownLineLimit = 2_000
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
    private let fileList = StackPanel()
    private let fileScroller = ScrollViewer()
    private let rule = SidePanelParts.rule()
    private let diffSlot = Border()
    private let limited = SidePanelParts.notice(L10n.string("Preview limited. Some changes are not shown."))
    private let body = Grid()
    private let message = Border()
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

    init(source: Source, context: Context, log: QAEventLog, onClose: @escaping @MainActor () -> Void) {
        self.source = source
        self.context = context
        self.log = log
        review = context.review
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
        make(onClose: onClose)
        if case .remote = source { followConnection() } else { load() }
    }

    func stop() {
        isStopped = true
        generation += 1
        ticket += 1
        loadTask?.cancel()
        loadTask = nil
    }

    private func make(onClose: @escaping @MainActor () -> Void) {
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        let refresh = ComposerParts.iconButton(ConversationStyle.Glyph.sync, name: L10n.string("Refresh"),
                                               foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        refresh.click.addHandler { [weak self] _, _ in self?.load() }
        view.children.append(SidePanelParts.toolbar(title: L10n.string("Review"), trailing: [status, refresh], onClose: onClose))
        makeBar()
        problem.background = WindowsTheme.subtleFill.brush
        problem.visibility = .collapsed
        try? Grid.setRow(problem, 2)
        view.children.append(problem)
        makeBody()
        try? Grid.setRow(message, 3)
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
        for element in [fileScroller, rule, diffSlot, limited] as [UIElement] { body.children.append(element) }
        arrange(beside: false)
        body.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.arrange(beside: self.body.actualWidth >= Self.besideWidth)
        }
        try? Grid.setRow(body, 3)
        view.children.append(body)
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
        try? Grid.setRow(diffSlot, beside ? 0 : 2)
        try? Grid.setRowSpan(diffSlot, beside ? 3 : 1)
        try? Grid.setColumn(diffSlot, beside ? 1 : 0)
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
            show(read, as: Shown(scope: next.scope, repository: repository, root: read.root ?? repository))
        } catch is CancellationError {
            return
        } catch {
            guard ticket == current, !Task.isCancelled else { return }
            show(error)
        }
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
        isMutating = true
        showProblem(nil)
        drawBar()
        Task { [reading, log] in
            var words: String?
            do { try await reading.mutate(action, workspaceURL: root, expected: expected) } catch { words = error.localizedDescription }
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
        self.shown = shown
        snapshot = read.snapshot
        isLoading = false
        log.write("review: \(snapshot.fileCount) files, \(shown.scope.rawValue)")
        drawBar()
        guard !snapshot.isEmpty else {
            showMessage(SidePanelParts.emptyState(title: read.emptyTitle ?? shown.scope.emptyTitle, detail: nil, glyph: "\u{E73E}"))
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
        drawDiff()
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
        guard !reading.isRemote, let path = file.newPath, let root = shown?.root ?? workspace else { return nil }
        return PathRules.current.isRelative(path) ? root.appending(path: path) : URL(filePath: path)
    }

    private func drawDiff() {
        guard let file = snapshot.files.first(where: { $0.path == review.selectedPath }) else {
            diffSlot.child = nil
            return
        }
        let shown = file.lines.filter { $0.kind != .fileHeader }
        let lines = Array(shown.prefix(Self.shownLineLimit))
        let numbers = lines.flatMap { [$0.oldLine, $0.newLine] }.compactMap { $0 }
        let gutter = Double(max(String(numbers.max() ?? 0).count, 2)) * 7.5 + 8
        let stack = StackPanel()
        stack.padding = Thickness(left: 0, top: 4, right: 0, bottom: 12)
        for line in lines { stack.children.append(Self.lineView(line, gutter: gutter)) }
        if shown.count > lines.count {
            stack.children.append(SidePanelParts.notice(L10n.format("%lld more lines", Int64(shown.count - lines.count))))
        }
        let scroller = ScrollViewer()
        scroller.horizontalScrollBarVisibility = .auto
        scroller.horizontalScrollMode = .enabled
        scroller.verticalScrollBarVisibility = .auto
        scroller.content = stack
        try? AutomationProperties.setName(scroller, file.path)
        diffSlot.child = scroller
    }

    private static func lineView(_ line: DiffLine, gutter: Double) -> UIElement {
        let frame = Border()
        frame.minHeight = 18
        frame.horizontalAlignment = .stretch
        switch line.kind {
        case .addition: frame.background = ConversationStyle.green.opacity(0.12).brush
        case .deletion: frame.background = ConversationStyle.red.opacity(0.12).brush
        case .hunkHeader: frame.background = WindowsTheme.subtleFill.brush
        case .context, .metadata, .fileHeader: break
        }
        let old = SidePanelParts.code(line.oldLine.map(String.init) ?? "", tone: .tertiary)
        old.width = gutter
        old.textAlignment = .right
        let new = SidePanelParts.code(line.newLine.map(String.init) ?? "", tone: .tertiary)
        new.width = gutter
        new.textAlignment = .right
        let tone: ConversationStyle.Tone = switch line.kind {
        case .hunkHeader, .metadata: .secondary
        default: .primary
        }
        let text = SidePanelParts.code(line.text.isEmpty ? " " : line.text, tone: tone)
        text.isTextSelectionEnabled = true
        text.margin = Thickness(left: 8, top: 0, right: 12, bottom: 0)
        switch line.kind {
        case .addition: text.foreground = ConversationStyle.green.solid.brush
        case .deletion: text.foreground = ConversationStyle.red.solid.brush
        default: break
        }
        let row = ConversationStyle.row([old, new, text], spacing: 0)
        row.verticalAlignment = .center
        frame.child = row
        return frame
    }
}
