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
    private var shown: (any FileTextView)?
    private var find: FileFind?
    private var preview: WinUI.Control?
    private var fileHasKeyboard = false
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

    private func open(_ path: String) {
        if let file = localFile(path) { return open(file) }
        state.open(WorkspaceFileLocation(relativePath: path), in: workspace)
        takeKeyboard()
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
        search.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .enter else { return }
            args.handled = true
            if self.state.preferences.query != self.search.text { self.state.preferences.query = self.search.text }
            if let path = self.state.matches.first { self.open(path) }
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
        fileSlot.gotFocus.addHandler { [weak self] _, _ in self?.fileHasKeyboard = true }
        fileSlot.lostFocus.addHandler { [weak self] _, _ in self?.fileHasKeyboard = false }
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

    var canSave: Bool { !isExplorer && state.isDirty && state.canEdit }

    func keepEdits() { editor?.edited() }

    func save() {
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
        if changed {
            shown = nil
            find = nil
            editor = nil
            preview = nil
        }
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
        let ready: @MainActor (WinUI.Control) -> Void = { [weak self] in self?.offerKeyboard(to: $0) }
        return switch media.kind {
        case .image: FilePreviews.image(media.url, in: workspace, name: name, ready: ready, unavailable: unavailable)
        case .pdf: PDFPages.view(media.url, name: name, ready: ready, unavailable: unavailable)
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
                let page = FilePreviews.markdown(file, name: document.path, links: self.links(from: document.path))
                self.fileSlot.child = self.fileFrame(path: document.path, notice: nil, body: page)
                self.offerKeyboard(to: page)
            case let .table(table):
                let notice: String? = switch table.notice {
                case .limited?: L10n.string("Table preview is limited")
                case .malformed?: L10n.string("Table preview stopped at a malformed row")
                case nil: nil
                }
                let page = FilePreviews.table(table, name: document.path)
                self.fileSlot.child = self.fileFrame(path: document.path, notice: notice, body: page)
                if let page = page as? ScrollViewer { self.offerKeyboard(to: page) }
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
            let row = SidePanelParts.row(SidePanelParts.path(path), name: path, isSelected: false) { [weak self] in self?.open(path) }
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

    private func offerKeyboard(to control: WinUI.Control) {
        control.isTabStop = true
        control.loaded.addHandler { [weak self] _, _ in self?.giveKeyboard() }
        preview = control
        giveKeyboard()
    }

    private func giveKeyboard() {
        guard wantsKeyboard, !state.isLoading, drawn?.place == currentPlace() else { return }
        if let shown {
            guard shown.isLoaded else { return }
            wantsKeyboard = false
            shown.focus(line: shown.line)
        } else if let preview, preview.isLoaded {
            wantsKeyboard = false
            _ = try? preview.focus(.programmatic)
        }
    }

    private func showRequestedLine() {
        guard !state.isLoading else { return }
        defer { giveKeyboard() }
        guard let shown, let wanted = state.requestedLocation else { return }
        state.didNavigate(state.navigationID)
        shown.line = wanted.line
        giveKeyboard()
        guard let line = wanted.line else { return }
        shown.showLine()
        log.write("files: at line \(line)")
    }

    private func heldBack(_ document: WorkspaceFileDocument) -> String? {
        if document.isPartial { return L10n.string("Large file: only its beginning is shown") }
        if document.isLossy { return L10n.string("Not UTF-8: what doesn't decode shows as �, not editable here") }
        if WorkspaceFileLocation(relativePath: document.path).isOutsideWorkspace {
            return L10n.string("Outside the task's folder: not editable here")
        }
        if !document.isEditable { return L10n.string("Large file: shown without syntax highlighting or editing") }
        if EditableFileText.isTooLong(document) { return L10n.string("Large file: not editable here") }
        return L10n.string("Mixed line endings or unusual characters: not editable here")
    }

    private func source(_ document: WorkspaceFileDocument, notice reason: String? = nil) -> Grid {
        let bookmark = state.preferences.bookmarks[document.path]
        let keep: @MainActor (FileReadingBookmark) -> Void = { [weak self] in
            self?.state.preferences.bookmarks[document.path] = $0
        }
        if reason == nil, let editor = FileEditor(document) {
            self.editor = editor
            editor.onEdit = { [weak self] in
                self?.state.edit($0)
                self?.find?.textChanged()
            }
            editor.onSave = { [weak self] in self?.save() }
            editor.box.isReadOnly = edits?.isSaving == true
            editor.box.loaded.addHandler { [weak self] _, _ in self?.giveKeyboard() }
            let text = EditedFileView(editor, path: document.path, bookmark: bookmark, keep: keep)
            return fileFrame(path: document.path, notice: nil, body: page(text))
        }
        let started = Date(), text = FileLinesView(document, bookmark: bookmark, keep: keep)
        text.view.loaded.addHandler { [weak self] _, _ in self?.giveKeyboard() }
        let spent = Int(Date().timeIntervalSince(started) * 1_000)
        log.write("files: \(document.lineStarts.count) lines to read, laid out in \(spent) ms")
        return fileFrame(path: document.path, notice: reason ?? heldBack(document), body: page(text))
    }

    private func page(_ text: any FileTextView) -> Grid {
        let find = FileFind(in: text, log: log), page = Grid()
        shown = text
        self.find = find
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            page.rowDefinitions.append(row)
        }
        page.children.append(find.row.view)
        try? Grid.setRow(text.view, 1)
        page.children.append(text.view)
        return page
    }

    func openFind() -> Bool {
        guard fileHasKeyboard, let find else { return false }
        find.open()
        return true
    }

    func findNext(backward: Bool) -> Bool {
        guard fileHasKeyboard, let find else { return false }
        find.step(backward: backward)
        return true
    }
}
