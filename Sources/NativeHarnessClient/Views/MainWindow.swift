import AppKit
import SwiftUI

/// Builds a task's surface in a body of its own. What the surface reads from the model — the task's
/// transcript, timeline, queue and provider state — is then observed by this view, not by
/// `MainWindow`: a task streaming on screen redraws its surface without re-evaluating the window
/// around it (the sidebar, the menu commands it publishes, and through them the menu bar and the
/// scene).
///
/// While the task's views are out of the window (`TaskSurfacePresence`), it gives the views it made
/// last and reads nothing, so what the task publishes while it is not shown updates none of its views;
/// shown again, it reads the task as it is then. Before, a task streaming at the end of a long
/// conversation in views the window kept cost the main thread about half as much as one on screen.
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

    /// The views made last, kept without being observed.
    private final class Made {
        var content: Content?
    }
}

private struct ProjectEditID: Identifiable {
    let id: UUID
}

struct MainWindow: View {
    @Bindable var model: AppModel
    @State private var isSidebarVisible = true
    @State private var sidebarSection: ShellSection = .tasks
    /// This window's thread, account and search in the mailbox.
    @State private var mailWindow = MailWindowState()
    @State private var calendarWindow = CalendarWindowState()
    /// Where the task list was left while another list takes its place.
    @State private var sidebarListPlace = SidebarListPlace()
    /// This window's place in `AppModel.taskWindowIDs`: windows share one model, each says for itself
    /// whether it shows Tasks.
    @State private var windowID = UUID()
    @State private var personalAgents: PersonalAgentCenter
    @State private var personalAccountID = AccountChoice.nativeID(for: .codex)
    /// The width the person set by dragging the sidebar's line (`SidebarWidth`), kept across launches.
    /// Only the sidebar's column and the title bar read it, so a drag does not rebuild the window.
    @State private var sidebarWidth = SidebarWidthState()
    /// The views of the tasks this window showed alone last, kept to show again (`TaskSurfaceHost`).
    @State private var taskSurfaceHostings = TaskSurfaceHostings()
    /// The task rows' hover card, drawn over the sidebar and the content beside it.
    @State private var sidebarHoverCard = SidebarHoverCardState()
    /// A chat dragged in the sidebar that Projects can take, which lists Projects while it lasts.
    @State private var sidebarChatDrag = SidebarChatDrag()
    /// The shown task's place in the sidebar while the list is scrolled away from its top. The window
    /// is drawn again only when the hold changes the order, not each time the list crosses its top.
    @State private var sidebarOrderHold = SidebarOrderHold()
    @State private var isSidebarListAtTop = true
    /// While the pointer is over the task list, every row keeps its place (`SidebarOrderHold.holdAll`).
    @State private var isPointerOverSidebarList = false
    /// How the task list groups its rows, the same in every window and kept across launches.
    @AppStorage(SidebarGrouping.defaultsKey, store: .yardlet) private var sidebarGrouping = SidebarGrouping.project
    @State private var searchText = ""
    /// Whose conversation holds the sidebar search, which the model keeps up to date as tasks stream.
    @State private var searchMemo: ConversationSearchMemo
    /// The sidebar shows archived tasks in place of the task list until Back.
    @State private var isShowingArchivedTasks = false
    @State private var archivedSearchText = ""
    /// The archived task whose conversation the window shows read-only in its item's place, while
    /// the sidebar lists archived tasks. Held by this window only, and let go with the list.
    @State private var archivedReading: ArchivedTaskReading?
    /// The sidebar shows the scheduled tasks, and the window the chosen one, until Back.
    @State private var schedulesWindow = ScheduledTasksWindowState()
    /// The sidebar shows the activity view (the Codex app's priority threads) in place of the
    /// task list until it is turned off.
    @State private var isShowingActivity = false
    /// Where each task the activity view has listed sits while the view stays open.
    @State private var activityPlaces: [UUID: TaskAttentionPlace] = [:]
    /// Collapsed projects and "Show more" in the sidebar.
    @State private var sidebarDisclosure = SidebarDisclosureStore()
    private var projects: ProjectStore { model.projects }
    private var newTaskDraft: NewTaskDraft { model.composerDrafts.home }
    @State private var sessionToRename: SessionRecord?
    @State private var sessionToDelete: SessionRecord?
    @State private var projectToEdit: UUID?
    /// A chat about to be made a project, asked about first (`NewProjectSheet`).
    @State private var newProjectRequest: NewProjectRequest?
    @State private var projectToArchive: WorkspaceGroup?
    /// The tasks nested under a task whose pull requests merged, about to be archived, asked about first.
    @State private var mergedTasksToArchive: [SessionRecord]?
    @State private var missingFolderArchive: AppModel.MissingFolderArchivePlan?
    @State private var projectToRemove: WorkspaceGroup?
    @State private var renameTitle = ""
    @State private var taskRenamePresentationID = UUID()
    @State private var splitToRename: SplitGroup?
    @State private var splitToArchive: SplitGroup?
    @State private var splitRenameTitle = ""
    @State private var contentSize: CGSize = .zero
    /// A window tab, a split pane or a side panel's tab being dragged in the window.
    @State private var windowDrag = WindowDragState()
    /// The whole window's size, so a sheet such as Settings can be sized to fit inside it.
    @State private var windowSize: CGSize = .zero
    private struct ConnectionPresentation: Identifiable {
        let id = UUID()
        let tab: ConnectionCenterTab
        let harness: HarnessKind?
        let addsAccount: Bool
        let choice: AccountChoice?
    }
    @State private var connectionPresentation: ConnectionPresentation?
    private var isPresentingHarnesses: Bool { connectionPresentation != nil }
    /// Each task's session rail switch, kept with its workspace, and where each task's rail is
    /// (`SessionRailStorage` keeps the switch a task shown next takes with the window).
    @State private var sessionRail: SessionRailWindowState
    @State private var isPresentingSettings = false
    /// The connector directory opened from a task's rail or composer ("Add connectors"), over the
    /// window rather than inside Settings.
    @State private var connectorAddStart: ConnectorAddSheet.Start?
    /// The section and account filter the next Settings presentation opens on; General by default.
    @State private var settingsRoute: (destination: SettingsDestination, harness: HarnessKind?, startsAddingAccount: Bool)?
    @State private var isPresentingCommandPalette = false
    @State private var isPresentingImport = false
    @State private var isPresentingOtherAppImport = false
    @State private var pendingCommand: CommandPaletteItem?
    @State private var shellFocusBookmark: WindowFocusBookmark?
    /// The new-task screen's keyboard handoff, which its panels share (`TaskWorkspaceStore.draft`).
    private var homeKeyboardFocus: TaskKeyboardFocus { model.taskWorkspaces.draft.keyboardFocus }
    /// The panels the title bar's buttons and the View menu's keys act on: the shown task's, or the
    /// new-task screen's.
    private var taskPanelState: Binding<TaskSurfaceNavigationProjection.PanelState> {
        guard let id = panelOwnerID else { return .constant(.init()) }
        let workspace = panelWorkspace(id)
        return Binding(get: { workspace.panels }, set: { workspace.setPanels($0) })
    }

    /// The tasks in the window's tabs, their split views' panes among them, that have no rail switch of
    /// their own, with their workspaces loaded as showing them would load them.
    private func openTabTaskIDs() -> [UUID] {
        let known = Set(model.store.sessions.map(\.id))
        let ids = model.splits.tabs.flatMap { item -> [UUID] in
            switch item {
            case .home: []
            case .session(let id): [id]
            case .split(let id): model.splits.splits.first { $0.id == id }?.sessionIDs ?? []
            }
        }.filter { known.contains($0) && model.taskWorkspaces.savedSessionRailSwitch(for: $0) == nil }
        for id in ids { _ = panelWorkspace(id) }
        return ids
    }

    /// The workspace whose panels `id` names: a task's, or the new-task screen's.
    private func panelWorkspace(_ id: UUID) -> TaskWorkspaceState {
        id == TaskWorkspaceStore.draftID
            ? model.taskWorkspaces.draft
            : model.taskWorkspaces.state(for: id, initialSurface: model.initialTaskSurface)
    }
    @FocusState private var focusedTaskSurface: TaskSurface?
    /// The task whose harness settings sheet is open.
    @State private var harnessSettingsSession: SessionRecord?
    /// The section the sheet opens at: Skills from Codex's Skills list, Plugins from Claude Code's
    /// `/plugin`, or the first one.
    @State private var harnessSettingsSection: HarnessSettingsSection?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.openWindow) private var openWindow
    /// Yardlet › Install Update…, which the account menu also offers.
    @Environment(\.yardletInstallUpdate) private var installUpdate
    /// An update waiting for tasks to finish, which the account menu shows and cancels too.
    @Environment(\.yardletUpdateWait) private var updateWait
    /// Sparkle in a public build: the account menu's Check for Updates….
    @Environment(\.yardletSparkle) private var sparkle
    /// A staged build ready to install: the sidebar's "Restart to update".
    @Environment(\.yardletStagedUpdate) private var stagedUpdate
    /// The person on this Mac, read once for the account button.
    @State private var accountIdentity = SidebarAccountIdentity.current()

    /// What the personal agents are read through in place of the chosen account's Dots, for a rendered
    /// window; its drafts then stay in memory, in `personalAgentDrafts` when one is given.
    private let personalAgentReader: (() -> any PersonalAgentClient)?

    init(model: AppModel, personalAgentDrafts: PersonalAgentDrafts? = nil,
         personalAgentReader: (() -> any PersonalAgentClient)? = nil) {
        self.model = model
        self.personalAgentReader = personalAgentReader
        _searchMemo = State(initialValue: model.conversationSearch())
        _sessionRail = State(initialValue: SessionRailWindowState(defaultShown: nil, workspaces: model.taskWorkspaces))
        // What the app's windows last read of the dots is shown while this one reads its own.
        _personalAgents = State(initialValue: personalAgentReader != nil
            ? PersonalAgentCenter(drafts: personalAgentDrafts ?? PersonalAgentDrafts(), readings: model.personalAgentReadings)
            : PersonalAgentCenter(drafts: .live, preparer: PersonalAgentImagePreparation.live,
                                  responses: DotsResponseJournalFiles.live, readings: model.personalAgentReadings))
    }

    /// What the task list shows in one pass of the window's body, worked out once: the sidebar, the
    /// Task menu's rows and the pinned rows' menu items read the same lists.
    private struct SidebarLists {
        /// Every project group and chat the task list can show, whatever a search shows.
        let groups: [WorkspaceGroup]
        let chats: [SessionRecord]
        /// The rows the task list shows, while the window shows Tasks.
        let layout: SidebarProjection.Layout?
    }

    private var sidebarLists: SidebarLists {
        let groups = allVisibleGroups, chats = allChats
        return SidebarLists(groups: groups, chats: chats,
                            layout: !schedulesWindow.isShowing && !isShowingArchivedTasks
                                ? sidebarLayout(groups: groups, chats: chats) : nil)
    }

    /// The sidebar search's words, or nil while there is none.
    private var searchQuery: String? {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether a task's conversation holds the search, which the window reads without reading the
    /// conversation: that would make it observe every task's and draw again whenever any task streams.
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

    /// The tasks the sidebar lists under Chats: in a chat's folder that no project holds.
    private var allChats: [SessionRecord] {
        projects.chats(sessions: listedSessions)
    }

    /// The tasks as the task list orders them: every task where it was while the pointer is over the
    /// list, and the shown task while the list is scrolled away from its top (`SidebarOrderHold`).
    private var listedSessions: [SessionRecord] {
        sidebarOrderHold.listing(model.store.listedSessions)
    }

    /// Holds every row's place while the pointer is over the list, and the shown task's while the
    /// list is away from its top; lets them go otherwise.
    private func holdSidebarOrder() {
        let state = sidebarGrouping == .state ? taskState : nil
        let listed = model.store.listedSessions
        let shown: Set<UUID>
        switch model.splits.selection {
        case let .session(id): shown = [id]
        case let .split(id): shown = Set(model.splits.splits.first { $0.id == id }?.sessionIDs ?? [])
        case .home: shown = []
        }
        if isPointerOverSidebarList {
            sidebarOrderHold.holdAll(showing: shown, listing: listed, state: state)
        } else if isSidebarListAtTop {
            sidebarOrderHold.hold([], listing: listed, state: state)
        } else {
            sidebarOrderHold.hold(listed.filter { shown.contains($0.id) }, listing: listed, state: state)
        }
    }

    /// A task's state, which the task list grouped by state lists it under.
    private var taskState: (SessionRecord) -> TaskAttentionState {
        let details = model.taskAttentionDetails
        let shellBusy = model.shellBusySessionIDs
        return { TaskAttentionProjection.state(of: $0, detail: details[$0.id], isShellBusy: shellBusy.contains($0.id)) }
    }

    /// The state each task is listed under while the task list groups by state: a held task's as the
    /// hold keeps it (`SidebarOrderHold`).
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

    /// Every task the sidebar can list, whatever a search shows: what `⌥⌘A`, the Dock badge and the
    /// activity view look through.
    private var sidebarSessions: [SessionRecord] { model.sidebarSessions }

    /// The activity view's tasks in attention order, narrowed by the search as the task list is.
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
            selectedSessionID: model.splits.selection == .home ? nil : model.store.selectedSessionID,
            subtitle: model.taskPlaceNames(),
            onMarkAllRead: markActivityRead
        )
    }

    /// Whether the sidebar shows the activity view: the Tasks tab lists it, not the archived tasks.
    /// Personal agents and Mail show in its place while it stays on for Tasks.
    private var isActivityShown: Bool {
        isSidebarVisible && sidebarSection == .tasks && isShowingActivity && !isShowingArchivedTasks
    }

    /// Turns the activity view on, keeping the places its tasks are listed at, or off while it shows.
    /// Over the archived tasks, Personal agents or Mail, or with the sidebar hidden, it shows it.
    private func toggleActivity() {
        let wasShown = isActivityShown
        sidebarSection = .tasks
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
                isSidebarVisible = true
                isShowingActivity = true
            }
        }
    }

    /// "Mark all as read": every listed task with an unread result. They stay listed until the
    /// view is turned off, as opened ones do.
    private func markActivityRead() {
        let listed = activitySessions
        activityPlaces = TaskAttentionProjection.places(
            of: listed, details: model.taskAttentionDetails, shellBusy: model.shellBusySessionIDs, kept: activityPlaces)
        let unread = listed.filter(\.hasUnreadUpdate).map(\.id)
        Task { await model.store.markRead(ids: unread) }
    }

    /// A task opened while the activity view lists it keeps its place there once it is read.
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

    /// Opens Settings at a destination: its section, and the row it names scrolled to and highlighted.
    private func presentSettings(_ destination: SettingsDestination, harness: HarnessKind? = nil, startsAddingAccount: Bool = false) {
        rememberShellFocus()
        settingsRoute = (destination, harness, startsAddingAccount)
        isPresentingSettings = true
    }

    /// Settings › Connectors › Google, where an account's Gmail is added to Mail.
    private func presentGoogleConnector() {
        guard let gmail = ConnectorPreset.preset(id: "gmail") else { return }
        rememberShellFocus()
        connectorAddStart = .preset(gmail)
    }

    private func presentConnectorDirectory() {
        rememberShellFocus()
        connectorAddStart = .directory
    }

    /// Every entry to a task's settings opens the one harness settings sheet (plan B6).
    /// The way out of a failed turn while the task's login is not signed in. Only a failed task
    /// asks: whether an account shares its history is read from the folders.
    private func signInRecovery(for session: SessionRecord) -> ConversationSignIn? {
        guard session.status == .failed || session.completionState == .failed else { return nil }
        let account = model.connections.choice(for: session.harness, connection: session.connection)
        guard account.snapshot?.state != .signedIn else { return nil }
        let other = model.connections.choices(for: [session.harness]).first { choice in
            guard let connection = choice.connection, connection != session.connection,
                  choice.snapshot?.state == .signedIn else { return false }
            return TaskAccountSwitch.allows(connection, for: session)
        }
        return ConversationSignIn(signIn: { presentAccounts(session.harness, connect: account) },
            moveTo: other.flatMap { choice in choice.connection.map { connection in
                let move: () -> Void = { Task { await model.chooseAccount(connection, for: session) } }
                return (choice.title, move)
            } })
    }

    private func presentHarnessSettings(_ session: SessionRecord, section: HarnessSettingsSection? = nil) {
        rememberShellFocus()
        harnessSettingsSection = section
        harnessSettingsSession = session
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

    private func modalBinding(_ presented: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { presented.wrappedValue }, set: { value in
            if value { rememberShellFocus() }
            presented.wrappedValue = value
        })
    }

    private var hasPresentedModal: Bool {
        isPresentingSettings || isPresentingHarnesses || isPresentingCommandPalette
            || connectorAddStart != nil
            || isPresentingImport || isPresentingOtherAppImport
            || harnessSettingsSession != nil
            || projectToEdit != nil || newProjectRequest != nil || hasManagementAlert
            || schedulesWindow.hasModal
            || model.pendingCodexReview != nil || accountSwitchSession != nil
    }

    private var hasManagementAlert: Bool {
        sessionToRename != nil || sessionToDelete != nil
            || projectToArchive != nil || mergedTasksToArchive != nil || projectToRemove != nil
            || missingFolderArchive != nil || splitToRename != nil || splitToArchive != nil
    }

    private func finishShellModal() {
        guard !hasPresentedModal, let bookmark = shellFocusBookmark else { return }
        // AppKit must finish disposing the sheet's field editor before restoring the parent.
        DispatchQueue.main.async {
            guard !hasPresentedModal, shellFocusBookmark === bookmark else { return }
            shellFocusBookmark = nil
            if !bookmark.restore() { focusCurrentContent() }
        }
    }

    private func restoreTaskModalFocus() {
        if shellFocusBookmark != nil { finishShellModal(); return }
        guard let id = model.store.selectedSessionID else { return }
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

    /// Adds a folder as a project (showing it again if it was hidden) and starts a task there.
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
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        model.splits.showNewTask()
        homeKeyboardFocus.move(to: .chat)
    }

    // MARK: - Personal agents

    /// The sidebar's "Tasks | Personal agents" words: the agents in the task list's place, under the same
    /// Home and Scheduled tasks, the chosen one's conversation beside it. The tasks keep what they showed.
    private func showPersonalAgents() {
        closeStandIns()
        closeArchivedTasks()
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            isSidebarVisible = true
            sidebarSection = .personalAgents
        }
    }

    /// Shows a dot in Personal agents under the account it was read with, and, with `thread`, opens
    /// that task of the dot's in its reader once the dot is shown.
    private func revealPersonalAgent(_ identity: PersonalAgentIdentity, accountChoiceID: String,
                                     thread: PersonalAgentThread? = nil) {
        if personalAccounts.contains(where: { $0.id == accountChoiceID }) { personalAccountID = accountChoiceID }
        Task { await personalAgents.reveal(identity, thread: thread) }
        showPersonalAgents()
    }

    /// A row of the sidebar's Cloud section: a Codex Cloud task opens on its page in the default
    /// browser, where the Codex CLI sends it; a dot's task opens in Personal agents, in the reader the
    /// dot's details open it in.
    private func openCloudItem(_ item: SidebarCloudItem) {
        switch item {
        case let .codexCloud(task):
            OutsideBrowser.open(task.url)
        case let .personalAgent(task):
            revealPersonalAgent(task.agent.id, accountChoiceID: task.accountChoiceID, thread: task.thread)
        }
    }

    private func closePersonalAgents() {
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) { sidebarSection = .tasks }
        focusCurrentContent()
    }

    /// The sidebar's section words.
    private func selectSection(_ section: ShellSection) {
        switch section {
        case .tasks: closePersonalAgents()
        case .personalAgents: showPersonalAgents()
        case .mail: showMail()
        case .calendar: showCalendar()
        }
    }

    // MARK: - Calendar

    /// The calendar in the task list's place, its days beside it. The tasks keep what they showed.
    private func showCalendar() {
        closeStandIns()
        closeArchivedTasks()
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            isSidebarVisible = true
            sidebarSection = .calendar
        }
    }

    /// The calendar at the event's day, the event chosen beside the days.
    private func showEvent(_ event: CalendarEvent) {
        if !calendarWindow.range.contains(event.start) { calendarWindow.show(event.start, as: calendarWindow.span) }
        calendarWindow.selection = event.id
        showCalendar()
    }

    // MARK: - Mail

    /// The mailbox in the task list's place, the chosen thread beside it. The tasks keep what they showed.
    private func showMail() {
        closeStandIns()
        closeArchivedTasks()
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            isSidebarVisible = true
            sidebarSection = .mail
        }
        model.mailbox.noteShown()
    }

    private var mailActions: MailActions {
        MailActions(compose: { thread, message, kind in
                        guard let account = model.mailbox.account(thread.summary.id.accountID) else { return }
                        mailWindow.write(kind, account: account, message: message, in: thread)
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

    // MARK: - Scheduled tasks

    /// The sidebar's "Scheduled tasks": the list in the task list's place, the chosen one beside it.
    private func showSchedules() {
        sidebarSection = .tasks
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            closeArchivedTasks()
            isShowingActivity = false
            activityPlaces = [:]
            isSidebarVisible = true
            if schedulesWindow.selection.flatMap(model.scheduledTasks.schedule(id:)) == nil {
                schedulesWindow.selection = model.scheduledTasks.schedules.first?.id
            }
            schedulesWindow.isShowing = true
        }
    }

    /// A created-schedule row's Open: Scheduled tasks with that schedule chosen.
    private func showSchedule(_ id: UUID) {
        guard model.scheduledTasks.schedule(id: id) != nil else { return }
        schedulesWindow.selection = id
        showSchedules()
    }

    /// The schedules a conversation's created-schedule rows read and open.
    private var scheduledTaskRowActions: ScheduledTaskRowActions {
        let center = model.scheduledTasks
        return ScheduledTaskRowActions(
            schedule: { center.schedule(id: $0) },
            nextRun: { center.nextRun(of: $0) },
            isStarting: { center.startingIDs.contains($0) },
            now: { center.displayNow },
            open: { showSchedule($0) })
    }

    /// The window shows its own item again: the scheduled tasks screen closes, and so does an archived
    /// task's conversation shown in the item's place (the archived list stays).
    private func closeStandIns() {
        archivedReading = nil
        guard schedulesWindow.isShowing else { return }
        schedulesWindow.isShowing = false
    }

    private var scheduleActions: ScheduledTaskActions {
        schedulesWindow.actions(model: model, newDraft: newScheduleDraft, openTask: { id in
            closeStandIns()
            activateTask(id)
        })
    }

    /// A new schedule starts with the new-task screen's place, harness, account, model and worktree.
    private func newScheduleDraft() -> ScheduleDraft {
        let draft = newTaskDraft
        let place: ScheduleDraft.Place
        if let id = draft.projectID, projects.project(id: id) != nil {
            place = .project(id)
        } else if let folder = draft.workspaceURL {
            place = projects.project(containingRoot: folder).map { .project($0.id) }
                ?? .folder(ProjectSidebarPresentation.normalizedPath(for: folder))
        } else {
            place = projects.projects.first { !$0.isHidden }.map { .project($0.id) } ?? .chat
        }
        let harness = draft.harness ?? model.runtimeSelections.connectedDescriptors.first?.id
        var worktree = false
        if case let .project(id) = place { worktree = draft.startsInNewWorktree(projectID: id) }
        return ScheduleDraft(now: model.scheduledTasks.now(), place: place, harness: harness,
                             accountID: harness.flatMap { model.connections.selection[$0] },
                             modelChoice: harness.flatMap { draft.modelChoices[$0] }, startsInNewWorktree: worktree)
    }

    /// "Use suggestion" on a Codex suggested task (`CodexSuggestedTaskCard`): as the Codex app opens a new
    /// thread with the prompt in its composer, a new task in the same project and harness opens with
    /// the prompt in its draft. Words already in the draft stay, before the prompt.
    private func startSuggestedTask(_ prompt: String, from session: SessionRecord) {
        newTaskDraft.takeSuggestedPrompt(prompt, project: projects.project(for: session), harness: session.harness)
        showNewTask()
    }

    /// Options on a suggested task's chip (`TaskSuggestionOptionsPopover`): what its Start starts
    /// with, over the new-task screen's own controls and model lists. Nil, with the reason on the
    /// row, where it cannot start now.
    private func taskSuggestionOptions(_ suggestion: ConversationTaskSuggestion,
                                       from session: SessionRecord) -> TaskSuggestionOptionsContext? {
        let source = sessionRecord(session.id) ?? session
        let start: SuggestedTaskStart
        switch model.suggestedTaskStart(for: suggestion, from: source) {
        case let .success(value): start = value
        case let .failure(failure):
            model.taskSuggestions.setProgress(.failed(failure.message), of: suggestion.id, in: source.id)
            return nil
        }
        let parent = start.parent
        let connections = model.connections, runtimes = model.runtimeSelections
        return TaskSuggestionOptionsContext(
            choice: { model.suggestedTaskChoice(for: suggestion, start: start, in: source.id) },
            parentLabel: parent.id == source.id ? nil : model.suggestedTaskPlaceLabel(for: suggestion, start: start, from: source),
            projects: projects.visibleGroups(sessions: model.store.sessions).compactMap(\.project),
            harnesses: runtimes.connectedDescriptors,
            models: NewTaskModelSource(catalogs: model.modelCatalogs) {
                await model.refreshModelsIfStale(harness: $0, runtimeURL: $1, connection: $2, workspaceURL: $3)
            },
            accounts: { connections.choices(for: [$0]) },
            checkAccounts: { await connections.checkNewTaskAccounts(for: $0, runtimeSelections: runtimes) },
            runtimeURL: { runtimes.selectedURL(for: $0) },
            defaults: { model.suggestedTaskOptions(harness: $0, parent: parent) },
            connection: { model.suggestedTaskConnection(harness: $0, parent: parent) },
            isRepository: SuggestedTaskPlace.isInRepository,
            asksForWorktree: suggestion.startsInNewWorktree,
            save: { model.taskSuggestions.setChoice($0, of: suggestion.id, in: source.id) },
            start: { choice in
                model.taskSuggestions.setChoice(choice, of: suggestion.id, in: source.id)
                Task { await model.startTaskSuggestion(suggestion, from: source.id) }
            })
    }

    /// The chips of `session`'s conversation, bound to it. Start and Do it here act in place; the
    /// window stays on this task.
    private func taskSuggestionActions(for session: SessionRecord) -> TaskSuggestionActions {
        TaskSuggestionActions(
            resolution: { model.taskSuggestions.resolution(of: $0, in: session.id) },
            progress: { model.taskSuggestions.progress(of: $0, in: session.id) },
            start: { suggestion in Task { await model.startTaskSuggestion(suggestion, from: session.id) } },
            doHere: { suggestion in Task { await model.doTaskSuggestionHere(suggestion, in: session.id) } },
            optionsContext: { taskSuggestionOptions($0, from: session) },
            startPlace: { suggestion in
                let source = sessionRecord(session.id) ?? session
                guard case let .success(start) = model.suggestedTaskStart(for: suggestion, from: source) else {
                    return TaskSuggestionStartPlace(startsInWorktree: false)
                }
                let choice = model.suggestedTaskChoice(for: suggestion, start: start, in: source.id)
                return TaskSuggestionStartPlace(
                    label: model.suggestedTaskPlaceLabel(for: suggestion, start: start, choice: choice, from: source),
                    startsInWorktree: choice.place.folder != nil && choice.place.startsInNewWorktree,
                    settings: model.suggestedTaskSettingsLabel(choice, for: suggestion))
            },
            dismiss: { model.dismissTaskSuggestion($0, in: session.id) },
            openTask: { activateTask($0) },
            canOpenTask: { id in model.store.sessions.contains { $0.id == id } }
        )
    }

    private func focusCurrentContent() {
        if let id = model.store.selectedSessionID {
            let workspace = model.taskWorkspaces.state(for: id, initialSurface: model.initialTaskSurface)
            workspace.keyboardFocus.move(to: .visibleContent(in: workspace.panels))
        } else {
            homeKeyboardFocus.move(to: .chat)
        }
    }

    private func activateTask(_ id: SessionRecord.ID) {
        activateRow(.session(id))
    }

    // MARK: - Window layer

    /// The window shows the new-task composer, one task, or a split view. A single task keeps the
    /// shell exactly as it is without pane chrome, so the common one-task layout is unchanged. The title
    /// bar heads what the tab shows: a task's or the new-task screen's area draws it over its conversation
    /// side, so a side panel beside the conversation reaches the header's top. A split view's panes head
    /// their tasks' areas themselves and reach the window's top, unless the window's tab bar stands over them.
    @ViewBuilder
    private var windowItemContent: some View {
        let item = model.splits.selection
        switch item {
        case .home:
            newTaskWorkspace
                .environment(\.taskAreaHeader, titleBarHeader(for: item))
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
        case .split:
            VStack(spacing: 0) {
                if let split = model.splits.activeSplit {
                    if let maximized = model.splits.maximizedPane {
                        // The split view keeps its tree; only this pane is drawn until it is restored.
                        paneCell(maximized, split: split)
                    } else {
                        SplitNodeView(
                            node: split.root,
                            path: [],
                            pane: { pane in paneCell(pane, split: split) },
                            onResize: { path, fractions in model.splits.resize(at: path, fractions: fractions) }
                        )
                    }
                } else {
                    titleBar(for: item)
                    newTaskHome
                }
            }
        }
    }

    /// The window has two tabs or more, so its tab bar stands at its top over what the tab shows.
    private var hasTabBar: Bool { model.splits.tabs.count > 1 }

    /// The tab bar shows over the window's item: the tasks are shown, with no screen in their place. The archived
    /// list in the sidebar leaves the item shown until an archived task is chosen to read in its place.
    private var showsWindowTabBar: Bool {
        hasTabBar && sidebarSection == .tasks && !model.isRestoringIndex
            && !(isShowingArchivedTasks && archivedReading != nil) && !schedulesWindow.isShowing
    }

    /// The window's top row, which the sidebar's top part and the window's buttons line up with.
    private var windowTopRowHeight: CGFloat {
        showsWindowTabBar ? ParityTheme.windowTabBarHeight : ParityTheme.titleBarHeight
    }

    private var isPaneMaximized: Bool { model.splits.maximizedPane != nil }

    /// Shows the focused pane alone over its split view, or the split view again: the Split View menu, the
    /// command palette and a pane header's button.
    private func toggleMaximizedPane() { model.splits.toggleMaximizedPane() }

    /// The window's tab bar, with the title bar's sidebar part ahead of the tabs while the sidebar is hidden.
    private var windowTabBar: some View {
        WindowTabBar(
            tabs: TitleBarTabs(
                tabs: windowTabs,
                selection: model.splits.selection,
                onSelect: selectTab,
                onClose: closeTab,
                onCloseOthers: { model.splits.closeOtherTabs(than: $0) },
                onNewTab: newTab,
                onOpenTask: openInOwnTab
            ),
            windowLead: isSidebarVisible ? nil : AnyView(TitleBarSidebarPart(
                isSidebarVisible: false, width: TitleBarSidebarPart.collapsedWidth,
                onToggleSidebar: toggleSidebar, onNewTask: showNewTask, height: ParityTheme.windowTabBarHeight)),
            history: titleBarHistory
        ) {
            // A split view has no header of its own, so its tab's name opens its actions.
            switch model.splits.selection {
            case .split:
                if let titleBarSplitTitle { titleBarSplitTitle }
            case let .session(id):
                WindowTabTitle(title: sessionRecord(id)?.title ?? L10n.string("New task"))
            case .home:
                WindowTabTitle(title: L10n.string("New task"))
            }
        }
    }

    private func sessionRecord(_ id: UUID?) -> SessionRecord? {
        id.flatMap { id in model.store.sessions.first { $0.id == id } }
    }

    private func paneCell(_ pane: SplitPane, split: SplitGroup) -> some View {
        let session = sessionRecord(pane.sessionID)
        let isFocused = pane.id == split.focusedPaneID
        let order = split.panes.firstIndex { $0.id == pane.id } ?? 0
        let frame = split.root.frames()[pane.id]
        let isMaximized = model.splits.maximizedPane?.id == pane.id
        let isAtWindowTop = !showsWindowTabBar && (isMaximized || frame?.y == 0)
        let isWindowTopLeft = isAtWindowTop && (isMaximized || frame?.x == 0)
        let leadsWindow = isWindowTopLeft && !isSidebarVisible
        // The window's chrome ahead of the top-left pane's header: the sidebar part, Back and Forward.
        let history = isWindowTopLeft ? titleBarHistory : nil
        let chromeWidth = (leadsWindow ? TitleBarSidebarPart.collapsedWidth + 1 : 0)
            + (history != nil ? SplitPaneHeader<EmptyView, EmptyView>.historyWidth : 0)
        // That chrome is the window's, not the pane's: a press there leaves the pane's focus as it is.
        let chrome = CGSize(width: chromeWidth, height: chromeWidth > 0 ? ParityTheme.titleBarHeight : 0)
        return Group {
            if let session {
                // The pane's header heads its task's area, where a side panel beside the conversation
                // puts its tabs in the header's row.
                TaskObservationScope { taskContent(for: session) }
                    .environment(\.taskAreaHeader, TaskAreaHeader(
                        height: isAtWindowTop ? ParityTheme.titleBarHeight : SplitLayoutMetrics.paneHeaderHeight,
                        isTitleBar: isAtWindowTop,
                        content: AnyView(paneHeader(pane, session: session, isFocused: isFocused,
                                                    isAtWindowTop: isAtWindowTop, leadsWindow: leadsWindow,
                                                    history: history, isMaximized: isMaximized))))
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
        // The focused pane reads as the window's front: its title clear and its composer raised. The others lie
        // under a faint wash, their titles faded (`SplitPaneHeader`) and their composers flat, so where typing
        // goes shows from the composers alone. No outline doubles the dividers between panes. A pane waiting on
        // an approval says so in its own progress line and the request docked above its composer, the one place
        // the task view marks it in orange.
        .environment(\.splitPaneEmphasis, isFocused ? .focused : .unfocused)
        // The composer taking the keyboard, by a click or Tab, brings its pane the focus.
        .environment(\.activateSplitPane, isFocused ? nil : SplitPaneActivation { focusPane(pane) })
        .overlay {
            // The window's chrome in the top-left pane's header keeps its tone whichever pane has the focus.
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
        // A press on what AppKit draws in the pane (its composer's or conversation's text, a terminal, a browser
        // page) never reaches the tap below.
        .background { PanePressMonitor(isActive: !isFocused, excludedTopLeading: chrome) { focusPane(pane) } }
        .contentShape(Rectangle())
        // A simultaneous tap keeps the pane's own controls working while a click also claims focus.
        .simultaneousGesture(SpatialTapGesture().onEnded { tap in
            if !CGRect(origin: .zero, size: chrome).contains(tap.location) { focusPane(pane) }
        })
        .modifier(PaneDropTarget(paneID: pane.id, sessionID: pane.sessionID) { dropped, direction in
            placeDroppedTask(dropped, beside: pane.id, direction: direction)
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Pane"))
        .accessibilityValue(paneAccessibilityValue(session: session, isFocused: isFocused))
        // Reading order follows the visible layout so moving pane focus cannot reorder VoiceOver.
        .accessibilitySortPriority(ParityAccessibility.mainContent - Double(order))
        .focusSection()
    }

    /// The pane's task's header, whose buttons act on this pane's task (Claude app split panes each
    /// have theirs), or for an empty pane what fills it. At the window's top it stands in for the title
    /// bar, and in the top-left corner while the sidebar is hidden it keeps the title bar's part for the
    /// window's buttons and the sidebar button.
    private func paneHeader(_ pane: SplitPane, session: SessionRecord?, isFocused: Bool,
                            isAtWindowTop: Bool, leadsWindow: Bool, history: TitleBarHistory?,
                            isMaximized: Bool) -> some View {
        SplitPaneHeader(
            isFocused: isFocused,
            onFocus: { focusPane(pane) },
            onClose: { model.splits.closePane(pane.id) },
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
                    // A narrow pane's title takes the room of the harness's name, its mark staying.
                    TaskHeaderIdentity(session: session, actions: taskHeaderActions, compact: !isAtWindowTop,
                                       showsHarnessName: !isFolded, dragsByHarness: isAtWindowTop)
                        .id(session.id)
                } else {
                    HStack(spacing: 6) {
                        Text(L10n.string("New task"))
                            .font(.parity(.caption, weight: .medium, scale: interfaceScale))
                            .lineLimit(1)
                        // An empty pane is filled from the sidebar, the way a split's empty half is. The hint
                        // is what the pane says to do, so it reads in secondary text (docs/DESIGN_SYSTEM.md).
                        Text(L10n.string("Or choose a task in the sidebar"))
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(.secondary)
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
                        // The focused pane's header takes `⌘1`–`⌘4`, as the title bar does for one task.
                        registersShortcuts: isFocused,
                        onActivate: { focusPane(pane) },
                        find: workspace.conversationFind
                    )
                    .environment(\.taskKeyboardFocus, workspace.keyboardFocus)
                    .id(session.id)
                }
            }
        )
    }

    /// What a task's header offers, in the title bar for one task and in each split pane's header.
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
            servers: { model.resourceMonitor.servers(of: $0.id) },
            onOpenServer: openServer
        )
    }

    /// A task's server in a browser tab of the task, shown, with the keyboard on the page; in the default
    /// browser when the task has no room for another tab.
    private func openServer(_ session: SessionRecord, _ server: TaskServerPort) {
        let workspace = model.taskWorkspaces.state(for: session.id, initialSurface: model.initialTaskSurface)
        guard workspace.showServer(server) else {
            NSWorkspace.shared.open(server.url)
            return
        }
        workspace.keyboardFocus.move(to: .browser)
    }

    /// "Back to conversation": the task's panels close and the composer takes focus.
    private func returnToConversation(_ session: SessionRecord) {
        let workspace = model.taskWorkspaces.state(for: session.id)
        workspace.setPanels(TaskSurfaceNavigationProjection.closingAllPanels(workspace.panels))
        focusedTaskSurface = nil
        workspace.keyboardFocus.move(to: .chat)
    }

    private func paneAccessibilityValue(session: SessionRecord?, isFocused: Bool) -> String {
        var parts = [session?.title ?? L10n.string("New task")]
        if let session { parts.append(session.status.displayName) }
        if isFocused { parts.append(L10n.string("Focused")) }
        return parts.joined(separator: ", ")
    }

    private func focusPane(_ pane: SplitPane) {
        guard pane.id != model.splits.activeSplit?.focusedPaneID else { return }
        shellFocusBookmark = nil
        model.splits.focusPane(pane.id)
    }

    /// A sidebar row chosen: shown in the active tab, or with ⌘ held on the click in a new tab, as
    /// a browser opens a link.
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
        model.splits.activate(item)
        focusCurrentContent()
    }

    /// View › Back, ⌘[ and the mouse's back button outside a browser page. The scheduled tasks list or
    /// an archived task's conversation, which stand in for what the window shows, close first.
    /// Personal agents keep no task history.
    private var goBack: (() -> Void)? {
        let hasStandIn = schedulesWindow.isShowing || archivedReading != nil
        guard sidebarSection == .tasks, hasStandIn || model.splits.canGoBack else { return nil }
        return {
            shellFocusBookmark = nil
            if hasStandIn { closeStandIns() } else { model.splits.goBack() }
            focusCurrentContent()
        }
    }

    /// Back and Forward in the window's top row while tasks show (`TitleBarHistoryNavigation`); the mail,
    /// calendar and personal agents keep no task history and show none.
    private var titleBarHistory: TitleBarHistory? {
        guard sidebarSection == .tasks else { return nil }
        return TitleBarHistory(goBack: goBack, goForward: goForward)
    }

    private var goForward: (() -> Void)? {
        guard sidebarSection == .tasks, model.splits.canGoForward else { return nil }
        return {
            shellFocusBookmark = nil
            closeStandIns()
            model.splits.goForward()
            focusCurrentContent()
        }
    }

    /// A conversation's link to another task (`TaskLink`): that task, in a new tab on ⌘-click as a
    /// sidebar row opens, or where the link's menu chose (`place`), as the row's menu opens it; the side
    /// panel is that of `sidePanelOwnerID`, the task whose area shows the conversation. A conversation link
    /// (`conversation://<UUID>`) to one of `session`'s own Antigravity subagents opens it beside the task, as
    /// its row in the Agents card does; where the conversation is shown without the task's own side panel
    /// (`conversationOnly`: a side panel or side chat), the window shows the task first. A Codex thread Yardlet
    /// does not have opens in the Codex app; any other link to a task Yardlet does not have only beeps.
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

    /// A file's related task: its conversation where it last touched the file, in a new tab on ⌘-click
    /// as a sidebar row opens.
    private func openFileTask(_ item: FileTasks.Item) {
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
            openInNewTab(.session(item.id))
        } else {
            show(.session(item.id))
        }
        Task { await model.revealCall(item.callID, in: item.id) }
    }

    // MARK: - Tabs

    private func openInNewTab(_ item: WindowItem) {
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        model.splits.openInNewTab(item)
        focusCurrentContent()
    }

    private func selectTab(_ item: WindowItem) {
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        model.splits.selectTab(item)
        focusCurrentContent()
    }

    private func selectTab(offset: Int) {
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        model.splits.selectTab(offset: offset)
        focusCurrentContent()
    }

    private func closeTab(_ item: WindowItem? = nil) {
        shellFocusBookmark = nil
        model.splits.closeTab(item)
        focusCurrentContent()
    }

    private func newTab() {
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        model.splits.newTab()
        focusCurrentContent()
    }

    private var windowTabs: [WindowTab] {
        WindowTabProjection.tabs(model.splits.tabs, sessions: model.store.sessions, splits: model.splits.splits,
                                 details: model.taskAttentionDetails, shellBusy: model.shellBusySessionIDs)
    }

    private func placeDroppedTask(_ sessionID: UUID, beside paneID: UUID?, direction: SplitDirection) {
        guard sessionRecord(sessionID) != nil else { return }
        shellFocusBookmark = nil
        model.splits.place(
            sessionID,
            beside: paneID,
            direction: direction,
            pinned: sessionRecord(model.store.selectedSessionID)?.isPinned ?? false
        )
    }

    /// A sidebar row's "Open in Split View": beside the focused pane when there is room for another,
    /// else a beep; from the new-task screen, which has no pane to put it beside, the task is shown.
    private func openInSplitView(_ id: UUID) {
        guard sessionRecord(id) != nil else { return }
        guard model.splits.selection != .home else { return show(.session(id)) }
        let isShown = model.splits.activeSplit?.pane(hosting: id) != nil
        guard isShown || canSplit(.right) else { return NSSound.beep() }
        shellFocusBookmark = nil
        closeStandIns()
        guard model.splits.openInSplitView(id, pinned: sessionRecord(model.store.selectedSessionID)?.isPinned ?? false)
        else { return NSSound.beep() }
        focusCurrentContent()
    }

    private func splitFocusedPane(_ direction: SplitDirection) {
        shellFocusBookmark = nil
        model.splits.split(direction, pinned: sessionRecord(model.store.selectedSessionID)?.isPinned ?? false)
        homeKeyboardFocus.move(to: .chat)
    }

    /// The focused pane's size, read from the content area and the pane's share of the split.
    private var focusedPaneSize: CGSize? {
        guard contentSize != .zero else { return nil }
        // Below the header, which heads one task's content; a split view's panes have their own. The tab bar
        // stands outside the content.
        let headerHeight = model.splits.activeSplit != nil ? 0
            : showsWindowTabBar ? ParityTheme.areaHeaderHeight : ParityTheme.titleBarHeight
        let area = CGSize(width: contentSize.width, height: max(0, contentSize.height - headerHeight))
        guard let split = model.splits.activeSplit else { return area }
        // A pane shown alone has the whole area.
        if model.splits.maximizedPane != nil { return area }
        guard let frame = split.root.frames()[split.focusedPaneID] else { return nil }
        return CGSize(width: area.width * frame.width, height: area.height * frame.height)
    }

    private func canSplit(_ direction: SplitDirection) -> Bool {
        model.splits.canSplit && SplitLayoutMetrics.canSplit(focusedPaneSize, direction)
    }

    /// The moves a task's menus and the command palette offer: the sidebar's projects, in its order.
    private func projectMoveOptions(for session: SessionRecord) -> TaskProjectMove.Options {
        model.projectMoveOptions(for: session, visibleProjects: allVisibleGroups.compactMap(\.project))
    }

    /// Moves a task to a project, or back to Chats (nil). The shown task stays in sight: a
    /// collapsed project it moves into opens, as going to a task in one does.
    private func moveTask(_ session: SessionRecord, to project: Project?) {
        Task {
            guard await model.moveTask(session, to: project) != nil, let project,
                  model.store.selectedSessionID == session.id else { return }
            sidebarDisclosure.expand(SidebarProjection.disclosureKey(
                for: WorkspaceGroup(workspaceURL: project.primaryRoot, sessions: [], project: project)))
        }
    }

    /// Asks before making a chat a project of its own folder (`NewProjectSheet`): nothing is made
    /// until the person confirms its name and folders.
    private func makeProject(from session: SessionRecord) {
        rememberShellFocus()
        newProjectRequest = model.newProjectRequest(for: session)
    }

    /// Makes the project the New project sheet confirmed and moves the chat there
    /// (`AppModel.makeProject(from:name:additionalRoots:)`). The shown chat stays in sight, as a move keeps it.
    private func createProject(from session: SessionRecord, name: String, additionalRoots: [URL]) {
        Task {
            guard let project = await model.makeProject(from: session, name: name, additionalRoots: additionalRoots),
                  model.store.selectedSessionID == session.id else { return }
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
            splits: model.splits.splits,
            isFiltering: searchQuery != nil,
            disclosure: sidebarDisclosure.disclosure,
            selection: model.splits.selection,
            waiting: waitingSessionIDs,
            archivedParents: model.store.archivedParentIDs,
            state: sidebarState
        )
    }

    /// Tasks waiting on the person, which stay listed in a collapsed family.
    private var waitingSessionIDs: Set<UUID> {
        Set(model.store.sessions.lazy.filter {
            TaskAttentionProjection.waitingRequest(of: $0, detail: model.taskAttentionDetails[$0.id]) != nil
        }.map(\.id))
    }

    /// Pinned rows in sidebar order, whatever the search shows, for `⌃1`–`⌃9`.
    private func pinnedRows(_ lists: SidebarLists) -> [SidebarRow] {
        SidebarProjection.layout(
            visibleGroups: lists.groups,
            allGroups: lists.groups,
            chats: lists.chats,
            splits: model.splits.splits,
            isFiltering: false,
            archivedParents: model.store.archivedParentIDs
        ).pinned.flatMap(\.rowsWithChildren)
    }

    /// File › Refresh from the Claude App and Codex; nil while a pass runs.
    private var refreshFromOtherApps: (@MainActor () -> Void)? {
        guard !model.isFollowingSessionLists else { return nil }
        return { [model] in Task { await model.followSessionListsNow() } }
    }

    private func splitCommands(_ lists: SidebarLists) -> YardletSplitCommandSet {
        YardletSplitCommandSet(
            canSplitRight: sidebarSection == .tasks && canSplit(.right),
            canSplitDown: sidebarSection == .tasks && canSplit(.down),
            canClosePane: sidebarSection == .tasks && model.splits.canClosePane,
            pinnedRows: pinnedRows(lists).map { PinnedRowMenuItem(id: $0.id, title: $0.title) },
            selection: sidebarSection == .tasks ? model.splits.selection : .home,
            splitRight: { splitFocusedPane(.right) },
            splitDown: { splitFocusedPane(.down) },
            closePane: { model.splits.closePane() },
            dissolve: {
                if let split = model.splits.activeSplit { model.splits.dissolve(split.id) }
            },
            isSplitPinned: model.splits.activeSplit?.isPinned ?? false,
            renameSplit: {
                if let split = model.splits.activeSplit { presentSplitRename(split) }
            },
            togglePinnedSplit: {
                if let split = model.splits.activeSplit { model.splits.togglePinned(split.id) }
            },
            archiveSplit: {
                if let split = model.splits.activeSplit { presentSplitArchive(split) }
            },
            focusPane: { model.splits.moveFocus($0) },
            isPaneMaximized: isPaneMaximized,
            toggleMaximizedPane: toggleMaximizedPane,
            activate: activateRow,
            tabs: YardletTabCommandSet(
                canCloseTab: sidebarSection == .tasks && model.splits.canCloseTab,
                canReopenClosedTab: model.splits.canReopenClosedTab,
                newTab: newTab,
                closeTab: { closeTab() },
                selectNextTab: { selectTab(offset: 1) },
                selectPreviousTab: { selectTab(offset: -1) },
                reopenClosedTab: {
                    sidebarSection = .tasks
                    shellFocusBookmark = nil
                    model.splits.reopenClosedTab()
                    focusCurrentContent()
                }
            )
        )
    }

    /// The window's width once it is known, which narrows the sidebar so the content keeps its minimum.
    private var knownWindowWidth: CGFloat? {
        windowSize == .zero ? nil : windowSize.width
    }

    /// The sidebar's footer: the person on this Mac, and the app-wide places the account menu opens.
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
            refreshing: { [model] in model.isFollowingSessionLists },
            update: { [stagedUpdate, updateWait] in
                MenuBarMenu.UpdateLine(ready: stagedUpdate?.ready, isWaiting: updateWait?.isWaiting ?? false)
            },
            onSelect: openAccountMenuDestination
        )
    }

    /// Each item goes where its app menu or command palette item goes.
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
            isSidebarVisible.toggle()
        }
    }

    private func showArchivedTasks() {
        sidebarSection = .tasks
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            closeStandIns()
            isSidebarVisible = true
            isShowingArchivedTasks = true
        }
    }

    private func closeArchivedTasks() {
        isShowingArchivedTasks = false
        archivedSearchText = ""
        archivedReading = nil
    }

    /// An archived task's conversation, read-only in the window's item's place, as the Codex app opens
    /// an archived chat from its archive: read from the provider's own history, while the task stays
    /// archived (`AppModel.readArchivedConversation`).
    private func openArchivedTask(_ record: ArchivedSessionRecord) {
        guard archivedReading?.record.id != record.id else { return }
        let reading = ArchivedTaskReading(record: record)
        archivedReading = reading
        Task { await model.readArchivedConversation(reading) }
    }

    /// Unarchive under the archived conversation: the task comes back and the window shows it, its
    /// composer in the note's place, as the Codex app leaves its archive with the restored chat.
    private func unarchiveShownTask(_ record: ArchivedSessionRecord) {
        Task {
            await model.unarchive(record)
            guard model.store.sessions.contains(where: { $0.id == record.id }) else { return }
            closeArchivedTasks()
            activateTask(record.id)
        }
    }

    /// The Task menu follows the rows the sidebar lists, the same order arrow keys move through.
    /// While a sheet, alert, or the environment panel is up, the task commands wait for it.
    private func taskCommands(_ lists: SidebarLists) -> YardletTaskCommandSet {
        var targets = TaskCommandTargets()
        if !hasPresentedModal, sidebarSection == .tasks, let layout = lists.layout {
            targets = TaskCommandTargets.make(
                layout: sidebarActivity.map(\.layout) ?? layout,
                selection: schedulesWindow.isShowing ? .home : model.splits.selection,
                shownSession: schedulesWindow.isShowing ? nil : model.store.selectedSession,
                sidebarSessions: sidebarSessions,
                splits: model.splits.splits,
                details: model.taskAttentionDetails,
                shellBusy: model.shellBusySessionIDs
            )
        }
        var commands = YardletTaskCommandSet(
            targets: targets,
            isSidebarVisible: isSidebarVisible,
            activate: activateRow,
            toggleSidebar: toggleSidebar,
            isActivityShown: isActivityShown,
            toggleActivity: toggleActivity,
            togglePinned: { target in
                switch target {
                case let .split(id, _):
                    model.splits.togglePinned(id)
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
            commands.stop = stopShownTask
            commands.goBack = goBack
            commands.goForward = goForward
            commands.openModelMenu = sidebarSection == .tasks ? {
                let focus = model.store.selectedSessionID.map {
                    model.taskWorkspaces.state(for: $0, initialSurface: model.initialTaskSurface).keyboardFocus
                } ?? homeKeyboardFocus
                focus.move(to: .modelMenu)
            } : nil
        }
        return commands
    }

    /// View › Show/Hide side panel (⌘⌥B) and terminal (⌘J, and the Codex app's Control-`), and the
    /// command palette, for the shown task or the new-task screen: what the title bar's buttons do from
    /// the keyboard, so focus moves to what they show.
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

    /// Find searches the shown task's conversation (the focused pane in split view). It waits while
    /// a sheet or alert is up, like the Task menu.
    private var conversationFind: ConversationFindModel? {
        guard !hasPresentedModal, let id = commandTaskID else { return nil }
        return model.taskWorkspaces.state(for: id, initialSurface: model.initialTaskSurface).conversationFind
    }

    private func splitMembers(_ split: SplitGroup) -> [SessionRecord] {
        split.sessionIDs.compactMap(sessionRecord)
    }

    /// The name the split view's sidebar row shows.
    private func splitName(_ split: SplitGroup) -> String {
        split.customName ?? splitMembers(split).map(\.title).joined(separator: " + ")
    }

    private func presentSplitRename(_ split: SplitGroup) {
        rememberShellFocus()
        splitRenameTitle = split.customName ?? ""
        splitToRename = split
    }

    private func presentSplitArchive(_ split: SplitGroup) {
        rememberShellFocus()
        splitToArchive = split
    }

    /// How the task's subagent cards and background-task rows name their harness and model: in the
    /// composer's names, from the lists the harness last advertised for the task's account, and for
    /// a Codex task its thread's model, which a child thread spawned without one inherits.
    private func harnessModelNames(for session: SessionRecord) -> HarnessModelNames {
        HarnessModelNames(
            harness: session.harness,
            claude: model.modelCatalogs.claudeModels(for: session.connection),
            codex: model.modelCatalogs.codexModels(for: session.connection),
            threadModel: model.modelCatalogs.codexThreads[session.id]?.model
        )
    }

    /// A Codex task's open `/status` panel.
    private func codexStatusPanel(for session: SessionRecord) -> CodexStatusPanelState? {
        guard session.harness == .codex, let reading = model.codexStatusBySessionID[session.id] else { return nil }
        return CodexStatusPanelState(reading: reading, close: { model.closeCodexStatus(for: session) })
    }

    /// A Claude task's bash mode (`!`). Other harnesses have none, as their apps have none.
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

    /// - Parameters:
    ///   - homeReply: the home answers the task in its composer's place (`NewTaskHome`): the
    ///     composer's Escape and Tab and every send or answer go to the home too.
    ///   - focusedSurface: the focus of the title bar's panel buttons where the task has a view graph of
    ///     its own (`TaskSurfaceHost`); the window's otherwise.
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
            onShowCodexCapabilities: { presentHarnessSettings(session) },
            conversationActions: homeReply.map { hooks in
                conversationActions(for: session).replying(hooks, waitsBeyond: { requestID in
                    // Another request of the task still waits: the home stays on it.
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
        // A side chat's conversation draws no rail of its own.
        .environment(\.sessionRail, conversationOnly ? nil : sessionRailServices(for: session))
        .environment(\.simulatorPanel, conversationOnly ? nil : simulatorPanelServices)
        // While shown and detached, the conversation follows another app's writes, read-only.
        .task(id: "\(session.id)|\(model.isAttached(session.id))") {
            await model.followDetachedConversation(for: session)
        }
        // A task whose folder is gone says so above its composer, looked at when it is shown and when
        // the app comes to the front.
        .environment(\.taskFolderMissing, model.missingTaskFolders[session.id].map { missing in
            TaskFolderMissingNotice.local(missing, for: session, model: model) {
                NewTaskDestination.askForFolder(prompt: L10n.string("Continue"))
            }
        })
        .environment(\.taskAccountMove, model.accountSwitchesAfterTurn[session.id].map { connection in
            TaskAccountMoveNotice(accountName: model.accountChoice(harness: session.harness, connection: connection).title,
                                  waitsFor: AppModel.isWorking(session)
                                      ? .turn : model.accountMoveHolds[session.id]?.waitsFor ?? .backgroundWork,
                                  cancel: { model.cancelAccountSwitchAfterTurn(for: session.id) })
        })
        .task(id: "\(session.id)|\(model.missingTaskFolders[session.id]?.path ?? "")") {
            await model.refreshTaskFolder(session.id)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refreshTaskFolder(session.id) }
        }
        .disabled(model.isHeld(session, by: TaskBlocker.holdingOffActions))
        .environment(\.openURL, OpenURLAction { url in
            // A link to another task opens that task, as the Claude app and Codex open theirs.
            if let link = TaskLink(url) {
                openLinkedTask(link, url: url, from: session, conversationOnly: conversationOnly)
                return .handled
            }
            // A conversation link Yardlet cannot read names nothing another app opens either.
            if TaskLink.isConversation(url) {
                NSSound.beep()
                return .handled
            }
            // Any other anchor names a place in the message, not a file.
            if url.scheme == nil, url.path(percentEncoded: false).isEmpty { return .discarded }
            guard url.isFileURL || url.scheme == nil else { return .systemAction }
            // A folder opens in Finder, as the Codex app opens a folder link; an app or another package
            // is shown there rather than run.
            if let folder = WorkspaceFileLocation.folder(url, in: session.workspaceURL) {
                if NSWorkspace.shared.isFilePackage(atPath: folder.path(percentEncoded: false)) {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                } else {
                    NSWorkspace.shared.open(folder)
                }
                return .handled
            }
            let owner = model.taskWorkspaces.state(for: panelOwnerID(for: session, filePanelOwnerID: filePanelOwnerID))
            owner.files.open(url, in: session.workspaceURL)
            var panels = owner.panels
            panels.trailingSurfaceID = "files"
            owner.setPanels(panels)
            owner.keyboardFocus.move(to: .files)
            return .handled
        })
        // The menu of a link to another task also opens it beside this one: in a new tab, a split view, or
        // the side panel of the task whose area shows the conversation.
        .environment(\.conversationLinkPlaces, ConversationLinkPlaces(task: { link, url, place in
            openLinkedTask(link, url: url, from: session, conversationOnly: conversationOnly, place: place, sidePanelOwnerID: filePanelOwnerID ?? session.id)
        }))
        // A Codex suggested task's "Use suggestion" opens a new task holding its prompt.
        .environment(\.startSuggestedTask, { prompt in startSuggestedTask(prompt, from: session) })
        // An agent's suggested task (`spawn_task`) is a chip that starts it under this task, sends it
        // here, or lets the person choose what it starts with.
        .environment(\.taskSuggestionActions, taskSuggestionActions(for: session))
        // A schedule an agent created (`create_scheduled_task`) is a row whose Open shows it.
        .environment(\.scheduledTaskRowActions, scheduledTaskRowActions)
        // A setting an agent changed (`update_setting`) is a row whose Open shows its row in Settings.
        .environment(\.openSettings, { presentSettings($0) })
        // A `run_agent` card reads its subagent's live line and conversation, and stops it.
        .environment(\.agentRunActions, agentRunActions(for: session, opensInPanel: !conversationOnly))
        // A file change row's diff that is too long for the conversation continues here.
        .environment(\.openTaskChanges, {
            let owner = model.taskWorkspaces.state(for: panelOwnerID(for: session, filePanelOwnerID: filePanelOwnerID))
            var panels = owner.panels
            panels.trailingSurfaceID = TaskSurface.diff.rawValue
            owner.setPanels(panels)
            owner.keyboardFocus.move(to: .destination(for: .diff, panels: panels))
        })
        // A file's related tasks in the review and the files panel, each opening its conversation where it
        // touched the file, and that place, which the task's conversation goes to.
        .environment(\.fileTaskServices, FileTaskServices(
            currentTaskID: session.id, lookup: { await model.tasks(touching: $0) }, open: openFileTask))
        .environment(\.conversationPlace, model.conversationPlaceRequests[session.id].map { request in
            ConversationPlace(request: request, done: { model.finishConversationPlace(request, in: session.id) })
        })
        // The task's values above belong to its identity: as the window opens another task, the
        // outgoing task's views are not updated once more with the next task's values on the way out.
        .id(session.id)
    }

    /// The task whose side panel a conversation's file link or long diff opens in: the task whose panel
    /// shows the conversation (a side chat, another task's tab) when it has the same folder, else the
    /// conversation's own task, which the window then shows, since the panel's Files and Review read
    /// the panel's task's folder.
    private func panelOwnerID(for session: SessionRecord, filePanelOwnerID: UUID?) -> UUID {
        guard let ownerID = filePanelOwnerID, ownerID != session.id else { return session.id }
        if sessionRecord(ownerID)?.workspaceURL == session.workspaceURL { return ownerID }
        activateTask(session.id)
        return session.id
    }

    /// Other tasks' conversations in `owner`'s side panel: the tasks the sidebar lists, most recent
    /// first, each drawn as its own view draws it (`taskContent`, its conversation and composer).
    private func sidePanelTaskServices(for owner: SessionRecord) -> SidePanelTaskServices {
        SidePanelTaskServices(
            record: { id in id == owner.id ? nil : sessionRecord(id) },
            choices: { model.sidebarSessions.filter { $0.id != owner.id }.sorted { $0.updatedAt > $1.updatedAt } },
            projectName: { projects.displayName(for: $0) },
            tab: { session, onClose in AnyView(sidePanelTaskTab(session, ownerID: owner.id, onClose: onClose)) }
        )
    }

    /// Other tasks' conversations in the new-task screen's side panel, as in a task's.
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

    /// Another task's conversation as a tab in the side panel of `ownerID`, a task or the new-task
    /// screen. Showing it reads its saved conversation as hovering its sidebar row would
    /// (`prefetchSavedConversation`): nothing resumes, and a turn cut off by a restart that waits for
    /// the task to be opened keeps waiting. Seeing it marks it read, as a side chat does.
    private func sidePanelTaskTab(_ session: SessionRecord, ownerID: UUID,
                                  onClose: @escaping () -> Void) -> some View {
        let otherPane = model.splits.activeSplit?.pane(hosting: session.id)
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

    /// A sidebar row's "Open in Side Panel": its conversation as a tab in the side panel of the task
    /// the window shows (in a split view, the focused pane's), or of the new-task screen; a link's menu
    /// names the task whose area shows its conversation (`ownerID`). With neither shown, or for the
    /// task shown itself, there is nothing to put it beside.
    private func openInSidePanel(_ id: UUID, ownerID: UUID? = nil) {
        guard let ownerID = ownerID ?? panelOwnerID, ownerID != id,
              ownerID == TaskWorkspaceStore.draftID || sessionRecord(ownerID) != nil, sessionRecord(id) != nil
        else { return NSSound.beep() }
        let workspace = model.taskWorkspaces.state(for: ownerID)
        workspace.setPanels(TaskSurfaceNavigationProjection.showing(TaskSurfaceNavigationProjection.taskTabID(id),
                                                                   in: workspace.panels))
        workspace.keyboardFocus.move(to: .taskTab)
    }

    /// What a task's conversation can ask of the app model, bound to the task.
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
            forkCodexTurn: { turnID in
                Task { await model.branch(session, at: .turn(turnID)) }
            },
            branch: model.canBranch(session) ? { point in
                Task { await model.branch(session, at: point) }
            } : nil,
            implementCodexPlan: { plan in
                Task { await model.implementCodexPlan(plan, in: session) }
            },
            answerQuestion: { answer in
                Task { await model.submitCodex(CodexComposerDraft(inputs: [.text(answer)]), action: .automatic, to: session) }
            },
            answerQuestionWhileWorking: { answer in
                Task { await model.submitCodex(CodexComposerDraft(inputs: [.text(answer)]), action: .steer, to: session) }
            },
            rewind: ConversationRewindActions(
                beginCodexEdit: { model.beginCodexEdit($0, in: session) },
                beginClaudeEdit: { text in Task { await model.beginClaudeEdit(text, in: session) } },
                cancelEdit: { model.cancelConversationEdit(in: session) },
                loadFilePoints: { try await model.loadClaudeFilePoints(in: session) },
                previewFiles: { try await model.previewClaudeFiles(pointID: $0, in: session) },
                restoreFiles: { try await model.restoreClaudeFiles($0) }
            ),
            showHarnessSettings: { presentHarnessSettings(session) },
            signIn: signInRecovery(for: session),
            providerNotices: model.providerNotices(for: session),
            readSubtask: { activity in
                try await model.readClaudeSubtask(activityID: activity.id, from: session)
            },
            stopSubtask: { activity in
                try await model.stopClaudeSubtask(activityID: activity.id, from: session)
            },
            connectorViews: model.connectorViewHost(for: session.id)
        )
    }

    /// Yardlet's connectors as this task's composer lists them: each one's state in this task
    /// (`ConnectorCenter.state`, with what the harness was found to load itself), its switch, and
    /// "Reconnect".
    private func composerConnectors(for session: SessionRecord) -> ComposerConnectorEnvironment {
        let center = model.connectorCenter
        let scope = model.connectorScopeBySessionID[session.id] ?? ConnectorTaskScope(harness: session.harness)
        return ComposerConnectorEnvironment(
            records: center?.agentConnectors ?? [],
            taskState: { record in center?.state(of: record, inTask: session.id, scope: scope) ?? .on },
            standInServerNames: Set(scope.leftOutNativeServers.map(\.name)),
            setOn: center.map { center in { id, on in center.setConnector(id, on: on, inTask: session.id) } },
            // A service that needs the user's client or a new token is set up in Settings.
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

    /// What a task's composer can ask of the app model, bound to the task. Whether the task has a
    /// follow-up queue, which submit its drafts take, and where its controls read their choices
    /// comes from the composer's wiring; the queue's actions are the same for every provider.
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
            answerApproval: { allowing in model.answerOldestApproval(in: session.id, allowing: allowing) }
        )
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
                // A side chat's own composer has no Side command; the parent opens it.
                case .sideChat: openSideChat(for: session)
                default: Task { await model.runCodexComposerCommand(command, in: session) }
                }
            }
        }
        return actions
    }

    private var newTaskHome: some View { newTaskHome(takesDraftWorkspace: false) }

    /// The new-task screen in the tab that shows it, with the panels a task's screen has; the task it
    /// starts takes them over. An empty split pane shows the screen without them (13.47).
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
            recentSessions: Array(model.store.listedSessions.prefix(6)),
            projects: projects.visibleGroups(sessions: model.store.sessions).compactMap(\.project),
            draft: newTaskDraft,
            runtimeSelections: model.runtimeSelections,
            connections: model.connections,
            models: NewTaskModelSource(catalogs: model.modelCatalogs) {
                await model.refreshModelsIfStale(harness: $0, runtimeURL: $1, connection: $2, workspaceURL: $3)
            },
            accounts: NewTaskAccountSource(
                preview: { model.newTaskAccountPreview(harness: $0, model: $1) },
                pick: { await model.newTaskAccount(harness: $0, model: $1) }),
            onSelectSession: { activateTask($0.id) },
            onShowHarnesses: presentHarnesses,
            onManageAccounts: { presentAccounts($0) },
            onAddAccount: { presentAccounts($0, add: true) },
            onConnectAccount: { presentAccounts($0.harness, connect: $0) },
            onCreate: { submission in
                var submission = submission
                submission.takesDraftWorkspace = takesDraftWorkspace
                return try await model.createTask(submission)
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
                isShownElsewhere: { model.splits.activeSplit?.pane(hosting: $0) != nil },
                focus: { model.taskWorkspaces.state(for: $0).keyboardFocus.move(to: .chat) }),
            // A visual fixture's screen names nothing of this Mac's own disk, memory or heat.
            readMacConditions: model.usesVisualFixture
                ? { @Sendable in [] } : { @Sendable in await MacConditionReader.notices() }
        )
        // The lists read the pull requests the sidebar rows read.
        .environment(model.pullRequests)
        // A pane without a session keeps the shell's home focus path, not the focused task's.
        .environment(\.taskKeyboardFocus, homeKeyboardFocus)
        // Its nearly spent limits are the Usage lines' readings. With the usage band shown, an account is
        // read again once its reading is 15 minutes old, the span its pace needs between two readings; one
        // a menu, a list or a limit card made meanwhile is used instead.
        .task(id: model.tokenUsage.isEnabled) {
            await model.checkUsageAccounts()
            while model.tokenUsage.isEnabled, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(TokenUsagePace.span))
                guard !Task.isCancelled else { return }
                await model.checkUsageAccounts(policy: .ifOlderThan(TokenUsagePace.span))
            }
        }
    }

    /// The home's reading of the tasks (`AppModel.newTaskHomeActivity`), with what is this window's own: the
    /// notice line's limits, the usage band, the window's height, and Scheduled tasks and the calendar.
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

    /// Settings › Usage: the counts and limits the app reads anew in the page's body. A visual fixture
    /// shows none of this Mac's.
    private var settingsUsage: SettingsUsageContext? {
        guard !model.usesVisualFixture else { return nil }
        let model = model
        return SettingsUsageContext(
            overview: { model.tokenUsageOverview() }, isCounting: { model.tokenUsage.isEnabled },
            limitsCheckedAt: {
                MenuBarMenuProjection.limitAccounts(
                    choices: model.connections.menuBarUsageChoices(for: HarnessCatalog.builtIns.map(\.id)))
                    .compactMap(\.checkedAt).max()
            })
    }

    /// A task the home answers in its composer's place: its conversation and composer as a side-panel
    /// tab draws them, its saved conversation read as hovering its sidebar row would (nothing resumes,
    /// and a turn a restart cut off that waits for the task to be opened keeps waiting).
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

    /// The split view the tab shows: its sidebar row's name and actions, for its window tab.
    private var titleBarSplitTitle: SplitViewTitleMenu? {
        guard !schedulesWindow.isShowing, let split = model.splits.activeSplit else { return nil }
        return SplitViewTitleMenu(
            title: splitName(split),
            isPinned: split.isPinned,
            rename: { presentSplitRename(split) },
            togglePinned: { model.splits.togglePinned(split.id) },
            dissolve: { model.splits.dissolve(split.id) },
            archive: { presentSplitArchive(split) }
        )
    }

    /// The task the View menu's rail key, Find and the palette's task commands act on: the shown task
    /// (the focused pane's in a split view), none while scheduled tasks are shown in its place.
    private var commandTaskID: UUID? {
        schedulesWindow.isShowing || sidebarSection != .tasks ? nil : model.store.selectedSessionID
    }

    /// Task › Stop: the shown task's turn, as the composer's Stop and the palette's Stop stop it. Nil
    /// while that task does not run.
    private var stopShownTask: (() -> Void)? {
        guard commandTaskID != nil, let session = model.store.selectedSession,
              session.status == .running || session.status == .waitingForApproval else { return nil }
        return { Task { await model.interrupt(session) } }
    }

    /// The panels the View menu's ⌘J and ⌘⌥B, the palette and "Open in Side Panel" act on: the shown
    /// task's, or the new-task screen's while the tab shows it.
    private var panelOwnerID: UUID? {
        guard sidebarSection == .tasks else { return nil }
        if let commandTaskID { return commandTaskID }
        return !schedulesWindow.isShowing && model.splits.selection == .home ? TaskWorkspaceStore.draftID : nil
    }

    private func windowContent(_ lists: SidebarLists) -> some View {
        HStack(spacing: 0) {
                if isSidebarVisible, schedulesWindow.isShowing {
                    SidebarColumn(state: sidebarWidth, windowWidth: knownWindowWidth) {
                        VStack(spacing: 0) {
                            sidebarTitleBar
                            ScheduledTasksSidebar(model: model, state: schedulesWindow, onBack: closeStandIns,
                                                  actions: scheduleActions)
                        }
                    }
                } else if isSidebarVisible, isShowingArchivedTasks {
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
                } else if isSidebarVisible {
                    SidebarColumn(state: sidebarWidth, windowWidth: knownWindowWidth) {
                    VStack(spacing: 0) {
                    sidebarTitleBar
                    let layout = lists.layout ?? SidebarProjection.Layout()
                    TaskSidebar(
                        layout: layout,
                        allGroups: lists.groups,
                        isRestoring: model.isRestoringIndex,
                        selection: SidebarProjection.row(for: model.splits.selection, in: layout)
                            ?? model.splits.selection,
                        searchText: $searchText,
                        grouping: $sidebarGrouping,
                        onNewTask: showNewTask,
                        onShowSchedules: showSchedules,
                        section: sidebarSection,
                        isHomeSelected: sidebarSection == .tasks && model.splits.selection == .home,
                        onSelectSection: selectSection,
                        onActivate: activateRow,
                        onNewTaskInProject: { workspaceURL in
                            guard let project = projects.project(containingRoot: workspaceURL) else { return }
                            newTaskDraft.parentTask = nil
                            newTaskDraft.projectID = project.id
                            newTaskDraft.workspaceURL = project.primaryRoot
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
                            // A chat in a folder of the person's own nests a task in that folder.
                            let isChat = projects.isChat(session)
                                && (session.isMovedToChats || projects.isChatFolder(session.workspaceURL))
                            let project = model.project(for: session)
                            newTaskDraft.startNested(under: session, project: project, isChat: isChat)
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
                            togglePinned: { model.splits.togglePinned($0.id) },
                            rename: presentSplitRename,
                            dissolve: { model.splits.dissolve($0.id) },
                            archive: presentSplitArchive,
                            combine: { dropped, target in
                                shellFocusBookmark = nil
                                model.splits.combine(dropped, with: target, pinned: sessionRecord(target)?.isPinned ?? false)
                            },
                            add: { dropped, split in
                                shellFocusBookmark = nil
                                model.splits.add(dropped, to: split.id)
                            }
                        ),
                        accountMenu: accountMenu,
                        disclosure: sidebarDisclosure,
                        activity: sidebarSection == .tasks ? sidebarActivity : nil,
                        cloudItems: model.cloudItems,
                        onOpenCloudItem: openCloudItem,
                        onListAtTopChange: { atTop in
                            isSidebarListAtTop = atTop
                            holdSidebarOrder()
                        },
                        onPointerOverList: { isOver in
                            isPointerOverSidebarList = isOver
                            holdSidebarOrder()
                        },
                        place: sidebarListPlace
                    )
                    // A note from the sidebar's Feedback names the screen beside it.
                    .environment(\.yardletFeedbackSurface, model.splits.selection == .home ? .home : .localTask)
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
                    .onChange(of: model.splits.selection, initial: true) { holdSidebarOrder() }
                    }
                    }
                }

                Group {
                    if sidebarSection == .personalAgents {
                        VStack(spacing: 0) {
                            titleBar(for: nil, title: L10n.string("Personal agents"))
                            Rectangle().fill(ParityTheme.separator).frame(height: 1)
                            HStack(spacing: 0) {
                                PersonalAgentsListRail(center: personalAgents, accounts: personalAccounts,
                                                       accountID: $personalAccountID,
                                                       onAccounts: { presentSettings(.harnesses) },
                                                       onRefresh: reconnectPersonalAgents)
                                    .frame(width: knownWindowWidth.map { $0 < 1040 ? 188 : 208 } ?? 208)
                                Rectangle().fill(ParityTheme.separator).frame(width: 1)
                                PersonalAgentsContent(center: personalAgents,
                                                      accountTitle: personalAccounts.first { $0.id == personalAccountID }?.title,
                                                      onRetry: reconnectPersonalAgents,
                                                      onAccounts: { presentSettings(.harnesses) })
                            }
                        }
                    } else if sidebarSection == .mail {
                        // The thread's browser panel reaches the window's top, its tabs in the title bar's row.
                        MailWorkspace(center: model.mailbox, window: mailWindow, actions: mailActions,
                                      panel: model.mailbox.isEnabled ? model.taskWorkspaces.mail : nil,
                                      onNewMessage: {
                                          let mailbox = model.mailbox
                                          guard let account = mailWindow.mailbox.accountID.flatMap(mailbox.account)
                                              ?? mailbox.accounts.first else { return }
                                          mailWindow.write(.new, account: account)
                                      },
                                      onRefresh: { Task { await model.mailbox.refresh() } },
                                      googleAccountsMissingFromMail: model.connectorCenter?.googleAccountsMissingFromMailbox
                                          .compactMap(\.address) ?? [],
                                      onAddGoogleAccountsToMail: presentGoogleConnector)
                            .environment(\.taskAreaHeader, TaskAreaHeader(height: ParityTheme.titleBarHeight, isTitleBar: true,
                                                                          content: AnyView(titleBar(for: nil, title: L10n.string("Mail")))))
                    } else if sidebarSection == .calendar {
                        CalendarWorkspace(center: model.calendar, window: calendarWindow, schedules: model.scheduledTasks.schedules,
                                          titleBar: { AnyView(titleBar(for: nil, accessory: $0)) }, onOpenSchedule: showSchedule,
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
                                    .foregroundStyle(.secondary)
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
                        }
                        // A task unarchived or deleted meanwhile is no longer shown as archived.
                        .onChange(of: model.store.archivedSessions) { _, archived in
                            guard archived?.contains(where: { $0.id == archivedReading.record.id }) == false else { return }
                            self.archivedReading = nil
                        }
                    } else if schedulesWindow.isShowing {
                        VStack(spacing: 0) {
                            titleBar(for: nil)
                            ScheduledTasksMain(model: model, state: schedulesWindow, actions: scheduleActions,
                                               projectName: { projects.displayName(for: $0) })
                        }
                    } else {
                        VStack(spacing: 0) {
                            if showsWindowTabBar { windowTabBar }
                            windowItemContent
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { contentSize = $0 }
                                // The side panel's default width reads the window's height, as the Codex app's does.
                                .environment(\.taskWindowHeight, windowSize.height > 0 ? windowSize.height : nil)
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
            if isSidebarVisible, !schedulesWindow.isShowing, !isShowingArchivedTasks {
                SidebarHoverCardLayer(state: sidebarHoverCard)
            }
        }
        // The label that follows a window drag, over everything.
        .overlay { WindowDragPreviewLayer(drag: windowDrag) }
        .environment(\.windowDrag, windowDrag)
        .onAppear { windowDrag.perform = { subject, target in performWindowDrop(subject, on: target) } }
        // The window's buttons stay centred on the window's top row, the title bar's or the tab bar's.
        .background(WindowChromeAlignmentAnchor(rowHeight: windowTopRowHeight))
        .background { SessionRailStorage(state: sessionRail, tabsKnown: !model.isRestoringIndex, openTaskIDs: openTabTaskIDs) }
        .task(id: personalLoadKey) {
            if sidebarSection == .personalAgents { await connectPersonalAgents() }
            else { await personalAgents.disconnect() }
        }
        .onDisappear { Task { await personalAgents.disconnect() } }
        // The app's watch marks the dots with something new, and learns which dot this window shows.
        .environment(\.personalAgentWatch, model.personalAgentWatch)
        .environment(\.mailbox, model.mailbox)
        .environment(\.calendarCenter, model.calendar)
        .onChange(of: sidebarSection, initial: true) { _, section in
            model.mailbox.setVisible(section == .mail, window: windowID)
        }
        .onDisappear { model.mailbox.setVisible(false, window: windowID) }
        // A new mail's notification was clicked: this window shows its thread.
        .onChange(of: model.mailReveal, initial: true) { _, thread in
            guard let thread else { return }
            model.mailReveal = nil
            mailWindow.show(.allInboxes, in: model.mailbox)
            mailWindow.select(thread, in: model.mailbox)
            showMail()
        }
        // A window leaves the calendar when it is turned off.
        .onChange(of: model.calendar.isEnabled) { _, enabled in
            guard !enabled else { return }
            calendarWindow.reset()
            if sidebarSection == .calendar { selectSection(.tasks) }
        }
        // A window leaves the mailbox when it is turned off.
        .onChange(of: model.mailbox.accounts) { _, accounts in
            mailWindow.forgetAccounts(keeping: Set(accounts.map(\.id)))
        }
        .onChange(of: model.mailbox.isEnabled) { _, enabled in
            guard !enabled else { return }
            mailWindow.reset()
            if sidebarSection == .mail { selectSection(.tasks) }
        }
        .onAppear { personalAgents.watch = model.personalAgentWatch }
        // A dot's notification was clicked: this window shows it, and no other window does too.
        .onChange(of: model.personalAgentReveal, initial: true) { _, reveal in
            guard let reveal else { return }
            model.personalAgentReveal = nil
            revealPersonalAgent(reveal.agent, accountChoiceID: reveal.accountChoiceID)
        }
        // Only the task on screen is looked up, when it comes into view and while it stays.
        .onChange(of: model.pullRequestTargets(), initial: true) { _, targets in
            model.pullRequests.show(targets)
        }
    }

    /// The title bar's part over the sidebar.
    private var sidebarTitleBar: some View {
        TitleBarSidebarPart(
            isSidebarVisible: true,
            width: sidebarWidth.shown(inWindowWidth: knownWindowWidth),
            onToggleSidebar: toggleSidebar,
            onNewTask: showNewTask,
            activityToggle: ActivityViewToggle(
                isOn: isActivityShown,
                needsAttention: model.attentionBadgeCount > 0,
                toggle: toggleActivity
            ),
            height: windowTopRowHeight
        )
    }

    private func reportTaskSurface() {
        model.setShowsTasks(sidebarSection == .tasks, inWindow: windowID)
        if sidebarSection == .tasks, let current = model.store.selectedSessionID {
            Task { await model.store.markRead(id: current) }
        }
    }

    private var personalAccounts: [AccountChoice] { model.connections.choices(for: [.codex]) }

    private var personalLoadKey: String {
        guard sidebarSection == .personalAgents else { return "tasks" }
        return personalDraftKey + "|" + (model.runtimeSelections.knownURL(for: .codex)?.path() ?? "")
    }

    private var personalDraftKey: String {
        let home = personalAccounts.first { $0.id == personalAccountID }?.connection?.homePath
            ?? model.codexEnvironmentManager?.paths.nativeHomeURL.path()
            ?? CodexEnvironmentPaths.live().nativeHomeURL.path()
        return personalAccountID + "|" + home
    }

    private func connectPersonalAgents() async {
        guard sidebarSection == .personalAgents, !Task.isCancelled else { return }
        if let personalAgentReader {
            return await personalAgents.connect(sourceKey: personalLoadKey, makeClient: personalAgentReader)
        }
        guard let runtime = model.runtimeSelections.selectedURL(for: .codex) else {
            await personalAgents.disconnect()
            guard !Task.isCancelled else { return }
            personalAgents.showUnavailable(.runtimeUnavailable)
            return
        }
        guard let account = personalAccounts.first(where: { $0.id == personalAccountID }) else {
            if let first = personalAccounts.first { personalAccountID = first.id }
            return
        }
        let key = personalLoadKey
        await personalAgents.connect(sourceKey: key, draftSourceKey: personalDraftKey) {
            DotsService(executable: runtime, environmentManager: model.codexEnvironmentManager,
                        connection: account.connection)
        }
        // The account whose dots were just read is the one the app watches for new messages.
        guard !Task.isCancelled, personalAgents.sourceKey == key, personalAgents.hasLoaded, personalAgents.failure == nil else { return }
        model.notePersonalAgentsRead(accountChoiceID: account.id, hasAgents: !personalAgents.agents.isEmpty)
    }

    private func reconnectPersonalAgents() {
        if personalAgents.failure == .accountChanged { personalAgents.forgetReadings() }
        Task { await connectPersonalAgents() }
    }

    /// The title bar beside the sidebar for what the tab shows: `item` is the window's item the tab shows
    /// (the shown task or the new-task screen), nil for a screen in its place (scheduled tasks, restoring),
    /// which shows no task's header. Under the window's tab bar it is the item's header, a step down.
    private func titleBar(for item: WindowItem?, focusedSurface: FocusState<TaskSurface?>.Binding? = nil,
                          title: String? = nil, accessory: AnyView? = nil) -> IntegratedTitleBar {
        let session = item.flatMap { item -> SessionRecord? in
            guard case let .session(id) = item else { return nil }
            return sessionRecord(id)
        }
        return IntegratedTitleBar(
            session: session,
            isSidebarVisible: isSidebarVisible,
            isAttached: session.map { model.isAttached($0.id) } ?? false,
            showsSessionRail: false,
            onToggleSessionRail: { sessionRail.toggle(for: session?.id ?? model.store.selectedSessionID) },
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
            servers: { model.resourceMonitor.servers(of: $0.id) },
            onOpenServer: openServer,
            conversationFind: session.map {
                model.taskWorkspaces.state(for: $0.id, initialSurface: model.initialTaskSurface).conversationFind
            },
            draftPanels: item == .home ? taskPanelState : nil,
            isBelowTabBar: item != nil && showsWindowTabBar,
            title: title,
            accessory: accessory,
            history: titleBarHistory
        )
    }

    /// A task dragged onto the tab bar gets a tab of its own there, which shows.
    private func openInOwnTab(_ id: UUID, before: WindowItem?) {
        guard sessionRecord(id) != nil else { return }
        sidebarSection = .tasks
        shellFocusBookmark = nil
        closeStandIns()
        model.splits.openInOwnTab(id, before: before)
        focusCurrentContent()
    }

    /// Carries out a drag in the window (`WindowDragState`): a tab along the tab bar or a side panel's
    /// strip, a task beside a pane, a pane onto another's middle, a task onto the tab bar. Another task's
    /// conversation dragged out of a side panel leaves the panel for where it went.
    private func performWindowDrop(_ subject: WindowDragSubject, on target: WindowDropTarget) {
        let geometry = windowDrag.geometry
        switch target {
        case let .windowTabs(index):
            let before = geometry.windowTabs?.id(before: index) as? WindowItem
            if case let .windowTab(item) = subject {
                // The dragged tab shows, as Safari shows a tab once it is pressed.
                model.splits.moveTab(item, before: before)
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
            model.splits.swap(task, withPane: paneID)
        case let .panelTabs(owner, index):
            guard case let .panelTab(_, tab) = subject else { return }
            let before = geometry.panelStrips[owner]?.id(before: index) as? String
            let workspace = panelWorkspace(owner)
            // The dragged tab shows, as a dragged window tab does.
            let moved = TaskSurfaceNavigationProjection.movingTab(tab, before: before, in: workspace.panels)
            workspace.setPanels(TaskSurfaceNavigationProjection.showing(tab, in: moved))
        }
    }

    private func closeDraggedPanelTab(_ subject: WindowDragSubject) {
        guard case let .panelTab(owner, tab) = subject else { return }
        let workspace = panelWorkspace(owner)
        workspace.setPanels(TaskSurfaceNavigationProjection.closingTrailingTab(tab, in: workspace.panels))
    }

    /// The title bar as the header of the area that shows the tab's task or new-task screen.
    private func titleBarHeader(for item: WindowItem, focusedSurface: FocusState<TaskSurface?>.Binding? = nil) -> TaskAreaHeader {
        // Under the window's tab bar the header is a step down and no longer moves the window.
        TaskAreaHeader(height: showsWindowTabBar ? ParityTheme.areaHeaderHeight : ParityTheme.titleBarHeight,
                       isTitleBar: !showsWindowTabBar,
                       content: AnyView(titleBar(for: item, focusedSurface: focusedSurface)))
    }

    /// The title bar's rail button, the View menu and ⌃⌘I: the shown task's rail (the focused pane's
    /// in split view) goes away, or comes back beside the conversation or raised over it.
    private func toggleSessionRail() {
        sessionRail.toggle(for: model.store.selectedSessionID)
    }

    /// What the window gives a task's Simulator tab.
    private var simulatorPanelServices: SimulatorPanelServices {
        SimulatorPanelServices(center: model.simulators, screens: .shared,
                               taskTitle: { [model] id in model.store.sessions.first { $0.id == id }?.title },
                               approvals: model.simulatorTools.approvals,
                               installs: model.simulatorInstalls, openURL: { NSWorkspace.shared.open($0) },
                               handoffs: model.simulatorTools.handoffs)
    }

    /// What the window gives a task's rail.
    private func sessionRailServices(for session: SessionRecord) -> SessionRailServices {
        SessionRailServices(
            window: sessionRail,
            preferences: model.sessionRailPreferences,
            projectName: projects.displayName(for: session),
            instructionSources: { model.instructionSources(for: session) },
            account: { [connections = model.connections] in
                SessionRailAccount(choice: connections.choice(for: session.harness, connection: session.connection))
            },
            accountMenu: TaskAccountSwitch.supports(session.harness) ? .local(
                session: session, store: model.connections, runtimes: model.runtimeSelections,
                choose: { connection in Task { await model.chooseAccount(connection, for: session) } },
                manage: { presentAccounts(session.harness) }
            ) : nil,
            pullRequest: model.pullRequests.pullRequest(for: session.id),
            details: model.pullRequestDetails,
            generatedFiles: { model.generatedFilesBySessionID[session.id] ?? [] },
            agents: railAgentServices(for: session))
    }

    /// A `run_agent` card reads its subagent's live line and conversation, and stops it; its
    /// conversation opens beside the task, or in a sheet where the task's panels are not shown.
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

    /// What the rail's Agents, Background tasks and Preview cards read from the app for a task.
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

    /// The task's browser tab the agent drives in its running turn, and the page's title.
    private static func browserPreviewTab(for session: UUID) -> SessionRailBrowserTab? {
        guard MacBrowserHost.isAvailable, let id = BrowserAgentUse.shared.tabs[session],
              let tab = MacBrowserHost.shared.client.tabs(forSession: session).first(where: { $0.id == id })
        else { return nil }
        return SessionRailBrowserTab(tab: id, title: tab.title, key: tab.key)
    }

    /// What a child task's row in the Agents card answers for it, as its own conversation does: its
    /// requests, and a Codex question's answer into its running turn, or as its next message once the
    /// turn ended and it can start one.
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

    /// A child task's row in the Agents card: that task, in a new tab on ⌘-click as a sidebar row opens.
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
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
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
        .environment(\.taskKeyboardFocus, model.store.selectedSessionID.map { panelWorkspace($0).keyboardFocus }
            ?? homeKeyboardFocus)
        .frame(minWidth: 760, minHeight: 560)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
        .background(ParityTheme.canvas)
        .background(WindowInitialFocusReset().allowsHitTesting(false))
        .background(MouseNavigationMonitor(goBack: hasPresentedModal ? nil : goBack,
                                           goForward: hasPresentedModal ? nil : goForward))
        // Keep ordinary shell controls monochrome. Semantic status, links, and the primary send
        // action opt into Yardlet's accent explicitly at their point of use.
        .tint(Color.primary)
        // The model asks for a review target; the shell keeps where the keyboard was before the sheet takes it.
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
                codexEnvironmentManager: model.codexEnvironmentManager
            )
        }
        .sheet(isPresented: $isPresentingSettings, onDismiss: {
            settingsRoute = nil
            finishShellModal()
        }) {
            SettingsCenterView(
                size: SettingsCenterView.fittingSize(in: windowSize),
                initialSection: settingsRoute?.destination.section.rawValue ?? model.initialSettingsSection,
                destination: settingsRoute?.destination,
                notificationCenter: model.systemNotificationCenter,
                // The connectors the composers and the rail read (the app's own, unless a visual fixture
                // put its own in place).
                connectors: model.connectorCenter ?? MacAgentToolService.shared.connectors,
                vault: MacAgentToolService.shared.vault,
                accounts: SettingsAccountsContext(
                    runtimeSelections: model.runtimeSelections, connections: model.connections,
                    initialHarness: settingsRoute?.harness,
                    startsAddingAccount: settingsRoute?.startsAddingAccount ?? false,
                    harnessUsage: AccountHarnessScope.Usage(withTasks: Set(model.store.sessions.map(\.harness)),
                        chosenForNewTask: newTaskDraft.harness,
                        withSubagents: AccountHarnessScope.SubagentUse.harnesses(in: model.preferences)),
                    codexEnvironmentManager: model.codexEnvironmentManager,
                    localSessionUsage: selectedLocalSessionUsage,
                    tasksUsingAccount: { model.accountTasks(on: $0) },
                    moveTasks: { source, target in Task { await model.moveTasks(from: source, to: target) } },
                    fixtureSnapshots: accountFixtureSnapshots, fixtureLogin: accountFixtureLogin),
                remote: model.remoteControl,
                cliUpdates: model.cliUpdates,
                instructions: model.yardletInstructions,
                evaluation: model.routingEvaluation,
                usage: settingsUsage,
                lidHelper: model.lidSleepHelper,
                launchAtLogin: model.launchAtLogin
            )
            .onAppear { MacShortcutPreferences.shared.readSystemAssignments(pinned: pinnedRows(lists).map(\.title), menu: NSApp.mainMenu) }
        }
        .sheet(item: $connectorAddStart, onDismiss: finishShellModal) { start in
            if let center = model.connectorCenter {
                ConnectorAddSheet(center: center, start: start) { connectorAddStart = nil }
            }
        }
        .sheet(isPresented: $isPresentingCommandPalette, onDismiss: finishCommandPalette) {
            CommandPaletteView(items: commandPaletteItems, tasks: commandPaletteTasks, settings: commandPaletteSettings,
                               onSelect: { pendingCommand = $0 })
        }
        .sheet(isPresented: $isPresentingImport, onDismiss: finishShellModal) {
            ImportConversationSheet(model: model,
                projects: projects.visibleGroups(sessions: model.store.sessions).compactMap(\.project),
                initialWorkspace: newTaskDraft.workspaceURL,
                // The DEBUG history fixture opens on Codex's search; launches leave both nil.
                initialHarness: model.initialCodexHistoryQuery == nil ? nil : .codex,
                initialSearchTerm: model.initialCodexHistoryQuery,
                onDismiss: { isPresentingImport = false })
        }
        .sheet(isPresented: $isPresentingOtherAppImport, onDismiss: finishShellModal) {
            OtherAppImportSheet(model: model, onDismiss: { isPresentingOtherAppImport = false })
        }
        .focusedSceneValue(\.yardletSettingsPresented, modalBinding($isPresentingSettings))
        // Panels that link to their settings (the browser panel's menu) open Settings at the row.
        .environment(\.openSettings, { presentSettings($0) })
        .focusedSceneValue(\.yardletCommandPalettePresented, modalBinding($isPresentingCommandPalette))
        .focusedSceneValue(\.yardletImportPresented, modalBinding($isPresentingImport))
        .focusedSceneValue(\.yardletOtherAppImportPresented, modalBinding($isPresentingOtherAppImport))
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
            Task { await model.refreshVisibleProviderTitles() }
        }
        .onChange(of: model.store.selectedSessionID) { previous, current in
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
        // Only a window showing Tasks shows the selected task; coming back to them reads it.
        .onAppear(perform: reportTaskSurface)
        .onChange(of: sidebarSection) { _, _ in reportTaskSurface() }
        .onChange(of: searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { _, isEmpty in
            if isEmpty { searchMemo.clear() }
        }
        .onDisappear { model.setShowsTasks(false, inWindow: windowID) }
        // A notification led to a task archived since: the archived list is where it is restored.
        .onChange(of: model.archivedTasksRevealRequest) { _, _ in showArchivedTasks() }
        // ⌘, in another Mac's window shows this Mac's Settings here, in the first main window to see it.
        .onChange(of: model.isSettingsRequested, initial: true) { _, requested in
            guard requested, model.isSettingsRequested else { return }
            model.isSettingsRequested = false
            presentSettings()
        }
        .onChange(of: model.taskSurfaceRevealRequest) { _, _ in
            sidebarSection = .tasks
            shellFocusBookmark = nil
            closeStandIns()
            focusCurrentContent()
        }
        // A notification or the menu bar menu opens the window again once it was closed.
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
        .alert(L10n.string("Delete task?"), isPresented: Binding(
            get: { sessionToDelete != nil },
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
                Task { await model.archive(group.sessions) }
            }
        } message: {
            if let group = projectToArchive {
                Text(L10n.format("Archive project chats confirmation",
                                 group.displayName, group.sessions.count))
                if model.containsAttachedCodexTask(group.sessions) {
                    Text(L10n.string("Archive attached Codex tasks confirmation"))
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
                // Which tasks go, by name, as the agents' archive card lists them.
                Text(SidebarMergedNestedTasks.confirmationList(tasks.map(\.title)))
                if model.containsAttachedCodexTask(tasks) {
                    Text(L10n.string("Archive attached Codex tasks confirmation"))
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
                if let id = group.project?.id { projects.hide(id) }
                if newTaskDraft.workspaceURL?.standardizedFileURL == group.workspaceURL.standardizedFileURL {
                    newTaskDraft.workspaceURL = nil
                }
                if model.store.selectedSession?.workspaceURL == group.workspaceURL {
                    model.store.selectedSessionID = nil
                }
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
            TextField(L10n.string("Split view name"), text: $splitRenameTitle)
            Button(L10n.string("Cancel"), role: .cancel) { splitToRename = nil }
            Button(L10n.string("Save")) {
                guard let split = splitToRename else { return }
                splitToRename = nil
                model.splits.rename(split.id, to: splitRenameTitle)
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
                    .foregroundStyle(.red)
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
                isPresentingSettings = true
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

    private var accountFixtureSnapshots: [HarnessAccountSnapshot]? {
#if DEBUG
        if model.usesVisualFixture { return VisualFixtureScenario.harnessCenterSnapshots }
        guard CommandLine.arguments.contains("--ui-fixture=account")
                || CommandLine.arguments.contains("--ui-fixture=account-login") else { return nil }
        return VisualFixtureScenario.accountSnapshots
#else
        return nil
#endif
    }

    private var accountFixtureLogin: (HarnessKind, AccountInteractiveCommand)? {
#if DEBUG
        guard CommandLine.arguments.contains("--ui-fixture=account-login") else { return nil }
        return (
            .grokBuild,
            AccountInteractiveCommand(
                executableURL: URL(filePath: "/bin/sh"),
                arguments: [
                    "-c",
                    "printf 'Open https://example.com/device\\n'; "
                        + "printf 'Verification code: ABCD-EFGH\\n'; /bin/sleep 120"
                ],
                initialInput: nil
            )
        )
#else
        return nil
#endif
    }

    private var selectedLocalSessionUsage: LocalSessionUsageOverview? {
        guard let session = model.store.selectedSession else { return nil }
        return LocalSessionUsageProjection.overview(
            session: session,
            state: model.codexPresentationBySessionID[session.id]
        )
    }

    /// The window layer has no toolbar of its own, so the palette mirrors the Split View menu.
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
        if let split = model.splits.activeSplit {
            items.append(
                CommandPaletteItem(
                    id: "close-pane",
                    title: L10n.string("Close pane"),
                    subtitle: L10n.string("Take the task out of the split view; it keeps its own row."),
                    systemName: "rectangle.badge.xmark",
                    shortcut: MacShortcut.closePane.binding,
                    action: { model.splits.closePane() }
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
                        action: { model.splits.moveFocus(direction) }
                    )
                )
            }
            items.append(
                CommandPaletteItem(
                    id: "end-split",
                    title: L10n.string("End split view"),
                    subtitle: L10n.string("Return each task to its own sidebar row."),
                    systemName: "rectangle.split.2x1",
                    action: { model.splits.dissolve(split.id) }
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
                    action: { model.splits.togglePinned(split.id) }
                )
            )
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
        return items
    }

    /// The tasks ⌘K finds: those the sidebar lists, most recent first, without the one on screen, each
    /// opening as its sidebar row does.
    private var commandPaletteTasks: [CommandPaletteItem] {
        model.sidebarSessions
            .filter { $0.id != model.store.selectedSessionID }
            .sorted { $0.updatedAt > $1.updatedAt }
            .map { session in
                CommandPaletteItem(
                    id: "task-\(session.id)",
                    title: session.title,
                    subtitle: projects.displayName(for: session),
                    systemName: "text.bubble",
                    isTask: true,
                    action: { activateTask(session.id) }
                )
            }
    }

    /// The settings ⌘K finds, as Settings search finds them in this window, each opening its row in Settings.
    private func commandPaletteSettings(_ query: String) -> [CommandPaletteItem] {
        let context = model.settingsContext
        let settings = YardletSettingCatalog.all.compactMap { setting in setting.target(in: context).map { (setting, $0) } }
        // The sections the Settings sheet offers from the same objects.
        let sections = SettingsSection.available(
            hasAccounts: true, hasConnectors: true, hasVault: true, hasRemote: model.remoteControl != nil,
            hasYardletAccount: model.remoteControl?.relayURL != nil, hasCLIUpdates: model.cliUpdates != nil,
            hasInstructions: model.yardletInstructions != nil, hasUsage: settingsUsage != nil)
        let items = SettingsSearch.items(sections: sections, settings: settings, pageItems: SettingsSearch.pageItems)
        return SettingsSearch.results(query, in: items, limit: CommandPaletteSelection.settingLimit).map { item in
            CommandPaletteItem(id: "settings-\(item.id)", title: item.title,
                               subtitle: item.kind == .section ? L10n.string("Settings")
                                   : L10n.format("%@ › %@", L10n.string("Settings"), item.section.title),
                               systemName: item.section.systemName, isSetting: true,
                               action: { presentSettings(item.destination) })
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
                title: isSidebarVisible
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
                action: { confirmMissingFolderArchive(in: model.store.listedSessions) }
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
            // The new-task screen has no task for a rail.
            if commandTaskID != nil {
                panelItems.insert(CommandPaletteItem(
                    id: "toggle-session-rail",
                    title: sessionRail.toggleTitle(for: model.store.selectedSessionID),
                    subtitle: L10n.string("The task's environment, settings, context, changes and progress beside the conversation."),
                    systemName: TaskPanelSymbol.sessionRail,
                    shortcut: MacShortcut.toggleSessionRail.binding,
                    action: toggleSessionRail
                ), at: 0)
                if let session = model.store.selectedSession {
                    panelItems.append(.harnessSettings(for: session) { presentHarnessSettings(session) })
                }
            }
            items.insert(contentsOf: panelItems, at: min(3, items.count))
        }
        if let session = model.store.selectedSession {
            if session.status == .running || session.status == .waitingForApproval {
                // Task › Stop's words.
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
            // The palette lists commands, not submenus: one per project the task can move to.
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





extension HarnessKind {
    var shortDisplayName: String {
        HarnessCatalog.descriptor(for: self)?.shortName ?? displayName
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
