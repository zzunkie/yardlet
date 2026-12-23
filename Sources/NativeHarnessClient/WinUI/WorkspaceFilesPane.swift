import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class WorkspaceFilesPane {
    enum Source {
        case local(workspace: URL)
        case remote(RemoteHostModel, taskID: String)
    }

    static let listedLimit = 400
    static let previewLineLimit = 3_000
    static let previewCharacterLimit = 400_000

    let view = Grid()
    private let source: Source
    private let log: QAEventLog
    private let state: WorkspaceFilesState
    private let search = TextBox()
    private let list = StackPanel()
    private let listScroller = ScrollViewer()
    private let fileSlot = Border()
    private let message = Border()
    private var generation = 0
    private var drawn: Drawn?
    private var listedKey: ListedKey?
    private var connected: Bool?
    private var indexTask: Task<Void, Never>?
    private var isStopped = false
    private var shown: ShownFile?

    private struct ListedKey: Equatable {
        let paths: [String]
        let isLimited: Bool
        let query: String
    }

    private let openPage: (@MainActor (URL) -> Void)?

    private struct Drawn: Equatable {
        enum Place: Equatable {
            case unavailable(String), indexing, list, loading, file(UUID), media(String), fileError(String)
        }
        let place: Place
    }

    init(source: Source, log: QAEventLog, openPage: (@MainActor (URL) -> Void)? = nil,
         onClose: @escaping @MainActor () -> Void) {
        self.source = source
        self.openPage = openPage
        self.log = log
        switch source {
        case .local:
            state = WorkspaceFilesState()
        case let .remote(model, taskID):
            let state = WorkspaceFilesState(preferences: model.files.panel(for: taskID),
                                            provider: RemoteWorkspaceFiles(model: model, taskID: taskID))
            state.onChange = { [weak files = model.files, weak state] in
                guard let files, let state else { return }
                files.keep(state.preferences, for: taskID)
            }
            self.state = state
        }
        make(onClose: onClose)
        follow()
        loadIndex(force: false)
    }

    func stop() {
        isStopped = true
        generation += 1
        indexTask?.cancel()
        indexTask = nil
    }

    private var workspace: URL {
        switch source {
        case let .local(workspace): workspace
        case let .remote(_, taskID):
            state.resolvedWorkspace
                ?? URL(string: "yardlet-remote://files/" + (taskID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? taskID))
                ?? URL(filePath: "/")
        }
    }

    func open(_ url: URL) {
        state.open(url, in: workspace)
        log.write("files: opening \(url.lastPathComponent)")
        if let document = state.document, drawn?.place == .file(document.id) { showRequestedLine() }
    }

    private func loadIndex(force: Bool) {
        guard !isStopped else { return }
        if case .remote = source, connected != true { return }
        indexTask?.cancel()
        let state = state
        let workspace = workspace
        indexTask = Task { [weak self] in
            await state.loadIndex(in: workspace, force: force)
            guard let self, !Task.isCancelled, !self.isStopped else { return }
            self.log.write("files: \(state.index.paths.count)")
            if force, let path = state.preferences.selectedPath {
                state.open(WorkspaceFileLocation(relativePath: path), in: self.workspace, refresh: true)
            } else {
                state.restore(in: self.workspace)
            }
        }
    }

    private func make(onClose: @escaping @MainActor () -> Void) {
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        let refresh = ComposerParts.iconButton(ConversationStyle.Glyph.sync, name: L10n.string("Refresh"),
                                               foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        refresh.click.addHandler { [weak self] _, _ in self?.loadIndex(force: true) }
        view.children.append(SidePanelParts.toolbar(title: L10n.string("Files"), trailing: [refresh], onClose: onClose))

        search.placeholderText = L10n.string("Find files")
        search.text = state.preferences.query
        search.fontSize = 12
        search.margin = Thickness(left: 10, top: 8, right: 10, bottom: 6)
        try? AutomationProperties.setName(search, L10n.string("Find files"))
        search.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            let query = self.search.text
            if self.state.preferences.query != query { self.state.preferences.query = query }
            if self.state.preferences.selectedPath != nil { self.state.showPicker() }
        }
        try? Grid.setRow(search, 1)
        view.children.append(search)

        list.padding = Thickness(left: 6, top: 0, right: 6, bottom: 8)
        listScroller.content = list
        listScroller.verticalScrollBarVisibility = .auto
        listScroller.horizontalScrollBarVisibility = .disabled
        try? Grid.setRow(listScroller, 2)
        view.children.append(listScroller)
        try? Grid.setRow(fileSlot, 2)
        view.children.append(fileSlot)
        try? Grid.setRow(message, 2)
        view.children.append(message)
        try? AutomationProperties.setName(view, L10n.string("Files"))
    }

    private func follow() {
        generation += 1
        let current = generation
        let (place, isConnected): (Drawn.Place, Bool) = withObservationTracking {
            if case let .remote(model, _) = source, !model.isConnected {
                return (.unavailable(L10n.string("Available when reconnected")), false)
            }
            return (currentPlace(), true)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        let reconnected = connected == false && isConnected
        connected = isConnected
        if reconnected { loadIndex(force: true) }
        draw(Drawn(place: place))
    }

    private func currentPlace() -> Drawn.Place {
        if let path = state.preferences.selectedPath {
            if let document = state.document, document.path == path { return .file(document.id) }
            if state.media != nil { return .media(path) }
            if let error = state.fileError { return .fileError(error) }
            return .loading
        }
        if let error = state.indexError { return .unavailable(error) }
        if state.isIndexing && state.index.paths.isEmpty { return .indexing }
        _ = state.index.paths.count
        _ = state.preferences.query
        return .list
    }

    private func draw(_ next: Drawn) {
        let changed = next != drawn
        drawn = next
        switch next.place {
        case let .unavailable(error):
            guard changed else { return }
            showOnly(message)
            message.child = SidePanelParts.emptyState(title: L10n.string("Files unavailable"), detail: error,
                                                      glyph: "\u{E8B7}")
        case .indexing:
            guard changed else { return }
            showOnly(message)
            message.child = SidePanelParts.loading(L10n.string("Loading…"))
        case .list:
            showOnly(listScroller)
            drawList()
        case .loading:
            guard changed else { return }
            showOnly(fileSlot)
            fileSlot.child = fileFrame(path: state.preferences.selectedPath ?? "", notice: nil,
                                       body: SidePanelParts.loading(L10n.string("Loading…")))
        case let .media(path):
            guard changed else { return }
            showOnly(fileSlot)
            fileSlot.child = fileFrame(path: path, notice: nil,
                                       body: SidePanelParts.emptyState(title: L10n.string("Preview unavailable for this file"),
                                                                       detail: nil, glyph: "\u{E8A5}"))
        case let .fileError(error):
            guard changed else { return }
            showOnly(fileSlot)
            fileSlot.child = fileFrame(path: state.preferences.selectedPath ?? "", notice: nil,
                                       body: SidePanelParts.emptyState(title: error, detail: nil, glyph: "\u{E8A5}"))
        case .file:
            guard changed, let document = state.document else { return }
            showOnly(fileSlot)
            fileSlot.child = preview(document)
            log.write("files preview: \(document.path)")
            showRequestedLine()
        }
    }

    private func showOnly(_ element: UIElement) {
        listScroller.visibility = element === listScroller ? .visible : .collapsed
        fileSlot.visibility = element === fileSlot ? .visible : .collapsed
        message.visibility = element === message ? .visible : .collapsed
        if element !== fileSlot { fileSlot.child = nil }
    }

    private func drawList() {
        let key = ListedKey(paths: state.index.paths, isLimited: state.index.isLimited, query: state.preferences.query)
        guard key != listedKey else { return }
        listedKey = key
        list.children.clear()
        let matches = state.matches
        guard !matches.isEmpty else {
            let empty = SidePanelParts.notice(L10n.string("No files found"))
            empty.horizontalAlignment = .center
            list.children.append(empty)
            return
        }
        for path in matches.prefix(Self.listedLimit) {
            let row = SidePanelParts.row(SidePanelParts.path(path), name: path, isSelected: false) { [weak self] in
                guard let self else { return }
                self.state.open(WorkspaceFileLocation(relativePath: path), in: self.workspace)
            }
            list.children.append(row)
        }
        if state.index.isLimited || matches.count > Self.listedLimit {
            list.children.append(SidePanelParts.notice(L10n.string("File list is limited")))
        }
    }

    private func webPage(_ path: String) -> URL? {
        guard case let .local(workspace) = source, !path.isEmpty else { return nil }
        return WorkspaceFileLocation.webPage(WorkspaceFileLocation.url(for: path, in: workspace), in: workspace)
    }

    private func fileFrame(path: String, notice: String?, body: UIElement) -> Grid {
        let grid = Grid()
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            grid.rowDefinitions.append(row)
        }
        let header = Grid()
        SidebarStyle.columns(header, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        header.columnSpacing = 4
        header.margin = Thickness(left: 6, top: 0, right: 10, bottom: 4)
        let back = ComposerParts.iconButton(ConversationStyle.Glyph.chevronLeft, name: L10n.string("Back"), size: 11,
                                            foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        back.click.addHandler { [weak self] _, _ in self?.state.showPicker() }
        header.children.append(back)
        let name = SidePanelParts.path(path)
        try? Grid.setColumn(name, 1)
        header.children.append(name)
        if let openPage, let page = webPage(path) {
            let show = ComposerParts.iconButton("\u{E774}", name: L10n.string("Open in the browser panel"), size: 12,
                                                foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
            show.click.addHandler { _, _ in openPage(page) }
            try? Grid.setColumn(show, 2)
            header.children.append(show)
        }
        grid.children.append(header)
        if let notice {
            let line = SidePanelParts.notice(notice)
            line.margin = Thickness(left: 12, top: 0, right: 12, bottom: 6)
            try? Grid.setRow(line, 1)
            grid.children.append(line)
        }
        let content = Border()
        content.child = body
        try? Grid.setRow(content, 2)
        grid.children.append(content)
        return grid
    }

    private func showRequestedLine() {
        guard let shown, let wanted = state.requestedLocation else { return }
        state.didNavigate(state.navigationID)
        shown.mark.visibility = .collapsed
        guard let line = wanted.line, line <= shown.lines else { return }
        shown.wanted = line
        shown.place()
        log.write("files: at line \(line)")
    }

    private func preview(_ document: WorkspaceFileDocument) -> Grid {
        let excerpt = WorkspaceFilePreviewExcerpt(document.text, lineLimit: Self.previewLineLimit,
                                                  characterLimit: Self.previewCharacterLimit)
        let notice: String? = document.isPartial ? L10n.string("Large file: only its beginning is shown")
            : document.isLossy ? L10n.string("Not UTF-8: what doesn't decode shows as �, not editable here") : nil
        let numbers = SidePanelParts.code((1...max(1, excerpt.lineCount)).map(String.init).joined(separator: "\n"),
                                          tone: .tertiary)
        numbers.textAlignment = .right
        numbers.verticalAlignment = .top
        numbers.minWidth = 28
        let text = SidePanelParts.code(excerpt.text.isEmpty ? " " : excerpt.text, tone: .primary)
        text.isTextSelectionEnabled = true
        text.verticalAlignment = .top
        let columns = ConversationStyle.row([numbers, text], spacing: 12)
        columns.padding = Thickness(left: 10, top: ShownFile.top, right: 16, bottom: 12)
        let stack = StackPanel(), lines = Grid(), mark = Border()
        mark.background = WindowsTheme.accent.brush
        mark.opacity = 0.18
        mark.verticalAlignment = .top
        mark.visibility = .collapsed
        lines.children.append(mark)
        lines.children.append(columns)
        stack.children.append(lines)
        if excerpt.hiddenLineCount > 0 {
            stack.children.append(SidePanelParts.notice(L10n.format("%lld more lines", Int64(excerpt.hiddenLineCount))))
        }
        let scroller = ScrollViewer()
        scroller.horizontalScrollBarVisibility = .auto
        scroller.horizontalScrollMode = .enabled
        scroller.verticalScrollBarVisibility = .auto
        scroller.content = stack
        try? AutomationProperties.setName(scroller, document.path)
        shown = ShownFile(scroller: scroller, text: text, mark: mark, lines: excerpt.lineCount)
        return fileFrame(path: document.path, notice: notice, body: scroller)
    }
}

@MainActor
private final class ShownFile {
    static let top = 4.0
    let scroller: ScrollViewer
    let text: TextBlock
    let mark: Border
    let lines: Int
    var wanted: Int?

    init(scroller: ScrollViewer, text: TextBlock, mark: Border, lines: Int) {
        self.scroller = scroller
        self.text = text
        self.mark = mark
        self.lines = lines
        text.sizeChanged.addHandler { [weak self] _, _ in self?.place() }
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.place() }
    }

    func place() {
        guard let wanted, text.actualHeight > 0, scroller.actualHeight > 0 else { return }
        self.wanted = nil
        let height = text.actualHeight / Double(max(1, lines)), top = Self.top + Double(wanted - 1) * height
        mark.height = height
        mark.margin = Thickness(left: 0, top: top, right: 0, bottom: 0)
        mark.visibility = .visible
        _ = try? scroller.changeView(nil, max(0, top - scroller.actualHeight / 3), nil, true)
    }
}

private struct WorkspaceFilePreviewExcerpt {
    let text: String
    let lineCount: Int
    let hiddenLineCount: Int

    init(_ source: String, lineLimit: Int, characterLimit: Int) {
        let bytes = source.utf8
        var newlines = 0
        var lastNewline: String.Index?
        var index = bytes.startIndex
        var read = 0
        while index < bytes.endIndex, newlines < lineLimit, read < characterLimit {
            if bytes[index] == 10 {
                newlines += 1
                lastNewline = index
            }
            read += 1
            index = bytes.index(after: index)
        }
        guard index < bytes.endIndex else {
            let whole = source.hasSuffix("\n") ? String(source.dropLast()) : source
            text = whole
            lineCount = whole.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
            hiddenLineCount = 0
            return
        }
        let cut = lastNewline ?? index
        text = String(decoding: bytes[..<cut], as: UTF8.self)
        lineCount = max(1, newlines)
        let rest = lastNewline.map { bytes[bytes.index(after: $0)...] } ?? bytes[index...]
        let breaks = rest.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
        hiddenLineCount = max(1, breaks + (rest.last == 10 ? 0 : 1))
    }
}
