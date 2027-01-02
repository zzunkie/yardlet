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
    var unanswered: [String]? = nil
}

extension WorkspaceFileDraft {
    private enum CodingKeys: String, CodingKey {
        case text, originalText, digest, encoding, unanswered
    }

    private static let mark: Unicode.Scalar = "\u{FEFF}"

    func moved(to file: WorkspaceFileDocument) -> Self {
        var draft = self
        draft.originalText = file.text
        draft.digest = file.sourceDigest ?? digest
        draft.unanswered = nil
        return draft
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        text = try values.decode(String.self, forKey: .text)
        originalText = try values.decode(String.self, forKey: .originalText)
        digest = try values.decode(String.self, forKey: .digest)
        encoding = try values.decode(WorkspaceFileEncoding.self, forKey: .encoding)
        unanswered = try values.decodeIfPresent([String].self, forKey: .unanswered)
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
        try values.encodeIfPresent(unanswered, forKey: .unanswered)
    }
}

private enum ActiveSaveContext {
    struct Key: Hashable, Sendable {
        let stateID: UInt
        let path: String
    }

    @TaskLocal static var active: Set<Key> = []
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
    var hasUnsavedDrafts: Bool { !(preferences.drafts?.isEmpty ?? true) }
    func isSavingPath(_ path: String) -> Bool { savingPaths.contains(path) }
    private(set) var saveError: String?
    private(set) var saveStatus: WorkspaceFileSaveStatus = .idle
    private(set) var conflict: WorkspaceFileConflict?
    private(set) var externalChangeRevision = UUID()
    @ObservationIgnored var autoSaveDelay: Duration = .seconds(1)
    @ObservationIgnored var isAutoSaveEnabled: @MainActor () -> Bool
    @ObservationIgnored var resolveConflictAuthor: (@MainActor (String) async -> (name: String, harness: HarnessKind?)?)?
    @ObservationIgnored private var autoSaveTask: Task<Void, Never>?
    @ObservationIgnored private var activeWorkspace: URL?
    @ObservationIgnored private var lastingError: String?
    @ObservationIgnored private var savesAgain: Set<String> = []
    @ObservationIgnored private var saveWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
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
         viewDefaults: UserDefaults = .yardlet, isAutoSaveEnabled: (@MainActor () -> Bool)? = nil) {
        self.preferences = preferences
        self.provider = provider
        self.viewDefaults = viewDefaults
        self.isAutoSaveEnabled = isAutoSaveEnabled ?? { NewDesign.isOn && FileAutoSavePreference.isEnabled(in: viewDefaults) }
    }

    func selectFileView(_ view: WorkspaceFileView) {
        guard let kind = previewKind else { return }
        fileView = view
        viewDefaults.set(view.rawValue, forKey: kind.preferenceKey)
    }
    var isDirty: Bool { document.flatMap { preferences.drafts?[$0.path] } != nil }
    var canEdit: Bool { document?.isEditable == true && document?.sourceDigest != nil && !isSaving }

    func edit(_ text: String, in workspace: URL? = nil) {
        if let workspace { activeWorkspace = workspace }
        guard let document, document.isEditable, let digest = document.sourceDigest else { return }
        if text.isSameText(as: document.text) { return }
        var draft = preferences.drafts?[document.path] ?? .init(text: document.text, originalText: document.text, digest: digest, encoding: document.encoding)
        draft.text = text
        keep(draft, at: document.path)
        self.document = WorkspaceFileDocument(id: document.id, path: document.path, text: text, sourceDigest: draft.digest,
                                              encoding: draft.encoding, highlight: .later(keeping: document.highlightID))
        if saveError != lastingError || !isDirty { saveError = nil }
        if !isDirty && conflict == nil {
            cancelAutoSave()
            saveStatus = .idle
        } else if let active = conflict, active.path == document.path {
            refreshConflictForEdit(text, in: active)
            saveStatus = .paused
        } else {
            saveStatus = .edited
            scheduleAutoSave(in: workspace ?? activeWorkspace ?? resolvedWorkspace)
        }
        highlightLater()
    }

    func keep(_ draft: WorkspaceFileDraft?, at path: String) {
        var drafts = preferences.drafts ?? [:]
        drafts[path] = draft.flatMap { $0.unanswered == nil && $0.text.isSameText(as: $0.originalText) ? nil : $0 }
        preferences.drafts = drafts.isEmpty ? nil : drafts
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
        guard let path = document?.path ?? preferences.selectedPath else { return }
        await save(at: path, in: workspace)
    }

    func save(at path: String, in workspace: URL) async {
        activeWorkspace = workspace
        cancelAutoSave()
        let key = ActiveSaveContext.Key(stateID: UInt(bitPattern: ObjectIdentifier(self)), path: path)
        if savingPaths.contains(path) {
            if preferences.drafts?[path] != nil { savesAgain.insert(path) }
            if ActiveSaveContext.active.contains(key) { return }
            await withCheckedContinuation { continuation in
                saveWaiters[path, default: []].append(continuation)
            }
            return
        }
        guard preferences.drafts?[path] != nil else { return }
        savingPaths.insert(path)
        if document?.path == path { saveStatus = .saving }
        defer {
            savingPaths.remove(path)
            let waiters = saveWaiters.removeValue(forKey: path) ?? []
            for waiter in waiters { waiter.resume() }
        }
        var next = ActiveSaveContext.active
        next.insert(key)
        await ActiveSaveContext.$active.withValue(next) {
            repeat {
                savesAgain.remove(path)
                await write(path, in: workspace)
            } while savesAgain.contains(path)
        }
    }

    func waitForSaves() async {
        let active = Array(savingPaths)
        for path in active where savingPaths.contains(path) {
            await withCheckedContinuation { continuation in
                saveWaiters[path, default: []].append(continuation)
            }
        }
    }

    private static let unansweredLimit = 8
    private static let maxMergeRetries = 4

    private func write(_ path: String, in workspace: URL) async {
        guard var draft = preferences.drafts?[path] else { return }
        if document?.path == path { saveError = nil }
        lastingError = nil
        saveFailures[path] = nil
        if draft.unanswered == nil, draft.text.isSameText(as: draft.originalText) {
            keep(nil, at: path)
            if document?.path == path {
                conflict = nil
                saveStatus = .saved
            }
            return
        }
        var attempts = 0
        while attempts < Self.maxMergeRetries {
            attempts += 1
            guard let currentDraft = preferences.drafts?[path] else {
                if self.document?.path == path {
                    saveError = nil
                    if conflict?.path == path { conflict = nil }
                    saveStatus = .saved
                }
                return
            }
            draft = currentDraft
            var sent = draft
            if let digest = draft.encoding.data(draft.text).map(WorkspaceFileService.digest) {
                sent.unanswered = ((draft.unanswered ?? []).filter { $0 != digest } + [digest]).suffix(Self.unansweredLimit)
            }
            keep(sent, at: path)
            do {
                let result = try await provider.save(path: path, text: draft.text, expectedDigest: draft.digest,
                                                     encoding: draft.encoding, in: workspace)
                let newer = preferences.drafts?[path].flatMap { $0.text.isSameText(as: draft.text) ? nil : $0 }
                keep(newer?.moved(to: result), at: path)
                if let current = self.document, current.path == path {
                    saveError = nil
                    if conflict?.path == path { conflict = nil }
                    saveStatus = newer == nil ? .saved : .edited
                    let nextText = preferences.drafts?[path]?.text ?? result.text
                    let externallyChanged = !nextText.isSameText(as: current.text)
                    show(nextText, of: result, in: current, externalChange: externallyChanged)
                }
                return
            } catch {
                if case WorkspaceFileError.changedOnDisk = error {
                    if draft.unanswered != nil, await takesOwnWrite(at: path, in: workspace) {
                        continue
                    }
                    let outcome = await handleChangedOnDisk(path: path, sentDraft: draft, in: workspace)
                    switch outcome {
                    case .retryMerged:
                        continue
                    case .completed, .paused:
                        return
                    }
                }
                if Self.isMissingDiskFileError(error) {
                    let latest = preferences.drafts?[path] ?? draft
                    let existing = conflict?.path == path ? conflict : nil
                    let missing = WorkspaceFileConflict.missing(
                        path: path,
                        baseText: latest.originalText,
                        mineText: latest.text,
                        encoding: latest.encoding,
                        authorName: existing?.authorName,
                        authorHarness: existing?.authorHarness
                    )
                    if var kept = preferences.drafts?[path] {
                        kept.unanswered = draft.unanswered
                        keep(kept, at: path)
                    }
                    if self.document?.path == path || self.document == nil {
                        setSaveState(status: .paused, error: WorkspaceFileError.words(for: error), conflict: missing)
                    } else {
                        saveFailures[path] = WorkspaceFileError.words(for: error)
                    }
                    return
                }
                let isAnswered = switch error {
                case WorkspaceFileError.unreached: false
                case is WorkspaceFileError: true
                default: provider.isLocal
                }
                if isAnswered, var kept = preferences.drafts?[path] {
                    kept.unanswered = draft.unanswered
                    keep(kept, at: path)
                }
                if self.document?.path == path || self.document == nil {
                    saveError = error.localizedDescription
                    saveStatus = .paused
                    if preferences.drafts?[path]?.text.isSameText(as: draft.text) == false { lastingError = saveError }
                } else {
                    saveFailures[path] = error.localizedDescription
                }
                return
            }
        }
        if self.document?.path == path || self.document == nil {
            saveError = WorkspaceFileError.changedOnDisk.localizedDescription
            saveStatus = .paused
        }
    }

    private func takesOwnWrite(at path: String, in workspace: URL) async -> Bool {
        guard case let .document(file)? = try? await provider.read(.init(relativePath: path), in: workspace),
              let digest = file.sourceDigest, let draft = preferences.drafts?[path], digest != draft.digest,
              draft.unanswered?.contains(digest) == true else { return false }
        keep(draft.moved(to: file), at: path)
        if let document, document.path == path { show(draft.text, of: file, in: document) }
        return true
    }

    func show(_ text: String, of file: WorkspaceFileDocument, in shown: WorkspaceFileDocument, externalChange: Bool = false) {
        if externalChange { externalChangeRevision = UUID() }
        document = WorkspaceFileDocument(id: shown.id, path: shown.path, text: text, sourceDigest: file.sourceDigest,
                                         encoding: file.encoding, highlight: .later(keeping: shown.highlightID))
        highlightLater()
    }

    func setSaveState(status: WorkspaceFileSaveStatus, error: String? = nil, conflict: WorkspaceFileConflict? = nil) {
        saveStatus = status
        saveError = error
        self.conflict = conflict
    }

    func setConflict(_ next: WorkspaceFileConflict?) {
        conflict = next
    }

    func scheduleAutoSave(in workspace: URL?) {
        cancelAutoSave()
        guard let workspace, isAutoSaveEnabled(), conflict == nil else { return }
        let delay = autoSaveDelay
        autoSaveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.isAutoSaveEnabled(), self.conflict == nil else { return }
            await self.save(in: workspace)
        }
    }

    func cancelAutoSave() {
        autoSaveTask?.cancel()
        autoSaveTask = nil
    }

    static func isMissingDiskFileError(_ error: any Error) -> Bool {
        if case WorkspaceFileError.notAFile = error { return true }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.code == CocoaError.fileReadNoSuchFile.rawValue
                || nsError.code == CocoaError.fileNoSuchFile.rawValue
        }
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == 2
        }
        return false
    }

    private func unsaved(_ draft: WorkspaceFileDraft, over file: WorkspaceFileDocument) -> WorkspaceFileDraft? {
        guard let digest = file.sourceDigest else { return draft }
        if digest == draft.digest {
            var draft = draft
            if !savingPaths.contains(file.path), draft.text.isSameText(as: draft.originalText) { draft.unanswered = nil }
            return draft
        }
        if file.text.isSameText(as: draft.text) { return nil }
        return draft.unanswered?.contains(digest) == true ? draft.moved(to: file) : draft
    }

    private func words(for draft: WorkspaceFileDraft?, left: WorkspaceFileDraft?, over file: WorkspaceFileDocument) -> String? {
        let failure = saveFailures.removeValue(forKey: file.path)
        guard let draft, file.sourceDigest != draft.digest else { return failure }
        return left == draft ? WorkspaceFileError.changedOnDisk.localizedDescription : nil
    }

    func discard(in workspace: URL) {
        guard let path = document?.path, !isSaving else { return }
        cancelAutoSave()
        preferences.drafts?.removeValue(forKey: path)
        if preferences.drafts?.isEmpty == true { preferences.drafts = nil }
        saveError = nil
        conflict = nil
        saveStatus = .idle
        externalChangeRevision = UUID()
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
        activeWorkspace = workspace
        cancelAutoSave()
        preferences.selectedPath = location.relativePath
        requestedLocation = location
        navigationID = UUID()
        fileError = nil
        if document?.path != location.relativePath {
            conflict = nil
            saveStatus = .idle
        }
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
        let outsideAllowed = location.isOutsideWorkspace && provider.isLocal
            && WorkspaceFileEditPolicy.allowsOutsideEditing(of: WorkspaceFileLocation.url(for: location.relativePath, in: workspace))
        let editable = !provider.isLocal || !location.isOutsideWorkspace || outsideAllowed
        loadTask = Task { [weak self] in
            do {
                let content = try await provider.read(location, in: workspace)
                try Task.checkCancellation()
                var shown: WorkspaceFileDocument?, left = draft
                if case let .document(file) = content, let draft {
                    left = self?.unsaved(draft, over: file)
                    if let left { shown = await Self.document(of: left, at: file.path, isEditable: editable) }
                }
                guard let self, !Task.isCancelled, self.loadID == id else { return }
                guard self.preferences.drafts?[location.relativePath] == draft else {
                    return self.open(location, in: workspace, refresh: true)
                }
                switch content {
                case let .media(media): self.media = media
                case let .document(file):
                    self.saveError = self.words(for: draft, left: left, over: file)
                    if left != draft { self.keep(left, at: file.path) }
                    self.document = shown ?? file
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
            let draft = preferences.drafts?[file.path], left = draft.flatMap { unsaved($0, over: file) }
            saveError = words(for: draft, left: left, over: file)
            if left != draft { keep(left, at: file.path) }
            if let kept = preferences.drafts?[file.path] {
                if kept.digest != document.sourceDigest { show(kept.text, of: file, in: document) }
                return
            }
            guard !file.isSame(as: document) else { return }
        }
        media = nil
        document = file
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
        cancelAutoSave()
        loadTask?.cancel()
        loadID = UUID()
        preferences.selectedPath = nil
        document = nil
        media = nil
        fileError = nil
        conflict = nil
        saveStatus = .idle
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
