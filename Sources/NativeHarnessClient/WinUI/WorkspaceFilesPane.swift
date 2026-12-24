import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class WorkspaceFilesPane {
    enum Source {
        case explorer(workspace: URL, WorkspaceFilesState, open: @MainActor (URL) -> Void)
        case file(workspace: URL, WorkspaceFilesState, open: @MainActor (URL) -> Void, list: @MainActor () -> Void)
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
    private let refresh = SidePanelParts.headerButton(ConversationStyle.Glyph.sync, "Refresh")
    private let saving = Button()
    private let discard = SidePanelParts.headerButton("\u{E7A7}", "Discard changes")
    private let problem = Border()
    private var edits: Edits?
    private var editor: FileEditor?
    private var wantsKeyboard = false
    private var wanted: WorkspaceFileLocation?
    private var hasIndexed = false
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
    private let fileTasks: FileTasksRow
    private var fileTasksPlace: Border?

    private struct Edits: Equatable {
        var isDirty = false
        var canSave = false
        var isSaving = false
        var error: String?
    }

    private struct ListedKey: Equatable {
        let paths: [String]
        let isLimited: Bool
        let query: String
    }

    private let openPage: (@MainActor (URL) -> Void)?

    private struct Drawn: Equatable {
        enum Place: Equatable {
            case unavailable(String), indexing, list, loading, file(UUID, WorkspaceFileView), media(String), fileError(String)
        }
        let place: Place
    }

    init(source: Source, log: QAEventLog, openPage: (@MainActor (URL) -> Void)? = nil, fileTasks: FileTaskServices? = nil) {
        self.fileTasks = FileTasksRow(fileTasks, log: log)
        self.fileTasks.view.padding = Thickness(left: 10, top: 0, right: 10, bottom: 6)
        self.source = source
        self.openPage = openPage
        self.log = log
        switch source {
        case let .explorer(_, state, _), let .file(_, state, _, _):
            self.state = state
        case let .remote(model, taskID):
            let state = WorkspaceFilesState(preferences: model.files.panel(for: taskID),
                                            provider: RemoteWorkspaceFiles(model: model, taskID: taskID))
            state.onChange = { [weak files = model.files, weak state] in
                guard let files, let state else { return }
                files.keep(state.preferences, for: taskID)
            }
            self.state = state
        }
        make()
        follow()
        load(force: false)
    }

    var headerActions: [FrameworkElement] { [saving, discard, refresh] }

    func stop() {
        isStopped = true
        generation += 1
        indexTask?.cancel()
        indexTask = nil
        fileTasks.show(nil)
    }

    private var workspace: URL {
        switch source {
        case let .explorer(workspace, _, _), let .file(workspace, _, _, _): workspace
        case let .remote(_, taskID):
            state.resolvedWorkspace
                ?? URL(string: "yardlet-remote://files/" + (taskID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? taskID))
                ?? URL(filePath: "/")
        }
    }

    private var showsList: Bool {
        if case .file = source { false } else { true }
    }

    func open(_ location: WorkspaceFileLocation) {
        wanted = location
        if hasIndexed { openWanted() }
    }

    private func openWanted() {
        guard let location = wanted else { return state.restore(in: workspace) }
        wanted = nil
        let path = RemoteFileReference.path(location.relativePath, in: state.resolvedWorkspace)
        log.write("files: opening \(URL(filePath: path).lastPathComponent)")
        state.open(WorkspaceFileLocation(relativePath: path, line: location.line, column: location.column), in: workspace)
    }

    private func open(_ url: URL) {
        switch source {
        case let .explorer(_, _, open), let .file(_, _, open, _): open(url)
        case .remote: state.open(url, in: workspace)
        }
    }

    private func load(force: Bool) {
        guard !isStopped else { return }
        guard showsList else {
            if force, let path = state.preferences.selectedPath {
                state.open(WorkspaceFileLocation(relativePath: path), in: workspace, refresh: true)
            } else {
                state.restore(in: workspace)
            }
            return
        }
        if case .remote = source, connected != true { return }
        indexTask?.cancel()
        let state = state
        let workspace = workspace
        indexTask = Task { [weak self] in
            await state.loadIndex(in: workspace, force: force)
            guard let self, !Task.isCancelled, !self.isStopped else { return }
            self.hasIndexed = true
            self.log.write("files: \(state.index.paths.count)")
            guard case .remote = self.source else { return }
            if force, let path = state.preferences.selectedPath {
                state.open(WorkspaceFileLocation(relativePath: path), in: self.workspace, refresh: true)
            } else {
                self.openWanted()
            }
        }
    }

    private func make() {
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        refresh.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            if self.edits?.isDirty == true { self.askToDiscard() } else { self.load(force: true) }
        }
        ComposerParts.styleFlat(saving, rest: WindowsTheme.selectedFill.brush)
        saving.height = ComposerParts.controlHeight
        saving.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        saving.content = ComposerParts.label(L10n.string("Save"), size: 12, color: WindowsTheme.text)
        try? AutomationProperties.setName(saving, L10n.string("Save"))
        try? ToolTipService.setToolTip(saving, L10n.string("Save") + " (Ctrl+S)")
        saving.click.addHandler { [weak self] _, _ in self?.save() }
        discard.click.addHandler { [weak self] _, _ in self?.askToDiscard() }
        problem.background = WindowsTheme.subtleFill.brush
        try? Grid.setRow(problem, 1)
        view.children.append(problem)
        show(Edits())
        search.placeholderText = L10n.string("Find files")
        search.text = state.preferences.query
        search.fontSize = 12
        search.margin = Thickness(left: 10, top: 8, right: 10, bottom: 6)
        try? AutomationProperties.setName(search, L10n.string("Find files"))
        search.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            let query = self.search.text
            if self.state.preferences.query != query { self.state.preferences.query = query }
            if case .remote = self.source, self.state.preferences.selectedPath != nil { self.state.showPicker() }
        }
        search.visibility = showsList ? .visible : .collapsed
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

    private func show(_ next: Edits) {
        guard next != edits else { return }
        edits = next
        saving.visibility = next.isDirty ? .visible : .collapsed
        saving.isEnabled = next.canSave
        discard.visibility = saving.visibility
        discard.isEnabled = !next.isSaving
        editor?.box.isReadOnly = next.isSaving
        problem.child = next.error.map {
            let words = SidePanelParts.notice($0)
            words.foreground = ComposerParts.red.brush
            words.isTextSelectionEnabled = true
            return words
        }
        problem.visibility = next.error == nil ? .collapsed : .visible
    }

    private func save() {
        editor?.edited()
        guard state.isDirty, edits?.canSave == true, let path = state.document?.path else { return }
        Task { [state, workspace, log] in
            await state.save(in: workspace)
            log.write(state.saveError == nil ? "files: saved \(path)" : "files: not saved \(path)")
        }
    }

    private func askToDiscard() {
        AgentParts.confirm(L10n.string("Discard unsaved changes?"), state.document?.path ?? "",
                           action: L10n.string("Discard changes"), over: view) { [weak self] in
            guard let self else { return }
            self.log.write("files: edits discarded")
            self.state.discard(in: self.workspace)
            self.takeKeyboard()
        }
    }

    private func follow() {
        generation += 1
        let current = generation
        let (place, isConnected, edits): (Drawn.Place, Bool, Edits) = withObservationTracking {
            if case let .remote(model, _) = source, !model.isConnected {
                return (.unavailable(L10n.string("Available when reconnected")), false, Edits())
            }
            return (currentPlace(), true, currentEdits())
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        let reconnected = connected == false && isConnected
        connected = isConnected
        if reconnected { load(force: true) }
        draw(Drawn(place: place))
        show(edits)
        if let document = state.document { editor?.color(document) }
    }

    private func currentEdits() -> Edits {
        guard !isExplorer, state.document != nil else { return Edits() }
        return Edits(isDirty: state.isDirty, canSave: state.canEdit, isSaving: state.isSaving, error: state.saveError)
    }

    private func currentPlace() -> Drawn.Place {
        if !isExplorer, let path = state.preferences.selectedPath {
            if let document = state.document, document.path == path {
                return .file(document.id, state.previewKind == nil ? .source : state.fileView)
            }
            if state.media != nil { return .media(path) }
            if let error = state.fileError { return .fileError(error) }
            return .loading
        }
        guard showsList else { return state.fileError.map(Drawn.Place.fileError) ?? .loading }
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
        case let .media(path): fileTasks.show(localFile(path))
        case .file: fileTasks.show(state.document.flatMap { localFile($0.path) })
        default: fileTasks.show(nil)
        }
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
            fileSlot.child = fileFrame(path: path, notice: nil, body: media(path))
            log.write("files preview: \(path)")
        case let .fileError(error):
            guard changed else { return }
            showOnly(fileSlot)
            fileSlot.child = fileFrame(path: state.preferences.selectedPath ?? "", notice: nil,
                                       body: noPreview(error, of: state.preferences.selectedPath))
        case let .file(_, view):
            guard changed, let document = state.document else { return }
            showOnly(fileSlot)
            shown = nil
            editor = nil
            log.write("files \(view.rawValue): \(document.path)")
            if view == .preview, let kind = state.previewKind { return showPreview(document, as: kind) }
            fileSlot.child = source(document)
            showRequestedLine()
        }
    }

    private func media(_ path: String) -> UIElement {
        let words = L10n.string("Preview unavailable for this file")
        guard let media = state.media else { return noPreview(words, of: path) }
        let name = PathRules.current.names(path).last ?? path
        let unavailable: @MainActor () -> UIElement = { [weak self] in self?.noPreview(words, of: path) ?? Border() }
        return switch media.kind {
        case .image: FilePreviews.image(media.url, in: workspace, name: name, unavailable: unavailable)
        case .pdf: PDFPages.view(media.url, name: name, unavailable: unavailable)
        case .movie, .audio: FilePreviews.film(media.url, name: name, unavailable: unavailable)
        }
    }

    private func noPreview(_ words: String, of path: String?) -> UIElement {
        let empty = SidePanelParts.emptyState(title: words, detail: nil, glyph: "\u{E8A5}")
        guard let file = path.flatMap(localFile), FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return empty
        }
        let isPDF = file.pathExtension.lowercased() == "pdf"
        empty.children.append(FilePreviews.elsewhere(file, openPage: isPDF ? openPage : nil))
        return empty
    }

    private var isExplorer: Bool {
        if case .explorer = source { true } else { false }
    }

    private func localFile(_ path: String) -> URL? {
        if case .remote = source { return nil }
        guard !path.isEmpty else { return nil }
        return WorkspaceFileLocation.url(for: path, in: workspace)
    }

    private func showPreview(_ document: WorkspaceFileDocument, as kind: WorkspaceFilePreviewKind) {
        fileSlot.child = fileFrame(path: document.path, notice: nil, body: SidePanelParts.loading(L10n.string("Loading…")))
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) { WorkspaceFilePreview.read(document, as: kind) }.value
            guard let self, self.drawn?.place == .file(document.id, .preview) else { return }
            switch read {
            case let .markdown(file):
                self.fileSlot.child = self.fileFrame(path: document.path, notice: nil, body: FilePreviews.markdown(
                    file, name: document.path, links: self.links(from: document.path)))
            case let .table(table):
                let notice: String? = switch table.notice {
                case .limited?: L10n.string("Table preview is limited")
                case .malformed?: L10n.string("Table preview stopped at a malformed row")
                case nil: nil
                }
                self.fileSlot.child = self.fileFrame(path: document.path, notice: notice,
                                                     body: FilePreviews.table(table, name: document.path))
            case .sourceOnly:
                let notice = document.isPartial ? nil : L10n.string("File is too large to preview")
                self.fileSlot.child = self.source(document, notice: notice)
            }
        }
    }

    private func links(from path: String) -> ConversationLinks {
        guard let file = localFile(path) else { return ConversationLinks() }
        return ConversationLinks(workspace: file.deletingLastPathComponent(), openFile: { [weak self] in self?.open($0) },
                                 openInPanel: openPage)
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
                if let file = self.localFile(path) { return self.open(file) }
                self.state.open(WorkspaceFileLocation(relativePath: path), in: self.workspace)
            }
            offerMenu(on: row, of: path)
            list.children.append(row)
        }
        if state.index.isLimited || matches.count > Self.listedLimit {
            list.children.append(SidePanelParts.notice(L10n.string("File list is limited")))
        }
    }

    private func webPage(_ path: String) -> URL? {
        localFile(path).flatMap { WorkspaceFileLocation.webPage($0, in: workspace) }
    }

    private func fileMenu(_ path: String) -> MenuFlyout {
        var items: [(String, @MainActor () -> Void)] = []
        if let file = localFile(path) {
            if let openPage, let page = webPage(path) {
                items.append((L10n.string("Open in the browser panel"), { openPage(page) }))
            }
            if !WindowsFileExplorer.runs(file) {
                items.append((L10n.string("Open in its app"), { WindowsFileExplorer.open(file) }))
            }
            items.append((L10n.string("Show in File Explorer"), { WindowsFileExplorer.reveal(file) }))
            items.append((L10n.string("Copy path"), { ConversationStyle.copy(ConversationLinkMenu.copiedPath(file)) }))
        }
        items.append((L10n.string("Copy relative path"), { ConversationStyle.copy(path) }))
        let menu = MenuFlyout()
        for (title, action) in items { menu.items.append(TaskActions.item(title, action: action)) }
        return menu
    }

    private func offerMenu(on element: UIElement, of path: String) {
        SidePanelParts.offerMenu(on: element) { [weak self] in self?.fileMenu(path) }
    }

    private func fileFrame(path: String, notice: String?, body: UIElement) -> Grid {
        let grid = Grid()
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            grid.rowDefinitions.append(row)
        }
        let header = Grid()
        SidebarStyle.columns(header, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        header.columnSpacing = 4
        header.margin = Thickness(left: 6, top: 0, right: 10, bottom: 4)
        let list: Button
        if case let .file(_, _, _, show) = source {
            list = SidePanelParts.headerButton("\u{E8B7}", "Files")
            list.click.addHandler { _, _ in show() }
        } else {
            list = SidePanelParts.headerButton(ConversationStyle.Glyph.chevronLeft, "Back")
            list.click.addHandler { [weak self] _, _ in self?.state.showPicker() }
        }
        header.children.append(list)
        let name = SidePanelParts.path(path)
        try? Grid.setColumn(name, 1)
        offerMenu(on: name, of: path)
        header.children.append(name)
        if let document = state.document, document.path == path, state.previewKind != nil {
            let views: [(WorkspaceFileView, String)] = [(.preview, L10n.string("Preview")),
                                                        (.source, L10n.string("File source", fallback: "Source"))]
            let choice = ConversationStyle.row(views.map { view, title in
                SidePanelParts.segment(title, isOn: state.fileView == view) { [weak self] in self?.state.selectFileView(view) }
            }, spacing: 2)
            try? Grid.setColumn(choice, 2)
            header.children.append(choice)
        }
        if let openPage, let page = webPage(path) {
            let show = ComposerParts.iconButton("\u{E774}", name: L10n.string("Open in the browser panel"), size: 12,
                                                foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
            show.click.addHandler { _, _ in openPage(page) }
            try? Grid.setColumn(show, 3)
            header.children.append(show)
        }
        grid.children.append(header)
        if let notice {
            let line = SidePanelParts.notice(notice)
            line.margin = Thickness(left: 12, top: 0, right: 12, bottom: 6)
            try? Grid.setRow(line, 1)
            grid.children.append(line)
        }
        fileTasksPlace?.child = nil
        let tasks = Border()
        tasks.child = fileTasks.view
        fileTasksPlace = tasks
        try? Grid.setRow(tasks, 2)
        grid.children.append(tasks)
        let content = Border()
        content.child = body
        try? Grid.setRow(content, 3)
        grid.children.append(content)
        return grid
    }

    func takeKeyboard() {
        wantsKeyboard = true
        showRequestedLine()
    }

    private func giveKeyboard(line: Int?) {
        guard wantsKeyboard, let editor, editor.box.isLoaded else { return }
        wantsKeyboard = false
        editor.focus(line: line)
    }

    private func showRequestedLine() {
        defer { giveKeyboard(line: nil) }
        guard let shown, let wanted = state.requestedLocation else { return }
        state.didNavigate(state.navigationID)
        giveKeyboard(line: wanted.line)
        shown.mark.visibility = .collapsed
        guard let line = wanted.line, line <= shown.lines else { return }
        shown.wanted = line
        shown.line = line
        shown.place()
        log.write("files: at line \(line)")
    }

    private func isLarge(_ document: WorkspaceFileDocument) -> Bool {
        document.lineStarts.count > EditableFileText.lineLimit || document.text.utf8.count > EditableFileText.characterLimit
    }

    private func heldBack(_ document: WorkspaceFileDocument) -> String? {
        if document.isPartial { return L10n.string("Large file: only its beginning is shown") }
        if document.isLossy { return L10n.string("Not UTF-8: what doesn't decode shows as �, not editable here") }
        if WorkspaceFileLocation(relativePath: document.path).isOutsideWorkspace {
            return L10n.string("Outside the task's folder: not editable here")
        }
        if !document.isEditable || isLarge(document) {
            return L10n.string("Large file: shown without syntax highlighting or editing")
        }
        return L10n.string("Mixed line endings or unusual characters: not editable here")
    }

    private func edit(_ document: WorkspaceFileDocument, in editor: FileEditor) -> Grid {
        self.editor = editor
        editor.onEdit = { [weak self] in self?.state.edit($0) }
        editor.onSave = { [weak self] in self?.save() }
        editor.box.isReadOnly = edits?.isSaving == true
        editor.box.loaded.addHandler { [weak self] _, _ in self?.giveKeyboard(line: self?.shown?.line) }
        let grid = lines(of: document, count: editor.lineCount, element: editor.box, notice: nil, hidden: 0)
        editor.onLines = { [weak self] in self?.shown?.count($0) }
        return grid
    }

    private func source(_ document: WorkspaceFileDocument, notice reason: String? = nil) -> Grid {
        if reason == nil, let editor = FileEditor(document) { return edit(document, in: editor) }
        let excerpt = WorkspaceFilePreviewExcerpt(document.text, lineLimit: Self.previewLineLimit,
                                                  characterLimit: Self.previewCharacterLimit)
        let text = SidePanelParts.code(excerpt.text.isEmpty ? " " : excerpt.text, tone: .primary)
        if !document.tokens.isEmpty, !isLarge(document) {
            text.inlines.clear()
            MarkdownView.color(text, excerpt.text, document.tokens)
        }
        text.isTextSelectionEnabled = true
        text.verticalAlignment = .top
        return lines(of: document, count: excerpt.lineCount, element: text, notice: reason ?? heldBack(document),
                     hidden: excerpt.hiddenLineCount)
    }

    private func lines(of document: WorkspaceFileDocument, count: Int, element: FrameworkElement, notice: String?,
                       hidden: Int) -> Grid {
        let numbers = SidePanelParts.code(ShownFile.numbers(count), tone: .tertiary)
        numbers.textAlignment = .right
        numbers.verticalAlignment = .top
        numbers.minWidth = 28
        let columns = ConversationStyle.row([numbers, element], spacing: 12)
        columns.padding = Thickness(left: 10, top: ShownFile.top, right: 16, bottom: 12)
        let stack = StackPanel(), lines = Grid(), mark = Border()
        mark.background = WindowsTheme.accent.brush
        mark.opacity = 0.18
        mark.verticalAlignment = .top
        mark.visibility = .collapsed
        lines.children.append(mark)
        lines.children.append(columns)
        stack.children.append(lines)
        if hidden > 0 { stack.children.append(SidePanelParts.notice(L10n.format("%lld more lines", Int64(hidden)))) }
        let scroller = ScrollViewer()
        scroller.horizontalScrollBarVisibility = .auto
        scroller.horizontalScrollMode = .enabled
        scroller.verticalScrollBarVisibility = .auto
        scroller.bringIntoViewOnFocusChange = false
        scroller.content = stack
        try? AutomationProperties.setName(scroller, document.path)
        shown = ShownFile(scroller: scroller, text: element, editor: editor, numbers: numbers, mark: mark, lines: count,
                          bookmark: state.preferences.bookmarks[document.path]) { [weak self] in
            self?.state.preferences.bookmarks[document.path] = $0
        }
        return fileFrame(path: document.path, notice: notice, body: scroller)
    }
}

@MainActor
private final class ShownFile {
    static let top = 4.0
    let scroller: ScrollViewer
    let text: FrameworkElement
    let editor: FileEditor?
    let numbers: TextBlock
    let mark: Border
    private(set) var lines: Int
    var wanted: Int?
    var line: Int?
    private var bookmark: FileReadingBookmark?
    private let keep: @MainActor (FileReadingBookmark) -> Void

    static func numbers(_ count: Int) -> String {
        (1...max(1, count)).map(String.init).joined(separator: "\n")
    }

    init(scroller: ScrollViewer, text: FrameworkElement, editor: FileEditor?, numbers: TextBlock, mark: Border, lines: Int,
         bookmark: FileReadingBookmark?, keep: @escaping @MainActor (FileReadingBookmark) -> Void) {
        self.editor = editor
        self.bookmark = bookmark
        self.keep = keep
        self.scroller = scroller
        self.text = text
        self.numbers = numbers
        self.mark = mark
        self.lines = lines
        text.sizeChanged.addHandler { [weak self] _, _ in
            self?.alignNumbers()
            self?.place()
        }
        scroller.sizeChanged.addHandler { [weak self] _, _ in self?.place() }
        scroller.viewChanged.addHandler { [weak self] _, args in
            if args?.isIntermediate == false { self?.keepPlace() }
        }
        spaceLines()
        CodeFont.shared.follow(self) { [weak self] in self?.followFont() }
    }

    private func followFont() {
        mark.visibility = .collapsed
        for block in blocks { CodeFont.shared.apply(to: block, size: 12) }
        editor?.applyFont()
        spaceLines()
    }

    private var blocks: [TextBlock] { [numbers] + ((text as? TextBlock).map { [$0] } ?? []) }

    private func spaceLines() {
        for block in blocks { FileLines.space(block) }
    }

    private func alignNumbers() {
        guard editor != nil, lineHeight > 0, abs(numbers.lineHeight - lineHeight) > 0.005 else { return }
        numbers.lineHeight = lineHeight
    }

    func count(_ lines: Int) {
        self.lines = lines
        mark.visibility = .collapsed
        numbers.text = Self.numbers(lines)
    }

    private var lineHeight: Double { text.actualHeight / Double(max(1, lines)) }

    private func keepPlace() {
        guard bookmark == nil, wanted == nil, lineHeight > 0 else { return }
        let offset = max(0, scroller.verticalOffset - Self.top), line = Int(offset / lineHeight)
        keep(FileReadingBookmark(line: line + 1, lineOffset: offset - Double(line) * lineHeight,
                                 horizontalOffset: scroller.horizontalOffset))
    }

    func place() {
        guard text.actualHeight > 0, scroller.actualHeight > 0 else { return }
        let height = lineHeight, bookmark = bookmark
        self.bookmark = nil
        guard let wanted else {
            guard let bookmark else { return }
            let top = Self.top + Double(min(bookmark.line, lines) - 1) * height + bookmark.lineOffset
            _ = try? scroller.changeView(bookmark.horizontalOffset, top, nil, true)
            return
        }
        self.wanted = nil
        let top = Self.top + Double(wanted - 1) * height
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
