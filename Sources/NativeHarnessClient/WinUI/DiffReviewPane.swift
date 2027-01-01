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
        var kept: (@MainActor () -> DiffReviewPreferences?)?
        var lastTurn: (@MainActor () -> ReviewLastTurn)?
        var openFile: (@MainActor (URL) -> Void)?
        var openHostFile: (@MainActor (WorkspaceFileLocation) -> Void)?
        var notes: DiffLinesView.Notes?
        var openPage: (@MainActor (URL) -> Void)?
        var changed: @MainActor () -> Void = {}
        var fileRewind: (@MainActor () -> TaskFileRewindActions?)?
        var fileTasks: FileTaskServices?
        var codexChanges: (@MainActor () -> [CodexChangeHandoff])?
        var unsaved = UnsavedReviewComments()
        var keepUnsaved: @MainActor (_ comments: UnsavedReviewComments, _ isClosing: Bool) -> Void = { _, _ in }
    }

    struct Shown {
        let scope: GitDiffScope
        let repository: URL?
        let root: URL?
        var target: GitDiffTarget?
        var turn: String?

        func isSame(as other: Self) -> Bool {
            scope == other.scope && repository == other.repository && root == other.root && target == other.target
        }
    }

    static let listWidth: Double = 200
    static let besideWidth: Double = 620
    private static let gap = 8.0

    let view = Grid()
    let source: Source
    let context: Context
    let log: QAEventLog
    private(set) var reading: any GitDiffReading
    private var remoteReading: RemoteGitDiffReading?
    private let look = DiffLook.current
    private let bar = Grid()
    private let pickers = Grid()
    private let changes = StackPanel()
    private lazy var repositoryPicker = PanelPicker(L10n.string("Repository"), limit: 120) { [weak self] in
        self?.repositoryChoices ?? []
    }
    private lazy var scopePicker = PanelPicker(L10n.string("Review scope")) { [weak self] in self?.scopeChoices ?? [] }
    private lazy var commitPicker = PanelPicker(L10n.string("Commit"), limit: 320) { [weak self] in self?.commitChoices ?? [] }
    private lazy var scopeBar: DiffScopeBar? = look.isDesign ? DiffScopeBar(picker: scopePicker, pick: { [weak self] scope in
        self?.choose { $0.scope = scope }
    }, offer: { [weak self] in self?.offer ?? .init() }, askToRewind: { [weak self] in self?.askToRewind() }) : nil
    private var rewindRevision: [Foundation.UUID]?
    private let stage = ConversationStyle.grayButton(L10n.string("Stage all")) {}
    private let discard = ConversationStyle.grayButton(L10n.string("Discard changes")) {}
    private let unstage = ConversationStyle.grayButton(L10n.string("Unstage all")) {}
    private lazy var waiting = (stage: WaitingButton(stage), discard: WaitingButton(discard), unstage: WaitingButton(unstage))
    private let problem = Border()
    private let codexChanges: CodexChangesRow
    lazy var fileList = DiffFileList(choose: { [weak self] in self?.pick($0) }, menu: { [weak self] in self?.fileMenu($0) })
    private let listPlace = Border()
    lazy var fileHead = DiffFileHead(tasks: fileTasks, files: { [weak self] in self?.fileChoices ?? [] },
                                     togglePreview: { [weak self] in self?.togglePreview() })
    let fileTasks: FileTasksRow
    let fileNote = Border()
    let diffSlot = Border()
    private let limited = PanelBand.make(L10n.string("Preview limited. Some changes are not shown."), glyph: "\u{E8C6}")
    private let body = Grid()
    private let message = Border()
    private let refresh = SidePanelParts.headerButton(ConversationStyle.Glyph.sync, "Refresh")
    var lines: DiffLinesView?
    var markdownTask: Task<Void, Never>?
    var shownMarkdown: String?
    var markdownPage: (file: String, page: MarkdownReviewPage)?
    var heldPage: HeldPage?
    var showsLines = false
    var asked: String?
    var review: DiffReviewPreferences {
        didSet {
            guard review != oldValue, !isFollowing else { return }
            isLed = false
            context.keep(review)
        }
    }
    private var isFollowing = false
    private var isLed = false
    var snapshot = DiffSnapshot(lines: [], isTruncated: false)
    var shown: Shown?
    var section: DiffFileSection?
    var linesPlace: UnsavedReviewComments.Place?
    var unsaved: UnsavedReviewComments
    private var repositories: [URL] = []
    private var commits: [GitCommitSummary] = []
    var workspace: URL?
    private var remoteLastTurn: ReviewLastTurn?
    private var isLoading = false
    private var isReadingAgain = false
    private var isMutating = false
    private var missedProblem: (scope: GitDiffScope, repository: String?, words: String)?
    private(set) var isStopped = false
    var isBeside: Bool?
    private var loadTask: Task<Void, Never>?
    private var ticket = 0
    private var generation = 0
    private var connected: Bool?
    private var isNotRepository = false

    init(source: Source, context: Context, log: QAEventLog) {
        self.source = source
        self.context = context
        self.log = log
        review = context.review
        unsaved = context.unsaved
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
        followChoice()
        followRewind()
    }

    func stop() {
        isStopped = true
        generation += 1
        ticket += 1
        loadTask?.cancel()
        loadTask = nil
        onState = { _, _ in }
        fileTasks.show(nil)
        codexChanges.stop()
        forgetLines()
        context.keepUnsaved(unsaved.takeAll(), true)
    }

    func forgetLines() {
        keepUnsaved()
        linesPlace = nil
        lines?.stop()
        lines = nil
        leaveMarkdown()
        showsLines = false
        diffSlot.child = nil
    }

    var headerActions: [FrameworkElement] { [refresh] }
    var onState: @MainActor (String?, Bool) -> Void = { _, _ in } {
        didSet { onState(headerState.words, headerState.isAlert) }
    }
    private var headerState: (words: String?, isAlert: Bool) = (nil, false) {
        didSet { onState(headerState.words, headerState.isAlert) }
    }

    private func make() {
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        refresh.click.addHandler { [weak self] _, _ in self?.load() }
        makeBar()
        problem.borderBrush = WindowsTheme.separator.brush
        problem.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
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
        bar.padding = Thickness(left: look.barSide, top: look.barAbove, right: look.barSide, bottom: look.barBelow)
        bar.borderBrush = WindowsTheme.separator.brush
        bar.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: look.barRule)
        SidebarStyle.columns(pickers, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        let inRow = look.isDesign ? [repositoryPicker, commitPicker] : [repositoryPicker, scopePicker, commitPicker]
        for (column, picker) in inRow.enumerated() {
            picker.button.horizontalAlignment = .left
            picker.button.margin = Thickness(left: 0, top: 0, right: Self.gap, bottom: 0)
            try? Grid.setColumn(picker.button, Int32(column))
            pickers.children.append(picker.button)
        }
        bar.children.append(pickers)
        try? Grid.setRow(bar, 1)
        view.children.append(bar)
        if let scopeBar {
            try? Grid.setColumnSpan(scopeBar.view, 2)
            bar.children.insertAt(0, scopeBar.view)
            pickers.margin = Thickness(left: 0, top: Self.gap, right: 0, bottom: 0)
            try? Grid.setRow(pickers, 1)
            return
        }
        changes.orientation = .horizontal
        changes.spacing = Self.gap
        changes.horizontalAlignment = .right
        for button in [stage, discard, unstage] {
            button.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        }
        for part in [waiting.stage, waiting.discard, waiting.unstage] { changes.children.append(part.view) }
        stage.click.addHandler { [weak self] _, _ in self?.perform(.stage) }
        unstage.click.addHandler { [weak self] _, _ in self?.perform(.unstage) }
        discard.click.addHandler { [weak self] _, _ in self?.askToDiscard() }
        try? Grid.setColumn(changes, 1)
        bar.children.append(changes)
        for element in [bar, pickers, changes] as [FrameworkElement] {
            element.sizeChanged.addHandler { [weak self] _, _ in self?.fitBar() }
        }
    }

    private func fitBar() {
        guard !look.isDesign, changes.visibility == .visible, bar.actualWidth > 0 else { return }
        let picked = [repositoryPicker, scopePicker, commitPicker].map(\.button).filter { $0.visibility == .visible }
            .reduce(0) { $0 + $1.actualWidth + Self.gap }
        let isBelow = picked + changes.actualWidth + bar.padding.left + bar.padding.right > bar.actualWidth
        changes.margin = Thickness(left: 0, top: isBelow ? 6 : 0, right: 0, bottom: 0)
        try? Grid.setRow(changes, isBelow ? 1 : 0)
        try? Grid.setColumn(changes, isBelow ? 0 : 1)
        try? Grid.setColumnSpan(changes, isBelow ? 2 : 1)
    }

    private func makeBody() {
        for height in [SidebarStyle.star, SidebarStyle.auto] {
            let row = RowDefinition()
            row.height = height
            body.rowDefinitions.append(row)
        }
        SidebarStyle.columns(body, [SidebarStyle.auto, SidebarStyle.star])
        listPlace.width = Self.listWidth + 1
        listPlace.borderBrush = WindowsTheme.separator.brush
        listPlace.borderThickness = Thickness(left: 0, top: 0, right: 1, bottom: 0)
        listPlace.child = fileList.view
        let fileArea = fileArea()
        try? Grid.setColumn(fileArea, 1)
        limited.visibility = .collapsed
        try? Grid.setRow(limited, 1)
        try? Grid.setColumnSpan(limited, 2)
        for element in [listPlace, fileArea, limited] as [UIElement] { body.children.append(element) }
        arrange(beside: false)
        if look.isDesign {
            body.background = DiffLineColors.card.brush
            body.borderBrush = WindowsTheme.quietEdge.brush
            body.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
            body.cornerRadius = ConversationStyle.corners(look.cardRadius)
            body.margin = Thickness(left: look.cardSide, top: 0, right: look.cardSide, bottom: look.cardBelow)
        }
        body.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.arrange(beside: self.body.actualWidth >= Self.besideWidth)
        }
        try? Grid.setRow(body, 4)
        view.children.append(body)
    }

    private func fileArea() -> Grid {
        let area = Grid()
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            area.rowDefinitions.append(row)
        }
        SidePanelParts.offerMenu(on: fileHead.view) { [weak self] in
            guard let self, let file = self.chosenFile else { return nil }
            return self.fileMenu(file)
        }
        fileNote.visibility = .collapsed
        for (row, element) in ([fileHead.view, fileNote, diffSlot] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(element, Int32(row))
            area.children.append(element)
        }
        return area
    }

    private func arrange(beside: Bool) {
        guard beside != isBeside else { return }
        isBeside = beside
        listPlace.visibility = beside ? .visible : .collapsed
        fileHead.arrange(besideList: beside)
        drawFiles()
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
        guard next != review, !isAway else { return drawBar() }
        review = next
        loadAnew()
    }

    private func loadAnew() {
        shown = nil
        snapshot = DiffSnapshot(lines: [], isTruncated: false)
        forgetLines()
        if isAway { showAway() } else { load() }
    }

    var isAway: Bool {
        guard case let .remote(model, _) = source else { return false }
        return connected == false || !model.isConnected
    }

    private static var awayWords: String { L10n.string("Available when reconnected") }

    private func showAway() {
        drawBar()
        showMessage(SidePanelParts.emptyState(title: L10n.string("Review"), detail: Self.awayWords, glyph: "\u{E8CD}"))
    }

    private func followChoice() {
        guard let kept = context.kept else { return }
        let current = generation
        let latest = withObservationTracking(kept) { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.followChoice()
            }
        }
        guard let latest, latest != review else { return }
        let before = review, repository = chosenRepository
        let next = before.following(latest, files: snapshot.files.map(\.path))
        follow(next)
        guard next.scope == before.scope, next.commit == before.commit, repository == chosenRepository else {
            isLed = true
            return loadAnew()
        }
        guard !snapshot.isEmpty, next.selectedPath != before.selectedPath || next.rendersMarkdown != before.rendersMarkdown
        else { return }
        if next.selectedPath != before.selectedPath { section = nil }
        drawFiles()
        drawDiff()
    }

    private func follow(_ next: DiffReviewPreferences) {
        isFollowing = true
        review = next
        isFollowing = false
    }

    private func settle(_ change: (inout DiffReviewPreferences) -> Void) {
        var next = review
        change(&next)
        if isLed { follow(next) } else { review = next }
    }

    nonisolated static func showsBar(isConnected: Bool, isNotRepository: Bool, offersLastTurn: @autoclosure () -> Bool) -> Bool {
        isConnected && (!isNotRepository || offersLastTurn())
    }

    private func drawBar() {
        bar.visibility = Self.showsBar(isConnected: !isAway || shown != nil, isNotRepository: isNotRepository,
                                       offersLastTurn: lastTurn.isOffered) ? .visible : .collapsed
        let isLastTurn = review.scope == .lastTurn
        let repository = isLastTurn ? nil : chosenRepository
        repositoryPicker.show(repository?.lastPathComponent, help: repository?.nativePath)
        scopePicker.show(review.scope.displayName)
        let commit = review.scope == .commit ? chosenCommit : nil
        commitPicker.show(commit.map(Self.title), help: commit?.subject)
        let offersChange = offersChange
        if let scopeBar {
            for picker in [repositoryPicker, scopePicker, commitPicker] { picker.hold(isAway) }
            pickers.visibility = repository == nil && commit == nil ? .collapsed : .visible
            scopeBar.show(review.scope, among: GitDiffScope.offered(includingLastTurn: lastTurn.isOffered), isHeld: isAway)
            scopeBar.showMore(offersChange && (review.scope == .unstaged || review.scope == .staged), or: refresh)
            scopeBar.show(snapshot)
            headerState = (isLoading && !isReadingAgain ? L10n.string("Loading") : nil, false)
            return
        }
        waiting.stage.view.visibility = offersChange && review.scope == .unstaged ? .visible : .collapsed
        waiting.discard.view.visibility = offersChange && review.scope == .unstaged && !snapshot.discardableFiles.isEmpty
            ? .visible : .collapsed
        waiting.unstage.view.visibility = offersChange && review.scope == .staged ? .visible : .collapsed
        for picker in [repositoryPicker, scopePicker, commitPicker] { picker.hold(isAway) }
        for part in [waiting.stage, waiting.discard, waiting.unstage] {
            part.show(isReady: isReadyToChange, reason: heldReason)
        }
        changes.visibility = offersChange && (review.scope == .unstaged || review.scope == .staged) ? .visible : .collapsed
        headerState = (isLoading && !isReadingAgain ? L10n.string("Loading") : shown == nil ? nil : snapshot.countsTitle, false)
        fitBar()
    }

    private func followRewind() {
        guard let scopeBar, let rewind = context.fileRewind, !isStopped else { return }
        let (offers, revision) = withObservationTracking {
            let actions = rewind()
            return (actions?.offersRewind == true, actions?.state.revision ?? [])
        } onChange: { [weak self] in
            Task { @MainActor in self?.followRewind() }
        }
        scopeBar.showRewind(offers, or: refresh)
        defer { rewindRevision = revision }
        if let rewindRevision, rewindRevision != revision { load(again: true) }
    }

    private func askToRewind() {
        guard let rewind = context.fileRewind else { return }
        FileRewindDialog.ask(.rewind, of: rewind, over: view, log: log) { [weak self] in
            guard let self, !self.isStopped else { return }
            _ = try? self.refresh.focus(.programmatic)
        }
    }

    private var offersChange: Bool {
        shown?.scope == review.scope && shown?.repository != nil && !snapshot.changeableFiles.isEmpty && !snapshot.isTruncated
    }

    private var heldReason: String? { reading.mutationUnavailableReason ?? (isAway ? Self.awayWords : nil) }
    private var isReadyToChange: Bool { (!isLoading || isReadingAgain) && !isMutating && heldReason == nil }

    private var offer: DiffScopeBar.Offer {
        guard offersChange else { return .init() }
        var changes: [DiffScopeBar.Change] = []
        func add(_ title: String, in scope: GitDiffScope, isBad: Bool = false, _ act: @escaping @MainActor () -> Void) {
            guard review.scope == scope else { return }
            changes.append(.init(title: title, isBad: isBad) { [weak self] in
                if let self, self.offersChange, self.isReadyToChange, self.review.scope == scope { act() }
            })
        }
        add(L10n.string("Stage all"), in: .unstaged) { [weak self] in self?.perform(.stage) }
        if !snapshot.discardableFiles.isEmpty {
            add(L10n.string("Discard changes"), in: .unstaged, isBad: true) { [weak self] in self?.askToDiscard() }
        }
        add(L10n.string("Unstage all"), in: .staged) { [weak self] in self?.perform(.unstage) }
        return .init(changes: changes, isReady: isReadyToChange, reason: heldReason)
    }

    private func showProblem(_ words: String?) {
        problem.child = words.map {
            PanelBand.make($0, glyph: ConversationStyle.Glyph.warning, size: ConversationStyle.calloutSize)
        }
        problem.visibility = words == nil ? .collapsed : .visible
    }

    private func followConnection() {
        guard case let .remote(model, taskID) = source else { return }
        let current = generation
        let (isConnected, isLit, offersChanges) = withObservationTracking {
            (model.isConnected, model.looksConnected, model.offersReviewChanges)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.followConnection()
            }
        }
        if offersChanges != (reading.mutationUnavailableReason == nil) {
            let remote = RemoteGitDiffReading(model: model, taskID: taskID)
            reading = remote
            remoteReading = remote
            if connected == isConnected { drawBar() }
        }
        if isLit || refresh.focusState == .unfocused { refresh.isEnabled = isLit }
        refresh.opacity = isLit ? 1 : 0.5
        guard isConnected != connected else { return }
        connected = isConnected
        if isConnected {
            load(again: shown != nil)
        } else {
            if isLoading, !isReadingAgain, snapshot.isEmpty { shown = nil }
            ticket += 1
            loadTask?.cancel()
            isLoading = false
            if shown == nil { showAway() } else { drawBar() }
        }
    }

    private func load(again: Bool = false) {
        guard !isStopped else { return }
        if case .remote = source, connected != true { return }
        if remoteReading == nil, review.scope == .lastTurn {
            if lastTurn.isOffered { return readTurn() }
            review.scope = .unstaged
        }
        startLoading(again: again)
        let current = ticket
        loadTask = Task { [weak self] in
            let isTurnKnown = await self?.read(current)
            if isTurnKnown == false { await self?.learnLastTurn(current) }
        }
    }

    private func startLoading(again: Bool = false) {
        ticket += 1
        loadTask?.cancel()
        isLoading = true
        isReadingAgain = again
        if !again { showProblem(nil) }
        if !again, shown == nil || snapshot.isEmpty { showMessage(SidePanelParts.loading(L10n.string("Loading diff…"), showsTitle: true)) }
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

    private func learnLastTurn(_ current: Int) async {
        guard ticket == current, !lastTurn.isOffered, let last = try? await remoteReading?.lastTurn(),
              ticket == current else { return }
        remoteLastTurn = last
        drawBar()
    }

    private func read(_ current: Int) async -> Bool {
        var isTurnKnown = remoteReading == nil
        do {
            if let remoteReading, review.scope == .lastTurn {
                let last = try await remoteReading.lastTurn()
                guard ticket == current else { return true }
                remoteLastTurn = last
                isTurnKnown = true
                if !lastTurn.isOffered { review.scope = .unstaged }
            }
            if review.scope == .lastTurn {
                let read = await DiffReviewReading.lastTurn(lastTurn.diff)
                guard ticket == current else { return true }
                show(read, as: Shown(scope: .lastTurn, repository: nil, root: nil))
                return true
            }
            let (workspace, found) = try await folders()
            guard ticket == current, !Task.isCancelled else { return true }
            self.workspace = workspace
            repositories = found
            var next = review
            let repository = next.resolveRepository(among: found, workspaceURL: workspace)
            let read = try await DiffReviewReading.read(next, in: repository, using: reading) { listed in
                guard ticket == current else { return }
                commits = listed
                drawBar()
            }
            guard ticket == current else { return true }
            next.commit = read.commit
            settle {
                $0.repositoryPath = next.repositoryPath
                $0.commit = next.commit
            }
            show(read, as: Shown(scope: next.scope, repository: repository, root: read.root ?? repository, target: read.target))
        } catch is CancellationError {
            return true
        } catch {
            guard ticket == current, !Task.isCancelled else { return true }
            if isAway { return true }
            show(error)
        }
        return isTurnKnown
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
        section = nil
        guard snapshot.files.contains(where: { $0.path == path }) else { return }
        drawFiles()
        drawDiff()
    }

    private func folders() async throws -> (workspace: URL, repositories: [URL]) {
        if case let .local(workspace, roots) = source {
            return (workspace, roots.isEmpty ? [] : try await reading.repositories(containing: [workspace] + roots))
        }
        guard let remoteReading else { throw RemoteError(.unavailable) }
        return try await remoteReading.folders()
    }

    func takeKeyboard() -> Bool { (try? refresh.focus(.programmatic)) == true }

    private var changeHasKeyboard: Bool { [stage, discard, unstage].contains { $0.focusState != .unfocused } }

    private func perform(_ action: GitMutation, frozen: GitDiscardRequest? = nil, hadKeyboard: Bool = false) {
        guard reading.mutationUnavailableReason == nil, !isMutating,
              let root = frozen?.workspaceURL ?? shown?.repository else { return }
        let expected = frozen?.snapshot ?? snapshot
        if hadKeyboard || changeHasKeyboard { _ = try? refresh.focus(.programmatic) }
        isMutating = true
        missedProblem = nil
        showProblem(nil)
        drawBar()
        let scope = review.scope, repository = review.repositoryPath
        Task { [reading, log] in
            var words: String?
            do {
                try await reading.mutate(action, workspaceURL: root, expected: expected)
            } catch {
                words = error.localizedDescription
            }
            log.write("review: \(action) \(words.map { QAEventLog.masked($0) } ?? "done")")
            isMutating = false
            context.changed()
            guard !isStopped else { return }
            let isSameRepository = review.repositoryPath == repository
            if let words {
                missedProblem = (scope, repository, words)
                if isAway {
                    if isSameRepository, review.scope == scope { showProblem(words) }
                    return drawBar()
                }
                if isSameRepository, review.scope == scope { return load() }
            } else if isSameRepository, review.scope != .commit, review.scope != .lastTurn {
                return load()
            }
            drawBar()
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

    private func followLastTurnOffer() {
        let current = ticket
        _ = withObservationTracking { lastTurn.isOffered } onChange: { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, self.ticket == current else { return }
                self.followLastTurnOffer()
            }
        }
        drawBar()
    }

    private func show(_ error: any Error) {
        shown = nil
        snapshot = DiffSnapshot(lines: [], isTruncated: false)
        isLoading = false
        isReadingAgain = false
        showProblem(nil)
        isNotRepository = (error as? GitDiffServiceError) == .notARepository
        drawBar()
        if isNotRepository {
            followLastTurnOffer()
            log.write("review: not a repository")
            showMessage(SidePanelParts.emptyState(
                title: L10n.string("Changes need a Git repository"),
                detail: L10n.string("None was found for this task, or its folder couldn’t be reached."), glyph: nil))
            return
        }
        log.write("review: unavailable")
        headerState = (L10n.string("Unavailable"), true)
        let state = SidePanelParts.emptyState(title: L10n.string("Diff unavailable"), detail: error.localizedDescription,
                                              glyph: ConversationStyle.Glyph.warning)
        let retry = ConversationStyle.grayButton(L10n.string("Refresh")) { [weak self] in
            guard let self else { return }
            if KeptKeyboard(in: self.message) != nil { _ = self.takeKeyboard() }
            self.load()
        }
        retry.horizontalAlignment = .center
        state.children.append(retry)
        showMessage(state)
    }

    private func showMessage(_ element: UIElement) {
        body.visibility = .collapsed
        message.child = element
        message.visibility = .visible
    }

    private func show(_ read: DiffReviewReading, as shown: Shown) {
        let isNew = isLoading, before = self.shown
        let isSame = isReadingAgain && before?.isSame(as: shown) == true && snapshot == read.snapshot
        if isReadingAgain, !isSame { showProblem(nil) }
        isReadingAgain = false
        if shown.scope != .lastTurn { isNotRepository = false }
        self.shown = shown
        snapshot = read.snapshot
        isLoading = false
        if let missed = missedProblem, missed.scope == review.scope, missed.repository == review.repositoryPath {
            missedProblem = nil
            showProblem(missed.words)
        }
        log.write("review: \(snapshot.fileCount) files, \(shown.scope.rawValue)")
        drawBar()
        guard !isSame else {
            if review.rendersMarkdown == true, shownMarkdown == nil, !snapshot.isEmpty { drawDiff() }
            return
        }
        guard !snapshot.isEmpty else {
            fileTasks.show(nil)
            forgetLines()
            dropCommentsOnMissingFiles()
            showMessage(SidePanelParts.emptyState(title: read.emptyTitle ?? shown.scope.emptyTitle, detail: nil, glyph: nil))
            return
        }
        message.child = nil
        message.visibility = .collapsed
        body.visibility = .visible
        limited.visibility = snapshot.isTruncated ? .visible : .collapsed
        let files = snapshot.files.map(\.path)
        if let path = context.kept?().flatMap({ review.fileToTake(from: $0, files: files) }) {
            var next = review
            next.selectedPath = path
            follow(next)
            section = nil
        }
        if !snapshot.files.contains(where: { $0.path == review.selectedPath }) {
            settle { $0.selectedPath = snapshot.files.first?.path }
        }
        drawFiles()
        drawDiff(isNew: isNew)
        dropCommentsOnMissingFiles()
    }
}

extension DiffReviewPreferences {
    func following(_ other: Self, files: [String]) -> Self {
        guard !files.isEmpty, other.scope == scope, other.commit == commit, other.repositoryPath == repositoryPath,
              !files.contains(where: { $0 == other.selectedPath }) else { return other }
        var next = other
        next.selectedPath = selectedPath
        return next
    }

    func fileToTake(from other: Self, files: [String]) -> String? {
        guard other.scope == scope, other.commit == commit, other.repositoryPath == repositoryPath,
              let path = other.selectedPath, path != selectedPath, files.contains(path) else { return nil }
        return path
    }
}
