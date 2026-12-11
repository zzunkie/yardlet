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

    static let shownLineLimit = 2_000
    static let scopes: [GitDiffScope] = [.unstaged, .staged]

    let view = Grid()
    private let source: Source
    private let log: QAEventLog
    private let reading: any GitDiffReading
    private let remoteReading: RemoteGitDiffReading?
    private let scopeRow = StackPanel()
    private let fileList = StackPanel()
    private let fileScroller = ScrollViewer()
    private let diffSlot = Border()
    private let body = Grid()
    private let message = Border()
    private var review = DiffReviewPreferences()
    private var snapshot: DiffSnapshot?
    private var loadTask: Task<Void, Never>?
    private var ticket = 0
    private var generation = 0
    private var connected: Bool?

    init(source: Source, log: QAEventLog, onClose: @escaping @MainActor () -> Void) {
        self.source = source
        self.log = log
        switch source {
        case .local:
            reading = GitDiffService()
            remoteReading = nil
        case let .remote(model, taskID):
            let remote = RemoteGitDiffReading(model: model, taskID: taskID)
            reading = remote
            remoteReading = remote
        }
        make(onClose: onClose)
        if case .remote = source { followConnection() } else { load() }
    }

    func stop() {
        generation += 1
        ticket += 1
        loadTask?.cancel()
        loadTask = nil
    }

    private func make(onClose: @escaping @MainActor () -> Void) {
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        let refresh = ComposerParts.iconButton(ConversationStyle.Glyph.sync, name: L10n.string("Refresh"),
                                               foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        refresh.click.addHandler { [weak self] _, _ in self?.load() }
        let toolbar = SidePanelParts.toolbar(title: L10n.string("Review"), trailing: [scopeRow, refresh],
                                             onClose: onClose)
        view.children.append(toolbar)
        scopeRow.orientation = .horizontal
        scopeRow.spacing = 2
        scopeRow.verticalAlignment = .center
        drawScopes()

        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            body.rowDefinitions.append(row)
        }
        fileScroller.content = fileList
        fileScroller.maxHeight = 196
        fileScroller.verticalScrollBarVisibility = .auto
        fileScroller.horizontalScrollBarVisibility = .disabled
        fileList.padding = Thickness(left: 6, top: 4, right: 6, bottom: 6)
        body.children.append(fileScroller)
        let rule = SidePanelParts.rule()
        try? Grid.setRow(rule, 1)
        body.children.append(rule)
        try? Grid.setRow(diffSlot, 2)
        body.children.append(diffSlot)
        try? Grid.setRow(body, 1)
        view.children.append(body)
        try? Grid.setRow(message, 1)
        view.children.append(message)
        try? AutomationProperties.setName(view, L10n.string("Review"))
    }

    private func drawScopes() {
        scopeRow.children.clear()
        for scope in Self.scopes {
            let button = SidePanelParts.segment(scope.displayName, isOn: review.scope == scope) { [weak self] in
                guard let self, self.review.scope != scope else { return }
                self.review.scope = scope
                self.drawScopes()
                self.load()
            }
            scopeRow.children.append(button)
        }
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
        if isConnected {
            load()
        } else {
            ticket += 1
            loadTask?.cancel()
            showMessage(SidePanelParts.emptyState(title: L10n.string("Review"),
                                                  detail: L10n.string("Available when reconnected"), glyph: "\u{E8CD}"))
        }
    }

    private func load() {
        if case .remote = source, connected != true { return }
        ticket += 1
        let current = ticket
        loadTask?.cancel()
        if snapshot == nil { showMessage(SidePanelParts.loading(L10n.string("Loading diff…"))) }
        let scope = review.scope
        let source = source
        let reading = reading
        let remoteReading = remoteReading
        let initial = review
        loadTask = Task { [weak self] in
            var preferences = initial
            do {
                let (workspace, roots) = try await Self.workspace(of: source, remote: remoteReading)
                let found = roots.isEmpty ? [] : try await reading.repositories(containing: [workspace] + roots)
                try Task.checkCancellation()
                let repository = preferences.resolveRepository(among: found, workspaceURL: workspace)
                let target: GitDiffTarget = scope == .staged ? .staged : .unstaged
                let result = try await reading.load(workspaceURL: repository, target: target)
                try Task.checkCancellation()
                guard let self, self.ticket == current else { return }
                self.review.repositoryPath = preferences.repositoryPath
                self.show(result)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.ticket == current, !Task.isCancelled else { return }
                self.show(error)
            }
        }
    }

    private static func workspace(of source: Source, remote: RemoteGitDiffReading?) async throws -> (URL, [URL]) {
        switch source {
        case let .local(workspace, roots):
            return (workspace, roots)
        case .remote:
            guard let remote else { throw RemoteError(.unavailable) }
            let context = try await remote.context()
            guard let workspace = context.workspace, !workspace.isEmpty else { throw RemoteError(.unavailable) }
            return (URL(filePath: workspace), (context.additionalRoots ?? []).map { URL(filePath: $0) })
        }
    }

    private func show(_ error: any Error) {
        snapshot = nil
        if (error as? GitDiffServiceError) == .notARepository {
            log.write("review: not a repository")
            showMessage(SidePanelParts.emptyState(title: L10n.string("Changes need a Git repository"), detail: nil,
                                                  glyph: "\u{E8B7}"))
            return
        }
        log.write("review: unavailable")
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

    private func show(_ result: DiffSnapshot) {
        snapshot = result
        log.write("review: \(result.fileCount) files")
        guard !result.isEmpty else {
            showMessage(SidePanelParts.emptyState(title: review.scope.emptyTitle, detail: nil, glyph: "\u{E73E}"))
            return
        }
        message.child = nil
        message.visibility = .collapsed
        body.visibility = .visible
        if !result.files.contains(where: { $0.path == review.selectedPath }) {
            review.selectedPath = result.files.first?.path
        }
        drawFiles(result)
        drawDiff()
    }

    private func drawFiles(_ result: DiffSnapshot) {
        fileList.children.clear()
        for file in result.files {
            fileList.children.append(fileRow(file, isSelected: file.path == review.selectedPath))
        }
        if result.isTruncated {
            fileList.children.append(SidePanelParts.notice(L10n.string("Diff preview truncated at 2 MiB")))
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
            guard let self, let snapshot = self.snapshot, self.review.selectedPath != file.path else { return }
            self.review.selectedPath = file.path
            self.drawFiles(snapshot)
            self.drawDiff()
        }
        return button
    }

    private func drawDiff() {
        guard let file = snapshot?.files.first(where: { $0.path == review.selectedPath }) else {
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
