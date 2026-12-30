import Foundation
import Observation

struct FileReadingBookmark: Codable, Equatable {
    var line = 1
    var lineOffset: Double = 0
    var horizontalOffset: Double = 0
}

struct WorkspaceFilePreferences: Codable, Equatable {
    var selectedPath: String?
    var query = ""
    var bookmarks: [String: FileReadingBookmark] = [:]
    var drafts: [String: WorkspaceFileDraft]? = nil
}

struct WorkspaceFileDraft: Codable, Equatable {
    var text: String
    var originalText: String
    var digest: String
    var encoding: WorkspaceFileEncoding
}

extension WorkspaceFileDraft {
    private enum CodingKeys: String, CodingKey {
        case text, originalText, digest, encoding
    }

    private static let mark: Unicode.Scalar = "\u{FEFF}"

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        text = try values.decode(String.self, forKey: .text)
        originalText = try values.decode(String.self, forKey: .originalText)
        digest = try values.decode(String.self, forKey: .digest)
        encoding = try values.decode(WorkspaceFileEncoding.self, forKey: .encoding)
        guard encoding == .utf8, originalText.unicodeScalars.first == Self.mark else { return }
        encoding = .utf8WithMark
        originalText.unicodeScalars.removeFirst()
        if text.unicodeScalars.first == Self.mark { text.unicodeScalars.removeFirst() }
    }

    func encode(to encoder: any Encoder) throws {
        let mark = encoding == .utf8WithMark ? String(Self.mark) : ""
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(mark + text, forKey: .text)
        try values.encode(mark + originalText, forKey: .originalText)
        try values.encode(digest, forKey: .digest)
        try values.encode(encoding == .utf8WithMark ? .utf8 : encoding, forKey: .encoding)
    }
}

@MainActor @Observable
final class WorkspaceFilesState {
    var preferences: WorkspaceFilePreferences { didSet { if preferences != oldValue { onChange?() } } }
    private(set) var resolvedWorkspace: URL?
    private(set) var index = WorkspaceFileIndex(paths: [], isLimited: false)
    private(set) var document: WorkspaceFileDocument?
    private(set) var media: WorkspaceFileMedia?
    private(set) var isIndexing = false
    private(set) var isLoading = false
    private var savingPaths: Set<String> = []
    var isSaving: Bool { document.map { savingPaths.contains($0.path) } ?? false }
    var hasSaves: Bool { !savingPaths.isEmpty }
    private(set) var saveError: String?
    private(set) var indexError: String?
    private(set) var fileError: String?
    private(set) var navigationID = UUID()
    private(set) var requestedLocation: WorkspaceFileLocation?
    private(set) var fileView: WorkspaceFileView = .source
    var previewKind: WorkspaceFilePreviewKind? { document.flatMap { WorkspaceFilePreviewKind(path: $0.path) } }
    @ObservationIgnored private let viewDefaults: UserDefaults
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var indexedWorkspace: URL?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var highlightTask: Task<Void, Never>?
    @ObservationIgnored private var loadID = UUID()
    @ObservationIgnored private var showsUnreadDraft = false
    @ObservationIgnored private var saveFailures: [String: String] = [:]
    @ObservationIgnored private var indexing: [(id: UUID, workspace: URL)] = []

    @ObservationIgnored let provider: any WorkspaceFiles
    var isLocal: Bool { provider.isLocal }

    init(preferences: WorkspaceFilePreferences = .init(), provider: any WorkspaceFiles = LocalWorkspaceFiles(),
         viewDefaults: UserDefaults = .yardlet) {
        self.preferences = preferences
        self.provider = provider
        self.viewDefaults = viewDefaults
    }

    func selectFileView(_ view: WorkspaceFileView) {
        guard let kind = previewKind else { return }
        fileView = view
        viewDefaults.set(view.rawValue, forKey: kind.preferenceKey)
    }
    var isDirty: Bool { document.flatMap { preferences.drafts?[$0.path] } != nil }
    var canEdit: Bool { document?.isEditable == true && document?.sourceDigest != nil && !isSaving }

    func edit(_ text: String) {
        guard let document, document.isEditable, let digest = document.sourceDigest else { return }
        var draft = preferences.drafts?[document.path] ?? .init(text: document.text, originalText: document.text, digest: digest, encoding: document.encoding)
        draft.text = text
        var drafts = preferences.drafts ?? [:]
        if text.isSameText(as: draft.originalText) { drafts.removeValue(forKey: document.path) } else { drafts[document.path] = draft }
        preferences.drafts = drafts.isEmpty ? nil : drafts
        self.document = WorkspaceFileDocument(id: document.id, path: document.path, text: text, sourceDigest: draft.digest,
                                              encoding: draft.encoding, highlight: .later(keeping: document.highlightID))
        saveError = nil
        highlightLater()
    }

    private func highlightLater() {
        highlightTask?.cancel()
        guard let document else { return }
        let text = document.text, path = document.path, revision = document.revision
        highlightTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let tokens = await Task.detached(priority: .userInitiated) {
                WorkspaceFileDocument.tokens(in: text, path: path)
            }.value
            guard let self, !Task.isCancelled, let current = self.document, current.revision == revision else { return }
            self.document = current.highlighted(tokens)
        }
    }

    func save(in workspace: URL) async {
        guard !isSaving, let document, let draft = preferences.drafts?[document.path] else { return }
        let path = document.path
        savingPaths.insert(path)
        saveError = nil
        saveFailures[path] = nil
        defer { savingPaths.remove(path) }
        do {
            let result = try await provider.save(path: path, text: draft.text, expectedDigest: draft.digest,
                                                 encoding: draft.encoding, in: workspace)
            var drafts = preferences.drafts ?? [:]
            if drafts[path]?.text.isSameText(as: draft.text) == true { drafts.removeValue(forKey: path) }
            else if var newer = drafts[path] { newer.originalText = result.text; newer.digest = result.sourceDigest!; drafts[path] = newer }
            preferences.drafts = drafts.isEmpty ? nil : drafts
            if let current = self.document, current.path == path {
                let text = drafts[path]?.text ?? result.text
                self.document = WorkspaceFileDocument(id: current.id, path: path, text: text, sourceDigest: result.sourceDigest,
                                                      encoding: result.encoding, highlight: .later(keeping: current.highlightID))
                highlightLater()
            }
        } catch {
            if self.document?.path == path {
                saveError = error.localizedDescription
            } else {
                saveFailures[path] = error.localizedDescription
            }
        }
    }

    func discard(in workspace: URL) {
        guard let path = document?.path, !isSaving else { return }
        preferences.drafts?.removeValue(forKey: path)
        if preferences.drafts?.isEmpty == true { preferences.drafts = nil }
        saveError = nil
        open(.init(relativePath: path), in: workspace, refresh: true)
    }

    var matches: [String] { Self.matches(preferences.query, in: index.paths) }

    nonisolated static func matches(_ query: String, in paths: [String], isCancelled: () -> Bool = { false }) -> [String] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return paths }
        return paths.filter { path in !isCancelled() && words.allSatisfy { path.localizedCaseInsensitiveContains($0) } }
    }

    func loadIndex(in workspace: URL, force: Bool = false, keepsShown: Bool = false) async {
        guard force || indexedWorkspace != workspace else { return }
        let id = UUID()
        indexing.removeAll { $0.workspace != workspace }
        indexing.append((id, workspace))
        isIndexing = true
        indexError = nil
        do {
            let result = try await provider.index(in: workspace)
            try Task.checkCancellation()
            guard let place = indexing.firstIndex(where: { $0.id == id }) else { return }
            indexing.removeFirst(place + 1)
            indexError = nil
            index = result
            resolvedWorkspace = result.workspaceURL ?? (isLocal ? workspace : nil)
            indexedWorkspace = result.workspaceURL ?? workspace
        } catch is CancellationError { }
        catch {
            let isUnreached = if case WorkspaceFileError.unreached = error { true } else { false }
            let isKept = keepsShown && isUnreached && !index.paths.isEmpty
            if !isKept, indexing.last?.id == id { indexError = error.localizedDescription }
        }
        indexing.removeAll { $0.id == id }
        isIndexing = !indexing.isEmpty
    }

    func open(_ url: URL, in workspace: URL) {
        do {
            guard isLocal else {
                open(.init(relativePath: url.isFileURL ? url.path(percentEncoded: false) : url.relativeString), in: workspace)
                return
            }
            open(try WorkspaceFileLocation.opening(url, in: workspace), in: workspace)
        }
        catch {
            loadTask?.cancel()
            loadID = UUID()
            preferences.selectedPath = nil
            requestedLocation = nil
            document = nil
            media = nil
            fileError = WorkspaceFileError.words(for: error)
            isLoading = false
        }
    }

    func open(_ location: WorkspaceFileLocation, in workspace: URL, refresh: Bool = false) {
        preferences.selectedPath = location.relativePath
        requestedLocation = location
        navigationID = UUID()
        fileError = nil
        if location.line != nil || location.column != nil { fileView = .source }
        else if document?.path != location.relativePath {
            fileView = WorkspaceFilePreviewKind(path: location.relativePath)?.preferredView(in: viewDefaults) ?? .source
        }
        if !refresh, !showsUnreadDraft, document?.path == location.relativePath { return }
        loadTask?.cancel()
        let id = UUID()
        loadID = id
        if refresh || showsUnreadDraft || document?.path != location.relativePath { document = nil }
        showsUnreadDraft = false
        media = nil
        isLoading = true
        let draft = preferences.drafts?[location.relativePath]
        let provider = provider
        let editable = !provider.isLocal || !location.isOutsideWorkspace
        loadTask = Task { [weak self] in
            do {
                let content = try await provider.read(location, in: workspace)
                try Task.checkCancellation()
                var shown: WorkspaceFileDocument?
                if case let .document(file) = content, let draft {
                    shown = await Self.document(of: draft, at: file.path, isEditable: editable)
                }
                guard let self, !Task.isCancelled, self.loadID == id else { return }
                guard self.preferences.drafts?[location.relativePath] == draft else {
                    return self.open(location, in: workspace, refresh: true)
                }
                switch content {
                case let .media(media): self.media = media
                case let .document(file):
                    let failure = self.saveFailures.removeValue(forKey: file.path)
                    if let draft, self.dropsDraft(draft, writtenIn: file) {
                        self.document = file
                        self.saveError = nil
                    } else {
                        self.document = shown ?? file
                        self.saveError = draft.map { file.sourceDigest != $0.digest } == true
                            ? WorkspaceFileError.changedOnDisk.localizedDescription : failure
                    }
                }
                self.isLoading = false
            } catch {
                var kept: WorkspaceFileDocument?
                if !Task.isCancelled, let draft {
                    kept = await Self.document(of: draft, at: location.relativePath, isEditable: editable)
                }
                guard let self, !Task.isCancelled, self.loadID == id else { return }
                guard self.preferences.drafts?[location.relativePath] == draft else {
                    return self.open(location, in: workspace, refresh: true)
                }
                let words = WorkspaceFileError.words(for: error)
                if let kept {
                    self.document = kept
                    self.showsUnreadDraft = true
                    self.saveError = words + "\n" + L10n.string("Your unsaved edits are kept.")
                } else {
                    self.fileError = words
                }
                self.isLoading = false
            }
        }
    }

    static let mediaReadAgainBytes = 4 * 1_048_576

    func readAgain(in workspace: URL, settle: @escaping @MainActor () -> Void = {}) {
        guard let path = preferences.selectedPath else { return }
        let location = WorkspaceFileLocation(relativePath: path)
        guard document?.path == path || media != nil else { return open(location, in: workspace, refresh: true) }
        loadTask?.cancel()
        let id = UUID()
        loadID = id
        isLoading = true
        let provider = provider, digest = document?.sourceDigest, held = media
        loadTask = Task { [weak self] in
            if let held, await held.isLarger(than: Self.mediaReadAgainBytes) {
                guard let self, !Task.isCancelled, self.loadID == id else { return }
                settle()
                self.isLoading = false
                return
            }
            let read: Result<WorkspaceFileContent, any Error>
            do { read = .success(try await provider.read(location, in: workspace)) } catch { read = .failure(error) }
            var isSameMedia = false
            if let held, case let .success(.media(copy)) = read { isSameMedia = await copy.isSame(as: held) }
            guard let self, !Task.isCancelled, self.loadID == id else { return }
            settle()
            self.isLoading = false
            switch read {
            case let .success(.media(copy)):
                guard !isSameMedia else { return provider.discard(copy) }
                self.document = nil
                self.media = copy
            case let .success(.document(file)): self.take(file, readFrom: digest)
            case let .failure(error): self.take(error, for: path)
            }
        }
    }

    private func take(_ file: WorkspaceFileDocument, readFrom digest: String?) {
        if let document {
            guard !isSaving, document.sourceDigest == digest else { return }
            showsUnreadDraft = false
            let failure = saveFailures.removeValue(forKey: file.path)
            if let draft = preferences.drafts?[file.path] {
                guard dropsDraft(draft, writtenIn: file) else {
                    saveError = file.sourceDigest == draft.digest ? failure : WorkspaceFileError.changedOnDisk.localizedDescription
                    return
                }
                saveError = nil
            } else {
                saveError = failure
            }
            guard !file.isSame(as: document) else { return }
        }
        media = nil
        document = file
    }

    private func dropsDraft(_ draft: WorkspaceFileDraft, writtenIn file: WorkspaceFileDocument) -> Bool {
        guard file.sourceDigest != draft.digest, file.text.isSameText(as: draft.text) else { return false }
        preferences.drafts?.removeValue(forKey: file.path)
        if preferences.drafts?.isEmpty == true { preferences.drafts = nil }
        return true
    }

    private func take(_ error: any Error, for path: String) {
        if case WorkspaceFileError.unreached = error { return }
        let words = WorkspaceFileError.words(for: error)
        if document != nil, preferences.drafts?[path] != nil {
            showsUnreadDraft = true
            saveError = words + "\n" + L10n.string("Your unsaved edits are kept.")
        } else {
            document = nil
            media = nil
            fileError = words
        }
    }

    private nonisolated static func document(of draft: WorkspaceFileDraft, at path: String,
                                             isEditable: Bool) async -> WorkspaceFileDocument {
        await Task.detached(priority: .utility) {
            WorkspaceFileDocument(path: path, text: draft.text, sourceDigest: draft.digest, encoding: draft.encoding,
                                  isEditable: isEditable)
        }.value
    }

    func restore(in workspace: URL) {
        guard document == nil || showsUnreadDraft, media == nil, !isLoading, let path = preferences.selectedPath else { return }
        open(WorkspaceFileLocation(relativePath: path), in: workspace)
    }

    func showPicker() {
        loadTask?.cancel()
        loadID = UUID()
        preferences.selectedPath = nil
        document = nil
        media = nil
        fileError = nil
        isLoading = false
    }

    func didNavigate(_ id: UUID) {
        if id == navigationID { requestedLocation = nil }
    }
}

extension String {
    func isSameText(as other: String) -> Bool {
        utf8.count == other.utf8.count && utf8.elementsEqual(other.utf8)
    }
}
