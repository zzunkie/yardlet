import AppKit
import SwiftUI

struct ImportConversationSheet: View {
    let model: AppModel
    let projects: [Project]
    let initialWorkspace: URL?
    let onDismiss: () -> Void

    @State private var harness: HarnessKind
    @State private var workspacePath: String
    @State private var otherFolder: URL?
    @State private var accountID: String
    @State private var proposedAccountID: String
    @State private var page = ImportableConversationPage(conversations: [])
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var error: String?
    @State private var importingID: String?
    @State private var searchTerm: String
    @State private var search: String
    @State private var selectedID: String?
    @FocusState private var isListFocused: Bool

    init(model: AppModel, projects: [Project], initialWorkspace: URL?, initialHarness: HarnessKind? = nil,
         initialSearchTerm: String? = nil, onDismiss: @escaping () -> Void) {
        self.model = model
        self.projects = projects
        self.initialWorkspace = initialWorkspace
        self.onDismiss = onDismiss
        let harness = initialHarness ?? .claudeCode
        let search = CodexHistorySearchProjection.searches(harness) ? (initialSearchTerm ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let other = initialWorkspace.flatMap { url in
            projects.contains { $0.contains(root: url) } ? nil : url.standardizedFileURL
        }
        let folders = Self.folders(in: projects, other: other)
        _harness = State(initialValue: harness)
        _otherFolder = State(initialValue: other)
        _workspacePath = State(initialValue:
            (initialWorkspace.flatMap { url in folders.first { Project.isSamePath($0.url, url) } } ?? folders.first)?.id ?? "")
        let accountID = Self.accountID(for: harness, in: model.connections)
        _accountID = State(initialValue: accountID)
        _proposedAccountID = State(initialValue: accountID)
        _searchTerm = State(initialValue: search)
        _search = State(initialValue: search)
    }

    private struct Folder: Identifiable, Hashable {
        let name: String
        let url: URL
        var id: String { url.standardizedFileURL.path(percentEncoded: false) }
    }

    private var folders: [Folder] { Self.folders(in: projects, other: otherFolder) }

    private static func folders(in projects: [Project], other: URL?) -> [Folder] {
        var seen = Set<String>()
        return (projects.flatMap { project in
            project.roots.map { root in
                Folder(name: project.roots.count > 1 ? "\(project.name) · \(root.lastPathComponent)" : project.name, url: root)
            }
        } + (other.map { [Folder(name: $0.lastPathComponent, url: $0)] } ?? []))
            .filter { seen.insert($0.id).inserted }
    }

    private static let chooseFolderTag = "choose-folder"

    private var folderSelection: Binding<String> {
        Binding(get: { workspacePath }, set: { id in
            guard id == Self.chooseFolderTag else { workspacePath = id; return }
            DispatchQueue.main.async { chooseFolder() }
        })
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = L10n.string("Open")
        guard panel.runModal() == .OK, let url = panel.url?.standardizedFileURL else { return }
        if let known = folders.first(where: { Project.isSamePath($0.url, url) }) {
            workspacePath = known.id
            return
        }
        otherFolder = url
        workspacePath = Folder(name: url.lastPathComponent, url: url).id
    }

    private var accounts: [AccountChoice] { Self.accounts(for: harness, in: model.connections) }

    private var harnesses: [HarnessKind] {
        [.claudeCode, .codex, .antigravityCLI] + HarnessCatalog.builtIns.map(\.id).filter {
            ACPSessionHistory.reads($0) && model.runtimeSelections.knownURL(for: $0) != nil
        }
    }

    private static func accounts(for harness: HarnessKind, in connections: ProviderConnectionStore) -> [AccountChoice] {
        connections.importChoices(for: harness)
    }

    private static func accountID(for harness: HarnessKind, in connections: ProviderConnectionStore) -> String {
        let accounts = accounts(for: harness, in: connections)
        let selected = connections.selection[harness]
        return accounts.first { $0.connection?.id == selected }?.id ?? accounts.first?.id ?? ""
    }

    private var account: AccountChoice? { accounts.first { $0.id == accountID } ?? accounts.first }

    private var searches: Bool { CodexHistorySearchProjection.searches(harness) }

    var body: some View {
        ScrollViewReader { proxy in
            content
                .modalListNavigation(page.conversations.map(\.id), selection: $selectedID, proxy: proxy,
                                     choose: chooseSelected,
                                     returnInTextField: searchTerm.trimmingCharacters(in: .whitespacesAndNewlines) == search)
        }
        .modalInitialFocus($isListFocused)
        .modalKeyboardScope(isBusy: importingID != nil, back: {
            guard !searchTerm.isEmpty || !search.isEmpty else { return false }
            searchTerm = ""
            search = ""
            return true
        }, dismiss: onDismiss)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.string("Import conversation")).font(.headline)
                Spacer()
                Button(L10n.string("Done"), action: onDismiss)
            }
            Text(L10n.string("Continue a conversation started in another app or CLI. Its history stays where it is."))
                .font(.callout).foregroundStyle(.secondaryText)
            Picker(L10n.string("Harness"), selection: $harness) {
                ForEach(harnesses) { harness in
                    Text(harnesses.count > 3 ? harness.shortDisplayName : harness.displayName).tag(harness)
                }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: harnesses.count > 3 ? nil : 420)
            HStack(spacing: 12) {
                if folders.isEmpty {
                    Button(L10n.string("Choose folder…"), action: chooseFolder)
                } else {
                    Picker(L10n.string("Project"), selection: folderSelection) {
                        ForEach(folders) { Text($0.name).tag($0.id) }
                        Divider()
                        Text(L10n.string("Choose folder…")).tag(Self.chooseFolderTag)
                    }
                    .frame(maxWidth: 320)
                }
                Picker(L10n.string("Account"), selection: $accountID) {
                    ForEach(accounts) { Text($0.title).tag($0.id) }
                }
                .frame(maxWidth: 280)
            }
            if searches { searchField }
            list
            if let error { Text(error).font(.callout).foregroundStyle(.warningTint) }
            if ImportableConversation.canBeOpenElsewhere(harness) {
                Text(L10n.string("A conversation still open in another app can be read here, and continues here once you close it there."))
                    .font(.caption).foregroundStyle(.secondaryText)
            }
        }
        .padding(20)
        .frame(width: 660, height: 540)
        .onChange(of: harness) { _, _ in
            selectAccount()
            searchTerm = ""
            search = ""
        }
        .task(id: "\(harness.rawValue)|\(workspacePath)|\(accountID)|\(search)") { await load() }
        .task(id: harness) {
            await model.connections.findUnsavedAccountHomes()
            await model.connections.check(defaultsOf: [harness], savedOf: [harness],
                runtimeSelections: model.runtimeSelections)
            let isOwn = accountID == proposedAccountID && accountID == AccountChoice.nativeID(for: harness)
            if isOwn || !accounts.contains(where: { $0.id == accountID }) { selectAccount() }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondaryText)
            TextField(designPrompt: L10n.string("Search Codex history"), text: $searchTerm)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(L10n.string("Search Codex history"))
                .accessibilityHint(L10n.string("Searches Codex history when submitted."))
                .onSubmit(submitSearch)
            Button(L10n.string("Search"), action: submitSearch)
                .disabled(searchTerm.trimmingCharacters(in: .whitespacesAndNewlines) == search)
        }
    }

    @ViewBuilder private var list: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                if isLoading && page.conversations.isEmpty {
                    ProgressView().padding(24)
                } else if page.conversations.isEmpty {
                    Text(search.isEmpty ? L10n.string("No conversations in this folder.")
                         : L10n.string("No matching Codex history"))
                        .foregroundStyle(.secondaryText).padding(24)
                }
                ForEach(page.conversations) { conversation in
                    row(conversation)
                }
                if page.nextCursor != nil {
                    Button(L10n.string("Load more history")) { Task { await loadMore() } }
                        .disabled(isLoadingMore)
                        .padding(.vertical, 10)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .background(ParityTheme.elevated.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        .focusable()
        .focused($isListFocused)
        .accessibilityLabel(L10n.string("Import conversation"))
        .accessibilityHint(L10n.string("Use the arrow keys to select a history result, then press Return."))
    }

    private func chooseSelected(_ id: String) {
        guard let conversation = page.conversations.first(where: { $0.id == id }), canImport(conversation) else { return }
        Task { await importConversation(conversation) }
    }

    private func row(_ conversation: ImportableConversation) -> some View {
        let imported = model.existingTask(for: conversation, connection: account?.connection) != nil
        let isSelected = selectedID == conversation.id
        return Button { Task { await importConversation(conversation) } } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(conversation.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if let snippet = conversation.snippet, !snippet.isEmpty, snippet != conversation.title {
                        highlighted(snippet).font(.system(size: 11.5)).lineLimit(2)
                    }
                    if conversation.updatedAt != .distantPast {
                        Text(conversation.updatedAt.formatted(.relative(presentation: .named)))
                            .font(.system(size: 11)).foregroundStyle(.secondaryText)
                    }
                }
                Spacer()
                if importingID == conversation.id {
                    ProgressView().controlSize(.small)
                } else if imported {
                    Text(L10n.string("Open")).font(.system(size: 11)).foregroundStyle(.secondaryText)
                } else if conversation.isOpenElsewhere {
                    Text(L10n.string("Open in another app")).font(.system(size: 11)).foregroundStyle(.secondaryText)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(isSelected ? ParityTheme.selectedFill : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canImport(conversation))
        .accessibilityLabel(CodexHistorySearchProjection.accessibleSummary(title: conversation.title,
            snippet: conversation.snippet, updatedLabel: conversation.updatedAt.formatted(.relative(presentation: .named))))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(conversation.title)
    }

    private func highlighted(_ text: String) -> Text {
        CodexHistorySearchProjection.segments(text, query: search).reduce(into: Text("")) { result, segment in
            let part = Text(segment.text).foregroundStyle(segment.isMatch ? ParityTheme.accentText : ParityTheme.text2)
            result = result + (segment.isMatch ? part.bold() : part)
        }
    }

    private func canImport(_ conversation: ImportableConversation) -> Bool {
        importingID == nil
    }

    private func selectAccount() {
        accountID = Self.accountID(for: harness, in: model.connections)
        proposedAccountID = accountID
    }

    private func submitSearch() {
        search = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func load() async {
        guard let folder = folders.first(where: { $0.id == workspacePath }) else {
            page = ImportableConversationPage(conversations: [])
            return
        }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let found = try await model.importableConversations(harness: harness, workspaceURL: folder.url,
                connection: account?.connection, searchTerm: searches ? search : "")
            guard !Task.isCancelled else { return }
            page = found
            if !found.conversations.contains(where: { $0.id == selectedID }) { selectedID = nil }
        } catch {
            guard !Task.isCancelled else { return }
            page = ImportableConversationPage(conversations: [])
            self.error = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard let cursor = page.nextCursor, let folder = folders.first(where: { $0.id == workspacePath }),
              !isLoadingMore else { return }
        let request = (harness, workspacePath, accountID, search)
        isLoadingMore = true
        error = nil
        defer { isLoadingMore = false }
        do {
            let next = try await model.importableConversations(harness: harness, workspaceURL: folder.url,
                connection: account?.connection, searchTerm: searches ? search : "", cursor: cursor)
            guard request == (harness, workspacePath, accountID, search) else { return }
            page = page.appending(next)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func importConversation(_ conversation: ImportableConversation) async {
        importingID = conversation.id
        defer { importingID = nil }
        let selection = search.isEmpty ? nil
            : CodexHistorySearchSelection(query: search, snippet: conversation.snippet,
                                          threadID: conversation.providerSessionID)
        if let task = await model.importConversation(conversation, connection: account?.connection,
                                                     historySelection: selection) {
            model.revealTask(task.id)
            onDismiss()
        } else {
            error = model.bootstrapError ?? L10n.string("The conversation could not be imported.")
        }
    }
}
