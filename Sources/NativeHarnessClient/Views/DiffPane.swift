import AppKit
import SwiftUI

struct DiffPane: View {
    let workspaceURL: URL
    var additionalRootURLs: [URL] = []
    @Binding var review: DiffReviewPreferences
    var codexChanges: [CodexChangeHandoff] = []
    var lastTurn: ReviewLastTurn = .notOffered
    var comments: Binding<[DiffComment]>? = nil
    var fileRewind: TaskFileRewindActions? = nil
    var reading: any GitDiffReading = GitDiffService()
    @State private var providerLastTurn: ReviewLastTurn?
    private var effectiveLastTurn: ReviewLastTurn { providerLastTurn ?? lastTurn }
    let onClose: () -> Void
    @Environment(\.openURL) private var openURL

    @State private var snapshot = DiffSnapshot(lines: [], isTruncated: false)
    @State private var emptyTitle: String?
    @State private var repositories: [URL] = []
    @State private var commits: [GitCommitSummary] = []
    @State private var errorMessage: String?
    @State private var mutationError: String?
    @State private var isNotRepository = false
    @State private var isLoading = false
    @State private var reloadTask: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var section: DiffFileSection?
    @State private var shownScope: GitDiffScope?
    @State private var loadedRepository: URL?
    @State private var loadedRoot: URL?
    @State private var shownTarget: GitDiffTarget?
    @State private var fileTasks = FileTasks()
    @State private var isMutating = false
    @State private var discardRequest: GitDiscardRequest?
    @State private var rewindRequest: FileRewindRequest?
    @FocusState private var isRefreshFocused: Bool
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(spacing: 0) {
            WorkSurfaceHeader(
                title: L10n.string("Review"),
                systemName: "plus.rectangle",
                workspaceURL: selectedRepository ?? workspaceURL,
                status: statusText,
                statusTint: statusTint,
                onClose: onClose
            ) {
                ParityHeaderButton(systemName: "arrow.clockwise", help: L10n.string("Refresh")) {
                    reloadTask?.cancel()
                    reloadTask = Task { await reload() }
                }
                .focused($isRefreshFocused)
                .disabled(isLoading)
            }

            if !isNotRepository || effectiveLastTurn.isOffered {
                if NewDesign.isOn { designScopeBar } else { scopeBar }
            }
            if !NewDesign.isOn { Divider() }
            if let mutationError {
                Label(mutationError, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondaryText)
                    .padding(.horizontal, 10).padding(.vertical, ParitySpace.s8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ParityTheme.subtleFill)
                Divider()
            }

            if !codexChanges.isEmpty {
                CodexChangeContext(changes: codexChanges)
            }

            Group {
                if isLoading && snapshot.isEmpty {
                    ProgressView(L10n.string("Loading diff…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    WorkSurfaceEmptyState(
                        title: L10n.string("Diff unavailable"),
                        message: errorMessage,
                        systemName: "exclamationmark.triangle"
                    )
                } else if isNotRepository, review.scope != .lastTurn {
                    WorkSurfaceEmptyState(
                        title: L10n.string("Changes need a Git repository"),
                        message: L10n.string("None was found for this task, or its folder couldn’t be reached.")
                    )
                } else if snapshot.isEmpty {
                    WorkSurfaceEmptyState(title: emptyTitle ?? review.scope.emptyTitle)
                } else {
                    diffContent
                }
            }
            .background(NewDesign.isOn ? ParityTheme.canvas : Color(ThemeSurface.review))
        }
        .background(NewDesign.isOn ? ParityTheme.canvas : .clear)
        .sheet(item: $rewindRequest) { request in
            if let fileRewind { FileRewindReviewSheet(request: request, actions: fileRewind) { rewindRequest = nil } }
        }
        .task(id: fileRewind?.isIdle) { await fileRewind?.refresh() }
        .sheet(item: $discardRequest) { request in
            GitDiscardReviewSheet(request: request, onCancel: { discardRequest = nil }, onDiscard: {
                discardRequest = nil
                perform(.discard, frozen: request)
            })
        }
        .task(id: LoadKey(
            workspaceURL: workspaceURL,
            additionalRootURLs: additionalRootURLs,
            scope: review.scope,
            commit: review.commit,
            repositoryPath: review.repositoryPath,
            lastTurnRevision: review.scope == .lastTurn ? effectiveLastTurn.diff?.revision ?? "" : nil,
            rewindRevision: fileRewind?.state.revision ?? []
        )) {
            reloadTask?.cancel()
            if !(review.scope == .lastTurn && shownScope == .lastTurn) {
                snapshot = DiffSnapshot(lines: [], isTruncated: false)
            }
            await reload()
        }
        .onAppear {
            if !reading.isRemote, review.scope == .lastTurn, !effectiveLastTurn.isOffered { review.scope = .unstaged }
        }
        .onDisappear { reloadTask?.cancel() }
        .taskFocus(.diff, isFocused: $isRefreshFocused, enabled: !isLoading)
    }

    private var scopeBar: some View {
        HStack {
            repositoryPicker
            Picker(L10n.string("Review scope"), selection: $review.scope) {
                ForEach(offeredScopes, id: \.self) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            commitPicker
            Spacer(minLength: 0)
            mutationButtons
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var designScopeBar: some View {
        DiffDesignScopeBar(files: snapshot.files, scopes: offeredScopes, scope: $review.scope,
                           showsSecondRow: showsRepositoryPicker || showsCommitPicker,
                           showsActions: showsMutationButtons,
                           onRewind: fileRewind?.offersRewind == true ? { rewindRequest = .rewind } : nil) {
            repositoryPicker
            commitPicker
        } actions: {
            mutationButtons
        }
    }

    private var offeredScopes: [GitDiffScope] { GitDiffScope.offered(includingLastTurn: effectiveLastTurn.isOffered) }
    private var showsRepositoryPicker: Bool { repositories.count > 1 && review.scope != .lastTurn }
    private var showsCommitPicker: Bool { review.scope == .commit && selectedCommit != nil }
    private var showsMutationButtons: Bool { (review.scope == .unstaged || review.scope == .staged) && mutationIsAvailable }

    @ViewBuilder private var repositoryPicker: some View {
        if repositories.count > 1, review.scope != .lastTurn {
            Picker(L10n.string("Repository"), selection: Binding(
                get: { selectedRepository?.path(percentEncoded: false) ?? "" },
                set: { review.repositoryPath = $0 }
            )) {
                ForEach(repositories, id: \.self) { repository in
                    Text(repository.lastPathComponent).tag(repository.path(percentEncoded: false))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .help(selectedRepository?.path(percentEncoded: false) ?? "")
        }
    }

    @ViewBuilder private var commitPicker: some View {
        if review.scope == .commit, let commit = selectedCommit {
            Picker(L10n.string("Commit"), selection: Binding(
                get: { commit.id }, set: { review.commit = $0 }
            )) {
                ForEach(commits) { item in
                    Text(verbatim: "\(item.shortID)  \(item.subject)  ·  "
                        + item.date.formatted(date: .abbreviated, time: .omitted))
                        .tag(item.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(commit.subject)
        }
    }

    @ViewBuilder private var mutationButtons: some View {
        if review.scope == .unstaged, mutationIsAvailable {
            Button(L10n.string("Stage all")) { perform(.stage) }
                .disabled(mutationUnavailableReason != nil).help(mutationUnavailableReason ?? "")
            Button(L10n.string("Discard changes"), role: NewDesign.isOn ? .destructive : nil) {
                if let loadedRepository { discardRequest = .init(workspaceURL: loadedRepository, snapshot: snapshot) }
            }
            .disabled(mutationUnavailableReason != nil).help(mutationUnavailableReason ?? "")
        } else if review.scope == .staged, mutationIsAvailable {
            Button(L10n.string("Unstage all")) { perform(.unstage) }
                .disabled(mutationUnavailableReason != nil).help(mutationUnavailableReason ?? "")
        }
    }

    private struct LoadKey: Equatable {
        let workspaceURL: URL
        let additionalRootURLs: [URL]
        let scope: GitDiffScope
        let commit: String?
        let repositoryPath: String?
        let lastTurnRevision: String?
        let rewindRevision: [UUID]
    }

    private var selectedRepository: URL? {
        guard repositories.count > 1 else { return nil }
        var preferences = review
        return preferences.resolveRepository(among: repositories, workspaceURL: workspaceURL)
    }

    private var selectedCommit: GitCommitSummary? {
        var preferences = review
        return preferences.resolveCommit(among: commits)
    }

    private var selectedFile: DiffFile? {
        snapshot.file(at: review.selectedPath, section: section) ?? snapshot.files.first
    }

    private func select(_ file: DiffFile) {
        review.selectedPath = file.path
        section = snapshot.section(of: file)
    }

    private var diffContent: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                if proxy.size.width < 620 {
                    HStack(spacing: ParitySpace.s8) {
                        Picker(L10n.string("Changed file"), selection: Binding(
                            get: { selectedFile?.id ?? 0 },
                            set: { id in if let file = snapshot.files.first(where: { $0.id == id }) { select(file) } }
                        )) {
                            ForEach(snapshot.files) { file in
                                Text(file.path).tag(file.id)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(selectedFile?.path ?? "")
                        if let file = selectedFile {
                            DiffFileContent.summary(file)
                            if let preview = markdownPreview(for: file) { MarkdownReviewToggle(isOn: preview.isOn) }
                        }
                    }
                    .padding(10)
                    if !fileTasks.isEmpty {
                        FileTasksLine(tasks: fileTasks).padding(.horizontal, 10).padding(.bottom, ParitySpace.s8)
                    }
                    Divider()
                }
                HStack(spacing: 0) {
                    if proxy.size.width >= 620 {
                        fileList.frame(width: 200)
                        Divider()
                    }
                    if let file = selectedFile {
                        DiffFileContent(
                            file: file, width: proxy.size.width - (proxy.size.width >= 620 ? 201 : 0),
                            showsHeader: proxy.size.width >= 620,
                            commentRoot: comments == nil ? nil : commentRoot,
                            comments: comments ?? .constant([]),
                            markdownPreview: markdownPreview(for: file),
                            fileTasks: fileTasks,
                            fileURL: localURL(of: file)
                        )
                        .id(snapshot.section(of: file))
                    }
                }
                if snapshot.isTruncated {
                    Label(L10n.string("Preview limited. Some changes are not shown."), systemImage: "scissors")
                        .font(.caption).foregroundStyle(.secondaryText)
                        .padding(ParitySpace.s8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(ParityTheme.subtleFill)
                }
            }
        }
        .modifier(DiffDesignCard())
        .loadsFileTasks(for: isLoading || reading.isRemote ? nil : selectedFileURL, refresh: requestID.uuidString, into: $fileTasks)
    }

    private var selectedFileURL: URL? {
        guard let file = selectedFile else { return nil }
        if file.path.hasPrefix("/") { return URL(filePath: file.path) }
        return (review.scope == .lastTurn ? workspaceURL : loadedRoot ?? workspaceURL).appending(path: file.path)
    }

    private func localURL(of file: DiffFile) -> URL? {
        guard !reading.isRemote, file.newPath != nil else { return nil }
        if file.path.hasPrefix("/") { return URL(filePath: file.path) }
        return (review.scope == .lastTurn ? workspaceURL : loadedRoot ?? workspaceURL).appending(path: file.path)
    }

    @ViewBuilder
    private func fileMenu(_ file: DiffFile) -> some View {
        Button(L10n.string("Copy path")) { TranscriptClipboard.copy(file.path) }
        Button(L10n.string("Copy diff")) { TranscriptClipboard.copy(file.diffText) }
        if let url = localURL(of: file) {
            Divider()
            Button(L10n.string("Open in Files")) { openURL(url) }
            Button(L10n.string("Show in Finder")) { FileMenuActions.reveal(url) }
        }
    }

    private var fileList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                ForEach(snapshot.files) { file in
                    let parts = FileRewindReview.nameAndFolder(file.path)
                    Button { select(file) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(parts.name)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(ParityTheme.text)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if let folder = parts.folder {
                                    Text(folder)
                                        .font(.caption)
                                        .foregroundStyle(ParityTheme.text2)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                            }
                            HStack(spacing: ParitySpace.s8) {
                                Text(file.status).foregroundStyle(.secondaryText)
                                Spacer(minLength: 0)
                                Text("+\(file.additionCount)").foregroundStyle(.successTint)
                                Text("−\(file.deletionCount)").foregroundStyle(.badTint)
                            }.font(.caption)
                        }
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(selectedFile?.id == file.id ? ParityTheme.selectedFill : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).parityPointer()
                    .contextMenu { fileMenu(file) }
                    .accessibilityLabel(file.path)
                    .accessibilityValue("\(file.status), +\(file.additionCount), −\(file.deletionCount)")
                    .accessibilityAddTraits(selectedFile?.id == file.id ? .isSelected : [])
                    .help(file.path)
                }
            }.padding(6)
        }
    }

    private var commentRoot: String {
        let root = review.scope == .lastTurn ? workspaceURL : loadedRoot ?? workspaceURL
        let path = root.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private func markdownPreview(for file: DiffFile) -> DiffMarkdownPreview? {
        guard MarkdownReviewDiff.isMarkdown(file.path), !file.isBinary, let scope = shownScope,
              scope == .lastTurn || shownTarget != nil else { return nil }
        let sections = snapshot.files.filter { $0.path == file.path }
        let root = scope == .lastTurn ? workspaceURL : loadedRoot ?? workspaceURL
        let place = MarkdownReviewDiff.Place(scope: scope, target: shownTarget, repository: loadedRepository ?? root, root: root)
        let document = file.url(in: root) ?? root.appending(path: file.path)
        return DiffMarkdownPreview(
            isOn: Binding(get: { review.rendersMarkdown == true }, set: { review.rendersMarkdown = $0 ? true : nil }),
            loadID: place.loadID(of: file, sections: sections),
            documentFolder: reading.isRemote ? nil : document.deletingLastPathComponent(),
            load: {
                await MarkdownReviewDiff.outcome(of: file, sections: sections, at: place, using: reading)
            }
        )
    }

    private var statusText: String? {
        if isLoading { return L10n.string("Loading") }
        if errorMessage != nil { return L10n.string("Unavailable") }
        if NewDesign.isOn || (isNotRepository && review.scope != .lastTurn) { return nil }
        return snapshot.countsTitle
    }

    private var statusTint: Color {
        errorMessage != nil ? .badTint : ParityTheme.text2
    }

    private var mutationIsAvailable: Bool {
        !isLoading && !isMutating && !snapshot.changeableFiles.isEmpty && !snapshot.isTruncated
            && shownScope == review.scope && loadedRepository != nil
    }

    private var mutationUnavailableReason: String? { reading.mutationUnavailableReason }

    private func perform(_ action: GitMutation, frozen: GitDiscardRequest? = nil) {
        guard mutationUnavailableReason == nil, !isMutating,
              let root = frozen?.workspaceURL ?? loadedRepository else { return }
        let expected = frozen?.snapshot ?? snapshot
        let reading = reading
        isMutating = true
        mutationError = nil
        Task {
            defer { isMutating = false }
            do {
                try await reading.mutate(action, workspaceURL: root, expected: expected)
                await reload()
            } catch { let words = error.localizedDescription; await reload(); mutationError = words }
        }
    }

    private func reload() async {
        let ticket = UUID()
        requestID = ticket
        mutationError = nil
        if reading.isRemote {
            isLoading = true
            do {
                let last = try await reading.lastTurn()
                guard requestID == ticket, !Task.isCancelled else { return }
                providerLastTurn = last
                if review.scope == .lastTurn, !effectiveLastTurn.isOffered { review.scope = .unstaged }
            } catch {
                guard requestID == ticket, !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isLoading = false
                return
            }
        }
        let scope = review.scope
        if scope == .lastTurn {
            await showLastTurn(ticket: ticket)
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            let service = reading
            let found = additionalRootURLs.isEmpty
                ? []
                : try await service.repositories(containing: [workspaceURL] + additionalRootURLs)
            try Task.checkCancellation()
            guard requestID == ticket else { return }
            repositories = found
            var resolved = review
            let repository = resolved.resolveRepository(among: found, workspaceURL: workspaceURL)
            let read = try await DiffReviewReading.read(resolved, in: repository, using: service) { listed in
                if requestID == ticket { commits = listed }
            }
            guard requestID == ticket, review.scope == scope else { return }
            let result = read.snapshot
            snapshot = result
            loadedRepository = repository
            loadedRoot = read.root ?? repository
            shownScope = scope
            shownTarget = read.target
            emptyTitle = read.emptyTitle
            isNotRepository = false
            if review.repositoryPath != resolved.repositoryPath { review.repositoryPath = resolved.repositoryPath }
            if scope == .commit, review.commit != read.commit { review.commit = read.commit }
            if !result.files.contains(where: { $0.path == review.selectedPath }) {
                review.selectedPath = result.files.first?.path
            }
        } catch is CancellationError {
            if requestID == ticket { isLoading = false }
            return
        } catch GitDiffServiceError.notARepository {
            guard requestID == ticket, review.scope == scope else { return }
            snapshot = DiffSnapshot(lines: [], isTruncated: false)
            loadedRepository = nil
            shownScope = scope
            emptyTitle = nil
            isNotRepository = true
        } catch {
            guard requestID == ticket, review.scope == scope else { return }
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func showLastTurn(ticket: UUID) async {
        let read = await DiffReviewReading.lastTurn(effectiveLastTurn.diff)
        let result = read.snapshot
        guard requestID == ticket, review.scope == .lastTurn else { return }
        snapshot = result
        shownScope = .lastTurn
        shownTarget = nil
        errorMessage = nil
        isLoading = false
        emptyTitle = read.emptyTitle
        if !result.files.contains(where: { $0.path == review.selectedPath }) {
            review.selectedPath = result.files.first?.path
        }
    }
}

private struct CodexChangeContext: View {
    let changes: [CodexChangeHandoff]
    @State private var outcomes: [CodexChangeHandoff.ID: CodexEditorHandoffOutcome] = [:]
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ScrollView {
                VStack(alignment: .leading, spacing: 5) { changeRows }
                    .padding(.vertical, 5)
            }
            .frame(height: min(120, CGFloat(changes.count) * 30))
        } label: {
            HStack(spacing: 6) {
                Label(L10n.string("Codex changes"), systemImage: "link")
                Text("\(changes.count)").monospacedDigit()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondaryText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ParityTheme.separator).frame(height: 1)
        }
    }

    private var changeRows: some View {
        ForEach(changes) { change in
            VStack(alignment: .leading, spacing: 3) {
                Button {
                    guard let url = change.verifiedURL else { return }
                    outcomes[change.id] = CodexEditorHandoffProjection.outcome(
                        opened: NSWorkspace.shared.open(url)
                    )
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: change.isVerified ? "checkmark.shield" : "xmark.shield")
                            .foregroundStyle(change.isVerified ? .successTint : .badTint)
                        Text(change.locationLabel)
                            .font(.caption.monospaced()).fontDesign(nil)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(change.status)
                            .font(.caption2)
                            .foregroundStyle(.tertiaryText)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .parityPointer()
                .disabled(!change.isVerified)
                .accessibilityLabel(change.locationLabel)
                .accessibilityValue(
                    change.isVerified
                        ? L10n.string("Open in editor")
                        : L10n.string("Path is outside the task workspace")
                )
                .help(
                    change.isVerified
                        ? change.verifiedURL?.path(percentEncoded: false) ?? change.relativePath
                        : L10n.string("Path is outside the task workspace")
                )
                outcomeLabel(for: outcomes[change.id])
            }
        }
    }

    @ViewBuilder
    private func outcomeLabel(for outcome: CodexEditorHandoffOutcome?) -> some View {
        if let outcome {
            Label(
                L10n.string(CodexEditorHandoffProjection.messageKey(for: outcome)),
                systemImage: CodexEditorHandoffProjection.symbolName(for: outcome)
            )
            .font(.caption2)
            .foregroundStyle(outcome == .opened ? ParityTheme.text2 : Color.badTint)
            .accessibilityValue(L10n.string(CodexEditorHandoffProjection.messageKey(for: outcome)))
        }
    }
}
