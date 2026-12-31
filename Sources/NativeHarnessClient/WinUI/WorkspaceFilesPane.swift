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

    let view = Grid()
    let source: Source
    private let log: QAEventLog
    let state: WorkspaceFilesState
    private let search = TextBox()
    private lazy var searchRow = SearchRow.plain(search, words: L10n.string("Find files"))
    private let refresh = SidePanelParts.headerButton(ConversationStyle.Glyph.sync, "Refresh")
    private let fileBar: WorkspaceFileBar
    private let problem = Border()
    private var edits: Edits?
    private var notOpened: String?
    private var editor: FileEditor?
    private var keyboard: KeyboardPromise?
    private var wanted: WorkspaceFileLocation?
    private var navigated: Foundation.UUID?
    private var hasIndexed = false
    private var readsByItself: Foundation.UUID?
    private var returnsToSearch = false
    private lazy var list = FileListView(open: { [weak self] in self?.open($0) }, menu: { [weak self] in self?.fileMenu($0) })
    private let fileSlot = Border()
    private let message = Border()
    private var generation = 0
    private var drawn: Drawn?
    private let finder = WorkspaceFileFinder()
    private var listedQuery: String?
    private var connected: Bool?
    private var indexTask: Task<Void, Never>?
    private var isStopped = false
    private var shown: (any FileTextView)?
    private var find: FileFind?
    private var preview: WinUI.Control?
    private var previewsAsked = 0
    private static let bytesCutAtOnce = 100_000
    private var heldPage: HeldPage?
    private var kept: KeptEditor?
    private var heldFile: HeldFile?
    private var fileHasKeyboard = false
    let fileTasks: FileTasksRow
    var fileTasksPlace: Border?

    private struct Edits: Equatable {
        var isDirty = false
        var canSave = false
        var isSaving = false
        var error: String?
        var reading: String?
        var isAway = false
    }

    private struct HeldFile {
        let path: String
        let caret: (text: String, selected: Range<Int>)?
        let promise: KeyboardPromise
    }

    private struct KeptEditor {
        let id: Foundation.UUID
        let page: UIElement
        let text: EditedFileView
        let find: FileFind
        let tasks: Border?
    }

    let openPage: (@MainActor (URL) -> Void)?

    private struct Drawn: Equatable {
        enum Place: Equatable {
            case unavailable(String), indexing, list, loading, file(UUID, WorkspaceFileView), media(String, URL),
                 fileError(String)
        }
        let place: Place
    }

    init(source: Source, log: QAEventLog, openPage: (@MainActor (URL) -> Void)? = nil, fileTasks: FileTaskServices? = nil) {
        self.fileTasks = FileTasksRow(fileTasks, log: log)
        self.fileTasks.view.padding = Thickness(left: 10, top: 7, right: 10, bottom: 7)
        self.fileTasks.view.borderBrush = WindowsTheme.separator.brush
        self.fileTasks.view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        let isRemote = if case .remote = source { true } else { false }
        fileBar = WorkspaceFileBar(namesFile: isRemote)
        self.source = source
        if case let .remote(model, taskID) = source {
            self.openPage = { page in
                if let path = RemoteFileReference.pagePath(page) { model.openHostPage(path, taskID: taskID) }
            }
        } else {
            self.openPage = openPage
        }
        self.log = log
        switch source {
        case let .explorer(_, state, _), let .file(_, state, _, _):
            self.state = state
        case let .remote(model, taskID):
            state = model.filesPanel(for: taskID)
        }
        make()
        follow()
        load(force: false)
    }

    var headerActions: [FrameworkElement] { showsList ? [refresh] : [] }

    func stop() {
        keepEdits()
        isStopped = true
        generation += 1
        indexTask?.cancel()
        indexTask = nil
        fileTasks.show(nil)
        finder.stop()
    }

    var workspace: URL {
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
        finder.forgetPress()
        if hasIndexed { openWanted() }
    }

    private func openWanted() {
        guard let location = wanted else { return state.restore(in: workspace) }
        wanted = nil
        keepEdits()
        if location.line == nil,
           let folder = RemoteFileReference.listedFolder(location.relativePath, in: state.index, of: state.resolvedWorkspace) {
            return showList(of: folder)
        }
        let path = RemoteFileReference.path(location.relativePath, in: state.resolvedWorkspace)
        log.write("files: opening \(QAEventLog.masked(URL(filePath: path).lastPathComponent))")
        state.open(WorkspaceFileLocation(relativePath: path, line: location.line, column: location.column), in: workspace)
    }

    private func open(_ url: URL) {
        keepEdits()
        switch source {
        case let .explorer(_, _, open), let .file(_, _, open, _): open(url)
        case .remote: state.open(url, in: workspace)
        }
    }

    private func open(_ path: String) {
        finder.forgetPress()
        if let file = localFile(path) { return open(file) }
        keepEdits()
        state.open(WorkspaceFileLocation(relativePath: path), in: workspace)
        takeKeyboard()
    }

    private func load(force: Bool, keepsShown: Bool = false) {
        guard !isStopped else { return }
        keepEdits()
        guard showsList else {
            if force, let path = state.preferences.selectedPath {
                state.open(WorkspaceFileLocation(relativePath: path), in: workspace, refresh: true)
            } else {
                state.restore(in: workspace)
            }
            return
        }
        if case .remote = source, connected != true { return }
        readsByItself = keepsShown && heldPlace != nil ? state.navigationID : nil
        indexTask?.cancel()
        let state = state
        let workspace = workspace
        indexTask = Task { [weak self] in
            await state.loadIndex(in: workspace, force: force, keepsShown: true)
            guard let self, !Task.isCancelled, !self.isStopped else { return }
            self.hasIndexed = true
            self.log.write("files: \(state.index.paths.count)")
            guard case .remote = self.source else { return }
            if keepsShown, state.preferences.selectedPath != nil {
                state.readAgain(in: self.workspace) { [weak self] in
                    self?.keepEdits()
                    self?.readsByItself = nil
                }
            } else if force, let path = state.preferences.selectedPath {
                state.open(WorkspaceFileLocation(relativePath: path), in: self.workspace, refresh: true)
            } else {
                self.openWanted()
            }
        }
    }

    private func make() {
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        refresh.click.addHandler { [weak self] _, _ in
            guard let self, !self.isReading, !self.isAway else { return }
            self.load(force: true)
        }
        makeFileBar()
        try? Grid.setRow(problem, 2)
        view.children.append(problem)
        show(Edits())
        finder.onAnswer = { [weak self] question, paths in self?.show(found: paths, for: question) }
        search.text = state.preferences.query
        search.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            let query = self.search.text
            if self.state.preferences.query != query { self.state.preferences.query = query }
        }
        search.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .enter else { return }
            args.handled = true
            if self.state.preferences.query != self.search.text { self.state.preferences.query = self.search.text }
            self.finder.open(self.question) { [weak self] in self?.open($0) }
        }
        search.lostFocus.addHandler { [weak self] _, _ in self?.finder.forgetPress() }
        view.children.append(searchRow)

        try? Grid.setRow(list.view, 3)
        view.children.append(list.view)
        try? Grid.setRow(fileSlot, 3)
        for part in [fileBar.view, fileSlot] {
            part.gotFocus.addHandler { [weak self] _, _ in self?.fileHasKeyboard = true }
            part.lostFocus.addHandler { [weak self] _, _ in self?.fileHasKeyboard = false }
            part.previewKeyDown.addHandler { [weak self] _, args in
                guard let args, let chord = TaskKeys.chord(args.key), WindowsFixedKey.replaceInFile.chords.contains(chord),
                      TaskKeys.command(args.key, in: .findBar) == nil, self?.find?.openReplacing() == true else { return }
                args.handled = true
            }
        }
        fileSlot.pointerPressed.addHandler { [weak self] _, _ in _ = try? self?.preview?.focus(.pointer) }
        view.children.append(fileSlot)
        try? Grid.setRow(message, 3)
        view.children.append(message)
        try? AutomationProperties.setName(view, L10n.string("Files"))
    }

    private func makeFileBar() {
        fileBar.choose = { [weak self] in self?.choose($0) }
        fileBar.save.click.addHandler { [weak self] sender, _ in
            if KeptKeyboard.pressed(sender) {
                Task {
                    guard let box = self?.editor?.box else { self?.takeKeyboard(); return }
                    box.leaveOutQuickPress()
                    WindowKeyboard.give(to: box)
                }
            }
            self?.save()
        }
        fileBar.discard.click.addHandler { [weak self] _, _ in self?.askToDiscard() }
        fileBar.web.click.addHandler { [weak self] _, _ in
            guard let self, let page = self.fileBar.file?.page else { return }
            self.openPage?(page)
        }
        fileBar.list.click.addHandler { [weak self] _, _ in self?.showList() }
        fileBar.refresh.click.addHandler { [weak self] _, _ in
            guard let self, !self.isReading, !self.isAway else { return }
            if self.edits?.isDirty == true { self.askToDiscard() } else { self.load(force: true) }
        }
        SidePanelParts.offerMenu(on: fileBar.view) { [weak self] in
            guard let self, let file = self.fileBar.file, !file.path.isEmpty else { return nil }
            return self.fileMenu(file.path)
        }
        try? Grid.setRow(fileBar.view, 1)
        view.children.append(fileBar.view)
    }

    private func showList() {
        if case let .file(_, _, _, list) = source { return list() }
        keepEdits()
        state.showPicker()
        returnsToSearch = true
    }

    private func showList(of folder: String) {
        log.write("files: listing \(QAEventLog.masked(folder))")
        state.showPicker()
        search.text = folder
        state.preferences.query = folder
        try? search.select(Int32(clamping: folder.utf16.count), 0)
        returnsToSearch = true
        if drawn?.place == .list { showBar(for: .list) }
    }

    func openInItsApp(_ file: URL) {
        tellNotOpened(nil)
        WindowsFileExplorer.open(file) { [weak self] in
            self?.tellNotOpened(L10n.format("%@ could not be opened in its app.", file.lastPathComponent))
        }
    }

    func shows(_ path: String) -> Bool { !isStopped && state.preferences.selectedPath == path }

    func tellNotOpened(_ words: String?) {
        guard !isStopped, notOpened != words else { return }
        notOpened = words
        follow()
    }

    private func show(_ shown: Edits) {
        var next = shown
        next.error = next.error ?? notOpened
        guard next != edits else { return }
        edits = next
        fileBar.show(isDirty: next.isDirty, canSave: next.canSave, isSaving: next.isSaving,
                     away: next.isAway ? Self.awayWords : nil)
        problem.child = (next.error ?? next.reading).map {
            let words = ConversationStyle.prose($0, size: ConversationStyle.calloutSize, tone: .secondary)
            if next.error != nil { words.foreground = ComposerParts.red.brush }
            words.margin = Thickness(left: 10, top: 10, right: 10, bottom: 10)
            return words
        }
        problem.visibility = problem.child == nil ? .collapsed : .visible
    }

    var canSave: Bool { !isExplorer && state.isDirty && (state.canEdit || state.isSaving) }

    func keepEdits() { editor?.edited() }

    func save() {
        editor?.edited()
        guard !isAway || !state.isDirty else { return tellNotOpened(Self.awayWords) }
        guard state.isDirty, let path = state.document?.path, state.canEdit || state.isSaving else { return }
        let isUnderWay = state.isSaving
        Task { [state, workspace, log] in
            await state.save(in: workspace)
            guard !isUnderWay else { return }
            log.write("files: \(state.saveError == nil ? "saved" : "not saved") \(QAEventLog.masked(path))")
        }
    }

    private func askToDiscard() {
        guard let path = state.document?.path else { return }
        AgentParts.confirm(L10n.string("Discard unsaved changes?"), path,
                           action: L10n.string("Discard changes"), over: view) { [weak self] in
            guard let self, self.state.document?.path == path else { return }
            guard !self.isAway else { return self.tellNotOpened(Self.awayWords) }
            self.log.write("files: edits discarded")
            self.state.discard(in: self.workspace)
            self.takeKeyboard()
        }
    }

    private typealias Reading = (Drawn.Place, Bool, Bool, Edits, Foundation.UUID, Bool)

    private var isReading: Bool { (state.isLoading || state.isIndexing) && readsByItself != state.navigationID }
    private var isAway: Bool { connected == false }
    private static var awayWords: String { L10n.string("Available when reconnected") }

    private func hold(_ button: Button, _ isHeld: Bool) {
        if button.focusState == .unfocused { button.isEnabled = !isHeld }
        button.opacity = isHeld ? 0.5 : 1
    }

    private func follow() {
        generation += 1
        let current = generation
        let (place, isConnected, isLit, edits, asked, isReading) = withObservationTracking { () -> Reading in
            let isReading = isReading
            let (isConnected, isLit) = if case let .remote(model, _) = source {
                (model.isConnected, model.looksConnected)
            } else {
                (true, true)
            }
            guard let place = isConnected ? currentPlace() : heldPlace else {
                return (.unavailable(Self.awayWords), false, isLit, Edits(), state.navigationID, isReading)
            }
            var edits = currentEdits()
            edits.reading = readingWords()
            edits.isAway = !isConnected
            return (place, isConnected, isLit, edits, state.navigationID, isReading)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        let reconnected = connected == false && isConnected
        connected = isConnected
        if reconnected {
            if notOpened == Self.awayWords { notOpened = nil }
            load(force: true, keepsShown: true)
        }
        draw(Drawn(place: place))
        for button in [refresh, fileBar.refresh] { hold(button, isReading || !isLit) }
        if asked != navigated { showRequestedLine() }
        show(edits)
        if let document = state.document, let editor, !editor.color(document) {
            let caret = typingPlace
            fileSlot.child = source(document)
            if let caret { takeKeyboard(at: caret) }
        }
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
            if let media = state.media { return .media(path, media.url) }
            if let error = state.fileError { return .fileError(error) }
            return .loading
        }
        guard showsList else { return state.fileError.map(Drawn.Place.fileError) ?? .loading }
        if let error = state.indexError { return .unavailable(error) }
        if state.isIndexing && state.index.paths.isEmpty { return .indexing }
        return listPlace
    }

    private var listPlace: Drawn.Place {
        _ = state.index.paths.count
        _ = state.preferences.query
        return .list
    }

    private var heldPlace: Drawn.Place? {
        if let path = state.preferences.selectedPath {
            return state.document?.path == path || state.media != nil ? currentPlace() : nil
        }
        return state.index.paths.isEmpty ? nil : listPlace
    }

    private func showBar(for place: Drawn.Place, allowsPreview: Bool = true) {
        let path: String?, view: WorkspaceFileView?
        switch place {
        case .unavailable where isAway && !state.index.paths.isEmpty: (path, view) = (state.preferences.selectedPath, nil)
        case .unavailable, .indexing, .list: (path, view) = (nil, nil)
        case let .media(shown, _): (path, view) = (shown, nil)
        case let .file(_, shown):
            (path, view) = (state.document?.path, state.previewKind == nil ? nil : allowsPreview ? shown : .source)
        case .loading, .fileError: (path, view) = (state.preferences.selectedPath ?? "", nil)
        }
        fileBar.show(path.map {
            .init(path: $0, page: openPage == nil ? nil : page($0), view: view, allowsPreview: allowsPreview)
        })
        let showsSearch: Visibility = showsList && path == nil ? .visible : .collapsed
        searchRow.visibility = showsSearch
        refresh.visibility = showsSearch
        guard returnsToSearch, path == nil else { return }
        returnsToSearch = false
        try? self.view.updateLayout()
        _ = try? search.focus(.programmatic)
    }

    private func draw(_ next: Drawn) {
        let changed = next != drawn
        if changed, fileHoldsKeyboard, let path = fileBar.file?.path {
            heldFile = HeldFile(path: path, caret: typingPlace, promise: WindowKeyboard.promise())
        }
        if changed { keepEditor(for: next.place) }
        drawn = next
        if changed {
            shown = nil
            find = nil
            editor = nil
            preview = nil
            heldPage = nil
            notOpened = nil
            showBar(for: next.place)
        }
        switch next.place {
        case let .media(path, _): fileTasks.show(localFile(path))
        case .file: fileTasks.show(state.document.flatMap { localFile($0.path) })
        default: fileTasks.show(nil)
        }
        switch next.place {
        case let .unavailable(error):
            guard changed else { return }
            showOnly(message)
            message.child = SidePanelParts.emptyState(title: L10n.string("Files unavailable"), detail: error,
                                                      glyph: ComposerParts.Glyph.folder)
        case .indexing:
            guard changed else { return }
            showOnly(message)
            message.child = FilePreviews.loading()
        case .list:
            showOnly(list.view)
            drawList()
        case .loading:
            guard changed else { return }
            showOnly(fileSlot)
            fileSlot.child = fileFrame(FilePreviews.loading())
        case let .media(path, _):
            guard changed else { return }
            showOnly(fileSlot)
            fileSlot.child = fileFrame(media(path))
            log.write("files preview: \(QAEventLog.masked(path))")
        case let .fileError(error):
            guard changed else { return }
            showOnly(fileSlot)
            let words = L10n.string("File unavailable")
            let path = isGone(error) ? nil : state.preferences.selectedPath
            let page = Self.notice(noPreview(words, detail: error, of: path), words)
            offerKeyboard(to: page)
            fileSlot.child = fileFrame(page)
            if let held = takeHeldFile(fileBar.file?.path) { takeKeyboard(held.promise) }
        case let .file(_, view):
            guard changed, let document = state.document else { return }
            showOnly(fileSlot)
            log.write("files \(view.rawValue): \(QAEventLog.masked(document.path))")
            let held = takeHeldFile(document.path)
            if view == .preview, let kind = state.previewKind {
                if let held { takeKeyboard(held.promise) }
                return showPreview(document, as: kind)
            }
            fileSlot.child = keptPage(document) ?? source(document)
            if let held { takeKeyboard(at: held.caret, held.promise) } else { showRequestedLine() }
        }
    }

    private func keepEditor(for next: Drawn.Place) {
        guard case let .file(id, view) = next else { return kept = nil }
        if view == .preview, drawn?.place == .file(id, .source), let text = shown as? EditedFileView, let find,
           let page = fileSlot.child {
            text.editor.edited()
            kept = KeptEditor(id: id, page: page, text: text, find: find, tasks: fileTasksPlace)
        } else if kept?.id != id {
            kept = nil
        }
    }

    private func keptPage(_ document: WorkspaceFileDocument) -> UIElement? {
        guard let kept, kept.id == document.id else { return nil }
        self.kept = nil
        guard kept.text.editor.color(document) else { return nil }
        kept.text.comeBack(to: state.preferences.bookmarks[document.path])
        (editor, shown, find) = (kept.text.editor, kept.text, kept.find)
        fileTasksPlace?.child = nil
        kept.tasks?.child = fileTasks.view
        fileTasksPlace = kept.tasks
        return kept.page
    }

    private func media(_ path: String) -> UIElement {
        let words = L10n.string("Preview unavailable for this file")
        let name = PathRules.current.names(path).last ?? path
        previewsAsked += 1
        let ready: @MainActor (WinUI.Control) -> Void = { [weak self, asked = previewsAsked] control in
            guard let self, self.previewsAsked == asked, case .media(path, _)? = self.drawn?.place else { return }
            self.offerKeyboard(to: control)
        }
        let without: @MainActor (String) -> UIElement = { [weak self] words in
            guard let self else { return Border() }
            let page = Self.notice(self.noPreview(words, of: path), words)
            ready(page)
            return page
        }
        guard let media = state.media else { return without(words) }
        let unavailable: @MainActor () -> UIElement = { without(words) }
        return switch media.kind {
        case .image: FilePreviews.image(media.url, in: workspace, name: name, home: home(of: path), ready: ready,
                                          unavailable: unavailable)
        case .pdf: PDFPages.view(media.url, name: name, home: home(of: path), openPage: localFile(path) == nil ? nil : openPage,
                                 ready: ready, unavailable: without)
        case .movie, .audio: FilePreviews.film(media.url, name: name, isSound: media.kind == .audio, ready: ready,
                                                 unavailable: unavailable)
        }
    }

    private static func notice(_ words: UIElement, _ name: String) -> ContentControl {
        let page = ContentControl()
        page.content = words
        page.horizontalContentAlignment = .stretch
        page.verticalContentAlignment = .stretch
        page.useSystemFocusVisuals = true
        try? AutomationProperties.setName(page, name)
        return page
    }

    private var isExplorer: Bool {
        if case .explorer = source { true } else { false }
    }

    func localFile(_ path: String) -> URL? {
        if case .remote = source { return nil }
        guard !path.isEmpty else { return nil }
        return WorkspaceFileLocation.url(for: path, in: workspace)
    }

    private func showPreview(_ document: WorkspaceFileDocument, as kind: WorkspaceFilePreviewKind) {
        fileSlot.child = fileFrame(FilePreviews.loading())
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) { WorkspaceFilePreview.read(document, as: kind) }.value
            guard let self, self.drawn?.place == .file(document.id, .preview) else { return }
            switch read {
            case let .markdown(file):
                let page = FilePreviews.markdown(file, name: document.path, links: self.links(from: document.path))
                self.offerKeyboard(to: page)
                self.fileSlot.child = self.fileFrame(page, band: FilePreviews.gaps(in: document).map { PanelBand.make($0) })
                self.heldPage = (page.content as? FrameworkElement).map { HeldPage(page, holding: $0) }
            case let .table(table):
                let openSource: @MainActor () -> Void = { [weak self] in self?.choose(.source) }
                let notice = table.notice.map {
                    L10n.string($0 == .limited ? "Table preview is limited" : "Table preview stopped at a malformed row")
                }
                let words = [FilePreviews.gaps(in: document), notice].compactMap(\.self)
                let band = words.isEmpty ? nil : PanelBand.make(words.joined(separator: "\n"),
                                                                actions: [(L10n.string("View source"), openSource)])
                let page = FileTable.make(table, name: document.path)
                if let scroller = page.scroller { self.offerKeyboard(to: scroller) }
                self.fileSlot.child = self.fileFrame(page.view, band: band)
            case .sourceOnly:
                let wasChoosing = self.fileBar.isChoosing
                self.showBar(for: .file(document.id, .preview), allowsPreview: false)
                let notice = document.isPartial ? nil : L10n.string("File is too large to preview")
                self.fileSlot.child = self.source(document, notice: notice)
                if wasChoosing { self.takeKeyboard() }
            }
        }
    }

    private func links(from path: String) -> ConversationLinks {
        guard let file = localFile(path) else { return hostLinks(from: path) }
        return ConversationLinks(workspace: file.deletingLastPathComponent(), openFile: { [weak self] in self?.open($0) },
                                 openInPanel: openPage)
    }

    private func hostLinks(from path: String) -> ConversationLinks {
        let shown = drawn
        return .onHost(RemoteMarkdownDocument(path: path, workspace: state.resolvedWorkspace), open: { [weak self] in
            self?.open($0)
            self?.takeKeyboard()
        }, copy: { [source] path, place in
            guard case let .remote(model, taskID) = source else { return }
            model.openCopy(of: path, taskID: taskID, in: place, doors: .thisPC)
        }, picture: { [weak self, source] picture in
            guard case let .remote(model, _) = source else { return nil }
            return await model.pictureOnceBack {
                guard let self, self.drawn == shown, !RemoteFileReference.isAbsolute(picture) else { return nil }
                let read = try await self.state.provider.read(WorkspaceFileLocation(relativePath: picture), in: self.workspace)
                guard case let .media(media) = read, media.kind == .image else { return nil }
                return media.url
            }
        })
    }

    private func showOnly(_ element: UIElement) {
        list.view.visibility = element === list.view ? .visible : .collapsed
        fileSlot.visibility = element === fileSlot ? .visible : .collapsed
        message.visibility = element === message ? .visible : .collapsed
        if element !== fileSlot { fileSlot.child = nil }
    }

    private func drawList() {
        let question = question, isTyping = search.focusState != .unfocused
        guard question != finder.asked else { return }
        if !isTyping, search.text != question.query { search.text = question.query }
        finder.ask(question, afterPause: isTyping && listedQuery != nil && listedQuery != question.query)
    }

    private var question: WorkspaceFileFinder.Question {
        .init(paths: state.index.paths, isLimited: state.index.isLimited, query: state.preferences.query)
    }

    private func show(found paths: [String], for question: WorkspaceFileFinder.Question) {
        list.show(paths, isLimited: question.isLimited, fromTop: question.query != listedQuery)
        listedQuery = question.query
    }

    func takeListKeyboard() {
        if searchRow.visibility != .visible || (try? search.focus(.programmatic)) != true { takeKeyboard() }
    }

    private func choose(_ view: WorkspaceFileView) {
        state.selectFileView(view)
        if view == .source || !showsList { takeKeyboard() }
    }

    func takeKeyboard(_ promise: KeyboardPromise? = nil) {
        keyboard = promise ?? WindowKeyboard.promise()
        showRequestedLine()
    }

    private var typingPlace: (text: String, selected: Range<Int>)? {
        editor.flatMap { $0.box.focusState == .unfocused ? nil : ($0.current, $0.selected) }
    }

    private var fileHoldsKeyboard: Bool {
        preview.map { $0.focusState != .unfocused } ?? false || KeptKeyboard(in: fileSlot.child) != nil
    }

    private func takeHeldFile(_ path: String?) -> HeldFile? {
        defer { heldFile = nil }
        return heldFile.flatMap { $0.path == path && WindowKeyboard.holds($0.promise) ? $0 : nil }
    }

    private func takeKeyboard(at caret: (text: String, selected: Range<Int>)?, _ promise: KeyboardPromise? = nil) {
        if let editor, let caret {
            editor.selected = EditableFileText.moved(caret.selected, from: caret.text, to: editor.current)
        }
        takeKeyboard(promise)
    }

    private func offerKeyboard(to control: WinUI.Control) {
        control.isTabStop = true
        control.loaded.addHandler { [weak self] _, _ in self?.giveKeyboard() }
        preview = control
        giveKeyboard()
    }

    private func giveKeyboard() {
        guard let keyboard, !state.isLoading, drawn?.place == currentPlace(), shown?.isLoaded ?? preview?.isLoaded ?? false,
              WindowKeyboard.keeps(keyboard, in: view, later: { [weak self] in self?.giveKeyboard() }) else { return }
        self.keyboard = nil
        if let shown {
            shown.focus(line: shown.line)
        } else if let preview {
            _ = try? preview.focus(.programmatic)
        }
    }

    private func showRequestedLine() {
        guard !state.isLoading else { return }
        navigated = state.navigationID
        defer { giveKeyboard() }
        guard let shown, let wanted = state.requestedLocation else { return }
        Task { [state, asked = state.navigationID] in state.didNavigate(asked) }
        (shown.line, shown.column) = (wanted.line, wanted.column)
        giveKeyboard()
        guard let line = wanted.line else { return }
        shown.showLine()
        log.write("files: at line \(line)")
    }

    private func heldBack(_ document: WorkspaceFileDocument) -> String {
        if document.isPartial { return L10n.string("Large file: only its beginning is shown") }
        if RemoteFileReference.isAbsolute(document.path) {
            return L10n.string("Outside the task's folder: not editable here")
        }
        if let gaps = FilePreviews.gaps(in: document) { return gaps }
        if document.isLossy { return L10n.string("Not saved as UTF-8: not editable here") }
        if !document.isEditable { return L10n.string("Large file: shown without syntax highlighting or editing") }
        if EditableFileText.isTooLong(document) { return L10n.string("Large file: not editable here") }
        return L10n.string("Mixed line endings or unusual characters: not editable here")
    }

    private func source(_ document: WorkspaceFileDocument, notice reason: String? = nil) -> Grid {
        let bookmark = state.preferences.bookmarks[document.path]
        let keep: @MainActor (FileReadingBookmark) -> Void = { [weak self] in
            self?.state.preferences.bookmarks[document.path] = $0
        }
        editor = nil
        if let editor = FileEditor(document) {
            self.editor = editor
            editor.onEdit = { [weak self] in
                guard let self, self.state.document?.id == document.id else { return }
                self.state.edit($0)
                self.find?.textChanged()
            }
            editor.latest = { [weak self] in self?.state.document.flatMap { $0.id == document.id ? $0.text : nil } }
            editor.onTake = { [weak self] in self?.find?.textChanged() }
            editor.onSave = { [weak self] in self?.save() }
            editor.box.loaded.addHandler { [weak self] _, _ in self?.giveKeyboard() }
            let text = EditedFileView(editor, path: document.path, bookmark: bookmark, keep: keep)
            return fileFrame(page(text), band: reason.map { PanelBand.make($0) })
        }
        guard document.text.utf8.count > Self.bytesCutAtOnce else { return lines(document, FileRows(document), keep, notice: reason) }
        (shown, find) = (nil, nil)
        previewsAsked += 1
        Task { [weak self, asked = previewsAsked, place = drawn] in
            let rows = await FileRows.read(document)
            guard let self, !self.isStopped, self.previewsAsked == asked, self.drawn == place else { return }
            self.fileSlot.child = self.lines(document, rows, keep, notice: reason)
            self.showRequestedLine()
        }
        return fileFrame(FilePreviews.loading())
    }

    private func lines(_ document: WorkspaceFileDocument, _ rows: FileRows, _ keep: @escaping @MainActor (FileReadingBookmark) -> Void,
                       notice reason: String?) -> Grid {
        let started = Date()
        let text = FileLinesView(document, rows: rows, bookmark: state.preferences.bookmarks[document.path], keep: keep)
        text.element.loaded.addHandler { [weak self] _, _ in self?.giveKeyboard() }
        let spent = Int(Date().timeIntervalSince(started) * 1_000)
        log.write("files: \(document.lineStarts.count) lines to read, laid out in \(spent) ms")
        let isElsewhere = document.isPartial || document.isLossy || RemoteFileReference.isAbsolute(document.path)
        let band = PanelBand.make(reason ?? heldBack(document), actions: isElsewhere ? places(of: document.path) : [])
        return fileFrame(page(text), band: band)
    }

    private func page(_ text: any FileTextView) -> Grid {
        let find = FileFind(in: text, editor: (text as? EditedFileView)?.editor, log: log), page = Grid()
        shown = text
        self.find = find
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            page.rowDefinitions.append(row)
        }
        page.children.append(find.view)
        try? Grid.setRow(text.element, 1)
        page.children.append(text.element)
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
