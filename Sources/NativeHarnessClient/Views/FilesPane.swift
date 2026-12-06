import SwiftUI

/// The local task and new-task screen share the explorer and document tabs.
struct TaskFilesPane: View {
    let workspaceURL: URL
    let workspace: TaskWorkspaceState
    let tab: WorkSurfaceTab
    let onClose: () -> Void
    let openInBrowser: @MainActor (URL) -> Void

    var body: some View {
        let path = TaskSurfaceNavigationProjection.filePath(inTab: tab.id)
        FilesPane(workspaceURL: workspaceURL,
                  state: path.map { workspace.fileTabs.reader(for: $0, in: workspaceURL) } ?? workspace.files,
                  onClose: onClose, openInBrowser: openInBrowser, tab: tab,
                  openFile: { if !workspace.openFileTab($0, in: workspaceURL) { NSSound.beep() } },
                  openExplorer: {
                      workspace.setPanels(TaskSurfaceNavigationProjection.showing("files", in: workspace.panels))
                      workspace.keyboardFocus.move(to: .files)
                  })
            .id(tab.id)
    }
}

struct FilesPane: View {
    let workspaceURL: URL
    @Bindable var state: WorkspaceFilesState
    let onClose: () -> Void
    /// Opens a page in the task's browser panel; nil where the task has none.
    var openInBrowser: (@MainActor (URL) -> Void)?
    /// The local panel's file or explorer tab. The remote panel browses and reads in one pane.
    var tab: WorkSurfaceTab?
    var openFile: ((URL) -> Void)?
    var openExplorer: (() -> Void)?
    private var isExplorer: Bool { tab?.id == "files" }
    private var isFileTab: Bool { TaskSurfaceNavigationProjection.filePath(inTab: tab?.id) != nil }
    @FocusState private var isReaderFocused: Bool
    @FocusState private var isSearchFocused: Bool
    @State private var confirmsDiscard = false
    @State private var preview: (documentID: UUID, revision: UUID, content: WorkspaceFilePreview)?
    @State private var mountedReader: UUID?
    @State private var panelWidth: CGFloat = 0
    @Environment(\.openURL) private var openURL
    /// The tasks that edited or read the open file.
    @State private var fileTasks = FileTasks()
    @Environment(\.taskKeyboardFocus) private var keyboardFocus
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        if isFileTab {
            pane
                .focusable(interactions: .edit)
                .focusEffectDisabled()
                .focused($isReaderFocused)
                .focusedValue(\.yardletCloseFileTab, onClose)
                // The source editor takes focus itself. A preview or error page can take it here,
                // and native descendants such as PDFView and the editor share the same close action.
                .taskFocus(.files, isFocused: $isReaderFocused, enabled: previewTakesFocus)
        } else {
            pane
        }
    }

    private var pane: some View {
        VStack(spacing: 0) {
            WorkSurfaceHeader(
                title: tab?.title ?? state.preferences.selectedPath.map { URL(filePath: $0).lastPathComponent } ?? L10n.string("Files"),
                systemName: tab?.systemName ?? (state.preferences.selectedPath == nil ? "folder" : "doc.text"),
                workspaceURL: isExplorer ? workspaceURL : state.preferences.selectedPath.map(fileURL) ?? workspaceURL,
                // Closes the tab as every tab's close does; the folder button goes back to the list.
                onClose: onClose
            ) {
                if tab == nil || isExplorer { fileControls }
            }
            if tab != nil && !isExplorer {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    fileControls
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                Divider()
            }
            if isExplorer { filePicker } else { fileContent }
        }
        .background(ParityTheme.canvas)
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { panelWidth = $0 }
        .onChange(of: state.document?.id) { _, id in
            if preview?.documentID != id { preview = nil }
        }
        .confirmationDialog(L10n.string("Discard unsaved changes?"), isPresented: $confirmsDiscard) {
            Button(L10n.string("Discard changes"), role: .destructive) { state.discard(in: workspaceURL) }
        }
        .task {
            if !isExplorer { state.restore(in: workspaceURL) }
            if isExplorer || tab == nil { await state.loadIndex(in: workspaceURL) }
        }
    }

    private var previewTakesFocus: Bool {
        if let document = state.document { return !showsSource(document) }
        return state.media != nil || state.fileError != nil || state.preferences.selectedPath == nil
    }

    @ViewBuilder
    private var fileControls: some View {
        fileViewPicker
        if state.isDirty {
            Button(L10n.string("Save")) { Task { await state.save(in: workspaceURL) } }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!state.canEdit)
            ParityIconButton(systemName: "arrow.uturn.backward", help: L10n.string("Discard changes")) { confirmsDiscard = true }
                .disabled(state.isSaving)
        }
        if !isExplorer, let page = state.preferences.selectedPath.flatMap(webPage), let openInBrowser {
            ParityIconButton(systemName: "globe", help: L10n.string("Open in the browser panel")) { openInBrowser(page) }
        }
        if !isExplorer && (state.preferences.selectedPath != nil || state.fileError != nil) {
            ParityIconButton(systemName: "folder", help: L10n.string("Files"), action: showPicker)
        }
        ParityIconButton(systemName: "arrow.clockwise", help: L10n.string("Refresh")) {
            if !isExplorer, let path = state.preferences.selectedPath {
                if state.isDirty { confirmsDiscard = true }
                else { state.open(WorkspaceFileLocation(relativePath: path), in: workspaceURL, refresh: true) }
            } else { Task { await state.loadIndex(in: workspaceURL, force: true) } }
        }
        .disabled(state.isLoading || state.isIndexing)
    }

    @ViewBuilder
    private var fileContent: some View {
        if let error = state.saveError {
            Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled).padding(10)
        }
        if let error = state.fileError {
            WorkSurfaceEmptyState(title: L10n.string("File unavailable"), message: error, systemName: "doc.badge.ellipsis") {
                // A file the panel cannot show (an image, a folder, an app) is still a click away.
                if state.isLocal, let path = state.preferences.selectedPath {
                    FileElsewhereButtons(url: fileURL(path)).controlSize(.small)
                }
            }
        } else if let media = state.media {
            VStack(spacing: 0) {
                if !fileTasks.isEmpty {
                    FileTasksLine(tasks: fileTasks).padding(.horizontal, 10).padding(.vertical, 7)
                    Divider()
                }
                WorkspaceFileMediaView(media: media).id(media.url)
            }
            .loadsFileTasks(for: state.isLocal ? media.url : nil, into: $fileTasks)
        } else if let document = state.document {
            VStack(spacing: 0) {
                FileNotice(document: document, url: fileURL(document.path), isLocal: state.isLocal)
                if !fileTasks.isEmpty {
                    FileTasksLine(tasks: fileTasks).padding(.horizontal, 10).padding(.vertical, 7)
                    Divider()
                }
                documentContent(document)
            }
            .loadsFileTasks(for: state.isLocal ? fileURL(document.path) : nil, into: $fileTasks)
        } else if state.isLoading {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else { filePicker }
    }

    @ViewBuilder
    private var fileViewPicker: some View {
        if let document = state.document, state.previewKind != nil {
            let previewTitle = L10n.string("Preview")
            let sourceTitle = L10n.string("File source", fallback: "Source")
            let viewTitle = L10n.string("File view")
            let source = showsSource(document)
            Group {
                // Leave room for the file title and Save when the sidebar is narrow.
                if panelWidth < (state.isDirty ? 460 : 355) {
                    Button(source ? previewTitle : sourceTitle) { selectFileView(source ? .preview : .source) }
                        .buttonStyle(.bordered)
                        .help(viewTitle)
                } else {
                    Picker(viewTitle, selection: Binding(
                        get: { source ? .source : .preview },
                        set: { selectFileView($0) }
                    )) {
                        Text(previewTitle).tag(WorkspaceFileView.preview)
                        Text(sourceTitle).tag(WorkspaceFileView.source)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
            }
            .controlSize(.small)
            .disabled(!allowsPreview(document))
        }
    }

    private func allowsPreview(_ document: WorkspaceFileDocument) -> Bool {
        if state.previewKind == .markdown && document.isPartial { return false }
        // Keep a size or rendering fallback for the life of this open file, including edits.
        if preview?.documentID == document.id, case .sourceOnly? = preview?.content { return false }
        return true
    }

    private func showsSource(_ document: WorkspaceFileDocument) -> Bool {
        state.fileView == .source || !allowsPreview(document)
    }

    private func selectFileView(_ view: WorkspaceFileView) {
        state.selectFileView(view)
        if isFileTab || view == .source { keyboardFocus?.move(to: .files) }
    }

    private func documentContent(_ document: WorkspaceFileDocument) -> some View {
        let isSource = showsSource(document)
        return VStack(spacing: 0) {
            if !allowsPreview(document), !document.isPartial, state.fileView == .preview {
                Text(L10n.string("File is too large to preview"))
                    .font(.caption).foregroundStyle(.secondary).padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ParityTheme.subtleFill)
            }
            ZStack {
                // Keep the editor and its undo manager alive once it has been visited.
                if isSource || mountedReader == document.id {
                    WorkspaceFileReader(document: document,
                        bookmark: state.preferences.bookmarks[document.path] ?? .init(),
                        location: state.requestedLocation, navigationID: state.navigationID,
                        fontSize: 12 * interfaceScale, focus: isSource ? keyboardFocus : nil,
                        onBookmark: { state.preferences.bookmarks[document.path] = $0 },
                        onNavigated: { state.didNavigate($0) }, onEdit: document.isEditable ? { state.edit($0) } : nil,
                        isSaving: state.isSaving, isVisible: isSource)
                        .id(document.id)
                        .opacity(isSource ? 1 : 0)
                        .allowsHitTesting(isSource)
                        .accessibilityHidden(!isSource)
                }
                if !isSource { renderedFile(document) }
            }
        }
        .onChange(of: isSource ? document.id : nil, initial: true) { _, id in
            if let id { mountedReader = id }
        }
        .task(id: isSource ? nil : document.revision) {
            guard !isSource, preview?.revision != document.revision, let kind = state.previewKind else { return }
            let parsed = await Task.detached(priority: .userInitiated) {
                WorkspaceFilePreview.read(document, as: kind)
            }.value
            guard !Task.isCancelled, state.document?.revision == document.revision else { return }
            preview = (document.id, document.revision, parsed)
        }
    }

    @ViewBuilder
    private func renderedFile(_ document: WorkspaceFileDocument) -> some View {
        if let preview, preview.revision == document.revision {
            switch preview.content {
            case let .markdown(markdown):
                let folder = fileURL(document.path).deletingLastPathComponent()
                markdownPreview(markdown, source: document.text, revision: document.revision, folder: folder)
            case let .table(data):
                VStack(spacing: 0) {
                    if let notice = data.notice {
                        HStack {
                            Text(L10n.string(notice == .limited ? "Table preview is limited" : "Table preview stopped at a malformed row"))
                                .lineLimit(2)
                            Spacer()
                            Button(L10n.string("View source")) { selectFileView(.source) }
                                .buttonStyle(.borderless)
                        }
                        .font(.caption).foregroundStyle(.secondary).padding(8)
                        .background(ParityTheme.subtleFill)
                        Divider()
                    }
                    if data.columnCount > 0 {
                        WorkspaceTablePreview(preview: data, revision: document.revision)
                    } else if data.notice == nil {
                        WorkSurfaceEmptyState(title: L10n.string("No table data"), systemName: "tablecells")
                    } else {
                        Spacer()
                    }
                }
            case .sourceOnly: EmptyView()
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func openMarkdownLink(_ url: URL, relativeTo folder: URL) -> OpenURLAction.Result {
        guard url.scheme == nil || url.isFileURL else { openURL(url); return .handled }
        guard let target = WorkspaceMarkdownLinks.fileURL(url, relativeTo: folder) else { return .discarded }
        if state.isLocal, FileMenuActions.openFolderLink(target, in: workspaceURL) { return .handled }
        if let openFile {
            openFile(target)
        } else if state.isLocal {
            state.open(target, in: workspaceURL)
        } else {
            state.open(WorkspaceMarkdownLinks.hostLocation(target, in: workspaceURL), in: workspaceURL)
        }
        return .handled
    }

    private func markdownPreview(_ markdown: WorkspaceMarkdownFile, source: String, revision: UUID, folder: URL) -> some View {
        let images = state.isLocal ? nil : RemoteMarkdownImages(state: state, workspace: workspaceURL, folder: folder)
        let action = OpenURLAction { url in openMarkdownLink(url, relativeTo: folder) }
        return WorkspaceMarkdownPreview(markdown: markdown, source: source, revision: revision,
                                        documentFolder: state.isLocal ? folder : nil, remoteImages: images)
            .environment(\.openURL, action)
    }

    private var filePicker: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L10n.string("Find files"), text: $state.preferences.query)
                    .textFieldStyle(.plain).focused($isSearchFocused)
                    .onSubmit { if let path = state.matches.first { open(path) } }
            }
            .padding(12)
            Divider()
            if let error = state.indexError {
                WorkSurfaceEmptyState(title: L10n.string("Files unavailable"), message: error, systemName: "folder")
            } else if state.isIndexing && state.index.paths.isEmpty {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if state.matches.isEmpty {
                WorkSurfaceEmptyState(title: L10n.string("No files found"), systemName: "folder")
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(state.matches, id: \.self) { path in
                            Button { open(path) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "doc.text").foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(URL(filePath: path).lastPathComponent).foregroundStyle(.primary)
                                        // The folder it is in tells files of one name apart; a file at the
                                        // top of the folder has none, and its name stays on one line.
                                        if let folder = Self.folder(of: path) {
                                            Text(folder).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                }
                                .font(.callout).padding(.horizontal, 12).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless).parityPointer().help(path)
                            .contextMenu { fileMenu(path) }
                            .accessibilityLabel(path)
                        }
                    }.padding(.vertical, 4)
                }
            }
            if state.index.isLimited {
                Text(L10n.string("File list is limited"))
                    .font(.caption).foregroundStyle(.secondary).padding(8)
            }
        }
        .taskFocus(.files, isFocused: $isSearchFocused)
    }

    /// A listed file's right-click menu: its app and Finder on this Mac, and its path either way.
    @ViewBuilder
    private func fileMenu(_ path: String) -> some View {
        let url = fileURL(path)
        if state.isLocal {
            if let page = webPage(path), let openInBrowser {
                Button(L10n.string("Open in the browser panel")) { openInBrowser(page) }
            }
            if !FileElsewhereButtons.runs(url) {
                Button(L10n.string("Open in its app")) { FileMenuActions.open(url) }
            }
            Button(L10n.string("Show in Finder")) { FileMenuActions.reveal(url) }
            Divider()
        }
        Button(L10n.string("Copy path")) { FileMenuActions.copyPath(url) }
        Button(L10n.string("Copy relative path")) { TranscriptClipboard.copy(path) }
    }

    /// A path the panel holds: relative to the task's folder, or absolute for a file outside it.
    private func fileURL(_ path: String) -> URL {
        WorkspaceFileLocation.url(for: path, in: workspaceURL)
    }

    /// The page an HTML file of this Mac is, for the task's browser panel; nil for another file or a host's.
    func webPage(_ path: String) -> URL? {
        state.isLocal ? WorkspaceFileLocation.webPage(fileURL(path), in: workspaceURL) : nil
    }

    /// The folder a listed file is in, relative to the workspace; nil for a file at its top.
    nonisolated static func folder(of path: String) -> String? {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return nil }
        return String(path[..<slash])
    }

    private func open(_ path: String) {
        if let openFile { openFile(fileURL(path)); return }
        state.open(WorkspaceFileLocation(relativePath: path), in: workspaceURL)
        keyboardFocus?.move(to: .files)
    }

    private func showPicker() {
        if let openExplorer { openExplorer() } else { state.showPicker() }
        keyboardFocus?.move(to: .files)
    }
}

/// One line over a file the panel does not show as usual: past 2 MB without colors or editing, past
/// 20 MB only its beginning, outside the task's folder or not UTF-8 read-only, with the file's own app
/// and Finder for the rest.
private struct FileNotice: View {
    let document: WorkspaceFileDocument
    let url: URL
    var isLocal = true

    var body: some View {
        let isOutside = WorkspaceFileLocation(relativePath: document.path).isOutsideWorkspace
        if document.isPartial || document.isLossy || !document.isEditable {
            HStack(spacing: 10) {
                Text(L10n.string(document.isPartial ? "Large file: only its beginning is shown"
                                 : isOutside ? "Outside the task's folder: not editable here"
                                 : document.isLossy ? "Not UTF-8: what doesn't decode shows as �, not editable here"
                                 : "Large file: shown without syntax highlighting or editing"))
                    .lineLimit(1).truncationMode(.tail)
                    .help(isOutside ? document.path : "")
                Spacer(minLength: 0)
                if isLocal && (document.isPartial || isOutside || document.isLossy) { FileElsewhereButtons(url: url) }
            }
            .buttonStyle(.borderless)
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ParityTheme.subtleFill)
        }
    }
}

/// The file in its own app and in Finder, for what the panel does not do. A program is only shown in
/// Finder: its own app would run it.
struct FileElsewhereButtons: View {
    let url: URL

    var body: some View {
        HStack(spacing: 10) {
            if !Self.runs(url) {
                Button(L10n.string("Open in its app")) { NSWorkspace.shared.open(url) }
            }
            Button(L10n.string("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    nonisolated static func runs(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && (isDirectory.boolValue ? NSWorkspace.shared.isFilePackage(atPath: path) : FileManager.default.isExecutableFile(atPath: path))
    }
}
