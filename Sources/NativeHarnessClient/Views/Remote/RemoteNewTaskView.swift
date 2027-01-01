import SwiftUI
import YardletRemote

struct RemoteNewTaskView: View {
    let model: RemoteHostModel
    @Bindable var draft: TaskComposerDraft
    @Binding var chosenProjectID: String?
    var onOpenEvent: (CalendarEvent) -> Void = { _ in }
    var onOpenSchedule: (UUID) -> Void = { _ in }
    var openTask: ((String) -> Void)?
    var manageAccounts: (() -> Void)?
    @State private var form: RemoteNewTaskForm
    @State private var showsAccounts = false
    @State private var isRefreshingAccounts = false
    @State private var showsCommands = false
    @State private var showsTypedCommands = false
    @State private var commandSearch = ""
    @State private var mentionIndex = RemoteComposerMentionIndex()
    @AppStorage(SendShortcut.preferenceKey) private var sendShortcut = SendShortcut.return
    @FocusState private var isFocused: Bool
    @State private var listKeyboard = NewTaskHomeListKeyboard()
    @FocusState private var listFocus: NewTaskHomeLists.Part?
    @AppStorage(NewTaskHomeView.key, store: .yardlet) private var homeView = NewTaskHomeView.now
    @State private var projectFacts = NewTaskHomeProjectFacts()

    init(model: RemoteHostModel, draft: TaskComposerDraft, chosenProjectID: Binding<String?>,
         onOpenEvent: @escaping (CalendarEvent) -> Void = { _ in }, onOpenSchedule: @escaping (UUID) -> Void = { _ in },
         openTask: ((String) -> Void)? = nil, manageAccounts: (() -> Void)? = nil) {
        self.model = model
        self.draft = draft
        _chosenProjectID = chosenProjectID
        self.onOpenEvent = onOpenEvent
        self.onOpenSchedule = onOpenSchedule
        self.openTask = openTask
        self.manageAccounts = manageAccounts
        let form = RemoteNewTaskForm(model: model, draft: draft)
        form.openTask = openTask
        _form = State(initialValue: form)
    }

    private func open(_ taskID: String) {
        if let openTask { openTask(taskID) } else { model.select(.task(taskID)) }
    }

    private var projects: [RemoteProject] { form.projects }

    private var isFirstRun: Bool { model.sidebar.sessions.isEmpty && !projects.contains { $0.kind != .chats } }

    private var showsViewSwitch: Bool { !isFirstRun }

    private var showsDesk: Bool { NewDesign.isOn || (showsViewSwitch && homeView == .now) }

    var body: some View {
        GeometryReader { viewport in
            if NewDesign.isOn {
                DesignHome(
                    activity: activity, size: viewport.size, onAction: perform,
                    keyboard: $listKeyboard, focus: $listFocus,
                    onListed: { listKeyboard.list($0) }, onReturnToComposer: { isFocused = true },
                    bottom: { newTask },
                    quietExtra: { if isFirstRun { homeLists(viewport: viewport, columns: 1) } })
            } else if showsDesk {
                DeskHome(
                    activity: activity, size: viewport.size, onAction: perform,
                    keyboard: $listKeyboard, focus: $listFocus,
                    onListed: { listKeyboard.list($0) }, onReturnToComposer: { isFocused = true },
                    viewSwitch: { NewTaskHomeViewSwitch(selection: $homeView) },
                    bottom: { newTask })
            } else {
                projectsView(viewport: viewport)
            }
        }
        .onAppear {
            form.appear()
            isFocused = true
        }
        .onChange(of: chosenProjectID, initial: true) { _, chosen in
            guard let chosen, form.take(chosenProjectID: chosen) else { return }
            chosenProjectID = nil
        }
        .alert(form.startConfirmation?.choices.first { $0.value == form.startConfirmation?.value }?.confirm?.title ?? "",
            isPresented: Binding(get: { form.startConfirmation != nil }, set: { if !$0 { form.startConfirmation = nil } }),
            presenting: form.startConfirmation) { setting in
                Button(L10n.string("Cancel"), role: .cancel) {}
                Button(setting.choices.first { $0.value == setting.value }?.confirm?.button ?? "", role: .destructive) {
                    form.confirmStart()
                }
            } message: { setting in
                Text(setting.choices.first { $0.value == setting.value }?.confirm?.message ?? "")
            }
        .task(id: form.optionsKey) {
            await form.readOptions()
        }
        .onChange(of: form.projects.map(\.id)) { form.dropUnavailableProject() }
        .onChange(of: form.isStartHeld) { form.dropHeldStart(ifChanged: true) }
        .onDisappear { form.leave() }
    }

    private func projectsView(viewport: GeometryProxy) -> some View {
        let columns = NewTaskHomeLayout.columns(width: viewport.size.width)
        return VStack(spacing: 0) {
            if showsViewSwitch {
                DeskHeader(date: Date(), summary: projectFacts.summary) { NewTaskHomeViewSwitch(selection: $homeView) }
                    .modifier(DeskHeaderPlacement(width: viewport.size.width))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let usage = activity.usage {
                        TokenUsageHomeBand(overview: usage, columns: columns, onOpen: activity.onOpenUsage)
                    }
                    homeLists(viewport: viewport, columns: columns)
                }
                    .frame(maxWidth: columns > 1 ? NewTaskHomeLayout.gridWidth : NewTaskHomeLayout.composerWidth)
                    .padding(.horizontal, NewTaskHomeLayout.inset)
                    .padding(.top, showsViewSwitch ? 4 : 28)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.top)
            newTask
                .frame(maxWidth: NewTaskHomeLayout.composerWidth)
                .padding(.horizontal, NewTaskHomeLayout.inset)
                .padding(.top, 14)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
        }
    }

    private var newTask: some View {
        VStack(spacing: 0) {
            let activity = activity
            NewTaskHomeNoticeLine { activity.notices(besides: [], showsUsage: activity.usage == nil || showsDesk) }
                .padding(.bottom, 10)
            if NewDesign.isOn {
                DesignHomeDestination(place: isChat ? L10n.string("Chat (no project)")
                                      : form.heroKind.parts.project ?? L10n.string("Choose project"), isChat: isChat) {
                    destinationMenuItems
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, ParitySpace.s8)
            } else {
                NewTaskHeroTitle(
                    kind: form.heroKind,
                    onClearProject: isChat ? nil : { form.projectID = RemoteTaskProjection.chatsProjectID }
                ) { destinationMenuItems }
                if isChat {
                    NewTaskDestinationButton(title: L10n.string("Chat (no project)"), systemName: "bubble.left") {
                        destinationMenuItems
                    }
                    .padding(.top, 8)
                }
            }
            composer
                .padding(.top, NewDesign.isOn ? 0 : 20)
        }
    }

    private var mentionSearch: (@MainActor (String) async -> WorkspaceFileSearchResult)? {
        guard model.composerExtensions, model.offersWorkspaceFiles, let projectID = form.projectID, !isChat else { return nil }
        return { query in
            await mentionIndex.search(query, key: projectID) {
                await model.response(to: .projectWorkspaceFiles(projectID: projectID))
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            ComposerEditor(
                draft: draft, placeholder: NewTaskComposerText.placeholder(harnessName: form.harnessName),
                accessibilityHint: sendShortcut.sendKeyName.isEmpty ? nil : L10n.format("Press %@ to start the task", sendShortcut.sendKeyName), metrics: .newTask,
                input: nil, onExternalInput: form.acceptsAttachments ? { receive($0) } : nil, mentionRoots: [],
                mentionSearch: mentionSearch,
                onInsertMention: { RemoteComposerMentionIndex.insert($0, replacing: $1, into: draft) },
                commands: editorCommands,
                isCommandMenuOpen: showsCommands, isMenuOpen: showsCommands || showsAccounts,
                showsChips: !draft.hostMentions.isEmpty, isFocused: $isFocused, onSubmit: form.start,
                onCommandQueryChange: { old, query in
                    showsTypedCommands = query != nil
                    if old == nil, query != nil { Task { await form.loadCommands() } }
                }
            ) {
                EmptyView()
            } chips: {
                RemoteComposerMentionChips(draft: draft)
            } footer: {
                if let line = form.options?.accountLine {
                    NewTaskAccountExplanation(line: line)
                        .padding(.horizontal, 16).padding(.bottom, 6)
                }
                NewTaskComposerControlRow {
                    commandMenu
                    if let worktree = form.worktree {
                        Toggle(L10n.string("New worktree"), isOn: Binding(get: { worktree }, set: { form.worktree = $0 }))
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                    }
                    harnessMenu
                } secondary: {
                    accountPicker
                    if model.composerExtensions {
                        ComposerSessionControls(options: form.sessionOptions, placement: .leading,
                            isDisabled: form.isStarting, onChoose: form.choose, onPrepare: form.readOptions)
                    } else {
                        ForEach(form.options?.settings ?? [], id: \.id) { setting in settingMenu(setting) }
                    }
                } trailing: {
                    if model.composerExtensions {
                        ComposerSessionControls(options: form.sessionOptions, placement: .trailing,
                            isDisabled: form.isStarting, onChoose: form.choose, onPrepare: form.readOptions,
                            shortensModelToFit: true)
                    }
                    NewTaskStartControl(canStart: form.canStart, isStarting: form.isStarting || form.isStartHeld,
                        commandMenuOpen: showsCommands || showsTypedCommands, onStart: form.start)
                }
            }
            if let error = model.commandError {
                Text(error).font(.caption).foregroundStyle(.warningTint)
            }
        }
    }

    private var activity: NewTaskHomeActivity { model.newTaskHomeActivity() }

    private func homeLists(viewport: GeometryProxy, columns: Int) -> NewTaskHomeLists {
        let mirror = model.sidebar
        let names = Dictionary(mirror.groups.map { ($0.workspaceURL, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        return NewTaskHomeLists(
            part: .projects, folder: nil, startsChat: isChat, canUseWorktree: false, startsInNewWorktree: false, git: .none,
            activity: activity, rowLimit: NewTaskHomeListsProjection.rowLimit(windowHeight: viewport.size.height),
            columns: columns, selectedProjectID: isChat ? nil : form.projectID.flatMap(UUID.init(uuidString:)),
            recentSessions: mirror.sessions.sorted { $0.updatedAt > $1.updatedAt },
            projectName: { names[$0.workspaceURL.standardizedFileURL] ?? $0.workspaceURL.lastPathComponent },
            onSelectSession: { open($0.id.uuidString) },
            onAction: perform,
            keyboard: $listKeyboard, focus: $listFocus,
            onListed: { _, entries in listKeyboard.list(entries) },
            onReturnToComposer: { isFocused = true },
            readFolderGit: { _ in .none }, readLeftWork: { _ in nil },
            onFacts: { facts in if facts != projectFacts { projectFacts = facts } })
    }

    private func perform(_ action: NewTaskHomeAction) {
        switch action {
        case let .openTask(id), let .reply(id):
            open(id.uuidString)
        case let .draft(prompt):
            draft.text = draft.text.isEmpty ? prompt : draft.text + "\n\n" + prompt
            isFocused = true
        case .useNewWorktree:
            if form.worktree != nil { form.worktree = true }
            isFocused = true
        case let .chooseProject(id):
            form.projectID = id.uuidString
            isFocused = true
        case .chooseChat:
            form.projectID = RemoteTaskProjection.chatsProjectID
            isFocused = true
        case let .openSchedule(id):
            onOpenSchedule(id)
        case let .openEvent(event):
            onOpenEvent(event)
        }
    }

    private var isChat: Bool { form.isChat }

    @ViewBuilder
    private var destinationMenuItems: some View {
        ForEach(projects.filter { $0.kind != .chats }, id: \.id) { project in
            Button(project.name) { form.projectID = project.id }
        }
        Divider()
        Button(L10n.string("Chat (no project)")) { form.projectID = RemoteTaskProjection.chatsProjectID }
    }

    private var harnessMenu: some View {
        NewTaskHarnessControl(harness: form.harnessID.map(HarnessKind.init(rawValue:))) {
            ForEach(form.options?.harnesses ?? [], id: \.harness) { option in
                Button {
                    form.chooseHarness(option.harness)
                } label: {
                    HarnessIdentityLabel(harness: HarnessKind(rawValue: option.harness))
                }
            }
        }
    }

    @ViewBuilder private var accountPicker: some View {
        if let accounts = form.options?.accounts, !accounts.isEmpty {
            let title = accounts.first { $0.id == form.accountID }?.name
                ?? accounts.first { $0.current == true }?.name ?? L10n.string("Account unavailable")
            ProviderConnectionControl(title: title, accessibilityTitle: title) {
                showsAccounts = true
                Task { await form.readOptions() }
            }
                .fixedSize(horizontal: true, vertical: false)
                .popover(isPresented: $showsAccounts) { accountList(accounts) }
        }
    }

    private func accountList(_ accounts: [RemoteAccount]) -> some View {
        RemoteNewTaskAccountList(
            accounts: accounts, harness: HarnessKind(rawValue: form.harnessID ?? HarnessKind.claudeCode.rawValue),
            selectedID: form.accountID ?? accounts.first { $0.current == true }?.id, isRefreshing: isRefreshingAccounts,
            onChoose: { id in
                form.chooseAccount(id)
                showsAccounts = false
            },
            onRefresh: { Task { await refreshAccounts() } },
            onManage: model.offersHostSettings && model.offersHostAccounts ? {
                showsAccounts = false
                model.openSettings(section: SettingsSection.accounts.rawValue)
                manageAccounts?()
            } : nil)
    }

    private func refreshAccounts() async {
        isRefreshingAccounts = true
        defer { isRefreshingAccounts = false }
        if model.offersHostAccounts, let harness = form.harnessID {
            await model.loadHostAccounts(refreshHarnesses: [harness])
        }
        await form.readOptions()
    }

    private var editorCommands: ComposerEditorCommands? {
        guard form.offersCommands, !isChat else { return nil }
        return ComposerEditorCommands(commands: form.commandRows, isLoading: form.loadingCommands, choose: insertCommand)
    }

    private func insertCommand(_ command: ProviderComposerCommand) {
        showsCommands = false
        ComposerFieldEditor.insert(command, into: draft, isFocused: $isFocused)
    }

    @ViewBuilder private var commandMenu: some View {
        if form.offersCommands {
            Button { commandSearch = ""; showsCommands = true; Task { await form.loadCommands() } } label: {
                Image(systemName: "plus").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondaryText).frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless).parityPointer()
            .accessibilityLabel(L10n.string("Slash commands"))
            .disabled(isChat || form.isStarting)
            .popover(isPresented: $showsCommands) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.string("Slash commands")).font(.callout.weight(.semibold))
                    TextField(designPrompt: L10n.string("Search commands"), text: $commandSearch).textFieldStyle(.roundedBorder)
                    ComposerCommandPicker(commands: form.commandRows, query: commandSearch, isLoading: form.loadingCommands,
                                          onSelect: insertCommand)
                }.padding(8).frame(width: 340)
            }
        }
    }

    private func settingMenu(_ setting: RemoteSetting) -> some View {
        Menu {
            ForEach(setting.choices, id: \.value) { choice in
                Button(choice.name) { form.pick(setting.id, choice.value) }
            }
        } label: {
            Text(setting.choices.first { $0.value == (form.picks[setting.id] ?? setting.value) }?.name ?? setting.value)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(setting.name)
        .accessibilityLabel(setting.name)
    }

    private func receive(_ input: ComposerExternalInput) {
        switch input {
        case let .files(urls):
            RemoteAttachments.addDropped(urls, to: draft)
        case let .image(data, type):
            guard let png = ComposerExternalInput.pngData(data, type: type), let url = RemoteAttachments.write(png) else { return }
            draft.attachments.append(.localImage(url))
        }
    }
}

struct RemoteNewTaskAccountList: View {
    let accounts: [RemoteAccount]
    let harness: HarnessKind
    let selectedID: String?
    var isRefreshing = false
    let onChoose: (String) -> Void
    let onRefresh: () -> Void
    var onManage: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                HarnessIdentityLabel(harness: harness)
                Spacer(minLength: 8)
                Button(action: onRefresh) { Image(systemName: "arrow.clockwise") }
                    .help(L10n.string("Refresh usage")).accessibilityLabel(L10n.string("Refresh usage"))
                    .disabled(isRefreshing)
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(accounts, id: \.id) { account in
                        if account.id == AppModelRemoteBridge.automaticAccountID {
                            AutomaticAccountRow(selected: account.id == selectedID, onSelect: { onChoose(account.id) })
                        } else {
                            row(account)
                        }
                    }
                }
            }
            .frame(maxHeight: 330)
            .fixedSize(horizontal: false, vertical: true)
            if let onManage {
                Divider()
                Button(L10n.string("Manage accounts"), action: onManage).font(.callout)
            }
        }
        .padding(16)
        .frame(width: 610)
    }

    private func row(_ account: RemoteAccount) -> some View {
        let choice = account.choice(harness: harness)
        let canChoose = account.canChooseForTask
        return AccountRow(
            choice: choice, accountLine: account.detail, selected: account.id == selectedID, canChoose: canChoose,
            freshness: account.checkedAt.map {
                AccountFreshness(checkedAt: Date(timeIntervalSince1970: Double($0) / 1000), status: nil, isChecking: isRefreshing)
            },
            usage: account.usage.isEmpty ? nil : AccountGroupProjection.groups(from: [choice]).first,
            onSelect: { if canChoose { onChoose(account.id) } })
    }
}
