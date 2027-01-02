import AppKit
import SwiftUI

struct TaskObservationScope<Content: View>: View {
    let content: () -> Content
    @Environment(\.taskSurfacePresence) private var presence
    @State private var made = Made()

    var body: some View {
        if presence?.isInWindow == false, let last = made.content { return last }
        let content = content()
        made.content = content
        return content
    }

    private final class Made {
        var content: Content?
    }
}

private struct ProjectEditID: Identifiable {
    let id: UUID
}

private struct RemoteSettingsRequest: Identifiable {
    let hostID: String
    var id: String { hostID }
}

struct MainWindow: View {
    @Bindable var model: AppModel
    @State private var isSidebarVisible = true
    @State private var keepsSidebarInNarrowWindow = false
    @State private var legacySection: ShellSection = .tasks
    @State private var ownSplits: SplitStore?
    @State private var mailWindow = MailWindowState()
    @State private var calendarWindow = CalendarWindowState()
    @State private var noteBook: NoteBook
    private let tabSwitches = SidebarTabSwitches()
    @State private var sidebarListPlace = SidebarListPlace()
    @State private var windowID = UUID()
    @State private var agentsWindow: PersonalAgentsWindowState
    @State private var sidebarWidth = SidebarWidthState()
    @State private var taskSurfaceHostings = TaskSurfaceHostings()
    @State private var sidebarHoverCard = SidebarHoverCardState()
    @State private var sidebarChatDrag = SidebarChatDrag()
    @State private var sidebarOrderHold = SidebarOrderHold()
    @State private var isSidebarListAtTop = true
    @State private var isPointerOverSidebarList = false
    @AppStorage(SidebarGrouping.defaultsKey, store: .yardlet) private var sidebarGrouping = SidebarGrouping.project
    @State private var searchText = ""
    @State private var searchMemo: ConversationSearchMemo
    @State private var isShowingArchivedTasks = false
    @State private var archivedSearchText = ""
    @State private var archivedReading: ArchivedTaskReading?
    @State private var schedulesWindow = ScheduledTasksWindowState()
    @State private var isShowingActivity = false
    @State private var activityPlaces: [UUID: TaskAttentionPlace] = [:]
    @State private var sidebarDisclosure = SidebarDisclosureStore()
    private var projects: ProjectStore { model.projects }
    private var newTaskDraft: NewTaskDraft { model.composerDrafts.home }
    @State private var sessionToRename: SessionRecord?
    @State private var sessionToDelete: SessionRecord?
    @State private var projectToEdit: UUID?
    @State private var newProjectRequest: NewProjectRequest?
    @State private var projectToArchive: WorkspaceGroup?
    @State private var mergedTasksToArchive: [SessionRecord]?
    @State private var missingFolderArchive: AppModel.MissingFolderArchivePlan?
    @State private var projectToRemove: WorkspaceGroup?
    @State private var renameTitle = ""
    @State private var taskRenamePresentationID = UUID()
    @State private var splitToRename: SplitGroup?
    @State private var splitToArchive: SplitGroup?
    @State private var splitRenameTitle = ""
    @State private var contentSize: CGSize = .zero
    @State private var windowDrag = WindowDragState()
    @State private var windowSize: CGSize = .zero
    @State private var remoteInline = RemoteInlineHosts()
    @State private var newTaskHost: DesktopHostID = .local
    @State private var remoteSettingsHost: RemoteSettingsRequest?
    @State private var remoteTitles = RemoteTabTitles()
    private struct ConnectionPresentation: Identifiable {
        let id = UUID()
        let tab: ConnectionCenterTab
        let harness: HarnessKind?
        let addsAccount: Bool
        let choice: AccountChoice?
    }
    @State private var connectionPresentation: ConnectionPresentation?
    private var isPresentingHarnesses: Bool { connectionPresentation != nil }
    @State private var sessionRail: SessionRailWindowState
    @State private var isPresentingSettings = false
    @State private var connectorAddStart: ConnectorAddSheet.Start?
    @State private var settingsRoute: (destination: SettingsDestination, harness: HarnessKind?, startsAddingAccount: Bool)?
    @State private var isPresentingCommandPalette = false
    @State private var isPresentingImport = false
    @State private var isPresentingOtherAppImport = false
    @State private var pendingCommand: CommandPaletteItem?
    @State private var shellFocusBookmark: WindowFocusBookmark?
    private var homeKeyboardFocus: TaskKeyboardFocus { model.taskWorkspaces.draft.keyboardFocus }
    private var taskPanelState: Binding<TaskSurfaceNavigationProjection.PanelState> {
        guard let id = panelOwnerID else { return .constant(.init()) }
        let workspace = panelWorkspace(id)
        return Binding(get: { workspace.panels }, set: { workspace.setPanels($0) })
    }

    private func openTabTaskIDs() -> [UUID] {
        let known = Set(model.store.sessions.map(\.id))
        let ids = splits.tabs.flatMap { item -> [UUID] in
            switch item {
            case .home, .personalAgent, .remoteTask, .bot, .mail, .calendar, .notes: []
            case .session(let id): [id]
            case .split(let id): splits.splits.first { $0.id == id }?.sessionIDs ?? []
            }
        }.filter { known.contains($0) && model.taskWorkspaces.savedSessionRailSwitch(for: $0) == nil }
        for id in ids { _ = panelWorkspace(id) }
        return ids
    }

    private func panelWorkspace(_ id: UUID) -> TaskWorkspaceState {
        id == TaskWorkspaceStore.draftID
            ? model.taskWorkspaces.draft
            : model.taskWorkspaces.state(for: id, initialSurface: model.initialTaskSurface)
    }
    @FocusState private var focusedTaskSurface: TaskSurface?
    @State private var homeTitle = HomeTitleState()
    @State private var harnessSettingsSession: SessionRecord?
    @State private var harnessSettingsSection: HarnessSettingsSection?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.openWindow) private var openWindow
    @Environment(\.yardletInstallUpdate) private var installUpdate
    @Environment(\.yardletUpdateWait) private var updateWait
    @Environment(\.yardletSparkle) private var sparkle
    @Environment(\.yardletRelaunch) private var relaunch
    @Environment(\.yardletSendFeedback) private var sendFeedback
    @Environment(\.yardletReportProblem) private var reportProblem
    @Environment(\.yardletStagedUpdate) private var stagedUpdate
    @Environment(\.botCenter) private var botCenter
    @Environment(\.appearsActive) private var appearsActive
    @State private var accountIdentity = SidebarAccountIdentity.current()

    init(model: AppModel, personalAgentDrafts: PersonalAgentDrafts? = nil,
         personalAgentReader: (() -> any PersonalAgentClient)? = nil, noteBook: NoteBook? = nil,
         mailWindow: MailWindowState? = nil) {
        self.model = model
        if let mailWindow { _mailWindow = State(initialValue: mailWindow) }
        _searchMemo = State(initialValue: model.conversationSearch())
        _noteBook = State(initialValue: noteBook ?? NoteBook(defaults: model.preferences,
                                                 projectRoots: { [projects = model.projects] in projects.projects.flatMap(\.roots) }))
        _sessionRail = State(initialValue: SessionRailWindowState(defaultShown: nil, workspaces: model.taskWorkspaces))
        let center = personalAgentReader != nil
            ? PersonalAgentCenter(drafts: personalAgentDrafts ?? PersonalAgentDrafts(), readings: model.personalAgentReadings)
            : PersonalAgentCenter(drafts: .live, preparer: PersonalAgentImagePreparation.live,
                                  responses: DotsResponseJournalFiles.live, readings: model.personalAgentReadings)
        _agentsWindow = State(initialValue: PersonalAgentsWindowState(model: model, center: center,
                                                                      providers: personalAgentReader.map { [.dots($0)] }))
    }

    private var splits: SplitStore { ownSplits ?? model.splits }

    private var sidebarSection: ShellSection {
        get { NewDesign.isOn ? splits.selection.section : legacySection }
        nonmutating set { if !NewDesign.isOn { legacySection = newValue } }
    }

    private struct SidebarLists {
        let groups: [WorkspaceGroup]
        let chats: [SessionRecord]
        let layout: SidebarProjection.Layout?
    }

    private var sidebarLists: SidebarLists {
        let groups = allVisibleGroups, chats = allChats
        return SidebarLists(groups: groups, chats: chats,
                            layout: !schedulesWindow.isShowing && !isShowingArchivedTasks
                                ? sidebarLayout(groups: groups, chats: chats) : nil)
    }

    private var searchQuery: String? {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func conversationMatches(_ id: SessionRecord.ID, _ query: String) -> Bool {
        searchMemo.matches(id, query: query)
    }

    private func visibleGroups(in groups: [WorkspaceGroup]) -> [WorkspaceGroup] {
        guard let query = searchQuery else { return groups }
        return TaskNavigationProjection.filteredGroups(in: groups, query: query, projectNames: projects.projectNames(for: groups),
                                                       conversationMatches: conversationMatches)
    }

    private var allVisibleGroups: [WorkspaceGroup] {
        projects.visibleGroups(sessions: listedSessions)
    }

    private var allChats: [SessionRecord] {
        projects.chats(sessions: listedSessions)
    }

    private var listedSessions: [SessionRecord] {
        sidebarOrderHold.listing(model.store.listedSessions)
    }

    private func holdSidebarOrder() {
        let state = sidebarGrouping == .state ? taskState : nil
        let listed = model.store.listedSessions
        let shown: Set<UUID>
        switch splits.selection {
        case let .session(id): shown = [id]
        case let .split(id): shown = Set(splits.splits.first { $0.id == id }?.sessionIDs ?? [])
        case .home, .personalAgent, .remoteTask, .bot, .mail, .calendar, .notes: shown = []
        }
        if isPointerOverSidebarList {
            sidebarOrderHold.holdAll(showing: shown, listing: listed, state: state)
        } else if isSidebarListAtTop {
            sidebarOrderHold.hold([], listing: listed, state: state)
        } else {
            sidebarOrderHold.hold(listed.filter { shown.contains($0.id) }, listing: listed, state: state)
        }
    }

    private var taskState: (SessionRecord) -> TaskAttentionState {
        let details = model.taskAttentionDetails
        let shellBusy = model.shellBusySessionIDs
        return { TaskAttentionProjection.state(of: $0, detail: details[$0.id], isShellBusy: shellBusy.contains($0.id)) }
    }

    private var sidebarState: ((SessionRecord) -> TaskAttentionState)? {
        guard sidebarGrouping == .state else { return nil }
        let held = sidebarOrderHold.heldStates
        let state = taskState
        return { held[$0.id] ?? state($0) }
    }

    private func visibleChats(in chats: [SessionRecord]) -> [SessionRecord] {
        guard let query = searchQuery else { return chats }
        return TaskNavigationProjection.filteredSessions(chats, query: query, conversationMatches: conversationMatches)
    }

    private var sidebarSessions: [SessionRecord] { model.sidebarSessions }

    private var activitySessions: [SessionRecord] {
        let listed = TaskAttentionProjection.activityList(
            in: sidebarSessions, details: model.taskAttentionDetails,
            shellBusy: model.shellBusySessionIDs, kept: activityPlaces)
        guard let query = searchQuery else { return listed }
        return TaskNavigationProjection.filteredSessions(listed, query: query, conversationMatches: conversationMatches)
    }

    private var sidebarActivity: SidebarActivity? {
        guard isShowingActivity else { return nil }
        return SidebarActivity(
            sessions: activitySessions,
            selectedSessionID: splits.selection == .home ? nil : shownSessionID,
            subtitle: model.taskPlaceNames(),
            onMarkAllRead: markActivityRead
        )
    }

    private var isActivityShown: Bool {
        showsSidebar && sidebarSection == .tasks && isShowingActivity && !isShowingArchivedTasks
    }

    private func toggleActivity() {
        let wasShown = isActivityShown
        enterTasks()
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            if wasShown {
                isShowingActivity = false
                activityPlaces = [:]
            } else {
                activityPlaces = TaskAttentionProjection.places(
                    of: sidebarSessions, details: model.taskAttentionDetails, shellBusy: model.shellBusySessionIDs,
                    kept: isShowingActivity ? activityPlaces : [:])
                closeArchivedTasks()
                closeStandIns()
                revealSidebar()
                isShowingActivity = true
            }
        }
    }

    private func markActivityRead() {
        let listed = activitySessions
        activityPlaces = TaskAttentionProjection.places(
            of: listed, details: model.taskAttentionDetails, shellBusy: model.shellBusySessionIDs, kept: activityPlaces)
        let unread = listed.filter(\.hasUnreadUpdate).map(\.id)
        Task { await model.store.markRead(ids: unread) }
    }

    private func keepActivityPlace(of sessionID: UUID) {
        guard isShowingActivity, activityPlaces[sessionID] == nil,
              let session = activitySessions.first(where: { $0.id == sessionID }) else { return }
        activityPlaces = TaskAttentionProjection.places(
            of: [session], details: model.taskAttentionDetails, shellBusy: model.shellBusySessionIDs, kept: activityPlaces)
    }

    private func rememberShellFocus() {
        if shellFocusBookmark == nil {
            shellFocusBookmark = WindowFocusBookmark(window: NSApp.keyWindow)
        }
    }

    @State private var accountSwitchSession: SessionRecord?

    private func presentHarnesses() {
        presentSettings(.harnesses)
    }

    private func presentAccounts(_ harness: HarnessKind? = nil, add: Bool = false, connect: AccountChoice? = nil) {
        switch ConnectionEntryRoute.accounts(harness: harness, adds: add, connects: connect != nil) {
        case let .settings(section, harness):
            presentSettings(section, harness: harness)
        case .accountSheet:
            rememberShellFocus()
            connectionPresentation = ConnectionPresentation(tab: .accounts, harness: harness, addsAccount: add,
                choice: connect)
        }
    }

    private func presentSettings(_ section: SettingsSection = .general, harness: HarnessKind? = nil) {
        presentSettings(SettingsDestination(section), harness: harness)
    }

    private func presentSettings(_ destination: SettingsDestination, harness: HarnessKind? = nil, startsAddingAccount: Bool = false) {
        if NewDesign.isOn {
            openSettingsWindow(SettingsWindowRequest(destination, harness: harness, startsAddingAccount: startsAddingAccount))
            return
        }
        rememberShellFocus()
        settingsRoute = (destination, harness, startsAddingAccount)
        isPresentingSettings = true
    }

    private func localSettings(size: CGSize = SettingsCenterView.preferredSize, initialSection: String?,
                               destination: SettingsDestination?, harness: HarnessKind?,
                               startsAddingAccount: Bool) -> SettingsCenterView {
        model.localSettings(size: size, initialSection: initialSection, destination: destination, harness: harness,
                            startsAddingAccount: startsAddingAccount, chosenHarness: newTaskDraft.harness)
    }

    private var settingsServices: SettingsWindowServices {
        SettingsWindowServices(relaunch: relaunch, sparkle: sparkle, sendFeedback: sendFeedback,
                               reportProblem: reportProblem)
    }

    private func openSettingsWindow(_ request: SettingsWindowRequest?) {
        MacShortcutPreferences.shared.readSystemAssignments(pinned: pinnedRows(sidebarLists).map(\.title), menu: NSApp.mainMenu)
        LocalSettingsWindow.show(request, model: model, services: settingsServices, chosenHarness: newTaskDraft.harness)
    }

    private func presentGoogleConnector() {
        guard let gmail = ConnectorPreset.preset(id: "gmail") else { return }
        rememberShellFocus()
        connectorAddStart = .preset(gmail)
    }

    private func presentConnectorDirectory() {
        rememberShellFocus()
        connectorAddStart = .directory
    }

    private func signInRecovery(for session: SessionRecord) -> ConversationSignIn? {
        guard let recovery = model.signInRecovery(for: session) else { return nil }
        return ConversationSignIn(signIn: { presentAccounts(session.harness, connect: recovery.account) },
            moveTo: recovery.other.flatMap { choice in choice.switchTarget.map { connection in
                let move: () -> Void = { Task { await model.chooseAccount(connection, for: session) } }
                return (choice.title, move)
            } })
    }

    private func presentHarnessSettings(_ session: SessionRecord, section: HarnessSettingsSection? = nil) {
        rememberShellFocus()
        harnessSettingsSection = section
        harnessSettingsSession = session
    }

    private func presentProgramOrHarnessSettings(_ session: SessionRecord) {
        guard model.runtimeSelections.knownURL(for: session.harness) != nil else {
            return presentSettings(.harnesses, harness: session.harness)
        }
        presentHarnessSettings(session)
    }

    private func renameFromRecentConversation(_ session: SessionRecord) {
        Task { await model.renameFromRecentConversation(session) }
    }

    private func presentAccountSelection(_ session: SessionRecord) {
        rememberShellFocus()
        accountSwitchSession = session
    }

    private func presentTaskRename(_ session: SessionRecord) {
        rememberShellFocus()
        taskRenamePresentationID = UUID()
        renameTitle = session.title
        sessionToRename = session
    }

    private func modalCommand(_ presented: Binding<Bool>) -> WindowCommand {
        WindowCommand(owner: windowID) {
            rememberShellFocus()
            presented.wrappedValue = true
        }
    }

    private var settingsCommand: WindowCommand {
        guard NewDesign.isOn else { return modalCommand($isPresentingSettings) }
        return WindowCommand(owner: windowID) { openSettingsWindow(nil) }
    }

    private var hasPresentedModal: Bool {
        isPresentingSettings || isPresentingHarnesses || isPresentingCommandPalette
            || connectorAddStart != nil
            || isPresentingImport || isPresentingOtherAppImport
            || harnessSettingsSession != nil
            || projectToEdit != nil || newProjectRequest != nil || hasManagementAlert
            || schedulesWindow.hasModal
            || model.pendingCodexReview != nil || accountSwitchSession != nil
            || remoteSettingsHost != nil
    }

    private var hasManagementAlert: Bool {
        sessionToRename != nil || sessionToDelete != nil
            || projectToArchive != nil || mergedTasksToArchive != nil || projectToRemove != nil
            || missingFolderArchive != nil || splitToRename != nil || splitToArchive != nil
    }

    private func finishShellModal() {
        guard !hasPresentedModal, let bookmark = shellFocusBookmark else { return }
        DispatchQueue.main.async {
            guard !hasPresentedModal, shellFocusBookmark === bookmark else { return }
            shellFocusBookmark = nil
            if !bookmark.restore() { focusCurrentContent() }
        }
    }

    private func restoreTaskModalFocus() {
        if shellFocusBookmark != nil { finishShellModal(); return }
        guard let id = shownSessionID else { return }
        model.taskWorkspaces.state(for: id).keyboardFocus.returnFromModal()
    }

    private func confirmMissingFolderArchive(in sessions: [SessionRecord]) {
        Task {
            let plan = await model.missingFolderArchivePlan(in: sessions)
            guard !hasPresentedModal else { return }
            rememberShellFocus()
            missingFolderArchive = plan
        }
    }

    private func finishCommandPalette() {
        let command = pendingCommand
        pendingCommand = nil
        command?.action()
        finishShellModal()
    }

    private var commandPaletteLayer: some View {
        DesignCommandPaletteLayer(palette: DesignCommandPalette(
            items: commandPaletteItems, tasks: commandPaletteTasks, notes: commandPaletteNotes,
            settings: commandPaletteSettings, taskSearch: commandPaletteTaskSearch, onSelect: { pendingCommand = $0 },
            close: {
                isPresentingCommandPalette = false
                if searchQuery == nil { searchMemo.clear() }
                finishCommandPalette()
            }))
        .onAppear { if tabSwitches.isShown(.notes) { noteBook.refresh() } }
    }

    private func addProject() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.string("Add project")
        guard panel.runModal() == .OK, let url = panel.url?.standardizedFileURL else { return }
        let project = projects.ensureProject(forRoot: url)
        newTaskDraft.projectID = project.id
        newTaskDraft.workspaceURL = url
        showNewTask()
    }

    private func showNewTask() {
        newTaskHost = .local
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        splits.showNewTask()
        homeKeyboardFocus.move(to: .chat)
    }

    private var personalAgents: PersonalAgentCenter { agentsWindow.center }

    private func revealPersonalAgent(_ identity: PersonalAgentIdentity, accountChoiceID: String? = nil) {
        if let accountChoiceID { agentsWindow.choose(account: accountChoiceID) }
        revealSidebar()
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true,
           [.leftMouseDown, .leftMouseUp].contains(NSApp.currentEvent?.type) {
            return openInNewTab(.personalAgent(identity))
        }
        show(.personalAgent(identity))
    }

    private func openPersonalAgentInSplitView(_ identity: PersonalAgentIdentity) {
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        guard splits.openPersonalAgentInSplitView(identity) else { return show(.personalAgent(identity)) }
    }

    private var canOpenPersonalAgentInSplitView: Bool {
        switch splits.selection {
        case .home, .personalAgent, .remoteTask, .bot, .mail, .calendar, .notes: false
        case .session: canSplit(.right)
        case .split: splits.activeSplit?.agent != nil || canSplit(.right)
        }
    }

    private var botSidebar: AnyView {
        guard let botCenter else { return personalAgentSidebar }
        return AnyView(BotSidebarSection(
            center: botCenter, agents: personalAgents,
            shownAgent: sidebarSection == .tasks && !showsScreenStandIn && !isShowingArchivedTasks
                ? splits.shownPersonalAgent : nil,
            shownBotID: shownBotID,
            openAgent: { revealPersonalAgent($0) },
            openBot: { id in revealSidebar(); activateRow(.bot(id)) },
            add: { closeStandIns(); botCenter.start() }))
    }

    private var personalAgentSidebar: AnyView {
        AnyView(TaskObservationScope { PersonalAgentSidebarSection(
            center: personalAgents, accounts: agentsWindow.accounts, accountID: $agentsWindow.accountID,
            isExpanded: $agentsWindow.isExpanded,
            shown: sidebarSection == .tasks && !showsScreenStandIn && !isShowingArchivedTasks
                ? splits.shownPersonalAgent : nil,
            actions: PersonalAgentSidebarActions(
                open: { revealPersonalAgent($0) },
                openInNewTab: { openInNewTab(.personalAgent($0)) },
                openInSplitView: canOpenPersonalAgentInSplitView ? { openPersonalAgentInSplitView($0) } : nil,
                accounts: { presentSettings(.harnesses) },
                refresh: agentsWindow.reconnect)) })
    }

    @ViewBuilder
    private func personalAgentContent(_ identity: PersonalAgentIdentity, chrome: PersonalAgentHeaderChrome) -> some View {
        TaskObservationScope {
            PersonalAgentsContent(center: personalAgents, showing: identity, showingName: agentsWindow.name(of: identity),
                                  accountTitle: agentsWindow.accountTitle,
                                  showsDetails: $agentsWindow.showsDetails,
                                  onRetry: agentsWindow.reconnect,
                                  onAccounts: { presentSettings(.harnesses) })
        }
        .environment(\.personalAgentHeaderChrome, chrome)
    }

    private func showTasksSection() {
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) { enterTasks() }
        focusCurrentContent()
    }

    private func enterTasks() {
        guard NewDesign.isOn else { return legacySection = .tasks }
        guard sidebarSection != .tasks else { return }
        closeArchivedTasks()
        showSection(.tasks, fallback: .home)
    }

    private func showSection(_ section: ShellSection, opening item: WindowItem? = nil, fallback: WindowItem) {
        let open = splits.tabs
        let keeping = WindowTabClosing(closing: open, tabs: open, pinned: splits.pinnedTabs, shown: splits.selection)
        splits.showSection(section, opening: item, fallback: fallback)
        if splits.tabs.isEmpty, !open.isEmpty { keepUnsavedWork(keeping) }
    }

    private func openSection(_ section: ShellSection, opening item: WindowItem? = nil) {
        closeStandIns()
        if section != .tasks { closeArchivedTasks() }
        switch section {
        case .tasks: break
        case .mail: model.mailbox.noteShown()
        case .calendar: break
        case .notes: noteBook.start()
        }
        let fallback: WindowItem = switch section {
        case .tasks: .home
        case .mail: .mail(mailWindow.selection ?? SidebarTabMemory.stored(in: model.preferences).mailThread)
        case .calendar: .calendar
        case .notes: .notes(noteBook.selection)
        }
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            revealSidebar()
            if item == nil, RemoteHostView.isCommandClick(NSApp.currentEvent) {
                splits.openInNewTab(splits.lastItem(in: section) ?? fallback)
            } else {
                showSection(section, opening: item, fallback: fallback)
            }
        }
    }

    private func selectSection(_ section: ShellSection) {
        if NewDesign.isOn { return openSection(section) }
        switch section {
        case .tasks: showTasksSection()
        case .mail: showMail()
        case .calendar: showCalendar()
        case .notes: showNotes()
        }
    }

    private var noteHarness: HarnessKind? {
        newTaskDraft.harness.flatMap { HarnessCatalog.descriptor(for: $0)?.isPrimaryCodingHarness == false ? nil : $0 }
            ?? model.runtimeSelections.newTaskDescriptors.first?.id
    }

    private var noteModel: String? {
        noteHarness.flatMap { harness in
            newTaskDraft.modelChoices[harness].flatMap { AppModel.modelOption($0.providerOptions(for: harness), harness: harness) }
        }
    }

    private var noteModelTitle: String? { model.noteModelTitle(noteModel, harness: noteHarness) }

    private var reviseNote: NoteBook.Reviser { model.noteReviser(model: noteModel, harness: noteHarness) }

    private func handOffNote(_ reference: String) {
        newTaskDraft.takeReference(reference)
        showNewTask()
    }

    private func createNote() {
        if sidebarSection != .notes { showNotes() }
        noteBook.create()
        if NewDesign.isOn, let name = noteBook.selection { splits.activate(.notes(name)) }
    }

    private func openNote(_ name: String) {
        if NewDesign.isOn {
            if RemoteHostView.isCommandClick(NSApp.currentEvent) { return openInNewTab(.notes(name)) }
            return openSection(.notes, opening: .notes(name))
        }
        if sidebarSection != .notes { showNotes() }
        noteBook.open(name)
    }

    private var commandPaletteNotes: [CommandPaletteItem] {
        guard NewDesign.isOn, tabSwitches.isShown(.notes) else { return [] }
        return CommandPaletteItem.notes(noteBook.notes, open: openNote)
    }

    private func showNotes() {
        if NewDesign.isOn { return openSection(.notes) }
        closeStandIns()
        closeArchivedTasks()
        if NewDesign.isOn { noteBook.start() }
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            revealSidebar()
            sidebarSection = .notes
        }
    }

    private var sidebarTab: SidebarTab { SidebarTab(sidebarSection) }

    private var markedSidebarTabs: Set<SidebarTab> {
        var marked: Set<SidebarTab> = []
        if model.mailbox.hasUnseenMail { marked.insert(.mail) }
        if sidebarSection != .tasks, model.store.sessions.contains(where: {
            SidebarRowMarkProjection.mark(of: $0, detail: model.taskAttentionDetails[$0.id]) == .needsAnswer
        }) { marked.insert(.tasks) }
        return marked
    }

    private var unlinkedSidebarTab: SidebarTab? {
        guard NewDesign.isOn, sidebarSection == .mail || sidebarSection == .calendar,
              model.connectorCenter?.hasAccount(for: sidebarTab) != true else { return nil }
        return sidebarTab
    }

    private var sidebarPlaceSection: ((ShellSection) -> Void)? {
        NewDesign.isOn ? nil : { selectSection($0) }
    }

    private var sidebarTabStrip: some View {
        SidebarTabStrip(current: sidebarTab, marked: markedSidebarTabs) { selectSection($0.section) }
    }

    private var sidebarTabList: some View {
        SidebarTabList(tab: sidebarTab, mailbox: model.mailbox, mailWindow: mailWindow, calendar: model.calendar,
                       calendarWindow: calendarWindow, schedules: model.scheduledTasks.schedules,
                       isConnected: unlinkedSidebarTab == nil,
                       googleAccountsMissingFromMail: model.connectorCenter?.googleAccountsMissingFromMailbox
                           .compactMap(\.address) ?? [],
                       onAddGoogleAccountsToMail: presentGoogleConnector, onNewMessage: writeNewMail,
                       onSelectEvent: showEvent, onOpenConnectors: { presentSettings(.connectors) },
                       notes: noteBook, onOpenNote: openNote, onNewNote: createNote,
                       accountMenu: accountMenu)
    }

    private func presentConnector(_ presetID: String) {
        guard let preset = ConnectorPreset.preset(id: presetID) else { return }
        rememberShellFocus()
        connectorAddStart = .preset(preset)
    }

    private func showCalendar() {
        if NewDesign.isOn { return openSection(.calendar) }
        closeStandIns()
        closeArchivedTasks()
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            revealSidebar()
            sidebarSection = .calendar
        }
    }

    private func showEvent(_ event: CalendarEvent) {
        calendarWindow.reveal(event)
        showCalendar()
    }

    private func showMail() {
        if NewDesign.isOn { return openSection(.mail) }
        closeStandIns()
        closeArchivedTasks()
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            revealSidebar()
            sidebarSection = .mail
        }
        model.mailbox.noteShown()
    }

    private func writeNewMail() {
        let mailbox = model.mailbox
        guard let account = mailWindow.mailbox.accountID.flatMap(mailbox.account) ?? mailbox.accounts.first else { return }
        mailWindow.write(.new, account: account, center: mailbox)
    }

    private var mailActions: MailActions {
        MailActions(compose: { thread, message, kind in
                        guard let account = model.mailbox.account(thread.summary.id.accountID) else { return }
                        mailWindow.write(kind, account: account, message: message, in: thread, center: model.mailbox)
                    },
                    editDraft: { thread, message in mailWindow.edit(message, in: thread, center: model.mailbox) },
                    sendDraft: { thread, message in mailWindow.sendDraft(message, in: thread, center: model.mailbox) },
                    discardDraft: { thread, message in mailWindow.discardDraft(message, in: thread, center: model.mailbox) },
                    askAgent: { thread in
                        guard let account = model.mailbox.account(thread.summary.id.accountID) else { return }
                        newTaskDraft.takeReference(MailText.handoff(thread, account: account, accounts: model.mailbox.accounts))
                        showNewTask()
                    },
                    openOriginal: { url in model.openMailLink(url, elsewhere: { OutsideBrowser.open($0) }) },
                    openLink: { url in model.openMailLink(url, elsewhere: { OutsideBrowser.open($0) }) },
                    openSettings: { presentSettings(.connectors) })
    }

    private func showSchedules() {
        enterTasks()
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            botCenter?.close(in: ownSplits?.id)
            closeArchivedTasks()
            isShowingActivity = false
            activityPlaces = [:]
            revealSidebar()
            if schedulesWindow.selection.flatMap(model.scheduledTasks.schedule(id:)) == nil {
                schedulesWindow.selection = model.scheduledTasks.schedules.first?.id
            }
            schedulesWindow.isShowing = true
        }
    }

    private func showSchedule(_ id: UUID) {
        guard model.scheduledTasks.schedule(id: id) != nil else { return }
        schedulesWindow.selection = id
        showSchedules()
    }

    private func openingContinuation(besides ownerID: UUID?) -> (@MainActor (SessionRecord.ID) -> Void)? {
        guard let ownerID else { return nil }
        return { id in openInSidePanel(id, ownerID: ownerID) }
    }

    private var scheduledTaskRowActions: ScheduledTaskRowActions {
        let center = model.scheduledTasks
        return ScheduledTaskRowActions(
            schedule: { center.schedule(id: $0) },
            nextRun: { center.nextRun(of: $0) },
            isStarting: { center.startingIDs.contains($0) },
            now: { center.displayNow },
            open: { showSchedule($0) })
    }

    private func closeStandIns() {
        botCenter?.close(in: ownSplits?.id)
        archivedReading = nil
        guard schedulesWindow.isShowing else { return }
        schedulesWindow.isShowing = false
    }

    private var scheduleActions: ScheduledTaskActions {
        schedulesWindow.actions(model: model, newDraft: model.newScheduleDraft, openTask: { id in
            closeStandIns()
            activateTask(id)
        })
    }

    private func startSuggestedTask(_ prompt: String, from session: SessionRecord) {
        newTaskDraft.takeSuggestedPrompt(prompt, project: projects.project(for: session), harness: session.harness)
        showNewTask()
    }

    private func focusComposer() {
        guard sidebarSection == .tasks, !hasPresentedModal, !hasStandIn else { return }
        if let id = shownSessionID {
            model.taskWorkspaces.state(for: id, initialSurface: model.initialTaskSurface).keyboardFocus.move(to: .chat)
        } else {
            homeKeyboardFocus.move(to: .chat)
        }
    }

    private func focusCurrentContent() {
        if NewDesign.isOn, sidebarSection != .tasks { return }
        if let id = shownSessionID {
            let workspace = model.taskWorkspaces.state(for: id, initialSurface: model.initialTaskSurface)
            workspace.keyboardFocus.move(to: .visibleContent(in: workspace.panels))
        } else {
            homeKeyboardFocus.move(to: .chat)
        }
    }

    private func activateTask(_ id: SessionRecord.ID) {
        activateRow(.session(id))
    }

    @ViewBuilder
    private var windowItemContent: some View {
        let item = splits.selection
        switch item {
        case .home:
            if case let .remote(hostID) = newTaskHost, let directory = model.remoteHosts,
               let host = directory.liveModel(hostID) {
                VStack(spacing: 0) {
                    titleBar(for: item)
                    RemoteInlineNewTask(model: host, directory: directory, hosts: remoteInline,
                                        onStarted: { show(.remoteTask($0)) },
                                        manageAccounts: { presentRemoteSettings(hostID) }, onOpenEvent: showEvent)
                        .id(hostID)
                }
                .environment(\.newTaskHostPicker, newTaskHostPicker)
                .environment(\.homeTitle, NewDesign.isOn ? homeTitle : nil)
            } else {
                newTaskWorkspace
                    .environment(\.homeRecipients, botCenter.map {
                        HomeRecipients.make(center: $0, agents: personalAgents, reveal: { revealPersonalAgent($0) },
                                            reconnect: agentsWindow.reconnect)
                    })
                    .environment(\.taskAreaHeader, titleBarHeader(for: item))
                    .environment(\.newTaskHostPicker, newTaskHostPicker)
                    .environment(\.homeTitle, NewDesign.isOn ? homeTitle : nil)
            }
        case let .remoteTask(ref):
            if let directory = model.remoteHosts {
                RemoteInlineTaskView(ref: ref, directory: directory, hosts: remoteInline,
                                     titleBar: remoteTitleBar(hostID: ref.hostID))
            } else {
                VStack(spacing: 0) {
                    titleBar(for: item)
                    newTaskHome
                }
            }
        case let .session(id):
            if let session = sessionRecord(id) {
                TaskSurfaceHost(taskID: id, hostings: taskSurfaceHostings, content: AnyView(
                    TaskSurfaceFocusScope { focusedSurface in
                        TaskObservationScope { taskContent(for: session, focusedSurface: focusedSurface) }
                            .environment(\.taskAreaHeader, titleBarHeader(for: item, focusedSurface: focusedSurface))
                    }
                ))
                    .modifier(PaneDropTarget(sessionID: id) { dropped, direction in
                        placeDroppedTask(dropped, beside: nil, direction: direction)
                    })
            } else {
                VStack(spacing: 0) {
                    titleBar(for: item)
                    newTaskHome
                }
            }
        case let .personalAgent(agent):
            personalAgentContent(agent, chrome: PersonalAgentHeaderChrome(
                height: showsWindowTabBar ? ParityTheme.areaHeaderHeight : ParityTheme.titleBarHeight,
                isTitleBar: !showsWindowTabBar,
                wrap: { AnyView(titleBar(for: item, accessory: $0)) }))
        case let .bot(id):
            if let botCenter {
                BotScreenHost(center: botCenter, screen: .chat(id)) { AnyView(titleBar(for: nil, accessory: $0)) }
            } else {
                VStack(spacing: 0) {
                    titleBar(for: item)
                    newTaskHome
                }
            }
        case .mail, .calendar, .notes:
            EmptyView()
        case .split:
            VStack(spacing: 0) {
                if let split = splits.activeSplit {
                    if let maximized = splits.maximizedPane {
                        paneCell(maximized, split: split)
                    } else {
                        SplitNodeView(
                            node: split.root,
                            path: [],
                            pane: { pane in paneCell(pane, split: split) },
                            onResize: { path, fractions in splits.resize(at: path, fractions: fractions) }
                        )
                    }
                } else {
                    titleBar(for: item)
                    newTaskHome
                }
            }
        }
    }

    private var isShowingWindowTab: Bool {
        (NewDesign.isOn || sidebarSection == .tasks) && splits.selection != .home
            && !(isShowingArchivedTasks && archivedReading != nil) && !showsScreenStandIn
    }

    private var showsWindowTabBar: Bool {
        !model.isRestoringIndex && splits.showsTabStrip(isShowingTab: isShowingWindowTab)
    }

    private var windowTopRowHeight: CGFloat {
        showsWindowTabBar ? ParityTheme.windowTabBarHeight : ParityTheme.titleBarHeight
    }

    private var isPaneMaximized: Bool { splits.maximizedPane != nil }

    private func toggleMaximizedPane() { splits.toggleMaximizedPane() }

    private var titleBarTabs: TitleBarTabs {
        TitleBarTabs(
            tabs: windowTabs,
            selection: isShowingWindowTab ? splits.selection : .home,
            onSelect: selectTab,
            onClose: closeTab,
            onCloseOthers: { item in
                if NewDesign.isOn { keepUnsavedWork(closing: splits.tabs.filter { $0 != item }) }
                splits.closeOtherTabs(than: item)
                resumeMailAfterClosing()
            },
            onNewTab: newTab,
            onOpenTask: openInOwnTab,
            onCloseToRight: { item in
                if NewDesign.isOn { keepUnsavedWork(closing: Array(splits.tabs.drop { $0 != item }.dropFirst())) }
                splits.closeTabs(toTheRightOf: item)
                resumeMailAfterClosing()
            },
            onTogglePin: { splits.togglePinTab($0) },
            onReopenClosed: reopenClosedTab,
            canReopenClosed: splits.canReopenClosedTab
        )
    }

    private var windowTabBar: some View {
        WindowTabBar(
            tabs: titleBarTabs,
            windowLead: showsSidebar ? nil : AnyView(TitleBarSidebarPart(
                isSidebarVisible: false, width: TitleBarSidebarPart.collapsedWidth,
                onToggleSidebar: toggleSidebar, onNewTask: showNewTask, height: ParityTheme.windowTabBarHeight)),
            history: titleBarHistory
        ) {
            switch splits.selection {
            case .split:
                if let titleBarSplitTitle { titleBarSplitTitle }
            case let .session(id):
                WindowTabTitle(title: sessionRecord(id)?.title ?? L10n.string("New task"))
            case .home:
                WindowTabTitle(title: L10n.string("New task"))
            case let .personalAgent(agent):
                WindowTabTitle(title: agentsWindow.name(of: agent))
            case let .remoteTask(ref):
                WindowTabTitle(title: remoteTitles.tasks[ref]?.session.title ?? L10n.string("Task"))
            case .bot, .mail, .calendar, .notes:
                WindowTabTitle(title: placeTitles.title(of: splits.selection) ?? "")
            }
        }
    }

    private var placeTitles: WindowTabPlaceTitles {
        let mailbox = model.mailbox, shownThread = mailWindow.thread
        return WindowTabPlaceTitles(
            mail: { key in shownThread?.summary.id == key ? shownThread?.summary.subject : mailbox.subject(of: key) },
            note: { [noteBook] name in noteBook.notes.first { $0.name == name }?.title },
            bot: { [botCenter] id in botCenter?.bot(id)?.name },
            unreadBots: Set(botCenter?.replies.filter { $0.value > 0 }.map(\.key) ?? []))
    }

    private var shownBotID: String? {
        if case let .bot(id) = splits.selection, sidebarSection == .tasks, !showsScreenStandIn { return id }
        return nil
    }

    private func sessionRecord(_ id: UUID?) -> SessionRecord? {
        id.flatMap { id in model.store.sessions.first { $0.id == id } }
    }

    private func paneCell(_ pane: SplitPane, split: SplitGroup) -> some View {
        let session = sessionRecord(pane.sessionID)
        let isFocused = pane.id == split.focusedPaneID
        let order = split.panes.firstIndex { $0.id == pane.id } ?? 0
        let frame = split.root.frames()[pane.id]
        let isMaximized = splits.maximizedPane?.id == pane.id
        let isAtWindowTop = !showsWindowTabBar && (isMaximized || frame?.y == 0)
        let isWindowTopLeft = isAtWindowTop && (isMaximized || frame?.x == 0)
        let leadsWindow = isWindowTopLeft && !showsSidebar
        let history = isWindowTopLeft ? titleBarHistory : nil
        let chromeWidth = (leadsWindow ? TitleBarSidebarPart.collapsedWidth(scale: interfaceScale) + SplitPaneHeader<EmptyView, EmptyView>.divider : 0)
            + (history != nil ? SplitPaneHeader<EmptyView, EmptyView>.historyWidth(scale: interfaceScale) : 0)
        let chrome = CGSize(width: chromeWidth, height: chromeWidth > 0 ? ParityTheme.titleBarHeight : 0)
        return Group {
            if let session {
                TaskObservationScope { taskContent(for: session) }
                    .environment(\.taskAreaHeader, TaskAreaHeader(
                        height: isAtWindowTop ? ParityTheme.titleBarHeight : SplitLayoutMetrics.paneHeaderHeight,
                        isTitleBar: isAtWindowTop,
                        content: AnyView(paneHeader(pane, session: session, isFocused: isFocused,
                                                    isAtWindowTop: isAtWindowTop, leadsWindow: leadsWindow,
                                                    history: history, isMaximized: isMaximized))))
            } else if let remote = pane.remote, let directory = model.remoteHosts {
                RemoteInlineTaskView(ref: remote, directory: directory, hosts: remoteInline,
                                     titleBar: remotePaneTitleBar(pane, hostID: remote.hostID, isFocused: isFocused,
                                                                  isAtWindowTop: isAtWindowTop, leadsWindow: leadsWindow,
                                                                  history: history, isMaximized: isMaximized),
                                     isFocused: isFocused)
            } else if let agent = pane.agent {
                personalAgentContent(agent, chrome: PersonalAgentHeaderChrome(
                    height: isAtWindowTop ? ParityTheme.titleBarHeight : SplitLayoutMetrics.paneHeaderHeight,
                    isTitleBar: isAtWindowTop,
                    wrap: { identity in
                        AnyView(paneHeader(pane, session: nil, agentHeader: identity, isFocused: isFocused,
                                           isAtWindowTop: isAtWindowTop, leadsWindow: leadsWindow, history: history,
                                           isMaximized: isMaximized))
                    }))
            } else {
                VStack(spacing: 0) {
                    paneHeader(pane, session: nil, isFocused: isFocused, isAtWindowTop: isAtWindowTop,
                               leadsWindow: leadsWindow, history: history, isMaximized: isMaximized)
                    newTaskHome
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ParityTheme.canvas)
        .environment(\.splitPaneEmphasis, isFocused ? .focused : .unfocused)
        .environment(\.activateSplitPane, isFocused ? nil : SplitPaneActivation { focusPane(pane) })
        .overlay {
            if !isFocused {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Color.clear.frame(width: chromeWidth)
                        ParityTheme.paneWash
                    }
                    .frame(height: chrome.height)
                    ParityTheme.paneWash
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .background { PanePressMonitor(isActive: !isFocused, excludedTopLeading: chrome) { focusPane(pane) } }
        .contentShape(Rectangle())
        .simultaneousGesture(SpatialTapGesture().onEnded { tap in
            if !CGRect(origin: .zero, size: chrome).contains(tap.location) { focusPane(pane) }
        })
        .modifier(PaneDropTarget(paneID: pane.id, sessionID: pane.sessionID) { dropped, direction in
            placeDroppedTask(dropped, beside: pane.id, direction: direction)
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Pane"))
        .accessibilityValue(paneAccessibilityValue(session: session ?? pane.remote.flatMap { remoteTitles.tasks[$0]?.session },
                                                   agent: pane.agent, isFocused: isFocused))
        .accessibilitySortPriority(ParityAccessibility.mainContent - Double(order))
        .focusSection()
    }

    private func paneHeader(_ pane: SplitPane, session: SessionRecord?, agentHeader: AnyView? = nil, isFocused: Bool,
                            isAtWindowTop: Bool, leadsWindow: Bool, history: TitleBarHistory?,
                            isMaximized: Bool) -> some View {
        SplitPaneHeader(
            isFocused: isFocused,
            onFocus: { focusPane(pane) },
            onClose: { splits.closePane(pane.id) },
            isMaximized: isMaximized,
            onToggleMaximized: {
                focusPane(pane)
                toggleMaximizedPane()
            },
            dragged: session.map { ($0.id, WindowDragPreview(title: $0.title, harness: $0.harness)) },
            isAtWindowTop: isAtWindowTop,
            windowLead: leadsWindow ? AnyView(TitleBarSidebarPart(
                isSidebarVisible: false, width: TitleBarSidebarPart.collapsedWidth,
                onToggleSidebar: toggleSidebar, onNewTask: showNewTask)) : nil,
            history: history,
            identity: { isFolded in
                if let session {
                    TaskHeaderIdentity(session: session, actions: taskHeaderActions, compact: !isAtWindowTop,
                                       showsHarnessName: !isFolded, dragsByHarness: isAtWindowTop)
                        .id(session.id)
                } else if let agentHeader {
                    agentHeader
                } else {
                    HStack(spacing: 6) {
                        Text(L10n.string("New task"))
                            .font(.parity(.caption, weight: .medium, scale: interfaceScale))
                            .lineLimit(1)
                        Text(L10n.string("Or choose a task in the sidebar"))
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(.secondaryText)
                            .lineLimit(1)
                    }
                }
            },
            controls: { isFolded in
                if let session {
                    let workspace = model.taskWorkspaces.state(for: session.id, initialSurface: model.initialTaskSurface)
                    TaskSurfaceControls(
                        showsSessionRail: sessionRail.isOnScreen(session.id),
                        onToggleSessionRail: { sessionRail.toggle(for: session.id) },
                        panelState: Binding(get: { workspace.panels }, set: { workspace.setPanels($0) }),
                        focusedSurface: isFocused ? $focusedTaskSurface : nil,
                        isFolded: isFolded,
                        registersShortcuts: isFocused,
                        onActivate: { focusPane(pane) },
                        railCarriesItsToggle: sessionRail.isInline(session.id),
                        find: workspace.conversationFind
                    )
                    .environment(\.taskKeyboardFocus, workspace.keyboardFocus)
                    .id(session.id)
                }
            }
        )
    }

    private var taskHeaderActions: TaskHeaderActions {
        TaskHeaderActions(
            accountName: { session in session.connection.map { model.connections.displayName(of: $0) } },
            isAttached: { model.isAttached($0.id) },
            onResume: { session in Task { await model.resume(session) } },
            onRename: presentTaskRename,
            onRenameFromConversation: renameFromRecentConversation,
            onTogglePinned: { session in Task { await model.togglePinned(session) } },
            onArchive: { session in Task { await model.archive(session) } },
            onBackToConversation: returnToConversation,
            projectName: { projects.displayName(for: $0) },
            projectMoveOptions: projectMoveOptions(for:),
            onMoveToProject: moveTask,
            onMakeProject: makeProject,
            onChooseAccount: presentAccountSelection,
            canOpenOriginalConversation: { model.canOpenOriginalConversation(in: $0) },
            onOpenOriginalConversation: { session in Task { await model.openOriginalClaudeConversation(from: session) } },
            pullRequest: { model.pullRequests.pullRequest(for: $0.id) },
            otherPullRequests: { model.pullRequests.otherPullRequests(for: $0.id) },
            servers: { model.resourceMonitor.servers(of: $0.id) },
            onOpenServer: openServer
        )
    }

    private func openServer(_ session: SessionRecord, _ server: TaskServerPort) {
        let workspace = model.taskWorkspaces.state(for: session.id, initialSurface: model.initialTaskSurface)
        guard workspace.showServer(server) else {
            NSWorkspace.shared.open(server.url)
            return
        }
        workspace.keyboardFocus.move(to: .browser)
    }

    private func returnToConversation(_ session: SessionRecord) {
        let workspace = model.taskWorkspaces.state(for: session.id)
        workspace.setPanels(TaskSurfaceNavigationProjection.closingAllPanels(workspace.panels))
        focusedTaskSurface = nil
        workspace.keyboardFocus.move(to: .chat)
    }

    private func paneAccessibilityValue(session: SessionRecord?, agent: PersonalAgentIdentity?, isFocused: Bool) -> String {
        var parts = [session?.title ?? agent.map(agentsWindow.name(of:)) ?? L10n.string("New task")]
        if let session { parts.append(session.status.displayName) }
        if isFocused { parts.append(L10n.string("Focused")) }
        return parts.joined(separator: ", ")
    }

    private func focusPane(_ pane: SplitPane) {
        guard pane.id != splits.activeSplit?.focusedPaneID else { return }
        shellFocusBookmark = nil
        splits.focusPane(pane.id)
    }

    private func activateRow(_ item: WindowItem) {
        if let event = NSApp.currentEvent, event.modifierFlags.contains(.command),
           [.leftMouseDown, .leftMouseUp].contains(event.type) {
            return openInNewTab(item)
        }
        show(item)
    }

    private func show(_ item: WindowItem) {
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        if NewDesign.isOn, item.section != .tasks || isShowingArchivedTasks { closeArchivedTasks() }
        splits.activate(item)
        focusCurrentContent()
    }

    private var hasStandIn: Bool { showsScreenStandIn || archivedReading != nil }

    private var showsBot: Bool { NewDesign.isOn && botCenter?.showsScreen(in: ownSplits?.id) == true }

    private var showsScreenStandIn: Bool { schedulesWindow.isShowing || showsBot }

    private var goBack: (() -> Void)? {
        if NewDesign.isOn { return windowStep(forward: false) }
        guard sidebarSection == .tasks, hasStandIn || splits.canGoBack else { return nil }
        return {
            shellFocusBookmark = nil
            if hasStandIn { closeStandIns() } else { splits.goBack() }
            focusCurrentContent()
        }
    }

    private var titleBarHistory: TitleBarHistory? {
        guard NewDesign.isOn || sidebarSection == .tasks else { return nil }
        return TitleBarHistory(goBack: goBack, goForward: goForward)
    }

    private var goForward: (() -> Void)? {
        if NewDesign.isOn { return windowStep(forward: true) }
        guard sidebarSection == .tasks, splits.canGoForward else { return nil }
        return {
            shellFocusBookmark = nil
            closeStandIns()
            splits.goForward()
            focusCurrentContent()
        }
    }

    private func windowStep(forward: Bool) -> (() -> Void)? {
        if !forward, sidebarSection == .tasks, hasStandIn {
            return { shellFocusBookmark = nil; closeStandIns(); focusCurrentContent() }
        }
        guard forward ? splits.canGoForward : splits.canGoBack else { return nil }
        return {
            shellFocusBookmark = nil
            closeStandIns()
            closeArchivedTasks()
            if forward { splits.goForward() } else { splits.goBack() }
            focusCurrentContent()
        }
    }

    private func openLinkedTask(_ link: TaskLink, url: URL, from session: SessionRecord, conversationOnly: Bool = false,
                                place: TaskLinkPlace? = nil, sidePanelOwnerID: UUID? = nil) {
        let place = place ?? (NSApp.currentEvent?.modifierFlags.contains(.command) == true ? .newTab : nil)
        Task {
            if case let .conversation(id) = link,
               let subagent = await model.antigravitySubagents(of: session).first(where: {
                   UUID(uuidString: $0.conversationID) == id
               }) {
                if conversationOnly { show(.session(session.id)) }
                model.taskWorkspaces.state(for: session.id)
                    .showPanelDetail(.antigravitySubagent(subagent.conversationID, title: subagent.displayTitle))
                return
            }
            guard let task = await model.task(linkedBy: link) else {
                if link.opensElsewhere { NSWorkspace.shared.open(url) } else { NSSound.beep() }
                return
            }
            switch place {
            case nil: show(.session(task.id))
            case .newTab: openInNewTab(.session(task.id))
            case .splitView: openInSplitView(task.id)
            case .sidePanel: openInSidePanel(task.id, ownerID: sidePanelOwnerID)
            }
        }
    }

    private func openFileTask(_ item: FileTasks.Item) {
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
            openInNewTab(.session(item.id))
        } else {
            show(.session(item.id))
        }
        Task { await model.revealCall(item.callID, in: item.id) }
    }

    private func openInNewTab(_ item: WindowItem) {
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        splits.openInNewTab(item)
        focusCurrentContent()
    }

    private func selectTab(_ item: WindowItem) {
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        if NewDesign.isOn { closeArchivedTasks() }
        splits.selectTab(item)
        focusCurrentContent()
    }

    private func selectTab(offset: Int) {
        let isShowingTab = isShowingWindowTab
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        splits.selectTab(offset: offset, isShowingTab: isShowingTab)
        focusCurrentContent()
    }

    private func closeTab(_ item: WindowItem? = nil) {
        let isShowingTab = isShowingWindowTab
        shellFocusBookmark = nil
        if NewDesign.isOn { keepUnsavedWork(closing: [item ?? splits.selection]) }
        splits.closeTab(item)
        resumeMailAfterClosing()
        if isShowingTab { focusCurrentContent() }
    }

    private func reopenClosedTab() {
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        splits.reopenClosedTab()
        focusCurrentContent()
    }

    private func newTab() {
        showNewTask()
    }

    private func keepUnsavedWork(closing items: [WindowItem]) {
        keepUnsavedWork(WindowTabClosing(closing: items, tabs: splits.tabs, pinned: splits.pinnedTabs, shown: splits.selection))
    }

    private func keepUnsavedWork(_ keeping: WindowTabClosing) {
        if keeping.putsMailAside { mailWindow.leave(model.mailbox) }
        if keeping.savesNotes { noteBook.flush() }
    }

    private func resumeMailAfterClosing() {
        guard NewDesign.isOn, splits.selection.section == .mail else { return }
        mailWindow.resume(in: model.mailbox)
    }

    private var windowTabs: [WindowTab] {
        WindowTabProjection.tabs(splits.tabs, sessions: model.store.sessions, splits: splits.splits,
                                 details: model.taskAttentionDetails, shellBusy: model.shellBusySessionIDs,
                                 pinned: splits.pinnedTabs, agentNames: agentsWindow.names,
                                 remoteTasks: remoteTitles.tasks, places: NewDesign.isOn ? placeTitles : WindowTabPlaceTitles())
    }

    @ViewBuilder
    private var remoteHostFollowers: some View {
        if let directory = model.remoteHosts {
            ZStack {
                RemoteTabTitleFollower(refs: openRemoteRefs, directory: directory, titles: remoteTitles)
                RemoteHostAlerts(directory: directory)
                if NewDesign.isOn {
                    ForEach(directory.openModels, id: \.remoteModelID) { host in
                        Color.clear.modifier(RemoteSettingsWindowFollower(model: host, services: settingsServices))
                    }
                }
            }
            .onChange(of: directory.hosts.map(\.id)) { old, new in leaveRemovedHosts(old, new) }
        }
    }

    private var openRemoteRefs: Set<RemoteTaskRef> {
        Set(splits.tabs.compactMap(\.remoteTask) + splits.splits.flatMap(\.remoteTasks))
    }

    private func remoteTitleBar(hostID: String) -> RemoteTitleBarContext {
        RemoteTitleBarContext(
            isSidebarVisible: showsSidebar, toggleSidebar: toggleSidebar, newTask: showNewTask,
            banner: AnyView(EmptyView()), tabs: showsWindowTabBar ? titleBarTabs : nil, history: titleBarHistory,
            openInNewTab: { item in
                if case let .session(id) = item { openInNewTab(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: id))) }
            },
            openTask: { taskID in
                if let id = UUID(uuidString: taskID) { openRemoteTask(RemoteTaskRef(hostID: hostID, taskID: id), .here) }
            })
    }

    private func remotePaneTitleBar(_ pane: SplitPane, hostID: String, isFocused: Bool, isAtWindowTop: Bool,
                                    leadsWindow: Bool, history: TitleBarHistory?, isMaximized: Bool) -> RemoteTitleBarContext {
        var context = remoteTitleBar(hostID: hostID)
        context.tabs = nil
        context.history = nil
        context.pane = RemoteTitleBarContext.Pane(
            height: isAtWindowTop ? ParityTheme.titleBarHeight : SplitLayoutMetrics.paneHeaderHeight,
            isTitleBar: isAtWindowTop,
            wrap: { content in
                AnyView(paneHeader(pane, session: nil, agentHeader: content, isFocused: isFocused,
                                   isAtWindowTop: isAtWindowTop, leadsWindow: leadsWindow, history: history,
                                   isMaximized: isMaximized))
            })
        return context
    }

    private var remoteSidebar: MultiHostSidebarContext? {
        guard let directory = model.remoteHosts else { return nil }
        return MultiHostSidebarContext(
            directory: directory, disclosure: sidebarDisclosure,
            shownRemote: sidebarSection == .tasks && !showsScreenStandIn && !isShowingArchivedTasks
                ? splits.shownRemoteTask : nil,
            actions: MultiHostSidebarActions(
                open: openRemoteTask,
                newTask: startNewTask(on:),
                connectAnother: { openWindow(id: RemoteConnectWindow.sceneID) },
                openInNewWindow: { directory.openHostWindow?($0) },
                showHostSettings: showRemoteHostSettings,
                showArchivedTasks: { hostID in
                    directory.liveModel(hostID)?.showsArchive = true
                    directory.openHostWindow?(hostID)
                },
                remove: removeRemoteHost))
    }

    private var newTaskHostPicker: NewTaskHostPickerContext? {
        guard let directory = model.remoteHosts else { return nil }
        return NewTaskHostPickerContext.make(directory: directory, selected: newTaskHost) { host in
            newTaskHost = host
            if host == .local { homeKeyboardFocus.move(to: .chat) }
        }
    }

    private func openRemoteTask(_ ref: RemoteTaskRef, _ place: RemoteTaskOpenPlace) {
        switch place {
        case .here: show(.remoteTask(ref))
        case .newTab: openInNewTab(.remoteTask(ref))
        case .splitView:
            sidebarSection = .tasks
            shellFocusBookmark = nil
            closeStandIns()
            if !splits.openRemoteInSplitView(ref) { show(.remoteTask(ref)) }
        }
    }

    private func startNewTask(on host: DesktopHostID) {
        showNewTask()
        newTaskHost = host
    }

    private func showRemoteHostSettings(_ hostID: String) {
        guard let host = model.remoteHosts?.liveModel(hostID), host.offersHostSettings else { return }
        host.openSettings()
        presentRemoteSettings(hostID)
    }

    private func presentRemoteSettings(_ hostID: String) {
        if NewDesign.isOn {
            if let host = model.remoteHosts?.liveModel(hostID) { RemoteSettingsWindow.show(host, services: settingsServices) }
            return
        }
        guard RemoteHostWindow.bringForward(hostID: hostID) == nil else { return }
        rememberShellFocus()
        remoteSettingsHost = RemoteSettingsRequest(hostID: hostID)
    }

    private func removeRemoteHost(_ hostID: String) {
        guard let directory = model.remoteHosts else { return }
        Task { await directory.forget(hostID) }
    }

    private func leaveRemovedHosts(_ old: [String], _ new: [String]) {
        for hostID in Set(old).subtracting(new) {
            splits.removeRemoteHost(hostID)
            remoteInline.forget(hostID)
            if newTaskHost == .remote(hostID) { newTaskHost = .local }
            if remoteSettingsHost?.hostID == hostID { remoteSettingsHost = nil }
            RemoteSettingsWindow.close(hostID)
            RemoteHostWindow.openWindow(hostID: hostID)?.close()
        }
    }

    private func placeDroppedTask(_ sessionID: UUID, beside paneID: UUID?, direction: SplitDirection) {
        guard sessionRecord(sessionID) != nil else { return }
        shellFocusBookmark = nil
        splits.place(
            sessionID,
            beside: paneID,
            direction: direction,
            pinned: sessionRecord(shownSessionID)?.isPinned ?? false
        )
    }

    private func openInSplitView(_ id: UUID) {
        guard sessionRecord(id) != nil else { return }
        guard splits.selection != .home else { return show(.session(id)) }
        let isShown = splits.activeSplit?.pane(hosting: id) != nil
        guard isShown || canSplit(.right) else { return NSSound.beep() }
        shellFocusBookmark = nil
        closeStandIns()
        guard splits.openInSplitView(id, pinned: sessionRecord(shownSessionID)?.isPinned ?? false)
        else { return NSSound.beep() }
        focusCurrentContent()
    }

    private func splitFocusedPane(_ direction: SplitDirection) {
        shellFocusBookmark = nil
        splits.split(direction, pinned: sessionRecord(shownSessionID)?.isPinned ?? false)
        homeKeyboardFocus.move(to: .chat)
    }

    private var focusedPaneSize: CGSize? {
        guard contentSize != .zero else { return nil }
        let headerHeight = splits.activeSplit != nil ? 0
            : showsWindowTabBar ? ParityTheme.areaHeaderHeight : ParityTheme.titleBarHeight
        let area = CGSize(width: contentSize.width, height: max(0, contentSize.height - headerHeight))
        guard let split = splits.activeSplit else { return area }
        if splits.maximizedPane != nil { return area }
        guard let frame = split.root.frames()[split.focusedPaneID] else { return nil }
        return CGSize(width: area.width * frame.width, height: area.height * frame.height)
    }

    private func canSplit(_ direction: SplitDirection) -> Bool {
        splits.canSplit && SplitLayoutMetrics.canSplit(focusedPaneSize, direction)
    }

    private func projectMoveOptions(for session: SessionRecord) -> TaskProjectMove.Options {
        model.projectMoveOptions(for: session, visibleProjects: allVisibleGroups.compactMap(\.project))
    }

    private func moveTask(_ session: SessionRecord, to project: Project?) {
        Task {
            guard await model.moveTask(session, to: project) != nil, let project,
                  shownSessionID == session.id else { return }
            sidebarDisclosure.expand(SidebarProjection.disclosureKey(
                for: WorkspaceGroup(workspaceURL: project.primaryRoot, sessions: [], project: project)))
        }
    }

    private func makeProject(from session: SessionRecord) {
        rememberShellFocus()
        newProjectRequest = model.newProjectRequest(for: session)
    }

    private func createProject(from session: SessionRecord, name: String, additionalRoots: [URL]) {
        Task {
            guard let project = await model.makeProject(from: session, name: name, additionalRoots: additionalRoots),
                  shownSessionID == session.id else { return }
            sidebarDisclosure.expand(SidebarProjection.disclosureKey(
                for: WorkspaceGroup(workspaceURL: project.primaryRoot, sessions: [], project: project)))
        }
    }

    private func sidebarLayout(groups: [WorkspaceGroup], chats: [SessionRecord]) -> SidebarProjection.Layout {
        SidebarProjection.layout(
            visibleGroups: visibleGroups(in: groups),
            allGroups: groups,
            chats: visibleChats(in: chats),
            allChats: chats,
            splits: splits.splits,
            isFiltering: searchQuery != nil,
            disclosure: sidebarDisclosure.disclosure,
            selection: splits.selection,
            waiting: waitingSessionIDs,
            archivedParents: model.store.archivedParentIDs,
            state: sidebarState
        )
    }

    private var waitingSessionIDs: Set<UUID> {
        Set(model.store.sessions.lazy.filter {
            TaskAttentionProjection.waitingRequest(of: $0, detail: model.taskAttentionDetails[$0.id]) != nil
        }.map(\.id))
    }

    private func pinnedRows(_ lists: SidebarLists) -> [SidebarRow] {
        SidebarProjection.layout(
            visibleGroups: lists.groups,
            allGroups: lists.groups,
            chats: lists.chats,
            splits: splits.splits,
            isFiltering: false,
            archivedParents: model.store.archivedParentIDs
        ).pinned.flatMap(\.rowsWithChildren)
    }

    private var refreshFromOtherApps: WindowCommand? {
        guard !model.isFollowingSessionLists else { return nil }
        return WindowCommand(owner: windowID) { [model] in Task { await model.followSessionListsNow() } }
    }

    private func splitCommands(_ lists: SidebarLists) -> YardletSplitCommandSet {
        YardletSplitCommandSet(
            owner: windowID,
            canSplitRight: sidebarSection == .tasks && canSplit(.right),
            canSplitDown: sidebarSection == .tasks && canSplit(.down),
            canClosePane: sidebarSection == .tasks && splits.canClosePane,
            pinnedRows: pinnedRows(lists).map { PinnedRowMenuItem(id: $0.id, title: $0.title) },
            selection: sidebarSection == .tasks ? splits.selection : .home,
            splitRight: { splitFocusedPane(.right) },
            splitDown: { splitFocusedPane(.down) },
            closePane: { splits.closePane() },
            dissolve: {
                if let split = splits.activeSplit { splits.dissolve(split.id) }
            },
            isSplitPinned: splits.activeSplit?.isPinned ?? false,
            renameSplit: {
                if let split = splits.activeSplit { presentSplitRename(split) }
            },
            togglePinnedSplit: {
                if let split = splits.activeSplit { splits.togglePinned(split.id) }
            },
            archiveSplit: {
                if let split = splits.activeSplit { presentSplitArchive(split) }
            },
            focusPane: { splits.moveFocus($0) },
            isPaneMaximized: isPaneMaximized,
            toggleMaximizedPane: toggleMaximizedPane,
            activate: activateRow,
            tabs: YardletTabCommandSet(
                canCloseTab: splits.canCloseTab(isShowingTab: isShowingWindowTab),
                canSelectTab: showsWindowTabBar,
                canReopenClosedTab: splits.canReopenClosedTab,
                newTab: newTab,
                closeTab: { closeTab() },
                selectNextTab: { selectTab(offset: 1) },
                selectPreviousTab: { selectTab(offset: -1) },
                reopenClosedTab: reopenClosedTab,
                canPinTab: isShowingWindowTab,
                isTabPinned: isShowingWindowTab && splits.isPinned(splits.selection),
                togglePinTab: { splits.togglePinTab(splits.selection) }
            )
        )
    }

    private var knownWindowWidth: CGFloat? {
        windowSize == .zero ? nil : windowSize.width
    }

    private var accountMenu: SidebarAccountMenuContext {
        let connections = model.connections
        return SidebarAccountMenuContext(
            identity: accountIdentity,
            settingsSections: SettingsSection.available(hasAccounts: true, hasConnectors: true, hasVault: true,
                                                        hasRemote: model.remoteControl != nil,
                                                        hasUsage: settingsUsage != nil),
            usage: { connections.usageLines() },
            usageToday: { [model] in model.tokenUsage.todayLine },
            checkUsage: { [model] in await model.checkUsageAccounts() },
            updateIsWaiting: { [updateWait] in updateWait?.isWaiting ?? false },
            checksForUpdates: sparkle != nil,
            canCheckForUpdates: { [sparkle] in sparkle?.canCheckForUpdates ?? false },
            refreshing: { [model] in model.isFollowingSessionLists },
            update: { [stagedUpdate, sparkle, updateWait] in
                MenuBarMenu.UpdateLine(ready: stagedUpdate?.ready, sparkleVersion: sparkle?.readyVersion,
                                       isWaiting: updateWait?.isWaiting ?? false)
            },
            activity: NewDesign.isOn ? sidebarActivityToggle : nil,
            onSelect: openAccountMenuDestination
        )
    }

    private var sidebarActivityToggle: ActivityViewToggle {
        ActivityViewToggle(isOn: isActivityShown, needsAttention: model.attentionBadgeCount > 0, toggle: toggleActivity)
    }

    private var sidebarTopActions: SidebarTopActions {
        SidebarTopActions(search: { rememberShellFocus(); isPresentingCommandPalette = true },
                          new: SidebarNewAction.shown(in: sidebarSection, canWriteMail: unlinkedSidebarTab == nil
                                                          && !model.mailbox.accounts.isEmpty && !mailWindow.isLeaving),
                          perform: performSidebarNew)
    }

    private func performSidebarNew(_ action: SidebarNewAction) {
        switch action {
        case .task: showNewTask()
        case .mail: writeNewMail()
        case .note: createNote()
        }
    }

    private func openAccountMenuDestination(_ destination: SidebarAccountMenu.Destination) {
        switch destination {
        case .settings: presentSettings()
        case .settingsSection(.accounts): presentAccounts()
        case let .settingsSection(section): presentSettings(section)
        case let .accountUsage(harness): presentAccounts(harness)
        case .usage: presentAccounts()
        case .addAccount: presentSettings(SettingsDestination(.accounts), startsAddingAccount: true)
        case .archivedTasks: showArchivedTasks()
        case .taskResourceUsage: openWindow(id: TaskResourceUsageWindow.sceneID)
        case .importConversation: rememberShellFocus(); isPresentingImport = true
        case .importFromOtherApps: rememberShellFocus(); isPresentingOtherAppImport = true
        case .refreshFromOtherApps: Task { await model.followSessionListsNow() }
        case .installUpdate: installUpdate?()
        case .checkForUpdates: sparkle?.checkForUpdates()
        case .updateWaiting: break
        case .cancelUpdateWait: updateWait?.cancel()
        }
    }

    private func toggleSidebar() {
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            if NewDesign.isOn {
                let shows = !showsSidebar
                isSidebarVisible = shows
                keepSidebar(after: .toggled(shows: shows))
            } else {
                isSidebarVisible.toggle()
            }
        }
    }

    private func revealSidebar() {
        isSidebarVisible = true
        if NewDesign.isOn { keepSidebar(after: .revealed) }
    }

    private func keepSidebar(after step: NarrowWindowLayout.SidebarStep) {
        keepsSidebarInNarrowWindow = NarrowWindowLayout.keepsSidebar(
            keepsSidebarInNarrowWindow, after: step, crowds: NarrowWindowLayout.crowdsConversation(narrowWindowRoom))
    }

    private var showsSidebar: Bool {
        NewDesign.isOn ? NarrowWindowLayout.resolve(narrowWindowRoom, wantsSidebar: isSidebarVisible,
                                                    keepsSidebar: keepsSidebarInNarrowWindow).showsSidebar
            : isSidebarVisible
    }

    private var narrowWindowRoom: NarrowWindowLayout.Room {
        let width = windowSize.width
        let sidebar = sidebarWidth.shown(inWindowWidth: knownWindowWidth) + SidebarWidth.chrome
        guard !hasStandIn else { return NarrowWindowLayout.Room(windowWidth: width, sidebarWidth: sidebar) }
        let panel = panelOwnerID.flatMap { id -> TaskWorkspacePreferences? in
            let workspace = panelWorkspace(id)
            return workspace.panels.trailingSurfaceID == nil ? nil : workspace.layout
        }
        return NarrowWindowLayout.room(windowWidth: width, sidebarWidth: sidebar, windowHeight: windowSize.height,
                                       wantsInfo: commandTaskID.map(sessionRail.isShown) ?? false, panel: panel)
    }

    private func showArchivedTasks() {
        enterTasks()
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            closeStandIns()
            revealSidebar()
            isShowingArchivedTasks = true
        }
    }

    private func closeArchivedTasks() {
        isShowingArchivedTasks = false
        archivedSearchText = ""
        archivedReading = nil
    }

    private func openArchivedTask(_ record: ArchivedSessionRecord) {
        guard archivedReading?.record.id != record.id else { return }
        let reading = ArchivedTaskReading(record: record)
        archivedReading = reading
        Task { await model.readArchivedConversation(reading) }
    }

    private func unarchiveShownTask(_ record: ArchivedSessionRecord) {
        let selection = splits.selection
        Task {
            await model.unarchive(record)
            guard model.store.sessions.contains(where: { $0.id == record.id }), sidebarSection == .tasks,
                  isShowingArchivedTasks, splits.selection == selection,
                  archivedReading.map({ $0.record.id == record.id }) ?? true else { return }
            closeArchivedTasks()
            activateTask(record.id)
        }
    }

    private func taskCommands(_ lists: SidebarLists) -> YardletTaskCommandSet {
        var targets = TaskCommandTargets()
        if !hasPresentedModal, sidebarSection == .tasks, let layout = lists.layout {
            targets = TaskCommandTargets.make(
                layout: sidebarActivity.map(\.layout) ?? layout,
                selection: showsScreenStandIn ? .home : splits.selection,
                shownSession: showsScreenStandIn ? nil : sessionRecord(shownSessionID),
                sidebarSessions: sidebarSessions,
                splits: splits.splits,
                details: model.taskAttentionDetails,
                shellBusy: model.shellBusySessionIDs
            )
        }
        var commands = YardletTaskCommandSet(
            owner: windowID,
            targets: targets,
            isSidebarVisible: showsSidebar,
            activate: activateRow,
            toggleSidebar: toggleSidebar,
            isActivityShown: isActivityShown,
            toggleActivity: toggleActivity,
            togglePinned: { target in
                switch target {
                case let .split(id, _):
                    splits.togglePinned(id)
                case let .session(id, _):
                    guard let session = sessionRecord(id) else { return }
                    Task { await model.togglePinned(session) }
                }
            },
            markUnread: { id in Task { await model.store.markUnread(id: id) } },
            archive: { id in
                guard let session = sessionRecord(id) else { return }
                Task { await model.archive(session) }
            },
            showArchivedTasks: showArchivedTasks,
            sessionRail: sessionRail,
            shownTaskID: hasPresentedModal ? nil : commandTaskID,
            toggleSessionRail: toggleSessionRail,
            panels: hasPresentedModal || panelOwnerID == nil ? nil : taskPanelState.wrappedValue,
            toggleSidePanel: { toggleTaskPanel(TaskSurfaceNavigationProjection.sidePanelToggleID) },
            toggleTerminal: { toggleTaskPanel(TaskSurface.terminal.rawValue) }
        )
        if !hasPresentedModal {
            commands.newTask = { showNewTask() }
            if NewDesign.isOn, tabSwitches.isShown(.notes) { commands.newNote = { createNote() } }
            commands.stop = stopShownTask
            commands.goBack = goBack
            commands.goForward = goForward
            commands.renameTask = commandTaskID.flatMap { id in
                sessionRecord(id) == nil ? nil : { if let session = sessionRecord(id) { presentTaskRename(session) } }
            }
            commands.openModelMenu = sidebarSection == .tasks ? {
                let focus = shownSessionID.map {
                    model.taskWorkspaces.state(for: $0, initialSurface: model.initialTaskSurface).keyboardFocus
                } ?? homeKeyboardFocus
                focus.move(to: .modelMenu)
            } : nil
        }
        return commands
    }

    private func toggleTaskPanel(_ targetID: String) {
        guard let id = panelOwnerID else { return }
        let workspace = panelWorkspace(id)
        workspace.setPanels(TaskSurfaceNavigationProjection.toggledPanelState(
            current: workspace.panels, targetID: targetID, terminalLocation: TerminalLocation.current()))
        focusedTaskSurface = nil
        if targetID == TaskSurface.terminal.rawValue {
            workspace.keyboardFocus.move(to: .destination(for: .terminal, panels: workspace.panels))
        } else {
            workspace.keyboardFocus.move(to: TaskFocusTarget.visibleContent(in: workspace.panels))
        }
    }

    private var conversationFind: ConversationFindModel? {
        guard !hasPresentedModal, let id = commandTaskID else { return nil }
        return model.taskWorkspaces.state(for: id, initialSurface: model.initialTaskSurface).conversationFind
    }

    private func splitMembers(_ split: SplitGroup) -> [SessionRecord] {
        split.sessionIDs.compactMap(sessionRecord)
    }

    private func splitName(_ split: SplitGroup) -> String {
        split.customName ?? split.panes.compactMap { pane in
            sessionRecord(pane.sessionID)?.title ?? pane.agent.map(agentsWindow.name(of:))
                ?? pane.remote.flatMap { remoteTitles.tasks[$0]?.session.title }
        }.joined(separator: " + ")
    }

    private func presentSplitRename(_ split: SplitGroup) {
        rememberShellFocus()
        splitRenameTitle = split.customName ?? ""
        splitToRename = split
    }

    private func presentSplitArchive(_ split: SplitGroup) {
        guard !splitMembers(split).isEmpty else { return }
        rememberShellFocus()
        splitToArchive = split
    }

    private var modelPickerHistory: ModelPickerHistory? {
        NewDesign.isOn ? ModelPickerHistory { [store = model.store] in store.sessions } : nil
    }

    private func harnessModelNames(for session: SessionRecord) -> HarnessModelNames {
        HarnessModelNames(
            harness: session.harness,
            claude: model.modelCatalogs.claudeModels(for: session.connection),
            codex: model.modelCatalogs.codexModels(for: session.connection),
            threadModel: model.modelCatalogs.codexThreads[session.id]?.model
        )
    }

    private func codexStatusPanel(for session: SessionRecord) -> CodexStatusPanelState? {
        guard session.harness == .codex, let reading = model.codexStatusBySessionID[session.id] else { return nil }
        return CodexStatusPanelState(reading: reading, close: { model.closeCodexStatus(for: session) })
    }

    private func shellCommands(for session: SessionRecord) -> ClaudeShellCommandActions? {
        guard ComposerSessionOptionsProjection.wiring(for: session.harness).runsShellCommands else { return nil }
        return ClaudeShellCommandActions(
            isRunning: model.isShellCommandRunning(in: session),
            run: { model.runShellCommand($0, in: session) },
            stop: { model.stopShellCommand(in: session) },
            runForEntry: { model.shellCommandRun(entryID: $0) },
            task: session
        )
    }

    private func taskContent(for session: SessionRecord, conversationOnly: Bool = false, filePanelOwnerID: UUID? = nil,
                             homeReply: NewTaskHomeReplyHooks? = nil,
                             focusedSurface: FocusState<TaskSurface?>.Binding? = nil) -> some View {
        let workspace = model.taskWorkspaces.state(for: session.id, initialSurface: model.initialTaskSurface)
        return TaskPresentationBoundary(
            conversationOnly: conversationOnly,
            sideChat: conversationOnly ? nil : AnyView(sideChatContent(for: session)),
            onOpenSideChat: conversationOnly ? nil : { openSideChat(for: session) },
            sidePanelTasks: conversationOnly ? nil : sidePanelTaskServices(for: session),
            session: session,
            composerDraft: model.composerDrafts.tasks.draft(for: session.id),
            workspaceState: workspace,
            panelState: Binding(get: { workspace.panels }, set: { workspace.setPanels($0) }),
            focusedSurface: focusedSurface ?? $focusedTaskSurface,
            transcript: TaskTranscriptReader { [model] in model.transcript(for: session.id) },
            isReadingSavedConversation: model.isReadingSavedConversation(session.id),
            errorMessage: model.errorBySessionID[session.id],
            codexTaskState: TaskCodexStateReader(read: { [model] in model.codexPresentationBySessionID[session.id] },
                                                 readRail: { [model] in model.codexRailStateBySessionID[session.id] }),
            codexHistorySelection: model.codexHistorySelectionBySessionID[session.id],
            codexQueue: model.followUps.queue(for: session.id),
            isCodexQueuePaused: model.followUps.isPaused(session.id),
            codexCapabilities: model.composerCodexCapabilities(for: session),
            providerCapabilities: model.composerProviderCapabilities(for: session),
            providerUsage: model.providerUsageBySessionID[session.id],
            restoredCodexTokenUsage: model.restoredCodexTokenUsageBySessionID[session.id],
            isProviderAttached: model.isAttached(session.id),
            onShowCodexCapabilities: { presentProgramOrHarnessSettings(session) },
            conversationActions: homeReply.map { hooks in
                conversationActions(for: session).replying(hooks, waitsBeyond: { requestID in
                    let task = sessionRecord(session.id) ?? session
                    return (model.railChildWait(task)?.requests ?? []).contains { $0.id != requestID }
                })
            } ?? conversationActions(for: session),
            composerActions: homeReply.map { composerActions(for: session).replying($0) } ?? composerActions(for: session)
        )
        .environment(\.taskKeyboardFocus, workspace.keyboardFocus)
        .environment(\.codexStatusPanel, codexStatusPanel(for: session))
        .environment(\.claudeShellCommands, shellCommands(for: session))
        .environment(\.harnessModelNames, harnessModelNames(for: session))
        .environment(\.composerConnectors, composerConnectors(for: session))
        .environment(\.sessionRail, conversationOnly ? nil : sessionRailServices(for: session))
        .environment(\.modelPickerHistory, modelPickerHistory)
        .environment(\.harnessSwitch, model.store.isTemporary(session.id) || !NewDesign.isOn ? nil : HarnessSwitchServices.make(
            model: model, session: session, openAccounts: { presentAccounts($0) }, manage: { presentHarnesses() }))
        .environment(\.simulatorPanel, conversationOnly ? nil : simulatorPanelServices)
        .task(id: "\(session.id)|\(model.isAttached(session.id))|\(session.workspaceURL.path)") {
            await model.followDetachedConversation(for: session)
        }
        .environment(\.taskFolderMissing, model.missingTaskFolders[session.id].map { missing in
            TaskFolderMissingNotice.local(
                missing, for: session, model: model,
                openTask: homeReply == nil ? openingContinuation(besides: filePanelOwnerID) : nil
            ) { use in
                if let folder = NewTaskDestination.askForFolder(prompt: L10n.string("Continue")) { use(folder) }
            }
        })
        .environment(\.taskAccountMove, model.accountMoveNotice(for: session))
        .task(id: "\(session.id)|\(model.missingTaskFolders[session.id]?.path ?? "")") {
            await model.refreshTaskFolder(session.id)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refreshTaskFolder(session.id) }
        }
        .disabled(model.isHeld(session, by: TaskBlocker.holdingOffActions))
        .environment(\.openURL, OpenURLAction { url in
            if let link = TaskLink(url) {
                openLinkedTask(link, url: url, from: session, conversationOnly: conversationOnly)
                return .handled
            }
            if TaskLink.isConversation(url) {
                NSSound.beep()
                return .handled
            }
            if url.scheme == nil, url.path(percentEncoded: false).isEmpty { return .discarded }
            guard url.isFileURL || url.scheme == nil else { return .systemAction }
            if FileMenuActions.openFolderLink(url, in: session.workspaceURL) { return .handled }
            let owner = model.taskWorkspaces.state(for: panelOwnerID(for: session, filePanelOwnerID: filePanelOwnerID))
            if !owner.openFileTab(url, in: session.workspaceURL) { NSSound.beep() }
            return .handled
        })
        .environment(\.conversationLinkPlaces, ConversationLinkPlaces(task: { link, url, place in
            openLinkedTask(link, url: url, from: session, conversationOnly: conversationOnly, place: place, sidePanelOwnerID: filePanelOwnerID ?? session.id)
        }))
        .environment(\.startSuggestedTask, { prompt in startSuggestedTask(prompt, from: session) })
        .environment(\.answerCodexQuestion, { answer in
            Task {
                if ComposerSessionOptionsProjection.wiring(for: session.harness).submission == .codexDraft {
                    await model.sendPersonsCodexDraft(CodexComposerDraft(inputs: [.text(answer)]), action: .automatic,
                                                      to: session)
                } else {
                    await model.sendPersonsMessage(HarnessUserInput(text: answer), to: session)
                }
            }
        })
        .environment(\.taskSuggestionActions, model.taskSuggestionActions(
            for: session, askForFolder: { $0(NewTaskDestination.askForFolder()) }, openTask: { activateTask($0) }))
        .environment(\.taskMessageSenders, model.taskMessageSenders(for: session))
        .environment(\.scheduledTaskRowActions, scheduledTaskRowActions)
        .environment(\.openSettings, { presentSettings($0) })
        .environment(\.agentRunActions, agentRunActions(for: session, opensInPanel: !conversationOnly))
        .environment(\.openTaskChanges, {
            let owner = model.taskWorkspaces.state(for: panelOwnerID(for: session, filePanelOwnerID: filePanelOwnerID))
            var panels = owner.panels
            panels.trailingSurfaceID = TaskSurface.diff.rawValue
            owner.setPanels(panels)
            owner.keyboardFocus.move(to: .destination(for: .diff, panels: panels))
        })
        .environment(\.fileTaskServices, FileTaskServices(
            currentTaskID: session.id, lookup: { await model.tasks(touching: $0) }, open: openFileTask))
        .environment(\.conversationPlace, model.conversationPlaceRequests[session.id].map { request in
            ConversationPlace(request: request, done: { model.finishConversationPlace(request, in: session.id) })
        })
        .id(session.id)
    }

    private func panelOwnerID(for session: SessionRecord, filePanelOwnerID: UUID?) -> UUID {
        guard let ownerID = filePanelOwnerID, ownerID != session.id else { return session.id }
        if sessionRecord(ownerID)?.workspaceURL == session.workspaceURL { return ownerID }
        activateTask(session.id)
        return session.id
    }

    private func sidePanelTaskServices(for owner: SessionRecord) -> SidePanelTaskServices {
        SidePanelTaskServices(
            record: { id in id == owner.id ? nil : sessionRecord(id) },
            choices: { model.sidebarSessions.filter { $0.id != owner.id }.sorted { $0.updatedAt > $1.updatedAt } },
            projectName: { projects.displayName(for: $0) },
            tab: { session, onClose in AnyView(sidePanelTaskTab(session, ownerID: owner.id, onClose: onClose)) }
        )
    }

    private var draftSidePanelTaskServices: SidePanelTaskServices {
        SidePanelTaskServices(
            record: { sessionRecord($0) },
            choices: { model.sidebarSessions.sorted { $0.updatedAt > $1.updatedAt } },
            projectName: { projects.displayName(for: $0) },
            tab: { session, onClose in
                AnyView(sidePanelTaskTab(session, ownerID: TaskWorkspaceStore.draftID, onClose: onClose))
            }
        )
    }

    private func sidePanelTaskTab(_ session: SessionRecord, ownerID: UUID,
                                  onClose: @escaping () -> Void) -> some View {
        let otherPane = splits.activeSplit?.pane(hosting: session.id)
        return SidePanelTaskTab(
            session: session,
            projectName: projects.displayName(for: session),
            showOtherPane: otherPane.map { pane in { focusPane(pane) } },
            parentFocus: model.taskWorkspaces.state(for: ownerID).keyboardFocus,
            childFocus: model.taskWorkspaces.state(for: session.id).keyboardFocus,
            onOpenTask: { activateTask(session.id) },
            onClose: onClose,
            content: AnyView(TaskObservationScope {
                taskContent(for: session, conversationOnly: true, filePanelOwnerID: ownerID)
            })
        )
        .task(id: session.id) { model.prefetchSavedConversation(of: session.id) }
        .task(id: "\(session.hasUnreadUpdate)|\(otherPane == nil)") {
            if otherPane == nil, session.hasUnreadUpdate { await model.store.markRead(id: session.id) }
        }
    }

    private func openInSidePanel(_ id: UUID, ownerID: UUID? = nil) {
        guard let ownerID = ownerID ?? panelOwnerID, ownerID != id,
              ownerID == TaskWorkspaceStore.draftID || sessionRecord(ownerID) != nil, sessionRecord(id) != nil
        else { return NSSound.beep() }
        let workspace = model.taskWorkspaces.state(for: ownerID)
        workspace.setPanels(TaskSurfaceNavigationProjection.showing(TaskSurfaceNavigationProjection.taskTabID(id),
                                                                   in: workspace.panels))
        workspace.keyboardFocus.move(to: .taskTab)
    }

    private func conversationActions(for session: SessionRecord) -> ConversationActions {
        ConversationActions(
            decide: { requestID, decision in
                Task { await model.respond(to: requestID, decision: decision, in: session) }
            },
            chooseOption: { requestID, action in
                Task { await model.respond(to: requestID, action: action, in: session) }
            },
            answer: { requestID, answer in
                Task { await model.respond(to: requestID, answer: answer, in: session) }
            },
            respondToCodexRequest: { requestID, response in
                Task { await model.respondCodex(to: requestID, response: response, in: session) }
            },
            heldRequests: model.heldRequests(in: session.id),
            openCodexSubagent: { threadID in
                Task { await model.openCodexSubagent(threadID: threadID, from: session) }
            },
            loadMoreCodexTurns: {
                Task { await model.loadMoreCodexTurns(for: session) }
            },
            readEarlierHistory: model.hasEarlierClaudeHistory(session) ? {
                Task { await model.readEarlierClaudeHistory(for: session) }
            } : nil,
            loadMoreCodexItems: { turnID in
                Task { await model.loadMoreCodexItems(for: session, turnID: turnID) }
            },
            retryTurn: { turnID in
                Task { await model.retryTurn(turnID, in: session) }
            },
            forkCodexTurn: model.harnessSwitchIsPending(session) ? nil : { turnID in
                Task { await model.branch(session, at: .turn(turnID)) }
            },
            branch: model.canBranch(session) ? { point in
                Task { await model.branch(session, at: point) }
            } : nil,
            implementCodexPlan: { plan in
                Task { await model.implementCodexPlan(plan, in: session) }
            },
            answerQuestion: { answer in
                Task { await model.submitCodex(CodexComposerDraft(inputs: [.text(answer)]), action: .automatic, to: session,
                                               returning: .queue) }
            },
            answerQuestionWhileWorking: { answer in
                Task { await model.submitCodex(CodexComposerDraft(inputs: [.text(answer)]), action: .steer, to: session,
                                               returning: .queue) }
            },
            rewind: ConversationRewindActions(
                beginCodexEdit: { model.beginCodexEdit($0, in: session) },
                beginClaudeEdit: { text in Task { await model.beginClaudeEdit(text, in: session) } },
                cancelEdit: { model.cancelConversationEdit(in: session) },
                loadFilePoints: { try await model.loadClaudeFilePoints(in: session) },
                previewFiles: { try await model.previewClaudeFiles(pointID: $0, in: session) },
                restoreFiles: { try await model.restoreClaudeFiles($0) }
            ),
            showHarnessSettings: { presentProgramOrHarnessSettings(session) },
            signIn: signInRecovery(for: session),
            providerNotices: model.providerNotices(for: session),
            readSubtask: { activity in
                try await model.readClaudeSubtask(activityID: activity.id, from: session)
            },
            stopSubtask: { activity in
                try await model.stopClaudeSubtask(activityID: activity.id, from: session)
            },
            backgroundSubtask: { activity in
                try await model.backgroundClaudeSubtask(activityID: activity.id, from: session)
            },
            connectorViews: model.connectorViewHost(for: session.id),
            planProceed: .offered(by: session.harness),
            proceedPlan: { requestID, mode in Task { await model.proceedWithPlan(requestID, mode: mode, in: session) } },
            takesDenialReasons: ConversationRequestControls.takesDenialReasons(session.harness),
            fileRewind: model.taskFileRewindActions(for: session)
        )
    }

    private func composerConnectors(for session: SessionRecord) -> ComposerConnectorEnvironment {
        let center = model.connectorCenter
        let scope = model.connectorScopeBySessionID[session.id] ?? ConnectorTaskScope(harness: session.harness)
        return ComposerConnectorEnvironment(
            records: center?.agentConnectors ?? [],
            taskState: { record in center?.state(of: record, inTask: session.id, scope: scope) ?? .on },
            standInServerNames: Set(scope.leftOutNativeServers.map(\.name)),
            setOn: center.map { center in { id, on in center.setConnector(id, on: on, inTask: session.id) } },
            reconnect: center.map { center in { id in
                if let record = center.record(id),
                   center.needsAccountApp(for: record) || record.needsSetupBeforeConnecting || (record.authorization == .token && record.status == .signInRequired) {
                    presentSettings(.connectors)
                } else {
                    center.reconnect(id)
                }
            } },
            openSettings: { presentSettings(.connectors) },
            addConnector: center.map { _ in { presentConnectorDirectory() } },
            target: .init(center: center.map(ObjectIdentifier.init), taskID: session.id, scope: scope))
    }

    private func composerActions(for session: SessionRecord) -> ComposerActions {
        let wiring = ComposerSessionOptionsProjection.wiring(for: session.harness)
        var actions = ComposerActions(
            send: { input in Task { await model.sendPersonsMessage(input, to: session) } },
            interrupt: { Task { await model.interrupt(session) } },
            refreshProviderStatus: {
                await model.refreshConversationStatus(for: session)
            },
            prepareModels: { await model.prepareModelPicker(for: session, hasChoices: $0) },
            prepareProviderSettings: {
                switch wiring.settings {
                case .codexModels: await model.loadCodexModels(for: session)
                case .providerCapabilities: await model.loadProviderCapabilities(for: session)
                }
            },
            setProviderOption: { id, value in
                Task { await model.setProviderOption(id, value: value, for: session) }
            },
            selectCodexModel: { selection in
                Task { await model.selectCodexModel(selection, for: session) }
            },
            selectCodexRunLocation: { location in
                Task { await model.selectCodexRunLocation(location, for: session) }
            },
            refreshConnectors: { await model.refreshMCPServers(for: session) },
            showHarnessSettings: { presentHarnessSettings(session, section: $0) },
            prepareCodexCommands: { await model.prepareCodexComposerCommands(for: session) },
            answerApproval: { allowing in model.answerOldestApproval(in: session.id, allowing: allowing) },
            isBoundForm: { model.sessionTools.isBoundForm($0) }
        )
        actions.planLimit = { model.planLimit(for: session, action: $0) }
        actions.switchAccount = {
            guard model.alternativeAccount(for: session) != nil else { return nil }
            return { presentAccountSelection(session) }
        }
        actions.sendOnce = { action, limit in
            model.sendDraft(of: session, action: action, allowing: limit)
        }
        if wiring.submission == .codexDraft {
            actions.submitCodex = { draft, action in
                Task { await model.sendPersonsCodexDraft(draft, action: action, to: session) }
            }
        }
        if wiring.followUpQueue != nil {
            actions.submitFollowUp = { input, action in
                Task { await model.sendPersonsMessage(input, action: action, to: session) }
            }
            actions.sendQueuedNow = { itemID in
                Task { await model.sendQueuedNow(itemID, for: session) }
            }
            actions.stopAndSendQueued = { itemID in
                Task { await model.stopAndSendQueued(itemID, for: session) }
            }
            actions.removeQueued = { itemID in
                Task { await model.removeQueued(itemID, for: session) }
            }
            actions.retryQueued = { itemID in model.retryQueued(itemID, for: session) }
            actions.moveQueued = { itemID, index in model.moveQueued(itemID, in: session, to: index) }
            actions.editQueued = { itemID in model.editQueued(itemID, for: session) }
            actions.resumeQueue = { model.resumeQueue(for: session) }
        }
        if wiring.runsCodexCommands {
            actions.runCodexCommand = { command in
                switch command {
                case .rename: presentTaskRename(session)
                case .sideChat: openSideChat(for: session)
                default: Task { await model.runCodexComposerCommand(command, in: session) }
                }
            }
        }
        return actions
    }

    private var newTaskHome: some View { newTaskHome(takesDraftWorkspace: false) }

    private var newTaskWorkspace: some View {
        NewTaskWorkspace(
            draft: newTaskDraft,
            workspaceState: model.taskWorkspaces.draft,
            focusedSurface: $focusedTaskSurface,
            sidePanelTasks: draftSidePanelTaskServices,
            home: { newTaskHome(takesDraftWorkspace: true) }
        )
        .environment(\.taskKeyboardFocus, homeKeyboardFocus)
    }

    private func newTaskHome(takesDraftWorkspace: Bool) -> some View {
        NewTaskHome(
            recentSessions: Array(model.recentSidebarSessions.prefix(6)),
            projects: projects.visibleGroups(sessions: model.store.sessions).compactMap(\.project),
            draft: newTaskDraft,
            runtimeSelections: model.runtimeSelections,
            connections: model.connections,
            models: NewTaskModelSource(catalogs: model.modelCatalogs) {
                await model.refreshModelsIfStale(harness: $0, runtimeURL: $1, connection: $2, workspaceURL: $3)
            },
            accounts: NewTaskAccountSource(
                preview: { model.newTaskAccountPreview(harness: $0, model: $1) },
                pick: { await model.newTaskAccount(harness: $0, model: $1) },
                refusal: { model.newTaskRefusal(harness: $0, model: $1) }),
            onSelectSession: { activateTask($0.id) },
            onShowHarnesses: presentHarnesses,
            onManageAccounts: { presentAccounts($0) },
            onAddAccount: { presentAccounts($0, add: true) },
            onConnectAccount: { presentAccounts($0.harness, connect: $0) },
            onCreate: { submission in
                var submission = submission
                submission.takesDraftWorkspace = takesDraftWorkspace
                let store = model.store, shown = splits
                let selectedAtStart = store.selectedSessionID, shownAtStart = shown.selection, paneAtStart = shown.activeSplit?.focusedPane
                submission.isStillShown = {
                    store.selectedSessionID == selectedAtStart && shown.selection == shownAtStart
                        && shown.activeSplit?.focusedPane == paneAtStart
                }
                let created = try await model.createTask(submission)
                return created ?? store.sessions.first { $0.id == submission.taskID && model.errorBySessionID[$0.id] != nil }
            },
            onReadCommands: { workspace, runtime, connection in
                try await model.readHomeComposerCommands(workspaceURL: workspace, runtimeURL: runtime, connection: connection)
            },
            onImportConversation: { rememberShellFocus(); isPresentingImport = true },
            onImportFromOtherApps: { rememberShellFocus(); isPresentingOtherAppImport = true },
            projectName: { projects.displayName(for: $0) },
            taskProjectName: { projects.displayName(for: $0) },
            activity: newTaskHomeActivity,
            reply: NewTaskHomeReplyServices(
                content: { session, hooks in AnyView(homeReplyContent(session, hooks: hooks)) },
                isShownElsewhere: { splits.activeSplit?.pane(hosting: $0) != nil },
                focus: { model.taskWorkspaces.state(for: $0).keyboardFocus.move(to: .chat) }),
            readMacConditions: model.usesVisualFixture
                ? { @Sendable in [] } : { @Sendable in await MacConditionReader.notices() }
        )
        .environment(model.pullRequests)
        .environment(\.taskKeyboardFocus, homeKeyboardFocus)
        .environment(\.modelPickerHistory, modelPickerHistory)
        .task(id: model.tokenUsage.isEnabled) {
            await model.checkUsageAccounts()
            while model.tokenUsage.isEnabled, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(TokenUsagePace.span))
                guard !Task.isCancelled else { return }
                await model.checkUsageAccounts(policy: .ifOlderThan(TokenUsagePace.span))
            }
        }
    }

    private var newTaskHomeActivity: NewTaskHomeActivity {
        var activity = model.newTaskHomeActivity()
        activity.notices = {
            NewTaskHomeListsProjection.usageNotices(
                choices: model.connections.menuBarUsageChoices(for: HarnessCatalog.builtIns.map(\.id)))
        }
        activity.usage = model.tokenUsage.isEnabled ? { model.tokenUsageOverview() } : nil
        activity.onOpenUsage = { presentSettings(.usage) }
        activity.windowHeight = windowSize.height > 0 ? windowSize.height : nil
        activity.onOpenSchedule = showSchedule
        activity.onOpenEvent = showEvent
        return activity
    }

    private var settingsUsage: SettingsUsageContext? { model.settingsUsage }

    private func homeReplyContent(_ session: SessionRecord, hooks: NewTaskHomeReplyHooks) -> some View {
        TaskObservationScope {
            taskContent(for: session, conversationOnly: true, filePanelOwnerID: TaskWorkspaceStore.draftID,
                        homeReply: hooks)
        }
        .task(id: session.id) { model.prefetchSavedConversation(of: session.id) }
    }

    private func openSideChat(for parent: SessionRecord) {
        let workspace = model.taskWorkspaces.state(for: parent.id)
        var panels = workspace.panels
        panels.trailingSurfaceID = "sideChat"
        workspace.setPanels(panels)
        workspace.keyboardFocus.move(to: .sideChat)
        Task { await model.branch(parent, placement: .sidePanel) }
    }

    private func sideChatContent(for parent: SessionRecord) -> some View {
        let workspace = model.taskWorkspaces.state(for: parent.id)
        let child = model.store.sessions.first { $0.id == workspace.sideChatSessionID && $0.id != parent.id }
        return SideChatPanel(
            workspaceURL: parent.workspaceURL,
            harness: child?.harness ?? parent.harness,
            childID: child?.id,
            isLoading: model.openingSideChats.contains(parent.id),
            errorMessage: model.sideChatErrors[parent.id],
            parentFocus: workspace.keyboardFocus,
            childFocus: child.map { model.taskWorkspaces.state(for: $0.id).keyboardFocus },
            onCreate: { openSideChat(for: parent) },
            onClose: {
                workspace.setPanels(TaskSurfaceNavigationProjection.closingTrailingTab("sideChat", in: workspace.panels))
                workspace.keyboardFocus.move(to: .visibleContent(in: workspace.panels))
            },
            content: child.map { child in
                AnyView(TaskObservationScope { taskContent(for: child, conversationOnly: true, filePanelOwnerID: parent.id) })
            }
        )
        .task(id: child?.hasUnreadUpdate) {
            if let child, child.hasUnreadUpdate { await model.store.markRead(id: child.id) }
        }
    }

    private var titleBarSplitTitle: SplitViewTitleMenu? {
        guard !showsScreenStandIn, let split = splits.activeSplit else { return nil }
        return SplitViewTitleMenu(
            title: splitName(split),
            isPinned: split.isPinned,
            rename: { presentSplitRename(split) },
            togglePinned: { splits.togglePinned(split.id) },
            dissolve: { splits.dissolve(split.id) },
            archive: splitMembers(split).isEmpty ? nil : { presentSplitArchive(split) }
        )
    }

    private var shownSessionID: UUID? {
        NewDesign.isOn ? splits.focusedSessionID : model.store.selectedSessionID
    }

    private var commandTaskID: UUID? {
        showsScreenStandIn || sidebarSection != .tasks ? nil : shownSessionID
    }

    private var stopShownTask: (() -> Void)? {
        guard let session = sessionRecord(commandTaskID),
              session.status == .running || session.status == .waitingForApproval else { return nil }
        return {
            guard let shown = sessionRecord(commandTaskID) else { return }
            Task { await model.interrupt(shown) }
        }
    }

    private var panelOwnerID: UUID? {
        guard sidebarSection == .tasks else { return nil }
        if let commandTaskID { return commandTaskID }
        return !showsScreenStandIn && splits.selection == .home ? TaskWorkspaceStore.draftID : nil
    }

    private func windowContent(_ lists: SidebarLists) -> some View {
        HStack(spacing: 0) {
                if showsSidebar, schedulesWindow.isShowing {
                    SidebarColumn(state: sidebarWidth, windowWidth: knownWindowWidth) {
                        VStack(spacing: 0) {
                            sidebarTitleBar
                            ScheduledTasksSidebar(model: model, state: schedulesWindow, onBack: closeStandIns,
                                                  actions: scheduleActions)
                        }
                    }
                } else if showsSidebar, isShowingArchivedTasks {
                    SidebarColumn(state: sidebarWidth, windowWidth: knownWindowWidth) {
                    VStack(spacing: 0) {
                    sidebarTitleBar
                    ArchivedTaskList(
                        archived: model.store.archivedSessions,
                        errorMessage: model.archivedTaskError,
                        restoringIDs: model.unarchivingSessionIDs,
                        searchText: $archivedSearchText,
                        projectName: { projects.displayName(for: $0) },
                        onBack: closeArchivedTasks,
                        onUnarchive: { record in Task { await model.unarchive(record) } },
                        shownID: archivedReading?.record.id,
                        onOpen: openArchivedTask
                    )
                    .task { await model.loadArchivedTasks() }
                    }
                    }
                } else if showsSidebar {
                    SidebarColumn(state: sidebarWidth, windowWidth: knownWindowWidth) {
                    VStack(spacing: 0) {
                    sidebarTitleBar
                    if NewDesign.isOn { sidebarTabStrip }
                    if NewDesign.isOn, sidebarSection != .tasks {
                        sidebarTabList
                            .environment(\.openWindowItemInNewTab, WindowItemNewTabAction(open: openInNewTab))
                    } else {
                    let layout = lists.layout ?? SidebarProjection.Layout()
                    TaskSidebar(
                        layout: layout,
                        allGroups: lists.groups,
                        isRestoring: model.isRestoringIndex,
                        selection: showsBot ? .home : SidebarProjection.row(for: splits.selection, in: layout)
                            ?? splits.selection,
                        searchText: $searchText,
                        grouping: $sidebarGrouping,
                        onNewTask: showNewTask,
                        onShowSchedules: showSchedules,
                        section: sidebarSection,
                        isHomeSelected: sidebarSection == .tasks && splits.selection == .home && !showsBot,
                        homeCount: NewDesign.isOn ? DeskProjection.waitingCount(
                            sessions: model.sidebarSessions, details: model.taskAttentionDetails,
                            shellBusy: model.shellBusySessionIDs, archivedParents: model.store.archivedParentTaskIDs,
                            pullRequest: { model.pullRequests.pullRequest(for: $0) }) : 0,
                        onSelectSection: sidebarPlaceSection,
                        onActivate: activateRow,
                        onNewTaskInProject: { workspaceURL in
                            guard let project = projects.project(containingRoot: workspaceURL) else { return }
                            newTaskDraft.choose(project)
                            showNewTask()
                        },
                        onAddProject: addProject,
                        projects: projects,
                        onEditProject: { group in
                            guard let id = group.project?.id else { return }
                            rememberShellFocus()
                            projectToEdit = id
                        },
                        onArchiveProjectChats: { rememberShellFocus(); projectToArchive = $0 },
                        onArchiveMissingFolderTasks: { confirmMissingFolderArchive(in: $0.sessions) },
                        onRemoveProject: { rememberShellFocus(); projectToRemove = $0 },
                        onTogglePinned: { session in Task { await model.togglePinned(session) } },
                        onArchive: { session in Task { await model.archive(session) } },
                        onDelete: { session in rememberShellFocus(); sessionToDelete = session },
                        onRename: presentTaskRename,
                        onRenameFromConversation: renameFromRecentConversation,
                        onChooseAccount: presentAccountSelection,
                        onMarkRead: { session in Task { await model.store.markRead(id: session.id) } },
                        onMarkUnread: { session in Task { await model.store.markUnread(id: session.id) } },
                        onMoveToProject: moveTask,
                        onMakeProject: makeProject,
                        onNest: { task, parent in Task { await model.nest(task, under: parent) } },
                        onNewNestedTask: { session in
                            model.startNestedDraft(under: session)
                            showNewTask()
                        },
                        mergedNestedArchive: SidebarMergedNestedArchive(
                            isHeld: { model.isArchiveHeld($0) },
                            confirm: { ids in
                                let tasks = ids.compactMap { sessionRecord($0) }
                                guard !tasks.isEmpty else { return }
                                rememberShellFocus()
                                mergedTasksToArchive = tasks
                            }),
                        splitActions: SidebarSplitActions(
                            togglePinned: { splits.togglePinned($0.id) },
                            rename: presentSplitRename,
                            dissolve: { splits.dissolve($0.id) },
                            archive: presentSplitArchive,
                            combine: { dropped, target in
                                shellFocusBookmark = nil
                                splits.combine(dropped, with: target, pinned: sessionRecord(target)?.isPinned ?? false)
                            },
                            add: { dropped, split in
                                shellFocusBookmark = nil
                                splits.add(dropped, to: split.id)
                            }
                        ),
                        accountMenu: accountMenu,
                        personalAgents: NewDesign.isOn && botCenter != nil ? botSidebar : personalAgentSidebar,
                        disclosure: sidebarDisclosure,
                        activity: sidebarSection == .tasks ? sidebarActivity : nil,
                        onListAtTopChange: { atTop in
                            isSidebarListAtTop = atTop
                            holdSidebarOrder()
                        },
                        onPointerOverList: { isOver in
                            isPointerOverSidebarList = isOver
                            holdSidebarOrder()
                        },
                        place: sidebarListPlace,
                        hosts: remoteSidebar
                    )
                    .environment(\.yardletFeedbackSurface, splits.selection == .home ? .home : .localTask)
                    .environment(\.shellBusyTaskIDs, model.shellBusySessionIDs)
                    .environment(\.openWindowItemInNewTab, WindowItemNewTabAction(open: openInNewTab))
                    .environment(\.openTaskInSplitView, TaskSplitViewAction(open: openInSplitView))
                    .environment(\.openTaskInSidePanel, TaskSidePanelAction(open: { openInSidePanel($0) }))
                    .environment(\.prefetchTaskConversation, TaskConversationPrefetch(model: model))
                    .environment(\.taskAttentionDetails, model.taskAttentionDetails)
                    .environment(\.scheduledTaskIDs, model.scheduledTasks.scheduledTaskIDs)
                    .environment(model.resourceMonitor)
                    .environment(model.pullRequests)
                    .environment(model.accountAssignments)
                    .environment(\.sidebarHoverCard, sidebarHoverCard)
                    .environment(\.sidebarChatDrag, sidebarChatDrag)
                    .onChange(of: splits.selection, initial: true) { holdSidebarOrder() }
                    }
                    }
                    }
                }

                VStack(spacing: 0) {
                    if showsWindowTabBar { windowTabBar }
                    Group {
                        if let tab = unlinkedSidebarTab {
                            ConnectServiceOnboarding(tab: tab, titleBar: AnyView(titleBar(for: nil, title: tab.title)),
                                                     onConnect: presentConnector)
                        } else if sidebarSection == .notes {
                            NotesWorkspace(book: noteBook, titleBar: { AnyView(titleBar(for: nil, accessory: $0)) },
                                           harness: noteHarness.flatMap(HarnessCatalog.descriptor(for:)),
                                           modelTitle: noteModelTitle, reviser: reviseNote, onHandoff: handOffNote)
                        } else if sidebarSection == .mail {
                            MailWorkspace(center: model.mailbox, window: mailWindow, actions: mailActions,
                                          panel: model.mailbox.isEnabled ? model.taskWorkspaces.mail : nil,
                                          showsList: !NewDesign.isOn,
                                          onNewMessage: writeNewMail,
                                          onRefresh: { Task { await model.mailbox.refresh() } },
                                          googleAccountsMissingFromMail: model.connectorCenter?.googleAccountsMissingFromMailbox
                                              .compactMap(\.address) ?? [],
                                          onAddGoogleAccountsToMail: presentGoogleConnector)
                                .environment(\.openWindowItemInNewTab, WindowItemNewTabAction(open: openInNewTab))
                                .environment(\.taskAreaHeader, TaskAreaHeader(height: showsWindowTabBar ? ParityTheme.areaHeaderHeight
                                                                                    : ParityTheme.titleBarHeight,
                                                                              isTitleBar: !showsWindowTabBar,
                                                                              content: AnyView(titleBar(for: nil, title: L10n.string("Mail")))))
                        } else if sidebarSection == .calendar {
                            CalendarWorkspace(center: model.calendar, window: calendarWindow, schedules: model.scheduledTasks.schedules,
                                              titleBar: { AnyView(titleBar(for: nil, accessory: $0)) }, onOpenSchedule: showSchedule,
                                              showsList: !NewDesign.isOn,
                                              onSelectEvent: showEvent,
                                              onOpenConnectors: { presentSettings(.connectors) },
                                              onAskAgent: { event, account in
                                                  newTaskDraft.takeReference(CalendarText.handoff(event, account: account,
                                                                                                  calendar: calendarWindow.calendar))
                                                  showNewTask()
                                              })
                        } else if model.isRestoringIndex {
                            VStack(spacing: 0) {
                                titleBar(for: nil)
                                VStack(spacing: 10) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text(L10n.string("Restoring tasks…"))
                                        .font(.callout)
                                        .foregroundStyle(.secondaryText)
                                }
                                .accessibilityElement(children: .combine)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        } else if isShowingArchivedTasks, let archivedReading {
                            VStack(spacing: 0) {
                                titleBar(for: nil, title: archivedReading.session.title)
                                ArchivedTaskConversation(
                                    reading: archivedReading,
                                    isUnarchiving: model.unarchivingSessionIDs.contains(archivedReading.record.id),
                                    onUnarchive: { unarchiveShownTask(archivedReading.record) },
                                    onReadEarlier: { Task { await model.readEarlierArchivedHistory(archivedReading) } })
                                .environment(\.taskMessageSenders, model.taskMessageSenders(for: archivedReading.session))
                            }
                            .onChange(of: model.store.archivedSessions) { _, archived in
                                guard archived?.contains(where: { $0.id == archivedReading.record.id }) == false else { return }
                                self.archivedReading = nil
                            }
                        } else if NewDesign.isOn, sidebarSection == .tasks, let botCenter, botCenter.showsScreen(in: ownSplits?.id),
                                  let screen = botCenter.screen {
                            BotScreenHost(center: botCenter, screen: screen) { AnyView(titleBar(for: nil, accessory: $0)) }
                        } else if schedulesWindow.isShowing {
                            VStack(spacing: 0) {
                                titleBar(for: nil)
                                ScheduledTasksMain(model: model, state: schedulesWindow, actions: scheduleActions,
                                                   projectName: { projects.displayName(for: $0) })
                            }
                        } else {
                            VStack(spacing: 0) {
                                windowItemContent
                                    .environment(\.openWindowItemInNewTab, WindowItemNewTabAction(open: openInNewTab))
                                    .onGeometryChange(for: CGSize.self) { $0.size } action: { contentSize = $0 }
                                    .environment(\.taskWindowHeight, windowSize.height > 0 ? windowSize.height : nil)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ParityTheme.canvas)
                .focusSection()
                #if DEBUG
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if model.usesVisualFixture && CommandLine.arguments.contains("--ui-fixture=workspace") {
                        HStack {
                            Text("Workspace fixture · No provider")
                            Spacer()
                            Button("Grow latest") { model.updateWorkspaceReadingFixture(addTurn: false) }
                            Button("Add turn") { model.updateWorkspaceReadingFixture(addTurn: true) }
                        }.font(.caption).buttonStyle(.borderless).padding(8)
                    }
                }
                #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusSection()
        .coordinateSpace(.named(SidebarHoverCardMetrics.space))
        .overlay(alignment: .topLeading) {
            if showsSidebar, !schedulesWindow.isShowing, !isShowingArchivedTasks {
                SidebarHoverCardLayer(state: sidebarHoverCard)
            }
        }
        .overlay { WindowDragPreviewLayer(drag: windowDrag) }
        .overlay { if NewDesign.isOn, isPresentingCommandPalette { commandPaletteLayer } }
        .environment(\.sidebarTopActions, NewDesign.isOn ? sidebarTopActions : nil)
        .environment(\.windowDrag, windowDrag)
        .onAppear {
            windowDrag.perform = { subject, target in performWindowDrop(subject, on: target) }
            if NewDesign.isOn { focusComposer() }
        }
        .background(WindowChromeAlignmentAnchor(rowHeight: windowTopRowHeight))
        .background { SessionRailStorage(state: sessionRail, tabsKnown: !model.isRestoringIndex, openTaskIDs: openTabTaskIDs) }
        .background { TaskObservationScope { personalAgentHooks } }
        .environment(\.personalAgentTabMark, PersonalAgentTabMark { [personalAgents] identity in
            AnyView(PersonalAgentTabAvatar(center: personalAgents, identity: identity))
        })
        .environment(\.personalAgentWatch, model.personalAgentWatch)
        .environment(\.mailbox, model.mailbox)
        .environment(\.openMailLink, OpenMailLinkAction { model.openMailLink($0, elsewhere: { OutsideBrowser.open($0) }) })
        .environment(\.calendarCenter, model.calendar)
        .keepsSidebarTabs(section: sidebarSection, mail: mailWindow, calendar: calendarWindow, mailbox: model.mailbox,
                          hide: { section in if sidebarSection == section, section != .tasks { selectSection(.tasks) } })
        .syncsWindowPlaces(own: $ownSplits, windows: model.splitWindows, mail: mailWindow, mailbox: model.mailbox,
                           notes: noteBook, bots: botCenter, leaving: { model.setShowsTasks(false, inWindow: $0.id) })
        .environment(\.botTabFace, botCenter.map { center in BotTabFace { center.bot($0)?.face } })
        .environment(\.botWindowID, ownSplits?.id)
        .onChange(of: sidebarSection, initial: true) { _, section in
            model.mailbox.setVisible(section == .mail, window: windowID)
            if section != .mail { mailWindow.attachments.leave() }
        }
        .onDisappear {
            model.mailbox.setVisible(false, window: windowID)
            mailWindow.leave(model.mailbox)
        }
        .onChange(of: model.mailReveal, initial: true) { _, thread in
            guard let thread else { return }
            model.mailReveal = nil
            mailWindow.show(.allInboxes, in: model.mailbox)
            if NewDesign.isOn { return openSection(.mail, opening: .mail(thread)) }
            mailWindow.select(thread, in: model.mailbox)
            showMail()
        }
        .onChange(of: model.calendar.isEnabled) { _, enabled in
            guard !enabled else { return }
            calendarWindow.reset()
            if sidebarSection == .calendar { selectSection(.tasks) }
        }
        .onChange(of: model.mailbox.accounts) { _, accounts in
            mailWindow.forgetAccounts(keeping: Set(accounts.map(\.id)))
        }
        .onChange(of: model.mailbox.isEnabled) { _, enabled in
            guard !enabled else { return }
            mailWindow.reset()
            if sidebarSection == .mail { selectSection(.tasks) }
        }
        .onChange(of: model.pullRequestTargets(), initial: true) { _, targets in
            model.pullRequests.show(targets)
        }
    }

    private func joinBots() {
        botCenter?.showHarnesses = { presentHarnesses() }
        botCenter?.useAgents(personalAgents, in: ownSplits?.id)
    }

    private var personalAgentHooks: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: botCenter != nil, initial: true) { _, has in
                agentsWindow.joinsBots = NewDesign.isOn && has
                joinBots()
            }
            .onChange(of: appearsActive) { _, active in if active { joinBots() } }
            .onChange(of: ownSplits?.id) { _, _ in joinBots() }
            .task(id: agentsWindow.loadKey) { await agentsWindow.load() }
            .task(id: splits.shownPersonalAgent) {
                guard let identity = splits.shownPersonalAgent else { return }
                await agentsWindow.show(identity)
            }
            .onAppear {
                agentsWindow.follow(model.personalAgentWatch)
            }
            .onDisappear {
                botCenter?.dropAgents(personalAgents)
                Task { await personalAgents.disconnect() }
            }
            .onChange(of: model.personalAgentReveal, initial: true) { _, reveal in
                guard let reveal else { return }
                model.personalAgentReveal = nil
                revealPersonalAgent(reveal.agent, accountChoiceID: reveal.accountChoiceID)
            }
    }

    private var sidebarTitleBar: some View {
        TitleBarSidebarPart(
            isSidebarVisible: true,
            width: sidebarWidth.shown(inWindowWidth: knownWindowWidth),
            onToggleSidebar: toggleSidebar,
            onNewTask: showNewTask,
            activityToggle: sidebarActivityToggle,
            height: windowTopRowHeight
        )
    }

    private var showsHomeWorkspace: Bool {
        if case let .remote(hostID) = newTaskHost, model.remoteHosts?.liveModel(hostID) != nil { return false }
        return panelOwnerID == TaskWorkspaceStore.draftID && !(isShowingArchivedTasks && archivedReading != nil)
    }

    private func reportTaskSurface() {
        if let own = ownSplits {
            model.splitWindows.reportsHome(in: own.id) { model.taskWindowIDs.contains(own.id) && showsHomeWorkspace }
            model.setShowsTasks(sidebarSection == .tasks, inWindow: own.id)
        } else if !NewDesign.isOn {
            model.splitWindows.showsHome = { _ in model.taskWindowIDs.contains(windowID) && showsHomeWorkspace }
            model.setShowsTasks(sidebarSection == .tasks, inWindow: windowID)
        }
        if sidebarSection == .tasks, let current = shownSessionID {
            Task { await model.store.markRead(id: current) }
        }
    }

    private func titleBar(for item: WindowItem?, focusedSurface: FocusState<TaskSurface?>.Binding? = nil,
                          title: String? = nil, accessory: AnyView? = nil) -> IntegratedTitleBar {
        let session = item.flatMap { item -> SessionRecord? in
            guard case let .session(id) = item else { return nil }
            return sessionRecord(id)
        }
        return IntegratedTitleBar(
            session: session,
            isSidebarVisible: showsSidebar,
            isAttached: session.map { model.isAttached($0.id) } ?? false,
            showsSessionRail: false,
            onToggleSessionRail: { sessionRail.toggle(for: session?.id ?? shownSessionID) },
            sessionRail: sessionRail,
            panelState: taskPanelState,
            focusedSurface: focusedSurface ?? $focusedTaskSurface,
            onToggleSidebar: toggleSidebar,
            onNewTask: showNewTask,
            onResume: { session in Task { await model.resume(session) } },
            onRename: presentTaskRename,
            onRenameFromConversation: renameFromRecentConversation,
            onTogglePinned: { session in Task { await model.togglePinned(session) } },
            onArchive: { session in Task { await model.archive(session) } },
            onBackToConversation: returnToConversation,
            projectName: { projects.displayName(for: $0) },
            projectMoveOptions: projectMoveOptions(for:),
            onMoveToProject: moveTask,
            onMakeProject: makeProject,
            accountName: { session in session.connection.map { model.connections.displayName(of: $0) } },
            onChooseAccount: presentAccountSelection,
            canOpenOriginalConversation: { model.canOpenOriginalConversation(in: $0) },
            onOpenOriginalConversation: { session in Task { await model.openOriginalClaudeConversation(from: session) } },
            pullRequest: session.flatMap { model.pullRequests.pullRequest(for: $0.id) },
            otherPullRequests: session.map { model.pullRequests.otherPullRequests(for: $0.id) } ?? [],
            servers: { model.resourceMonitor.servers(of: $0.id) },
            onOpenServer: openServer,
            conversationFind: session.map {
                model.taskWorkspaces.state(for: $0.id, initialSurface: model.initialTaskSurface).conversationFind
            },
            draftPanels: item == .home ? taskPanelState : nil,
            isBelowTabBar: showsWindowTabBar,
            title: title,
            accessory: accessory ?? homeTitleAccessory(item),
            history: titleBarHistory
        )
    }

    private func homeTitleAccessory(_ item: WindowItem?) -> AnyView? {
        guard NewDesign.isOn, item == .home else { return nil }
        return AnyView(DesignHomeTitleDate(state: homeTitle))
    }

    private func openInOwnTab(_ id: UUID, before: WindowItem?) {
        guard sessionRecord(id) != nil else { return }
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        splits.openInOwnTab(id, before: before)
        focusCurrentContent()
    }

    private func performWindowDrop(_ subject: WindowDragSubject, on target: WindowDropTarget) {
        let geometry = windowDrag.geometry
        switch target {
        case let .windowTabs(index):
            let before = geometry.windowTabs?.id(before: index) as? WindowItem
            if case let .windowTab(item) = subject {
                splits.moveTab(item, before: before)
                return selectTab(item)
            }
            guard let task = subject.task else { return }
            closeDraggedPanelTab(subject)
            openInOwnTab(task, before: before)
        case let .pane(paneID, direction):
            guard let task = subject.task else { return }
            closeDraggedPanelTab(subject)
            placeDroppedTask(task, beside: paneID, direction: direction)
        case let .swapPane(paneID):
            guard case let .pane(task) = subject else { return }
            shellFocusBookmark = nil
            splits.swap(task, withPane: paneID)
        case let .panelTabs(owner, index):
            guard case let .panelTab(_, tab) = subject else { return }
            let before = geometry.panelStrips[owner]?.id(before: index) as? String
            let workspace = panelWorkspace(owner)
            let moved = TaskSurfaceNavigationProjection.movingTab(tab, before: before, in: workspace.panels)
            workspace.setPanels(TaskSurfaceNavigationProjection.showing(tab, in: moved))
        }
    }

    private func closeDraggedPanelTab(_ subject: WindowDragSubject) {
        guard case let .panelTab(owner, tab) = subject else { return }
        let workspace = panelWorkspace(owner)
        workspace.setPanels(TaskSurfaceNavigationProjection.closingTrailingTab(tab, in: workspace.panels))
    }

    private func titleBarHeader(for item: WindowItem, focusedSurface: FocusState<TaskSurface?>.Binding? = nil) -> TaskAreaHeader {
        TaskAreaHeader(height: showsWindowTabBar ? ParityTheme.areaHeaderHeight : ParityTheme.titleBarHeight,
                       isTitleBar: !showsWindowTabBar,
                       content: AnyView(titleBar(for: item, focusedSurface: focusedSurface)))
    }

    private func toggleSessionRail() {
        sessionRail.toggle(for: shownSessionID)
    }

    private var simulatorPanelServices: SimulatorPanelServices {
        SimulatorPanelServices(center: model.simulators, screens: .shared,
                               taskTitle: { [model] id in model.store.sessions.first { $0.id == id }?.title },
                               approvals: model.simulatorTools.approvals,
                               installs: model.simulatorInstalls, openURL: { NSWorkspace.shared.open($0) },
                               handoffs: model.simulatorTools.handoffs)
    }

    private func sessionRailServices(for session: SessionRecord) -> SessionRailServices {
        SessionRailServices(
            window: sessionRail,
            preferences: model.sessionRailPreferences,
            projectName: projects.displayName(for: session),
            instructionSources: { model.instructionSources(for: session) },
            account: { [connections = model.connections] in
                connections.railAccount(for: session.harness, connection: session.connection)
            },
            accountMenu: TaskAccountSwitch.supports(session.harness) ? .local(
                session: session, store: model.connections, runtimes: model.runtimeSelections,
                choose: { connection in Task { await model.chooseAccount(connection, for: session) } },
                manage: { presentAccounts(session.harness) }
            ) : nil,
            pullRequest: model.pullRequests.pullRequest(for: session.id),
            otherPullRequests: model.pullRequests.otherPullRequests(for: session.id),
            details: model.pullRequestDetails,
            generatedFiles: { model.generatedFilesBySessionID[session.id] ?? [] },
            agents: railAgentServices(for: session))
    }

    private func agentRunActions(for session: SessionRecord, opensInPanel: Bool) -> AgentRunActions {
        var actions = AgentRunActions(
            run: { model.sessionTools.run(agentID: $0, prompt: $1, hostTaskID: session.id) },
            stop: { run in Task { await model.stopAgentRun(run) } })
        if opensInPanel {
            let workspaces = model.taskWorkspaces
            actions.open = { run in
                workspaces.state(for: session.id).showPanelDetail(.agentRun(run.id, title: run.name))
            }
        }
        return actions
    }

    private func railAgentServices(for session: SessionRecord) -> SessionRailAgentServices {
        var services = SessionRailAgentServices()
        services.agentRuns = { model.railAgentRuns(hostedBy: session.id) }
        services.childTasks = { model.railChildTasks(of: session.id) }
        services.childRequests = { id in childRequestActions(id) }
        services.browserPreviewTab = { Self.browserPreviewTab(for: session.id) }
        services.openTask = { id in openTaskFromRail(id) }
        services.agentRun = { model.sessionTools.run($0) }
        services.keptAgentRun = { model.keptAgentRun($0, hostTaskID: session.id) }
        services.stopAgentRun = { run in Task { await model.stopAgentRun(run) } }
        services.stopChildTask = { id in Task { await model.stopChildTask(id) } }
        services.readCodexThread = { threadID in try await model.readCodexChildThread(threadID, of: session) }
        services.readTaskOutput = { activity in await model.readClaudeTaskOutput(activity, of: session) }
        if session.harness == .claudeCode { services.sessionJobs = { model.sessionJobs(of: session.id) } }
        services.continuingSchedules = { model.scheduledTasks.schedules(continuing: session.id) }
        services.openSchedule = { id in showSchedule(id) }
        if session.harness == .codex {
            services.readBackgroundTerminals = { await model.codexBackgroundTerminals(of: session) }
            services.stopTerminal = { terminal in try await model.stopCodexBackgroundTerminal(terminal.processID, of: session) }
            services.stopAllTerminals = { try await model.stopAllCodexBackgroundTerminals(of: session) }
        }
        if session.harness == .antigravityCLI {
            services.readAntigravitySubagents = { await model.antigravitySubagents(of: session) }
            services.readAntigravitySubagent = { id in try await model.readAntigravitySubagent(id, of: session) }
        }
        return services
    }

    private static func browserPreviewTab(for session: UUID) -> SessionRailBrowserTab? {
        guard MacBrowserHost.isAvailable, let id = BrowserAgentUse.shared.tabs[session],
              let tab = MacBrowserHost.shared.client.tabs(forSession: session).first(where: { $0.id == id })
        else { return nil }
        return SessionRailBrowserTab(tab: id, title: tab.title, key: tab.key)
    }

    private func childRequestActions(_ id: UUID) -> ConversationActions {
        guard let child = sessionRecord(id) else { return ConversationActions() }
        let own = conversationActions(for: child)
        var actions = own.answeringRequestsOnly
        let isWorking = child.status == .running || child.status == .waitingForApproval
            || model.codexPresentationBySessionID[id]?.activeTurnID != nil
        if isWorking {
            actions.answerQuestionWhileWorking = own.answerQuestionWhileWorking
        } else if model.composerDrafts.tasks.draft(for: id).editState == nil, model.followUps.queue(for: id).isEmpty {
            actions.answerQuestion = own.answerQuestion
        }
        return actions
    }

    private func openTaskFromRail(_ id: UUID) {
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
            openInNewTab(.session(id))
        } else {
            show(.session(id))
        }
    }

    private func draftManagedContent(_ lists: SidebarLists) -> some View {
        windowContent(lists)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let failure = model.composerDrafts.storageFailure {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.warningTint)
                    Text(L10n.string(failure == .restore
                        ? "Drafts could not be restored. Copy your current input before closing."
                        : "Drafts could not be saved. Copy your input before closing."))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(L10n.string("Retry")) { model.composerDrafts.retry() }
                        .buttonStyle(.borderless)
                        .fixedSize()
                }
                .font(.system(size: 12 * interfaceScale))
                .foregroundStyle(.primary)
                .padding(12)
                .background(.bar)
            }
        }
    }

    private func shellPresentedContent(_ lists: SidebarLists) -> some View {
        draftManagedContent(lists)
        .environment(\.taskKeyboardFocus, shownSessionID.map { panelWorkspace($0).keyboardFocus }
            ?? homeKeyboardFocus)
        .frame(minWidth: 760, minHeight: 560)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
        .onChange(of: NewDesign.isOn && NarrowWindowLayout.crowdsConversation(narrowWindowRoom)) { _, crowds in
            keepsSidebarInNarrowWindow = NarrowWindowLayout.keepsSidebar(keepsSidebarInNarrowWindow, after: .roomChanged,
                                                                         crowds: crowds)
        }
        .background(ParityTheme.canvas)
        .background(WindowInitialFocusReset().allowsHitTesting(false))
        .background(MouseNavigationMonitor(goBack: hasPresentedModal ? nil : goBack,
                                           goForward: hasPresentedModal ? nil : goForward))
        .tint(Color.primary)
        .onChange(of: model.pendingCodexReview != nil) { _, presented in
            if presented { rememberShellFocus() }
        }
        .sheet(item: $model.pendingCodexReview, onDismiss: finishShellModal) { request in
            CodexReviewTargetSheet(request: request, onCancel: { model.pendingCodexReview = nil }, onReview: { target in
                model.pendingCodexReview = nil
                Task { await model.startCodexReview(target, in: request.session, submittedDraft: request.draft) }
            })
        }
        .sheet(item: $accountSwitchSession, onDismiss: finishShellModal) { session in
            TaskAccountSelectionView(session: session, store: model.connections, runtimeSelections: model.runtimeSelections) { connection in
                accountSwitchSession = nil
                Task { await model.chooseAccount(connection, for: session) }
            }
        }
        .sheet(item: $connectionPresentation, onDismiss: finishShellModal) { presentation in
            HarnessCenterView(
                runtimeSelections: model.runtimeSelections,
                connections: model.connections,
                initialTab: presentation.tab,
                initialHarness: presentation.harness,
                addsAccount: presentation.addsAccount,
                initialChoice: presentation.choice,
                fixtureSnapshots: accountFixtureSnapshots,
                fixtureLoginHarness: accountFixtureLogin?.0,
                fixtureLoginCommand: accountFixtureLogin?.1,
                localSessionUsage: selectedLocalSessionUsage,
                harnessUsage: harnessUsage,
                codexEnvironmentManager: model.codexEnvironmentManager
            )
        }
        .sheet(isPresented: $isPresentingSettings, onDismiss: {
            settingsRoute = nil
            finishShellModal()
        }) {
            localSettings(size: SettingsCenterView.fittingSize(in: windowSize),
                          initialSection: settingsRoute?.destination.section.rawValue ?? model.initialSettingsSection,
                          destination: settingsRoute?.destination, harness: settingsRoute?.harness,
                          startsAddingAccount: settingsRoute?.startsAddingAccount ?? false)
            .onAppear { MacShortcutPreferences.shared.readSystemAssignments(pinned: pinnedRows(lists).map(\.title), menu: NSApp.mainMenu) }
        }
        .sheet(item: $connectorAddStart, onDismiss: finishShellModal) { start in
            if let center = model.connectorCenter {
                ConnectorAddSheet(center: center, start: start) { connectorAddStart = nil }
            }
        }
        .background(remoteHostFollowers)
        .sheet(item: $remoteSettingsHost, onDismiss: {
            for host in model.remoteHosts?.openModels ?? [] where host.showsSettings { host.closeSettings() }
            finishShellModal()
        }) { request in
            if let host = model.remoteHosts?.liveModel(request.hostID) {
                SettingsCenterView(size: SettingsCenterView.fittingSize(in: windowSize),
                                   initialSection: host.requestedSettingsSection, remoteHost: host)
            }
        }
        .sheet(isPresented: NewDesign.isOn ? .constant(false) : $isPresentingCommandPalette, onDismiss: finishCommandPalette) {
            CommandPaletteView(items: commandPaletteItems, tasks: commandPaletteTasks, notes: commandPaletteNotes,
                               settings: commandPaletteSettings, onSelect: { pendingCommand = $0 })
                .onAppear { if NewDesign.isOn, tabSwitches.isShown(.notes) { noteBook.refresh() } }
        }
        .sheet(isPresented: $isPresentingImport, onDismiss: finishShellModal) {
            ImportConversationSheet(model: model,
                projects: projects.visibleGroups(sessions: model.store.sessions).compactMap(\.project),
                initialWorkspace: newTaskDraft.workspaceURL,
                initialHarness: model.initialCodexHistoryQuery == nil ? nil : .codex,
                initialSearchTerm: model.initialCodexHistoryQuery,
                onDismiss: { isPresentingImport = false })
        }
        .sheet(isPresented: $isPresentingOtherAppImport, onDismiss: finishShellModal) {
            OtherAppImportSheet(model: model, onDismiss: { isPresentingOtherAppImport = false })
        }
        .focusedSceneValue(\.yardletPresentSettings, settingsCommand)
        .environment(\.openSettings, { presentSettings($0) })
        .focusedSceneValue(\.yardletPresentCommandPalette, modalCommand($isPresentingCommandPalette))
        .focusedSceneValue(\.yardletPresentImport, modalCommand($isPresentingImport))
        .focusedSceneValue(\.yardletPresentOtherAppImport, modalCommand($isPresentingOtherAppImport))
        .focusedSceneValue(\.yardletRefreshFromOtherApps, refreshFromOtherApps)
        .onAppear { MacShortcutPreferences.shared.readSystemAssignments(pinned: pinnedRows(lists).map(\.title), menu: NSApp.mainMenu) }
        .focusedSceneValue(\.yardletSplitCommands, splitCommands(lists))
        .focusedSceneValue(\.yardletTaskCommands, taskCommands(lists))
        .background(TerminalToggleKey(isEnabled: !hasPresentedModal && panelOwnerID != nil) {
            toggleTaskPanel(TaskSurface.terminal.rawValue)
        })
        .focusedSceneValue(\.yardletConversationFind, conversationFind)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            MacShortcutPreferences.shared.readSystemAssignments(pinned: pinnedRows(lists).map(\.title), menu: NSApp.mainMenu)
            personalAgents.windowCameForward()
            Task { await model.refreshVisibleProviderTitles() }
        }
        .onChange(of: shownSessionID) { previous, current in
            sessionRail.dismissRaised()
            if let previous { model.taskWorkspaces.state(for: previous).keyboardFocus.cancel() }
            else { homeKeyboardFocus.cancel() }
            shellFocusBookmark = nil
            if !model.isRestoringIndex { model.taskWorkspaces.rememberSelection(model.store.selectedSessionID) }
            focusedTaskSurface = nil
            if let current {
                keepActivityPlace(of: current)
                if sidebarSection == .tasks { Task { await model.store.markRead(id: current) } }
            }
        }
        .onAppear(perform: reportTaskSurface)
        .onChange(of: sidebarSection) { _, _ in reportTaskSurface() }
        .onChange(of: model.isRestoringIndex) { _, restoring in
            guard NewDesign.isOn, !restoring else { return }
            DispatchQueue.main.async { focusComposer() }
        }
        .onChange(of: searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { _, isEmpty in
            if isEmpty { searchMemo.clear() }
        }
        .onDisappear {
            model.setShowsTasks(false, inWindow: windowID)
            if NewDesign.isOn { return }
            model.splitWindows.showsHome = { _ in false }
        }
        .onChange(of: ownSplits?.id) { old, _ in
            if let old { model.setShowsTasks(false, inWindow: old) }
            reportTaskSurface()
        }
        .onChange(of: model.archivedTasksRevealRequest) { _, _ in showArchivedTasks() }
        .onChange(of: model.isSettingsRequested, initial: true) { _, requested in
            guard requested, model.isSettingsRequested else { return }
            model.isSettingsRequested = false
            if NewDesign.isOn { openSettingsWindow(nil) } else { presentSettings() }
        }
        .onChange(of: model.taskSurfaceRevealRequest) { _, _ in
            enterTasks()
            shellFocusBookmark = nil
            closeStandIns()
            focusCurrentContent()
        }
        .onAppear { TaskResourceUsageWindow.reopenMainWindow = { openWindow(id: "main") } }
    }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.mainWindow)
#endif
        shellPresentedContent(sidebarLists)
        .environment(\.renamingTaskIDs, model.renamingFromConversationIDs)
        .sheet(item: Binding(
            get: { projectToEdit.map(ProjectEditID.init) },
            set: { if $0 == nil { projectToEdit = nil } }
        ), onDismiss: finishShellModal) { presentation in
            ProjectEditSheet(projects: projects, projectID: presentation.id, instructions: model.yardletInstructions)
        }
        .sheet(item: $newProjectRequest, onDismiss: finishShellModal) { request in
            NewProjectSheet(request: request) { name, roots in
                createProject(from: request.session, name: name, additionalRoots: roots)
            }
        }
        .sheet(item: $harnessSettingsSession, onDismiss: restoreTaskModalFocus) { session in
            let actions = HarnessSettingsActions(model: model, session: session,
                                                 dismiss: { harnessSettingsSession = nil })
            let source = HarnessSettingsSource(harness: session.harness)
            HarnessSettingsSheet(
                session: session,
                content: model.harnessSettings(for: session),
                onRefresh: { Task { await actions.refresh(source) } },
                onCommand: { actions.perform($0) },
                onDismiss: { harnessSettingsSession = nil },
                initialSection: harnessSettingsSection?.rawValue ?? model.initialCodexCapabilitySection
            )
            .task {
                await actions.open(source, sourceIsLoaded: model.hasLoadedHarnessSettings(for: session))
            }
        }
        .onChange(of: hasManagementAlert) { _, isPresented in
            if !isPresented { finishShellModal() }
        }
        .modifier(TaskRenameAlert(session: $sessionToRename, title: $renameTitle, presentationID: taskRenamePresentationID) { session, title in
            Task { await model.rename(session, to: title) }
        })
        .modifier(ExternalAgentApprovalAlert(bridge: model.usesVisualFixture ? nil : MacAgentToolService.ifPrepared?.externalAgents))
        .modifier(TaskDeletePresentation(session: NewDesign.isOn ? $sessionToDelete : .constant(nil)) { session, copy in
            Task { await model.delete(session, providerCopy: copy) }
        })
        .alert(L10n.string("Delete task?"), isPresented: Binding(
            get: { !NewDesign.isOn && sessionToDelete != nil },
            set: { if !$0 { sessionToDelete = nil } }
        )) {
            Button(L10n.string("Cancel"), role: .cancel) { sessionToDelete = nil }
            Button(L10n.string("Delete task"), role: .destructive) {
                guard let session = sessionToDelete else { return }
                sessionToDelete = nil
                Task { await model.delete(session) }
            }
        } message: {
            if let session = sessionToDelete {
                Text(L10n.format(
                    session.harness == .codex && model.isAttached(session.id)
                        ? "Delete attached Codex task confirmation" : "Delete task confirmation",
                    session.title
                ))
            }
        }
        .alert(L10n.string("Archive project chats?"), isPresented: Binding(
            get: { projectToArchive != nil },
            set: { if !$0 { projectToArchive = nil } }
        )) {
            Button(L10n.string("Cancel"), role: .cancel) { projectToArchive = nil }
            Button(L10n.string("Archive chats"), role: .destructive) {
                guard let group = projectToArchive else { return }
                projectToArchive = nil
                Task { await model.archiveChats(of: group) }
            }
        } message: {
            if let group = projectToArchive {
                Text(L10n.format("Archive project chats confirmation",
                                 group.displayName, group.sessions.count))
                if model.containsAttachedCodexTask(group.sessions) {
                    Text(L10n.string("Archive attached Codex tasks confirmation"))
                }
                if model.hasQueuedChildTask(group.sessions) {
                    Text(L10n.string("Subtasks that still wait to start will be stopped."))
                }
            }
        }
        .alert(L10n.string("Archive tasks with missing folders?"), isPresented: Binding(
            get: { missingFolderArchive != nil }, set: { if !$0 { missingFolderArchive = nil } }
        ), presenting: missingFolderArchive) { plan in
            if plan.tasks.isEmpty {
                Button(L10n.string("OK"), role: .cancel) {}
            } else {
                Button(L10n.string("Cancel"), role: .cancel) {}
                Button(L10n.string("Archive tasks"), role: .destructive) {
                    Task { await model.archiveMissingFolderTasks(plan) }
                }
            }
        } message: { plan in
            Text(L10n.format("Missing folder archive confirmation", Int64(plan.tasks.count), Int64(plan.skipped)))
            if model.containsAttachedCodexTask(plan.tasks) {
                Text(L10n.string("Archive attached Codex tasks confirmation"))
            }
            if model.hasQueuedChildTask(plan.tasks) {
                Text(L10n.string("Subtasks that still wait to start will be stopped."))
            }
        }
        .alert(L10n.string("Archive tasks with merged pull requests?"), isPresented: Binding(
            get: { mergedTasksToArchive != nil },
            set: { if !$0 { mergedTasksToArchive = nil } }
        )) {
            Button(L10n.string("Cancel"), role: .cancel) { mergedTasksToArchive = nil }
            Button(L10n.string("Archive tasks"), role: .destructive) {
                guard let tasks = mergedTasksToArchive else { return }
                mergedTasksToArchive = nil
                Task { await model.archiveUnlessHeld(tasks) }
            }
        } message: {
            if let tasks = mergedTasksToArchive {
                Text(SidebarMergedNestedTasks.confirmationList(tasks.map(\.title)))
                if model.containsAttachedCodexTask(tasks) {
                    Text(L10n.string("Archive attached Codex tasks confirmation"))
                }
                if model.hasQueuedChildTask(tasks) {
                    Text(L10n.string("Subtasks that still wait to start will be stopped."))
                }
            }
        }
        .alert(L10n.string("Remove project?"), isPresented: Binding(
            get: { projectToRemove != nil },
            set: { if !$0 { projectToRemove = nil } }
        )) {
            Button(L10n.string("Cancel"), role: .cancel) { projectToRemove = nil }
            Button(L10n.string("Remove project"), role: .destructive) {
                guard let group = projectToRemove else { return }
                projectToRemove = nil
                if let id = group.project?.id { model.removeProject(id) }
            }
        } message: {
            if let group = projectToRemove {
                Text(L10n.format("Remove project confirmation", group.displayName))
            }
        }
        .alert(L10n.string("Rename split view"), isPresented: Binding(
            get: { splitToRename != nil },
            set: { if !$0 { splitToRename = nil } }
        )) {
            TextField(designPrompt: L10n.string("Split view name"), text: $splitRenameTitle)
            Button(L10n.string("Cancel"), role: .cancel) { splitToRename = nil }
            Button(L10n.string("Save")) {
                guard let split = splitToRename else { return }
                splitToRename = nil
                splits.rename(split.id, to: splitRenameTitle)
            }
        } message: {
            Text(L10n.string("Leave the name empty to show the tasks' titles."))
        }
        .alert(L10n.string("Archive the split view's tasks?"), isPresented: Binding(
            get: { splitToArchive != nil },
            set: { if !$0 { splitToArchive = nil } }
        )) {
            Button(L10n.string("Cancel"), role: .cancel) { splitToArchive = nil }
            Button(L10n.string("Archive tasks"), role: .destructive) {
                guard let split = splitToArchive else { return }
                splitToArchive = nil
                let members = splitMembers(split)
                Task { await model.archive(members) }
            }
        } message: {
            if let split = splitToArchive {
                Text(L10n.format("Archive split view confirmation", Int64(splitMembers(split).count)))
                if model.hasQueuedChildTask(splitMembers(split)) {
                    Text(L10n.string("Subtasks that still wait to start will be stopped."))
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let worktreeNotice = model.worktreeNotice {
                WorktreeNoticeBar(message: worktreeNotice, onDismiss: model.dismissWorktreeNotice)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let cliUpdates = model.cliUpdates, let notice = cliUpdates.notice {
                WorktreeNoticeBar(message: notice.message, systemImage: "arrow.uturn.backward.circle",
                                  onDismiss: cliUpdates.dismissNotice)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let bootstrapError = model.bootstrapError ?? model.storageFailure ?? StateFileFailures.shared.notice {
                Label(bootstrapError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.badTint)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.bar)
                }
        }
        .task {
            if automaticallyShowsHarnessFixture {
                presentHarnesses()
            }
            if model.initialCodexHistoryQuery != nil {
                isPresentingImport = true
            }
            if model.initialSettingsSection != nil {
                if NewDesign.isOn {
                    openSettingsWindow(LocalSettingsWindow.request(forInitialSection: model.initialSettingsSection))
                } else {
                    isPresentingSettings = true
                }
            }
        }
    }

    private var automaticallyShowsHarnessFixture: Bool {
#if DEBUG
        CommandLine.arguments.contains("--ui-fixture=account")
            || CommandLine.arguments.contains("--ui-fixture=account-login")
#else
        false
#endif
    }

    private var accountFixtureSnapshots: [HarnessAccountSnapshot]? { model.accountFixtureSnapshots }

    private var accountFixtureLogin: (HarnessKind, AccountInteractiveCommand)? { model.accountFixtureLogin }

    private var harnessUsage: AccountHarnessScope.Usage {
        model.settingsHarnessUsage(chosenForNewTask: newTaskDraft.harness)
    }

    private var selectedLocalSessionUsage: LocalSessionUsageOverview? { model.selectedLocalSessionUsage }

    private var splitPaletteItems: [CommandPaletteItem] {
        var items: [CommandPaletteItem] = []
        for direction in [SplitDirection.right, .down] where canSplit(direction) {
            items.append(
                CommandPaletteItem(
                    id: "split-\(direction.rawValue)",
                    title: SplitCommandTitle.split(direction),
                    subtitle: L10n.string("Show another task beside the focused pane."),
                    systemName: direction == .right
                        ? "rectangle.righthalf.inset.filled"
                        : "rectangle.bottomhalf.inset.filled",
                    shortcut: (direction == .right ? MacShortcut.splitRight : .splitDown).binding,
                    action: { splitFocusedPane(direction) }
                )
            )
        }
        if let split = splits.activeSplit {
            items.append(
                CommandPaletteItem(
                    id: "close-pane",
                    title: L10n.string("Close pane"),
                    subtitle: L10n.string("Take the task out of the split view; it keeps its own row."),
                    systemName: "rectangle.badge.xmark",
                    shortcut: MacShortcut.closePane.binding,
                    action: { splits.closePane() }
                )
            )
            items.append(
                CommandPaletteItem(
                    id: "maximize-pane",
                    title: SplitCommandTitle.maximize(isMaximized: isPaneMaximized),
                    subtitle: L10n.string("Show the focused pane alone for now; the split view keeps its panes."),
                    systemName: isPaneMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    shortcut: MacShortcut.maximizePane.binding,
                    action: toggleMaximizedPane
                )
            )
            for direction in PaneFocusDirection.allCases {
                items.append(
                    CommandPaletteItem(
                        id: "focus-pane-\(direction.rawValue)",
                        title: SplitCommandTitle.focus(direction),
                        subtitle: L10n.string("Move the pane focus inside this split view."),
                        systemName: SplitCommandTitle.focusSymbol(direction),
                        shortcut: MacShortcut.focus(direction).binding,
                        action: { splits.moveFocus(direction) }
                    )
                )
            }
            items.append(
                CommandPaletteItem(
                    id: "end-split",
                    title: L10n.string("End split view"),
                    subtitle: L10n.string("Return each task to its own sidebar row."),
                    systemName: "rectangle.split.2x1",
                    action: { splits.dissolve(split.id) }
                )
            )
            items.append(
                CommandPaletteItem(
                    id: "rename-split",
                    title: L10n.string("Rename split view…"),
                    subtitle: splitName(split),
                    systemName: "pencil",
                    action: { presentSplitRename(split) }
                )
            )
            items.append(
                CommandPaletteItem(
                    id: "pin-split",
                    title: L10n.string(split.isPinned ? "Unpin split view" : "Pin split view"),
                    subtitle: splitName(split),
                    systemName: split.isPinned ? "pin.slash" : "pin",
                    action: { splits.togglePinned(split.id) }
                )
            )
            if !splitMembers(split).isEmpty {
            items.append(
                CommandPaletteItem(
                    id: "archive-split",
                    title: L10n.string("Archive tasks…"),
                    subtitle: splitName(split),
                    systemName: "archivebox",
                    action: { presentSplitArchive(split) }
                )
            )
            }
        }
        return items
    }

    private var commandPaletteTasks: [CommandPaletteItem] {
        let local = model.sidebarSessions
            .filter { $0.id != shownSessionID }
            .map { session in
                (session.updatedAt, CommandPaletteItem(
                    id: "task-\(session.id)",
                    title: session.title,
                    subtitle: projects.displayName(for: session),
                    systemName: "text.bubble",
                    isTask: true,
                    harness: session.harness,
                    date: session.updatedAt,
                    action: { activateTask(session.id) }
                ))
            }
        let shown = splits.shownRemoteTask
        let remote = (model.remoteHosts?.sidebarHosts ?? []).flatMap { host in
            host.sidebar.sessions.compactMap { session -> (Date, CommandPaletteItem)? in
                let ref = RemoteTaskRef(hostID: host.id, taskID: session.id)
                guard ref != shown else { return nil }
                return (session.updatedAt, CommandPaletteItem(
                    id: "remote-task-\(host.id)-\(session.id)",
                    title: session.title,
                    subtitle: L10n.format("%@ · %@", host.name, host.sidebar.place(of: session)),
                    systemName: "desktopcomputer",
                    isTask: true,
                    harness: session.harness,
                    date: session.updatedAt,
                    action: { openRemoteTask(ref, .here) }
                ))
            }
        }
        return (local + remote).sorted { $0.0 > $1.0 }.map(\.1)
    }

    private func commandPaletteTaskSearch(_ query: String) -> [CommandPaletteItem] {
        let listed = model.store.listedSessions
        let groups = projects.visibleGroups(sessions: listed)
        let local = CommandPaletteTaskSearch.found(
            groups: groups, chats: projects.chats(sessions: listed), query: query,
            projectNames: projects.projectNames(for: groups),
            conversationMatches: conversationMatches
        ).map { found in
            CommandPaletteItem(id: "task-\(found.session.id)", title: found.session.title,
                               subtitle: projects.displayName(for: found.session), systemName: "text.bubble", isTask: true,
                               harness: found.session.harness, date: found.session.updatedAt, isMessage: found.byMessage,
                               action: { activateTask(found.session.id) })
        }
        let remote = (model.remoteHosts?.sidebarHosts ?? []).flatMap { host in
            let mirror = host.sidebar
            return CommandPaletteTaskSearch.found(groups: mirror.groups, chats: mirror.chats, query: query,
                                                  projectNames: projects.projectNames(for: mirror.groups),
                                                  hostName: host.name).map { found in
                let ref = RemoteTaskRef(hostID: host.id, taskID: found.session.id)
                return CommandPaletteItem(id: "remote-task-\(host.id)-\(found.session.id)", title: found.session.title,
                                          subtitle: L10n.format("%@ · %@", host.name, mirror.place(of: found.session)),
                                          systemName: "desktopcomputer", isTask: true, harness: found.session.harness,
                                          date: found.session.updatedAt, action: { openRemoteTask(ref, .here) })
            }
        }
        return local.filter { !$0.isMessage } + remote + local.filter(\.isMessage)
    }

    private func commandPaletteSettings(_ query: String) -> [CommandPaletteItem] {
        let context = model.settingsContext
        let settings = YardletSettingCatalog.all.compactMap { setting in setting.target(in: context).map { (setting, $0) } }
        let sections = SettingsSection.available(
            hasAccounts: true, hasConnectors: true, hasVault: true, hasRemote: model.remoteControl != nil,
            hasYardletAccount: model.remoteControl?.relayURL != nil, hasCLIUpdates: model.cliUpdates != nil,
            hasInstructions: model.yardletInstructions != nil, hasUsage: settingsUsage != nil)
        let items = SettingsSearch.items(sections: sections, settings: settings, pageItems: SettingsSearch.pageItems)
        return CommandPaletteItem.settings(SettingsSearch.results(query, in: items, limit: CommandPaletteSelection.settingLimit)) {
            presentSettings($0)
        }
    }

    private var botPaletteItems: [CommandPaletteItem] {
        guard NewDesign.isOn, let botCenter else { return [] }
        let show: (@escaping () -> Void) -> () -> Void = { open in
            { enterTasks(); closeStandIns(); revealSidebar(); open() }
        }
        return [CommandPaletteItem(id: "new-bot", title: L10n.string("New bot"),
                                   subtitle: L10n.string("Describe the job the way you'd say it"),
                                   systemName: "plus.bubble", action: show { botCenter.start() })]
            + botCenter.bots.map { bot in
                CommandPaletteItem(id: "bot-" + bot.id, title: bot.name, subtitle: L10n.string("Bots"),
                                   systemName: "bubble.left", action: { revealSidebar(); self.show(.bot(bot.id)) })
            }
    }

    private var commandPaletteItems: [CommandPaletteItem] {
        var items = [
            CommandPaletteItem(
                id: "new-task",
                title: L10n.string("New task"),
                subtitle: L10n.string("Choose a project and harness to start a task."),
                systemName: "square.and.pencil",
                shortcut: MacShortcut.newTask.binding,
                action: showNewTask
            ),
            CommandPaletteItem(
                id: "toggle-sidebar",
                title: showsSidebar
                    ? L10n.string("Hide sidebar")
                    : L10n.string("Show sidebar"),
                subtitle: L10n.string("Change the task navigation layout."),
                systemName: "sidebar.left",
                shortcut: MacShortcut.toggleSidebar.binding,
                action: toggleSidebar
            ),
            CommandPaletteItem(
                id: "toggle-activity",
                title: TaskCommandTitle.activity(isShown: isActivityShown),
                subtitle: L10n.string("Turn the sidebar activity view on or off"),
                systemName: "bell",
                shortcut: MacShortcut.toggleActivityView.binding,
                action: toggleActivity
            ),
            CommandPaletteItem(
                id: "archived-tasks",
                title: L10n.string("Archived tasks"),
                subtitle: L10n.string("Show archived tasks, read them and restore them."),
                systemName: "archivebox",
                action: showArchivedTasks
            ),
            CommandPaletteItem(
                id: "archive-missing-folders",
                title: L10n.string("Archive tasks with missing folders…"),
                subtitle: L10n.string("Tasks"),
                systemName: "archivebox",
                action: { confirmMissingFolderArchive(in: model.sidebarSessions) }
            ),
            CommandPaletteItem(
                id: "task-resource-usage",
                title: L10n.string("Task Resource Usage"),
                subtitle: L10n.string("See how much CPU and memory each task's processes use."),
                systemName: "cpu",
                action: { openWindow(id: TaskResourceUsageWindow.sceneID) }
            ),
            CommandPaletteItem(
                id: "import-conversation",
                title: L10n.string("Import conversation…"),
                subtitle: L10n.string("Continue a conversation started in another app or CLI."),
                systemName: "square.and.arrow.down",
                action: { isPresentingImport = true }
            ),
            CommandPaletteItem(
                id: "import-other-apps",
                title: L10n.string("Import Conversations from Other Apps…"),
                subtitle: L10n.string("Bring in the conversations open in the Claude and Codex apps."),
                systemName: "square.and.arrow.down.on.square",
                action: { isPresentingOtherAppImport = true }
            ),
            CommandPaletteItem(
                id: "harnesses",
                title: L10n.string("Harnesses"),
                subtitle: L10n.string("Connect harnesses and check account status."),
                systemName: "square.grid.2x2",
                action: presentHarnesses
            ),
            CommandPaletteItem(
                id: "settings",
                title: L10n.string("Settings"),
                subtitle: L10n.string("Change appearance, notifications, and app preferences."),
                systemName: "gearshape.2",
                shortcut: MacShortcut.settings.binding,
                action: { presentSettings() }
            )
        ]
        items.append(contentsOf: splitPaletteItems)
        items.append(contentsOf: botPaletteItems)
        if panelOwnerID != nil {
            let panels = taskPanelState.wrappedValue
            var panelItems = [
                CommandPaletteItem(
                    id: "toggle-side-panel",
                    title: TaskCommandTitle.sidePanel(isShown: panels.trailingSurfaceID != nil),
                    subtitle: L10n.string("Review, browser, files and side chat beside the conversation."),
                    systemName: TaskPanelSymbol.sidePanel,
                    shortcut: MacShortcut.toggleSidePanel.binding,
                    action: { toggleTaskPanel(TaskSurfaceNavigationProjection.sidePanelToggleID) }
                ),
                CommandPaletteItem(
                    id: "toggle-terminal",
                    title: TaskCommandTitle.terminal(isShown: panels.showsTerminal),
                    subtitle: L10n.string(TerminalLocation.current() == .right ? "A shell in the task's folder in the side panel."
                                                                               : "A shell in the task's folder below the conversation."),
                    systemName: TaskPanelSymbol.terminal,
                    shortcut: MacShortcut.toggleTerminal.binding,
                    action: { toggleTaskPanel(TaskSurface.terminal.rawValue) }
                )
            ]
            if commandTaskID != nil {
                panelItems.insert(CommandPaletteItem(
                    id: "toggle-session-rail",
                    title: sessionRail.toggleTitle(for: shownSessionID),
                    subtitle: L10n.string("The task's environment, settings, context, changes and progress beside the conversation."),
                    systemName: TaskPanelSymbol.sessionRail,
                    shortcut: MacShortcut.toggleSessionRail.binding,
                    action: toggleSessionRail
                ), at: 0)
                if let session = sessionRecord(commandTaskID) {
                    panelItems.append(.harnessSettings(for: session) { presentHarnessSettings(session) })
                }
            }
            items.insert(contentsOf: panelItems, at: min(3, items.count))
        }
        if let session = sessionRecord(shownSessionID) {
            if session.status == .running || session.status == .waitingForApproval {
                items.append(
                    CommandPaletteItem(
                        id: "interrupt-\(session.id)",
                        title: L10n.string("Stop"),
                        subtitle: session.title,
                        systemName: "stop.circle",
                        action: { Task { await model.interrupt(session) } }
                    )
                )
            } else if !model.isAttached(session.id) {
                items.append(
                    CommandPaletteItem(
                        id: "resume-\(session.id)",
                        title: L10n.string("Resume task"),
                        subtitle: session.title,
                        systemName: "play.circle",
                        action: { Task { await model.resume(session) } }
                    )
                )
            }
            items.append(
                CommandPaletteItem(
                    id: "mark-read-\(session.id)",
                    title: L10n.string("Mark task as read"),
                    subtitle: session.title,
                    systemName: "checkmark.circle",
                    action: { Task { await model.store.markRead(id: session.id) } }
                )
            )
            if !session.hasUnreadUpdate {
                items.append(
                    CommandPaletteItem(
                        id: "mark-unread-\(session.id)",
                        title: L10n.string("Mark task as unread"),
                        subtitle: session.title,
                        systemName: "circlebadge",
                        shortcut: MacShortcut.markUnread.binding,
                        action: { Task { await model.store.markUnread(id: session.id) } }
                    )
                )
            }
            if model.canBranch(session) {
                items.append(
                    CommandPaletteItem(
                        id: "fork-\(session.id)",
                        title: L10n.string("Fork task"),
                        subtitle: L10n.string("Create a new task from this conversation."),
                        systemName: "arrow.triangle.branch",
                        action: { Task { await model.branch(session) } }
                    )
                )
            }
            if model.canOpenOriginalConversation(in: session) {
                items.append(CommandPaletteItem(id: "original-\(session.id)",
                    title: L10n.string("Open original conversation"), subtitle: session.title,
                    systemName: "arrow.uturn.backward",
                    action: { Task { await model.openOriginalClaudeConversation(from: session) } }))
            }
            items.append(
                CommandPaletteItem(
                    id: "finder-\(session.id)",
                    title: L10n.string("Show in Finder"),
                    subtitle: session.workspaceURL.path(percentEncoded: false),
                    systemName: "folder",
                    action: {
                        NSWorkspace.shared.activateFileViewerSelecting([session.workspaceURL])
                    }
                )
            )
            for command in TaskProjectMove.commands(projectMoveOptions(for: session)) {
                let systemName = switch command.target {
                case .project: "folder"
                case .newProject: "folder.badge.plus"
                case .chats: "bubble.left"
                }
                items.append(
                    CommandPaletteItem(
                        id: "\(command.id)-\(session.id)",
                        title: command.title,
                        subtitle: session.title,
                        systemName: systemName,
                        action: {
                            if command.target == .newProject {
                                makeProject(from: session)
                            } else {
                                moveTask(session, to: command.destination)
                            }
                        }
                    )
                )
            }
        }
        return items
    }
}

extension HarnessTransportKind {
    var displayName: String {
        switch self {
        case .codexAppServer: L10n.string("Codex App Server")
        case .claudeStreamJSON: L10n.string("Claude streaming JSON")
        case .msp: L10n.string("Muse Session Protocol")
        case .acp: L10n.string("Agent Client Protocol")
        case .piRPC: L10n.string("Pi JSONL RPC")
        case .cursorStreamJSON: L10n.string("Cursor streaming JSON")
        }
    }
}
