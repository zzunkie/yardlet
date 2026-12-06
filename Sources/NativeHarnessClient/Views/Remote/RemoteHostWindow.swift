import QuickLook
import SwiftUI
import YardletRemote

/// A window for another Mac's Yardlet (File › Connect to Mac…): one window per host, its title the host's
/// name and how it is connected. Its sidebar lists the host's projects and tasks with their marks, a task
/// opens in the app's own conversation view with the same request cards, and the composer sends through the
/// host's own paths (docs/REMOTE_PROTOCOL.md). This Mac's own tasks stay in their own window; nothing of
/// the host's is mixed into them.
struct RemoteHostWindow: View {
    static let sceneID = "remote-host"

    let hostID: String?
    let directory: RemoteHostDirectory
    var onOpenLocalSettings: RemoteLocalSettingsAction? = nil
    @State private var model: RemoteHostModel?

    var body: some View {
        Group {
            // A host removed meanwhile (from File › Connect to Mac…) leaves its window with nothing to show.
            if let model, directory.host(model.id) != nil {
                RemoteHostView(model: model, directory: directory)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "desktopcomputer.trianglebadge.exclamationmark")
                        .font(.system(size: 22))
                        .foregroundStyle(.tertiary)
                    Text(L10n.string("This Mac is no longer paired."))
                        .font(.callout.weight(.semibold))
                    Text(L10n.string("Pair it again from File › Connect to Mac…."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ParityTheme.canvas)
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        // ⌘, opens the host's Settings sheet in this window when the host offers it (§15.36), or this Mac's
        // Settings in its main window when connected to an older host.
        .focusedSceneValue(\.yardletSettingsPresented, Binding(get: { model?.showsSettings ?? false }, set: { requested in
            if requested {
                if let model, model.offersHostSettings {
                    model.openSettings()
                } else {
                    onOpenLocalSettings?()
                }
            } else {
                model?.closeSettings()
            }
        }))
        .background(RemoteHostWindowTag(hostID: hostID))
        .task(id: hostID) {
            model = hostID.flatMap(directory.model(for:))
        }
        // A closed window ends its connection; reopening it connects again.
        .onDisappear {
            if let hostID {
                Self.unregister(window: nil, forHostID: hostID)
                directory.close(hostID)
            }
        }
    }

    @MainActor
    private static let windowsByHostID = NSMapTable<NSString, NSWindow>.strongToWeakObjects()
    @MainActor
    private static var closeObserversByHostID: [String: any NSObjectProtocol] = [:]

    @MainActor
    static func register(window: NSWindow?, forHostID hostID: String?) {
        guard let hostID else { return }
        if let observer = closeObserversByHostID.removeValue(forKey: hostID) {
            NotificationCenter.default.removeObserver(observer)
        }
        if let window {
            window.identifier = windowIdentifier(hostID: hostID)
            windowsByHostID.setObject(window, forKey: hostID as NSString)
            closeObserversByHostID[hostID] = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: nil
            ) { [weak window] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        unregister(window: window, forHostID: hostID)
                    }
                } else {
                    Task { @MainActor in
                        unregister(window: window, forHostID: hostID)
                    }
                }
            }
        } else {
            windowsByHostID.removeObject(forKey: hostID as NSString)
        }
    }

    @MainActor
    static func unregister(window: NSWindow?, forHostID hostID: String?) {
        guard let hostID else { return }
        if window == nil || windowsByHostID.object(forKey: hostID as NSString) === window {
            windowsByHostID.removeObject(forKey: hostID as NSString)
            if let observer = closeObserversByHostID.removeValue(forKey: hostID) {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    static func windowIdentifier(hostID: String) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("\(Self.sceneID).\(hostID)")
    }

    /// Brings the host's open window forward by its host ID, out of the Dock if it was minimized.
    @MainActor
    @discardableResult
    static func bringForward(hostID: String?) -> NSWindow? {
        guard let hostID else { return nil }
        if let registered = windowsByHostID.object(forKey: hostID as NSString),
           !registered.isVisible, !registered.isMiniaturized {
            unregister(window: registered, forHostID: hostID)
        }
        let window = windowsByHostID.object(forKey: hostID as NSString)
            ?? NSApp.windows.first {
                $0.identifier == windowIdentifier(hostID: hostID)
                    && ($0.isVisible || $0.isMiniaturized)
                    && $0.canBecomeMain
            }
        guard let window, window.isVisible || window.isMiniaturized else { return nil }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return window
    }
}

/// Opens this Mac's own Settings in its main window, for ⌘, in a window whose host offers no Settings of its own. One
/// action from the app, always equal: the scene makes it again each time its body runs, and as a closure it was not
/// always found equal to the last one, so the window was evaluated again and published its Settings command again,
/// as the main window did with Install Update… (`YardletInstallUpdateAction`).
struct RemoteLocalSettingsAction: Equatable {
    let open: @MainActor () -> Void

    @MainActor func callAsFunction() { open() }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

/// Associates a `RemoteHostWindow` with its `NSWindow` by `hostID`, so two hosts with the same display
/// name still raise their own window when chosen from the menu bar or a notification.
private struct RemoteHostWindowTag: NSViewRepresentable {
    let hostID: String?

    func makeNSView(context: Context) -> TagView {
        let view = TagView()
        view.hostID = hostID
        return view
    }

    func updateNSView(_ nsView: TagView, context: Context) {
        nsView.hostID = hostID
    }

    final class TagView: NSView {
        var hostID: String? {
            didSet {
                if oldValue != hostID, let oldValue {
                    RemoteHostWindow.unregister(window: window, forHostID: oldValue)
                }
                if let hostID, let window {
                    RemoteHostWindow.register(window: window, forHostID: hostID)
                }
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil, let hostID, let window {
                RemoteHostWindow.unregister(window: window, forHostID: hostID)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let hostID, let window {
                RemoteHostWindow.register(window: window, forHostID: hostID)
            }
        }
    }
}

/// The window's content once its host is known, in this Mac's own window shell: the sidebar column with the title bar's
/// sidebar part (Hide sidebar, the activity view, New task), this Mac's own sidebar (`TaskSidebar`) listing the host's
/// projects and tasks as the host's sidebar does (`RemoteHostModel.sidebar`), and the host's task, new task or schedule
/// beside it. The Task and View menus act on it as on the local window, through the host's own paths.
struct RemoteHostView: View {
    let model: RemoteHostModel
    let directory: RemoteHostDirectory
    @State var drafts: RemoteComposerDrafts
    @State var shell = RemoteHostShell()
    @State private var windowWidth: CGFloat?
    /// How the task list groups its rows, as this Mac's own windows group theirs.
    @AppStorage(SidebarGrouping.defaultsKey, store: .yardlet) private var grouping = SidebarGrouping.project
    @State private var windowSize: CGSize = .zero
    /// Every row's place in the task list while the pointer is over it, as in this Mac's own windows
    /// (`SidebarOrderHold.holdAll`).
    @State private var sidebarOrderHold = SidebarOrderHold()
    @State private var isPointerOverSidebarList = false
    /// ⌘K, and the command chosen in it, carried out once the palette has closed (`RemoteCommandPalette`).
    @State private var isPresentingCommandPalette = false
    /// Where the keyboard was before Settings or the palette took it, given back when the sheet closes.
    @State private var sheetFocusBookmark: WindowFocusBookmark?
    @State private var pendingCommand: CommandPaletteItem?
    /// A drag of the window's tabs (`WindowDragState`).
    @State private var windowDrag: WindowDragState
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    init(model: RemoteHostModel, directory: RemoteHostDirectory, drafts: RemoteComposerDrafts = RemoteComposerDrafts(),
         shell: RemoteHostShell = RemoteHostShell(), windowDrag: WindowDragState = WindowDragState()) {
        self.model = model
        self.directory = directory
        _drafts = State(initialValue: drafts)
        _shell = State(initialValue: shell)
        _windowDrag = State(initialValue: windowDrag)
    }

    var body: some View {
        HStack(spacing: 0) {
            if shell.isSidebarVisible {
                SidebarColumn(state: shell.sidebarWidth, windowWidth: windowWidth) {
                    VStack(spacing: 0) {
                        TitleBarSidebarPart(
                            isSidebarVisible: true, width: shell.sidebarWidth.shown(inWindowWidth: windowWidth),
                            onToggleSidebar: toggleSidebar, onNewTask: showNewTask,
                            activityToggle: ActivityViewToggle(isOn: isActivityShown, needsAttention: needsAttention,
                                                               toggle: toggleActivity),
                            height: windowTopRowHeight)
                        if model.showsSchedules {
                            RemoteScheduleList(model: model)
                        } else {
                            sidebar
                        }
                    }
                }
            }
            VStack(spacing: 0) {
                // The window's tab bar, as the local window's, over the header of what the tab shows.
                if let tabs = tabStrip {
                    WindowTabBar(tabs: tabs, windowLead: shell.isSidebarVisible ? nil : AnyView(TitleBarSidebarPart(
                        isSidebarVisible: false, width: TitleBarSidebarPart.collapsedWidth,
                        onToggleSidebar: toggleSidebar, onNewTask: showNewTask,
                        height: ParityTheme.windowTabBarHeight)), history: titleBarHistory) {
                        WindowTabTitle(title: shownTaskID.flatMap { model.task($0.uuidString)?.title }
                                       ?? L10n.string("New task"))
                    }
                }
                detail
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ParityTheme.canvas)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: {
            windowSize = $0
            windowWidth = $0.width
        }
        // The title bar's row, or the tab bar's, is the window's top, as in the local window, with the window's
        // buttons centred on it.
        .background(WindowChromeAlignmentAnchor(rowHeight: windowTopRowHeight))
        .ignoresSafeArea(.container, edges: .top)
        // Ordinary controls stay monochrome, as in the local window; status, links and Send opt into the accent.
        .tint(Color.primary)
        // The sidebar's words and the home's desk read the host's calendar; the host's window lists no personal agents.
        .environment(\.calendarCenter, model.calendar)
        .environment(\.mailbox, model.mailbox)
        .environment(\.offersPersonalAgents, false)
        // The mailbox shown here has been seen; a window leaves the mailbox when the host turns it off.
        .onChange(of: showsMail, initial: true) { _, shown in model.mailbox.setVisible(shown, window: shell.id) }
        .onDisappear { model.mailbox.setVisible(false, window: shell.id) }
        .onChange(of: model.mailbox.accounts) { _, accounts in
            shell.mailWindow.forgetAccounts(keeping: Set(accounts.map(\.id)))
        }
        .onChange(of: model.mailbox.isEnabled) { _, enabled in
            guard !enabled else { return }
            shell.mailWindow.reset()
            if shell.section == .mail { shell.section = .tasks }
        }
        // A window leaves the calendar when the host turns it off.
        .onChange(of: model.calendar.isEnabled) { _, enabled in
            guard !enabled else { return }
            shell.calendarWindow.reset()
            if shell.section == .calendar { shell.section = .tasks }
        }
        .navigationTitle(model.name)
        .navigationSubtitle(RemoteConnectionText.line(model.connection))
        .modifier(RemotePresence(model: model))
        .modifier(RemoteTaskActionAlerts(model: model))
        .modifier(RemoteScheduleSheets(model: model))
        .onChange(of: model.showsSettings || isPresentingCommandPalette) { _, presented in
            if presented, sheetFocusBookmark == nil { sheetFocusBookmark = WindowFocusBookmark(window: NSApp.keyWindow) }
        }
        .sheet(isPresented: Binding(get: { model.showsSettings }, set: { if !$0 { model.closeSettings() } }),
               onDismiss: { restoreSheetFocus() }) {
            SettingsCenterView(
                size: SettingsCenterView.fittingSize(in: windowSize),
                initialSection: model.requestedSettingsSection,
                remoteHost: model
            )
        }
        .sheet(isPresented: $isPresentingCommandPalette, onDismiss: {
            let command = pendingCommand
            pendingCommand = nil
            // The chosen command runs after the keyboard is back where it was, so a command that moves it wins.
            restoreSheetFocus { command?.action() }
        }) {
            let palette = RemoteCommandPalette(model: model, commands: taskCommands, showsRail: shownRail)
            CommandPaletteView(items: palette.items, tasks: palette.tasks, onSelect: { pendingCommand = $0 })
        }
        .focusedSceneValue(\.yardletTaskCommands, taskCommands)
        .focusedSceneValue(\.yardletSplitCommands, splitCommands)
        // File › Search Tasks and Commands, off while the host's Settings sheet is up.
        .focusedSceneValue(\.yardletCommandPalettePresented, model.showsSettings ? nil : $isPresentingCommandPalette)
        .onChange(of: windowSelection) { old, new in
            shell.follow(new, from: old)
            shell.noteVisit(new, from: old)
            holdSidebarOrder()
        }
        // The mouse's back and forward buttons, as in the local window, while no sheet is up.
        .background(MouseNavigationMonitor(goBack: hasPresentedSheet ? nil : goBack,
                                           goForward: hasPresentedSheet ? nil : goForward))
        // A window tab dragged along the tab bar, and the label that follows it, as in the local window.
        .overlay { WindowDragPreviewLayer(drag: windowDrag) }
        .environment(\.windowDrag, windowDrag)
        .onAppear { windowDrag.perform = { subject, target in performWindowDrop(subject, on: target) } }
        // The footer's usage and accounts and the home's usage band follow the host while the window is open.
        // By the host, so a window that comes to show another host leaves the last one's following too.
        .task(id: model.id) { [model] in
            model.followHostSummary()
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3_600)) }
            model.unfollowHostSummary()
        }
        .background(RemoteDraftAutosave(draft: shownDraft, drafts: drafts))
        .onAppear { drafts.restore(from: model.cacheFolder) }
        .onChange(of: model.selection) { _, _ in drafts.save() }
        .onDisappear { drafts.save() }
    }

    /// Gives the keyboard back to where it was before a sheet, once AppKit has let go of the sheet's field editor,
    /// then does `then`.
    private func restoreSheetFocus(then: (() -> Void)? = nil) {
        let bookmark = sheetFocusBookmark
        DispatchQueue.main.async {
            if !model.showsSettings, !isPresentingCommandPalette, sheetFocusBookmark === bookmark {
                sheetFocusBookmark = nil
                bookmark?.restore()
            }
            then?()
        }
    }

    /// The draft the window shows: the task's, or the new task's.
    private var shownDraft: TaskComposerDraft {
        if case let .task(id) = model.selection { return drafts.draft(for: id) }
        return drafts.newTask
    }

    // MARK: Sidebar

    @ViewBuilder private var sidebar: some View {
        if model.showsArchive && model.taskActions {
            VStack(spacing: 0) {
                ArchivedTaskList(archived: model.archivedTasks, errorMessage: model.commandError,
                    restoringIDs: model.restoringArchived, searchText: $shell.archivedSearchText,
                    projectName: { model.archiveProjectNames[$0.id] ?? L10n.string("Chats") },
                    onBack: { model.showsArchive = false },
                    onUnarchive: { record in Task { await model.restoreTask(record) } }, showsWorkspace: false)
                if model.archiveCursor != nil {
                    Button(L10n.string("Load more")) { Task { await model.loadArchivedTasks(reset: false) } }
                        .disabled(model.readingArchive)
                }
            }.task { await model.loadArchivedTasks() }
        } else { taskSidebar }
    }

    /// The host's lists as the task list orders them: every task where it was while the pointer is over the list
    /// (`SidebarOrderHold`).
    private var listedSidebar: RemoteSidebarMirror {
        var mirror = model.sidebar
        mirror.groups = mirror.groups.map {
            WorkspaceGroup(workspaceURL: $0.workspaceURL, sessions: sidebarOrderHold.listing($0.sessions), project: $0.project)
        }
        mirror.chats = sidebarOrderHold.listing(mirror.chats)
        return mirror
    }

    /// Holds every row's place while the pointer is over the list, or lets them go.
    private func holdSidebarOrder() {
        let mirror = model.sidebar
        let state: ((SessionRecord) -> TaskAttentionState)? = grouping == .state
            ? { TaskAttentionProjection.state(of: $0, detail: mirror.details[$0.id]) } : nil
        guard isPointerOverSidebarList else {
            sidebarOrderHold.hold([], listing: mirror.sessions, state: state)
            return
        }
        sidebarOrderHold.holdAll(showing: Set(shownTaskID.map { [$0] } ?? []), listing: mirror.sessions, state: state)
    }

    private var taskSidebar: some View {
        let mirror = listedSidebar
        let layout = sidebarLayout(mirror)
        let activeSection: ShellSection = showsMail ? .mail : (showsCalendar ? .calendar : .tasks)
        return TaskSidebar(
            layout: layout,
            allGroups: mirror.groups,
            isRestoring: !model.hasSnapshot,
            selection: SidebarProjection.row(for: windowSelection, in: layout) ?? windowSelection,
            searchText: $shell.searchText,
            grouping: $grouping,
            onNewTask: showNewTask,
            onShowSchedules: model.offersSchedules ? { showSchedules() } : nil,
            section: activeSection,
            isHomeSelected: activeSection == .tasks && model.selection == .newTask,
            onSelectSection: model.offersHostCalendar || model.offersHostMail ? { selectSection($0) } : nil,
            onActivate: activateRow,
            onNewTaskInProject: { folder in showNewTaskInProject(mirror.projectIDs[folder.standardizedFileURL]) },
            projects: shell.projects,
            onEditProject: { _ in },
            onArchiveProjectChats: { model.archiveProject = $0 },
            onRemoveProject: { _ in },
            onTogglePinned: { session in model.send(.setPinned(taskID: session.id.uuidString, pinned: !session.isPinned)) },
            onArchive: { session in model.send(.archiveTask(taskID: session.id.uuidString)) },
            onDelete: model.taskActions ? { model.deleteTask = $0 } : nil,
            onRename: model.taskActions ? { model.renameTitle = $0.title; model.renameTask = $0 } : nil,
            onChooseAccount: model.chooseTaskAccount,
            onMarkRead: { session in model.send(.markRead(taskID: session.id.uuidString)) },
            onMarkUnread: model.taskActions ? { model.taskAction($0, .init(.markUnread)) } : nil,
            onMoveToProject: model.taskActions ? { model.taskAction($0, .init(.move, value: $1?.id.uuidString)) } : nil,
            onNest: model.taskActions ? { task, parent in model.send(.taskAction(taskID: task.uuidString, action: .init(.nest, value: parent?.uuidString))) } : nil,
            managesProjects: false,
            onRemoteProjectPin: model.taskActions ? { group in
                if let project = group.project { model.send(.projectAction(projectID: project.id.uuidString, pinned: !project.isPinned, archive: false)) }
            } : nil,
            canArchiveRemoteProject: model.taskActions,
            remoteProjectMoveOptions: model.projectMoveOptions,
            footer: AnyView(RemoteHostFooter(model: model, directory: directory, onShowArchivedTasks: showArchivedTasks)),
            disclosure: shell.disclosure,
            activity: activeSection == .tasks ? activity(mirror) : nil,
            onPointerOverList: { isOver in
                isPointerOverSidebarList = isOver
                holdSidebarOrder()
            }
        )
        .environment(\.taskAttentionDetails, mirror.details)
        .environment(\.openWindowItemInNewTab, WindowItemNewTabAction(open: { openInNewTab($0, before: nil) }))
    }

    /// The host's lists as the local sidebar lays them out, filtered by the search on titles and project names (a
    /// conversation's words stay on the host).
    private func sidebarLayout(_ mirror: RemoteSidebarMirror) -> SidebarProjection.Layout {
        let query = shell.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = Dictionary(mirror.groups.map { ($0.workspaceURL, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        return SidebarProjection.layout(
            visibleGroups: query.isEmpty ? mirror.groups
                : TaskNavigationProjection.filteredGroups(in: mirror.groups, query: query, projectNames: names),
            allGroups: mirror.groups,
            chats: query.isEmpty ? mirror.chats : TaskNavigationProjection.filteredSessions(mirror.chats, query: query),
            allChats: mirror.chats,
            splits: [],
            isFiltering: !query.isEmpty,
            disclosure: shell.disclosure.disclosure,
            selection: windowSelection,
            waiting: Set(mirror.sessions.filter {
                TaskAttentionProjection.waitingRequest(of: $0, detail: mirror.details[$0.id]) != nil
            }.map(\.id)),
            state: grouping == .state ? { [held = sidebarOrderHold.heldStates] in
                held[$0.id] ?? TaskAttentionProjection.state(of: $0, detail: mirror.details[$0.id])
            } : nil)
    }

    /// The activity view's list while it is on: the host's tasks that need the person or work, in attention order.
    private func activity(_ mirror: RemoteSidebarMirror) -> SidebarActivity? {
        guard shell.isShowingActivity else { return nil }
        let query = shell.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let listed = TaskAttentionProjection.activityList(in: mirror.sessions, details: mirror.details, kept: shell.activityPlaces)
        let names = Dictionary(mirror.groups.flatMap { group in group.sessions.map { ($0.id, group.displayName) } },
                               uniquingKeysWith: { first, _ in first })
        return SidebarActivity(
            sessions: query.isEmpty ? listed : TaskNavigationProjection.filteredSessions(listed, query: query),
            selectedSessionID: shownTaskID,
            subtitle: { names[$0.id] ?? L10n.string("Chats") },
            onMarkAllRead: {
                for session in mirror.sessions where session.hasUnreadUpdate {
                    model.send(.markRead(taskID: session.id.uuidString))
                }
            })
    }

    private var needsAttention: Bool {
        model.attentionBadgeCount > 0
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if showsCalendar {
            calendarDetail
        } else if showsMail {
            mailDetail
        } else {
            taskDetail
        }
    }

    @ViewBuilder
    private var taskDetail: some View {
        switch model.selection {
        case let .task(taskID):
            if let conversation = model.conversations[taskID] {
                RemoteTaskView(model: model, conversation: conversation, draft: drafts.draft(for: taskID),
                               editing: Binding(get: { drafts.edits[taskID] }, set: { drafts.edits[taskID] = $0 }),
                               titleBar: titleBar, find: drafts.find(for: taskID),
                               readingPosition: drafts.readingPosition(for: taskID), renderState: drafts.renderState(for: taskID),
                               showsRail: Binding(get: { shell.showsRail(taskID) }, set: { shell.setShowsRail($0, for: taskID) }),
                               railFolds: $shell.railFolds, railPreferences: shell.railPreferences,
                               panels: Binding(get: { shell.panels[taskID] ?? .init() }, set: { shell.panels[taskID] = $0 }),
                               layout: $shell.workspaceLayout,
                               review: Binding(get: { shell.reviews[taskID] ?? .init() }, set: { shell.reviews[taskID] = $0 }))
                    .id(taskID)
                    .onAppear { shell.noteRailShown(taskID) }
            }
        case .newTask:
            // The new task draws its refusals under its own composer.
            plainDetail(showsRefusal: false) {
                RemoteNewTaskView(model: model, draft: drafts.newTask, chosenProjectID: $drafts.newTaskProjectID,
                                  onOpenEvent: showEvent, onOpenSchedule: openHostSchedule)
            }
        case let .schedule(id):
            plainDetail {
                if let schedule = model.schedules.schedule(id) {
                    RemoteScheduleDetail(model: model, schedule: schedule)
                } else {
                    schedulePlaceholder
                }
            }
        case .none where model.showsSchedules:
            plainDetail { schedulePlaceholder }
        case .none:
            plainDetail {
                VStack(spacing: 10) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(.tertiary)
                    Text(model.hasSnapshot ? L10n.format("Choose a task on %@, or start a new one.", model.name)
                                           : L10n.format("Connecting to %@…", model.name))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if model.hasSnapshot, model.newTask != nil {
                        Button(L10n.string("New task")) { model.select(.newTask) }
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// A detail with nothing to name in the title bar: the bar's row over it, then the connection's line and what the
    /// host refused last (a schedule's Run now, Pause or Delete, or a sidebar action taken from here).
    private func plainDetail(showsRefusal: Bool = true, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            // Under the window's tab bar there is nothing to name in a row of its own.
            if titleBar.tabs == nil {
                RemoteTitleBar(context: titleBar) { WindowDragRegion().frame(maxWidth: .infinity) }
            }
            RemoteConnectionBanner(model: model, directory: directory)
            if showsRefusal, let error = model.commandError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            content()
        }
    }

    var titleBarContext: RemoteTitleBarContext { titleBar }

    private var titleBar: RemoteTitleBarContext {
        RemoteTitleBarContext(isSidebarVisible: shell.isSidebarVisible, toggleSidebar: toggleSidebar, newTask: showNewTask,
                              banner: AnyView(RemoteConnectionBanner(model: model, directory: directory)),
                              tabs: tabStrip, history: titleBarHistory,
                              openInNewTab: { openInNewTab($0, before: nil) })
    }

    // MARK: History

    /// Back and Forward in the window's top row while the host's tasks show (`TitleBarHistoryNavigation`), as in the
    /// local window; the mail and calendar keep no task history and show none.
    private var titleBarHistory: TitleBarHistory? {
        guard !showsMail, !showsCalendar else { return nil }
        return TitleBarHistory(goBack: goBack, goForward: goForward)
    }

    /// Whether Back or Forward can show `item`: a task the host still lists, or the home while the host offers it.
    private func isVisitable(_ item: WindowItem) -> Bool {
        switch item {
        case let .session(id): model.task(id.uuidString) != nil
        case .home: model.newTask != nil
        case .split: false
        }
    }

    /// View › Back, ⌘[ and the mouse's back button. The scheduled tasks list, which stands in for what the window
    /// shows, closes first.
    private var goBack: (() -> Void)? {
        guard !showsMail, !showsCalendar else { return nil }
        let closesSchedules = model.showsSchedules
        guard closesSchedules || shell.canGoBack(from: windowSelection, isVisitable: isVisitable) else { return nil }
        return {
            if closesSchedules {
                model.showsSchedules = false
                // The list closes alone over a task or the home it was opened from; a schedule it showed goes back.
                switch model.selection {
                case .task, .newTask: return
                case .none, .schedule: break
                }
            }
            if let item = shell.goBack(from: windowSelection, isVisitable: isVisitable) {
                activate(item)
            } else {
                showNewTask()
            }
        }
    }

    private var goForward: (() -> Void)? {
        guard !showsMail, !showsCalendar, shell.canGoForward(from: windowSelection, isVisitable: isVisitable) else { return nil }
        return {
            model.showsSchedules = false
            if let item = shell.goForward(from: windowSelection, isVisitable: isVisitable) { activate(item) }
        }
    }

    /// Settings or the command palette is up, which the mouse's buttons leave alone.
    private var hasPresentedSheet: Bool { model.showsSettings || isPresentingCommandPalette }

    // MARK: Dragging

    /// A tab dragged along the tab bar moves there and shows, as in the local window (`MainWindow.performWindowDrop`).
    /// Another task dropped on the bar opens in a tab of its own; the host's window has no split view to drop beside.
    private func performWindowDrop(_ subject: WindowDragSubject, on target: WindowDropTarget) {
        guard case let .windowTabs(index) = target else { return }
        let before = windowDrag.geometry.windowTabs?.id(before: index) as? WindowItem
        if case let .windowTab(item) = subject {
            shell.moveTab(item, before: before)
            activate(item)
        } else if let task = subject.task, model.task(task.uuidString) != nil {
            openInNewTab(.session(task), before: before)
        }
    }

    /// The window's top row: the tab bar's once there are two tabs or more, otherwise the title bar's.
    private var windowTopRowHeight: CGFloat {
        tabStrip == nil ? ParityTheme.titleBarHeight : ParityTheme.windowTabBarHeight
    }

    // MARK: Tabs

    /// The window's tabs once there are two or more, drawn by the local window's tab bar.
    private var tabStrip: TitleBarTabs? {
        // Over the host's tasks only, as the local window's: the mailbox, the calendar and the schedules take their place.
        guard shell.tabs.count > 1, !showsMail, !showsCalendar, !model.showsSchedules else { return nil }
        let mirror = model.sidebar
        return TitleBarTabs(
            tabs: WindowTabProjection.tabs(shell.tabs, sessions: mirror.sessions, splits: [], details: mirror.details),
            selection: windowSelection, onSelect: activate, onClose: closeTab, onCloseOthers: closeOtherTabs,
            onNewTab: newTab, onOpenTask: { id, before in openInNewTab(.session(id), before: before) })
    }

    private func newTab() { openInNewTab(.home, before: nil) }

    /// Opens `item` in a tab of its own, before `before` or after the shown one, and shows it.
    private func openInNewTab(_ item: WindowItem, before: WindowItem?) {
        if shell.tabs.isEmpty { shell.tabs = [windowSelection] }
        shell.tabs.removeAll { $0 == item && $0 != windowSelection }
        if !shell.tabs.contains(item) {
            let index = before.flatMap { shell.tabs.firstIndex(of: $0) }
                ?? shell.tabs.firstIndex(of: windowSelection).map { $0 + 1 } ?? shell.tabs.endIndex
            shell.tabs.insert(item, at: index)
        }
        activate(item)
    }

    private func closeTab(_ item: WindowItem) {
        guard shell.tabs.count > 1, let index = shell.tabs.firstIndex(of: item) else { return }
        shell.tabs.remove(at: index)
        shell.closedTabs.append(item)
        if item == windowSelection { activate(shell.tabs[min(index, shell.tabs.count - 1)]) }
        if shell.tabs.count == 1 { shell.tabs = [] }
    }

    private func closeOtherTabs(_ item: WindowItem) {
        shell.closedTabs += shell.tabs.filter { $0 != item }
        shell.tabs = []
        activate(item)
    }

    private func selectTab(by offset: Int) {
        guard let index = shell.tabs.firstIndex(of: windowSelection), !shell.tabs.isEmpty else { return }
        activate(shell.tabs[(index + offset + shell.tabs.count) % shell.tabs.count])
    }

    /// The File and Window menus' tab commands, and ⌃1–⌃9 for the pinned rows, as the local window offers them.
    private var splitCommands: YardletSplitCommandSet {
        var commands = YardletSplitCommandSet()
        commands.selection = windowSelection
        commands.pinnedRows = sidebarLayout(model.sidebar).rows.filter(\.isPinned).prefix(9).compactMap { row in
            guard case let .session(session) = row.content else { return nil }
            return PinnedRowMenuItem(id: row.id, title: session.title)
        }
        commands.activate = activate
        commands.tabs.canCloseTab = tabStrip != nil
        commands.tabs.canReopenClosedTab = !shell.closedTabs.isEmpty
        commands.tabs.newTab = newTab
        commands.tabs.closeTab = { closeTab(windowSelection) }
        commands.tabs.selectNextTab = { selectTab(by: 1) }
        commands.tabs.selectPreviousTab = { selectTab(by: -1) }
        commands.tabs.reopenClosedTab = {
            guard let item = shell.closedTabs.popLast() else { return }
            openInNewTab(item, before: nil)
        }
        return commands
    }

    // MARK: Actions

    /// What the window shows, as the local window's selection: the host's task, or the home for the rest.
    private var windowSelection: WindowItem {
        if case let .task(id) = model.selection, let uuid = UUID(uuidString: id) { return .session(uuid) }
        return .home
    }

    /// The host's task the window shows.
    /// Whether the shown task's rail is on, for the command palette's words.
    private var shownRail: Bool {
        if case let .task(taskID) = model.selection { return shell.showsRail(taskID) }
        return shell.defaultShowsRail
    }

    private var shownTaskID: UUID? {
        if case let .session(id) = windowSelection { return id }
        return nil
    }

    private func activate(_ item: WindowItem) {
        shell.section = .tasks
        switch item {
        case let .session(id): model.select(.task(id.uuidString))
        case .home: showNewTask()
        case .split: break
        }
    }

    /// A sidebar row chosen: shown in the window, or with ⌘ held on the click in a new tab, as the local window's row
    /// opens and a browser opens a link.
    private func activateRow(_ item: WindowItem) {
        if RemoteHostView.isCommandClick(NSApp.currentEvent) { return openInNewTab(item, before: nil) }
        activate(item)
    }

    /// A click with ⌘ held, which opens a task or link in a new tab.
    static func isCommandClick(_ event: NSEvent?) -> Bool {
        guard let event else { return false }
        return event.modifierFlags.contains(.command) && [.leftMouseDown, .leftMouseUp].contains(event.type)
    }

    func showHome() { showNewTask() }

    func showHostSchedules() { showSchedules() }

    private func showNewTask() {
        guard model.newTask != nil else { return }
        shell.section = .tasks
        model.select(.newTask)
    }

    /// New task in a project, from its row: the new task screen with the project chosen.
    private func showNewTaskInProject(_ projectID: String?) {
        drafts.newTaskProjectID = projectID
        showNewTask()
    }

    private func showSchedules() {
        shell.section = .tasks
        model.showsArchive = false
        model.showsSchedules = true
        model.schedules.load()
    }

    func showArchivedTasks() {
        guard model.taskActions else { return }
        shell.section = .tasks
        model.showsSchedules = false
        shell.isSidebarVisible = true
        model.showsArchive = true
    }

    /// Opens or closes the shown task's side panel or terminal, as its title bar's buttons do.
    private func togglePanel(_ taskID: String, _ targetID: String) {
        shell.panels[taskID] = TaskSurfaceNavigationProjection.toggledPanelState(
            current: shell.panels[taskID] ?? .init(), targetID: targetID, terminalLocation: TerminalLocation.current())
    }

    private func toggleSidebar() {
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) { shell.isSidebarVisible.toggle() }
    }

    /// Whether the sidebar shows the activity view: the scheduled tasks, archive, Mail and Calendar show in its place while it stays on.
    private var isActivityShown: Bool {
        shell.isSidebarVisible && shell.isShowingActivity && !model.showsSchedules && !model.showsArchive && !showsMail && !showsCalendar
    }

    /// Turns the activity view on, keeping where its tasks are listed while it stays on, or off while it shows.
    /// Over the scheduled tasks, archive, Mail, Calendar, or with the sidebar hidden, it shows it.
    private func toggleActivity() {
        let wasShown = isActivityShown
        model.showsSchedules = false
        model.showsArchive = false
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            if wasShown {
                shell.isShowingActivity = false
                shell.activityPlaces = [:]
            } else {
                let mirror = model.sidebar
                shell.section = .tasks
                shell.activityPlaces = TaskAttentionProjection.places(
                    of: mirror.sessions, details: mirror.details, kept: shell.isShowingActivity ? shell.activityPlaces : [:])
                shell.isShowingActivity = true
                shell.isSidebarVisible = true
            }
        }
    }

    /// The Task and View menus' commands for this window: what they act on read from the host's lists as the local
    /// window reads its own (`TaskCommandTargets`), carried out through the host. Actions an older host does not
    /// advertise stay dimmed; the panels are the host's.
    private var taskCommands: YardletTaskCommandSet {
        let showingTasks = !showsMail && !showsCalendar
        let mirror = model.sidebar
        let layout = sidebarLayout(mirror)
        let activity = showingTasks ? activity(mirror) : nil
        let shown = showingTasks ? shownTaskID.flatMap { id in mirror.sessions.first { $0.id == id } } : nil
        var targets = TaskCommandTargets()
        if showingTasks {
            targets = TaskCommandTargets.make(
                layout: activity?.layout ?? layout, selection: activity?.selection ?? windowSelection, shownSession: shown,
                sidebarSessions: mirror.sessions, splits: [], details: mirror.details)
            if !model.taskActions { targets.markUnread = nil }
        }
        var commands = YardletTaskCommandSet()
        commands.targets = targets
        commands.isSidebarVisible = shell.isSidebarVisible
        commands.activate = activate
        commands.toggleSidebar = toggleSidebar
        commands.isActivityShown = isActivityShown
        commands.toggleActivity = toggleActivity
        if let shown, shown.status == .running || shown.status == .waitingForApproval {
            commands.stop = { model.send(.stopTurn(taskID: shown.id.uuidString)) }
        }
        commands.togglePinned = { target in
            if case let .session(id, isPinned) = target { model.send(.setPinned(taskID: id.uuidString, pinned: !isPinned)) }
        }
        commands.archive = { id in model.send(.archiveTask(taskID: id.uuidString)) }
        commands.shownTaskID = showingTasks ? shownTaskID : nil
        if showingTasks, case let .task(taskID) = model.selection, shownTaskID != nil {
            commands.toggleSessionRail = { shell.setShowsRail(!shell.showsRail(taskID), for: taskID) }
            // The View menu's side panel and terminal keys, as the title bar's buttons toggle them.
            commands.sessionRailTitle = L10n.string(shell.showsRail(taskID) ? "Hide session rail" : "Show session rail")
            commands.panels = shell.panels[taskID] ?? .init()
            commands.toggleSidePanel = { togglePanel(taskID, TaskSurfaceNavigationProjection.sidePanelToggleID) }
            if model.offersTerminals {
                commands.toggleTerminal = { togglePanel(taskID, TaskSurface.terminal.rawValue) }
            }
        }
        commands.markUnread = { id in model.send(.taskAction(taskID: id.uuidString, action: .init(.markUnread))) }
        commands.showArchivedTasks = model.taskActions ? { showArchivedTasks() } : nil
        if model.newTask != nil { commands.newTask = { showNewTask() } }
        commands.goBack = goBack
        commands.goForward = goForward
        return commands
    }
}

/// What one window of a host keeps for itself, as the local window keeps its own: whether the sidebar shows and how
/// wide, the search, which projects are collapsed (only while the window is open), the activity view and the session
/// rail.
@MainActor
@Observable
final class RemoteHostShell {
    var isSidebarVisible = true
    let sidebarWidth = SidebarWidthState()
    var searchText = ""
    var archivedSearchText = ""
    let disclosure = SidebarDisclosureStore(defaults: nil)
    var isShowingActivity = false
    var activityPlaces: [UUID: TaskAttentionPlace] = [:]
    /// Whether each task's rail is shown, as each local task keeps its own (`TaskWorkspaceState.showsSessionRail`).
    var railShown: [String: Bool] = [:]
    /// The switch the person last turned, which a task not yet shown in this window takes.
    var defaultShowsRail = true
    /// The tasks this window showed, which keep the switch they showed when another task's turns.
    @ObservationIgnored private var railShownTaskIDs: Set<String> = []
    /// Each task's side panel as the local task keeps its own (the tab shown, the tabs open), the panel's width, and each
    /// task's Review choices.
    var panels: [String: TaskSurfaceNavigationProjection.PanelState] = [:]
    var workspaceLayout = TaskWorkspacePreferences()
    var reviews: [String: DiffReviewPreferences] = [:]
    /// The rail's folded cards and the order the person gave them, as the local rail keeps them.
    var railFolds = SessionRailFolds()
    let railPreferences = SessionRailPreferenceStore()

    func showsRail(_ taskID: String) -> Bool { railShown[taskID] ?? defaultShowsRail }

    func noteRailShown(_ taskID: String) { railShownTaskIDs.insert(taskID) }

    /// Turns one task's rail on or off. The tasks already shown keep theirs; a task shown next takes this one.
    func setShowsRail(_ shown: Bool, for taskID: String) {
        if shown != defaultShowsRail {
            for id in railShownTaskIDs where id != taskID && railShown[id] == nil { railShown[id] = defaultShowsRail }
        }
        railShown[taskID] = shown
        defaultShowsRail = shown
    }
    /// The sidebar's project actions are the host's (`TaskSidebar.managesProjects`); this store only stands in for them.
    let projects = ProjectStore()
    /// The window's tabs once it has two or more, as the local window's: what each shows, the shown one following what
    /// the window shows. Empty while there is one.
    var tabs: [WindowItem] = []
    /// Closed tabs, the latest last, for Reopen Closed Tab.
    var closedTabs: [WindowItem] = []
    /// What the sidebar lists, as the local window's words switch it: the host's tasks, or its calendar.
    var section: ShellSection = .tasks
    /// The calendar's days and chosen event, and the mailbox's list, thread and search, as the local window keeps its own.
    let calendarWindow = CalendarWindowState()
    let mailWindow = MailWindowState()
    /// The window, for the mailbox to know when a window shows it.
    let id = UUID()

    /// The shown tab now shows `shown`, unless another tab already does.
    func follow(_ shown: WindowItem, from old: WindowItem) {
        guard !tabs.isEmpty, !tabs.contains(shown), let index = tabs.firstIndex(of: old) else { return }
        tabs[index] = shown
    }

    /// Moves a tab before `before`, or after the last, as a tab dragged along the tab bar lands (`WindowDragState`).
    func moveTab(_ item: WindowItem, before: WindowItem?) {
        guard item != before, let from = tabs.firstIndex(of: item) else { return }
        tabs.remove(at: from)
        tabs.insert(item, at: before.flatMap { tabs.firstIndex(of: $0) } ?? tabs.endIndex)
    }

    // MARK: History

    /// What the window showed before and after what it shows, most recent last, for Back and Forward, as the local
    /// window keeps its own (`SplitStore.goBack`): the order things were shown in, for as long as the window is open.
    private(set) var backItems: [WindowItem] = []
    private(set) var forwardItems: [WindowItem] = []
    /// The item Back or Forward is showing, which is no new visit.
    @ObservationIgnored private var stepping: WindowItem?

    /// The window showed `new` after `old`: a visit, unless Back or Forward showed it. The forward list ends, as a
    /// browser's does.
    func noteVisit(_ new: WindowItem, from old: WindowItem) {
        defer { stepping = nil }
        guard new != old, new != stepping else { return }
        backItems.append(old)
        if backItems.count > SplitStore.historyLimit { backItems.removeFirst() }
        forwardItems.removeAll()
    }

    func canGoBack(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> Bool {
        backItems.contains { $0 != shown && isVisitable($0) }
    }

    func canGoForward(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> Bool {
        forwardItems.contains { $0 != shown && isVisitable($0) }
    }

    /// What Back shows from `shown`, passing over what is gone (a task deleted or archived on the host); `shown` goes
    /// on the forward list.
    func goBack(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        step(from: shown, taking: \.backItems, keeping: \.forwardItems, isVisitable: isVisitable)
    }

    /// What Forward shows from `shown`, undoing a Back.
    func goForward(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        step(from: shown, taking: \.forwardItems, keeping: \.backItems, isVisitable: isVisitable)
    }

    private func step(from shown: WindowItem, taking list: ReferenceWritableKeyPath<RemoteHostShell, [WindowItem]>,
                      keeping other: ReferenceWritableKeyPath<RemoteHostShell, [WindowItem]>,
                      isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        while let item = self[keyPath: list].popLast() {
            guard item != shown, isVisitable(item) else { continue }
            self[keyPath: other].append(shown)
            stepping = item
            return item
        }
        return nil
    }
}

/// What a detail's title bar row needs from the window: the sidebar part it starts with while the sidebar is hidden,
/// and the connection's line under it.
struct RemoteTitleBarContext {
    var isSidebarVisible: Bool
    var toggleSidebar: () -> Void
    var newTask: () -> Void
    var banner: AnyView
    /// The window's tabs, once there are two or more; their bar then stands over the detail's row.
    var tabs: TitleBarTabs?
    /// Back and Forward, at the row's start while there is no tab bar to hold them.
    var history: TitleBarHistory? = nil
    /// Opens a host's task in a new tab of the window, for a conversation's link (⌘-click or its menu).
    var openInNewTab: (WindowItem) -> Void = { _ in }

    /// The detail's row: the window's title bar, or a step down under the tab bar.
    var rowHeight: CGFloat { tabs == nil ? ParityTheme.titleBarHeight : ParityTheme.areaHeaderHeight }
}

/// The row over the detail, as the local window's: in the window's title bar, with the sidebar hidden the bar's sidebar
/// part (Show sidebar, New task) first, then what the detail names, with a drag region where it leaves room. Under the
/// window's tab bar (`WindowTabBar`) it is the detail's header, a step down.
struct RemoteTitleBar<Content: View>: View {
    let context: RemoteTitleBarContext
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) {
            if !context.isSidebarVisible, context.tabs == nil {
                TitleBarSidebarPart(isSidebarVisible: false, width: TitleBarSidebarPart.collapsedWidth,
                                    onToggleSidebar: context.toggleSidebar, onNewTask: context.newTask)
                Rectangle().fill(ParityTheme.separator).frame(width: 1)
            }
            // Outside the header's part, as the local title bar keeps them; under the tab bar they lead the tabs instead.
            if let history = context.history, context.tabs == nil {
                TitleBarHistoryNavigation(history: history)
                    .frame(maxHeight: .infinity)
            }
            HStack(spacing: 8) {
                content
            }
            .padding(.horizontal, context.tabs == nil ? 16 : 12)
        }
        .frame(height: context.rowHeight)
    }
}

/// Tells the host whether the person is using its window: in front, with input in the last two minutes. The
/// host holds its phone pushes meanwhile (docs/REMOTE_PROTOCOL.md §18), as Claude Code's remote control does not
/// push to a phone while the person watches the terminal.
private struct RemotePresence: ViewModifier {
    let model: RemoteHostModel
    @Environment(\.controlActiveState) private var activeState

    static let idleLimit: Double = 120
    static let checkInterval: Duration = .seconds(30)

    func body(content: Content) -> some View {
        content
            .task(id: activeState == .key) {
                model.isWindowInFront = activeState == .key
                while !Task.isCancelled {
                    model.setPresence(activeState == .key && UserIdleTime.seconds < Self.idleLimit)
                    try? await Task.sleep(for: Self.checkInterval)
                }
            }
            .onDisappear {
                model.isWindowInFront = false
                model.setPresence(false)
            }
    }
}

extension RemoteHostView {
    /// The detail while the host's scheduled tasks are listed and none is chosen.
    var schedulePlaceholder: some View {
        ScheduledTaskEmptyDetail(hasSchedules: model.schedules.list?.isEmpty == false,
                                 actions: model.schedules.actions)
    }

}

/// Keeps the shown draft's words a moment after the person stops typing, without the window drawing again for each key.
private struct RemoteDraftAutosave: View {
    @Bindable var draft: TaskComposerDraft
    let drafts: RemoteComposerDrafts

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .task(id: RemoteComposerMentionIndex.message(draft.text, mentions: draft.hostMentions)) {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                drafts.save()
            }
    }
}

/// One line above the conversation while the host cannot be reached, closed its connection, or removed
/// this Mac. What was last read stays below it; sending waits for the connection.
struct RemoteConnectionBanner: View {
    let model: RemoteHostModel
    let directory: RemoteHostDirectory

    var body: some View {
        if let text {
            HStack(spacing: 10) {
                Image(systemName: model.connection == .removed ? "xmark.octagon" : "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                Text(text)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if model.connection == .removed {
                    Button(L10n.string("Remove from This Mac")) {
                        Task { await directory.forget(model.id) }
                    }
                    .controlSize(.small)
                } else {
                    Button(L10n.string("Try Again")) { model.reconnectNow() }
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Color.orange.opacity(0.08))
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    private var text: String? {
        switch model.connection {
        case .unreachable:
            switch model.closingReason {
            case "disabled": return L10n.format("%@ turned off remote connections.", model.name)
            case "quitting": return L10n.format("Yardlet on %@ quit.", model.name)
            default: return L10n.format("Can't reach %@. It may be off or asleep.", model.name)
            }
        case .removed:
            return L10n.format("%@ removed this Mac. To connect again, pair with a new link from its Settings › Remote.", model.name)
        case .connecting, .connected, .stopped:
            return nil
        }
    }
}

// MARK: - The host

/// The sidebar's last row, where the local window keeps Settings and Feedback: the host's name and how it is reached,
/// with its menu (connect again, the paired Macs, and removing the host from this Mac), and Feedback beside it as its
/// own target. A note from here is sent by this Mac, not the host.
struct RemoteHostFooter: View {
    let model: RemoteHostModel
    let directory: RemoteHostDirectory
    var onShowArchivedTasks: (() -> Void)? = nil
    @State private var isHovering = false
    @State private var confirmsRemoval = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.yardletSendFeedback) private var sendFeedback

    var body: some View {
        HStack(spacing: 2) {
            hostMenu
            if let sendFeedback {
                SidebarFeedbackButton(height: 36) { sendFeedback(feedbackContext) }
            }
        }
    }

    /// A note about the host, or, while it cannot be reached, a report naming why.
    private var feedbackContext: PrivateFeedbackContext {
        switch model.connection {
        case .unreachable:
            .problem(surface: .remoteHost, harness: nil, failure: .init(kind: "remoteConnection", code: "unreachable"))
        case .removed:
            .problem(surface: .remoteHost, harness: nil, failure: .init(kind: "remoteConnection", code: "removed"))
        case .connecting, .connected, .stopped:
            .feedback(surface: .remoteHost)
        }
    }

    /// The host's usage as the local account menu lists this Mac's: today's count, which opens Settings › Usage, then
    /// a line per account with its limits, which opens Settings › Harness Accounts.
    @ViewBuilder private var usageSection: some View {
        let items = usageItems
        // The heading stands over account lines; without them the Usage item names itself, as in the local menu.
        if items.contains(where: { if case .accountUsage = $0.destination { true } else { false } }) {
            Section(L10n.string("Usage")) { usageButtons(items) }
        } else if !items.isEmpty {
            Divider()
            usageButtons(items)
        }
    }

    private func usageButtons(_ items: [SidebarAccountMenu.Item]) -> some View {
        ForEach(items) { item in
            Button { open(item.destination) } label: {
                if let harness = item.harness, let mark = MenuBarItemMarks.harness(harness) {
                    Label { usageLabel(item) } icon: { Image(nsImage: mark) }
                } else {
                    Label { usageLabel(item) } icon: { Image(systemName: item.systemName ?? "chart.bar.xaxis") }
                }
            }
            .help(item.help ?? "")
        }
    }

    /// The Usage section of the local account menu (`SidebarAccountMenu.make`) for the host: today's count, then a line
    /// per account with a reading, or one Usage item. Adding an account is the host's, so the section leaves it out.
    var usageItems: [SidebarAccountMenu.Item] {
        SidebarAccountMenu.make(settingsSections: model.hostSettingsSections, usage: model.remoteConnections.usageLines(),
                                usageToday: model.hostUsageToday).items.filter {
            switch $0.destination {
            case .usage, .accountUsage, .settingsSection(.usage): true
            default: false
            }
        }
    }

    /// Opens the host's Settings on what a Usage line names: Settings › Usage for today's count, Settings › Harness
    /// Accounts for an account.
    private func open(_ destination: SidebarAccountMenu.Destination) {
        switch destination {
        case let .settingsSection(section): model.openSettings(section: section.rawValue)
        default: model.openSettings(section: SettingsSection.accounts.rawValue)
        }
    }

    @ViewBuilder private func usageLabel(_ item: SidebarAccountMenu.Item) -> some View {
        Text(item.title)
        if let subtitle = item.subtitle { Text(subtitle) }
    }

    private var hostMenu: some View {
        Menu {
            if !model.isConnected {
                Button(L10n.string("Try Again")) { model.reconnectNow() }
            }
            if model.offersHostSettings {
                Button(L10n.string("Settings…")) { model.openSettings() }
                if model.offersHostAccounts {
                    Button(SettingsSection.accounts.title) { model.openSettings(section: SettingsSection.accounts.rawValue) }
                }
                usageSection
            }
            Button(L10n.string("Connect to Mac…")) { openWindow(id: RemoteConnectWindow.sceneID) }
            Button(L10n.string("Archived tasks")) {
                if let onShowArchivedTasks { onShowArchivedTasks() } else { model.showsArchive = true }
            }.disabled(!model.taskActions)
            Divider()
            Button(L10n.string("Remove from This Mac"), role: .destructive) { confirmsRemoval = true }
        } label: {
            HStack(spacing: 0) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 13 * interfaceScale))
                    .foregroundStyle(.secondary)
                    .frame(width: SidebarMetrics.gutterWidth)
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.name)
                        .font(.system(size: 13 * interfaceScale))
                        .foregroundStyle(isHovering ? .primary : .secondary)
                        .lineLimit(1)
                    let line = RemoteConnectionText.line(model.connection)
                    if !line.isEmpty {
                        Text(line)
                            .font(.system(size: 11 * interfaceScale))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9 * interfaceScale, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.trailing, 10)
            .frame(height: 36 * interfaceScale)
            .contentShape(Rectangle())
            .background(isHovering ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityLabel(L10n.format("%@, %@", model.name, RemoteConnectionText.line(model.connection)))
        .confirmationDialog(L10n.format("Remove %@ from this Mac?", model.name), isPresented: $confirmsRemoval) {
            Button(L10n.string("Remove from This Mac"), role: .destructive) { Task { await directory.forget(model.id) } }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.format("To connect again, pair with a new link from %@'s Settings › Remote.", model.name))
        }
    }
}


// MARK: - A task

/// A task of the host: its conversation in the app's own timeline, with the plan limit's actions on its card,
/// the queue's chips, and the composer; beside it, as the local session rail, the task's outputs when the host
/// serves its files (§15.22), and where the Mac's own window has the task's side panel, its browser (§15.25) while
/// it is open. Suggested tasks' chips act through the host (§15.9), and a file a link names or an output is read
/// from the host and opened here (`RemoteHostFiles`).
struct RemoteTaskView: View {
    let model: RemoteHostModel
    let conversation: RemoteConversationModel
    let draft: TaskComposerDraft
    /// A turn's message being edited in the composer (§15.23).
    @Binding var editing: RemoteMessageEdit?
    let titleBar: RemoteTitleBarContext
    /// Find in the conversation (⌘F), the task's own as the local task's is.
    let find: ConversationFindModel
    /// Where the person was reading and the drawn conversation, kept while the window is open.
    let readingPosition: TranscriptReadingPosition
    let renderState: ConversationRenderState
    /// The rail is shown, as the local rail is unless the person hid it; it draws only where it fits.
    @Binding var showsRail: Bool
    @Binding var railFolds: SessionRailFolds
    let railPreferences: SessionRailPreferenceStore
    /// The task's side panel, the panel's width and the task's Review choices, kept by the window.
    @Binding var panels: TaskSurfaceNavigationProjection.PanelState
    @Binding var layout: TaskWorkspacePreferences
    @Binding var review: DiffReviewPreferences
    /// An answer that leaves a rule behind, asked about once more before it goes.
    @State private var standingAnswer: (requestID: String, action: PermissionRequestAction)?
    @AppStorage(TerminalLocation.key) private var terminalLocation = TerminalLocation.bottom.rawValue
    @State private var width: CGFloat = 0
    /// A file read from the host, shown in Quick Look.
    @State private var preview: URL?
    @State private var changesSelectionID = UUID()
    @State private var selectedSubtask: HarnessActivity?
    @State private var stoppingSubtasks: Set<String> = []
    @State private var subtaskErrors: [String: String] = [:]
    @State private var subtaskReading = TranscriptReadingPosition()
    @State private var subtaskReturnSurface: String?
    @State private var stopSubtask: HarnessActivity?

    private var task: RemoteTask? { model.task(conversation.taskID) }

    /// The task's settings as the composer's bottom row reads them, from a host that sent them.
    private var settingsOptions: ComposerSessionOptions? {
        model.railComposerOptions(conversation.taskID)
    }

    /// The project the task is listed under, or Chats.
    private var projectName: String {
        guard let projectID = task?.projectId else { return L10n.string("Chats") }
        return model.projects.first { $0.id == projectID && $0.kind != .chats }?.name ?? L10n.string("Chats")
    }

    private var outputs: [RemoteOutput] { model.offersTaskFiles ? model.files.outputs[conversation.taskID] ?? [] : [] }

    private var showsBrowser: Bool { model.browser.taskID == conversation.taskID }

    /// The conversation as the host draws it, but for the handoff whose tab the browser panel shows: that one is the
    /// panel's bar alone, as on the Mac, where a handed tab's request is its panel's bar and no card. With the panel
    /// closed, the card's Show Tab opens it.
    private var presentation: ConversationPresentation {
        guard showsBrowser, let handed = model.browser.watchedTab?.requestId else { return conversation.presentation }
        return conversation.presentation.withoutRequest(handed)
    }

    var body: some View {
        // The local task's layout: the conversation, the rail beside it, and the side panel, whose tab strip shares the
        // title bar's row.
        TaskWorkspaceLayout(
            showsTrailing: panels.trailingSurfaceID != nil, showsTerminal: panels.isTerminalPresented && model.offersTerminals,
            preferences: $layout,
            wantsRail: showsRail && railSession != nil,
            onReturnToChat: closeSidePanel, onCloseTrailing: closeSidePanel, onCloseTerminal: closeTerminal,
            chat: {
                VStack(spacing: 0) {
                    titleBar.banner
                    conversationColumn
                }
            },
            rail: { rail },
            trailing: { sidePanel.environment(\.workSurfaceNavigation, sidePanelNavigation) },
            bottom: { terminal(inSidePanel: false) })
        .environment(\.taskAreaHeader, TaskAreaHeader(height: titleBar.rowHeight, isTitleBar: titleBar.tabs == nil,
                                                      content: AnyView(RemoteTitleBar(context: titleBar) { header })))
        // The browser's tab follows the host's watch, also as the view appears: a handoff's Show Tab or a new tab
        // shows it in the panel.
        .onChange(of: watchedSurfaceID, initial: true) { _, watched in
            if let watched, panels.trailingSurfaceID != watched { showSidePanelTab(watched) }
        }
        // The host's tabs are the panel's browser tabs, as the local task's engine tabs are its panel's. One the host
        // lists joins, so the panel's button and ⌘4 show the task's tab, the host's front tab first. One it no longer
        // lists has closed there: the panel forgets it and, where it showed it, goes to the tab shown before it.
        .onChange(of: browserTabIDs, initial: true) { _, listed in followHostTabs(listed) }
        // Leaving the browser's tab ends the watch, which the host's frames follow.
        .onChange(of: panels.trailingSurfaceID) { old, new in
            if let old, Self.isBrowserTab(old), new.map(Self.isBrowserTab) != true, showsBrowser { model.browser.hide() }
        }
        .confirmationDialog(L10n.string("Stop task"), isPresented: Binding(
            get: { stopSubtask != nil }, set: { if !$0 { stopSubtask = nil } })) {
            Button(L10n.string("Stop task"), role: .destructive) {
                if let activity = stopSubtask { requestSubtaskStop(activity) }; stopSubtask = nil
            }
            Button(L10n.string("Cancel"), role: .cancel) { stopSubtask = nil }
        }
        .focusedSceneValue(\.yardletConversationFind, find)
        .environment(\.taskSuggestionActions, suggestionActions)
        // The host's files: named here, and opened once read from the host where it serves them.
        .environment(\.transcriptOpensLocalFiles, false)
        .environment(\.openTaskFileChanges, fileChangesAction)
        // A link to another of the host's tasks opens in a new tab from its menu; the window has no split view or side
        // chat. A web page opens in the host's browser panel where the host takes new tabs.
        .transformEnvironment(\.conversationLinkPlaces) { [taskPlace, browserPanel, fileElsewhere] places in
            places.fileElsewhere = fileElsewhere
            places.task = taskPlace
            places.taskPlaces = [.newTab]
            places.browserPanel = browserPanel
        }
        .environment(\.openURL, OpenURLAction(handler: openLink))
        .quickLookPreview($preview)
        // What the task made, read again as it settles.
        .task(id: outputsMoment) {
            if model.offersTaskFiles { model.files.loadOutputs(conversation.taskID) }
        }
    }

    /// Where a link's menu opens another of the host's tasks: a new tab of the window, the only place it offers.
    private var taskPlace: @MainActor (TaskLink, URL, TaskLinkPlace) -> Void {
        { [model, titleBar] link, _, place in
            guard place == .newTab, let id = Self.taskID(of: link), model.task(id.uuidString) != nil else { return }
            titleBar.openInNewTab(.session(id))
        }
    }

    /// The host's browser panel for a web page, where the host opens new tabs (§15.25).
    private var browserPanel: (@MainActor (URL) -> Void)? {
        guard model.offersBrowser, model.browser.canControlTabs else { return nil }
        return { [model, taskID = conversation.taskID] url in model.openInHostBrowser(url, taskID: taskID) }
    }

    /// The host's task a link names.
    static func taskID(of link: TaskLink) -> UUID? {
        switch link {
        case let .task(id), let .conversation(id): id
        default: nil
        }
    }

    /// Where a file link of the host's opens: read from the host first, where it serves files.
    private var fileElsewhere: (@MainActor (URL) -> Void)? {
        guard model.offersTaskFiles else { return nil }
        return { url in open(url, .viewer) }
    }

    // MARK: Rail and side panel

    /// The host's task as the sidebar reads it, for the rail.
    private var railSession: SessionRecord? {
        model.sidebar.sessions.first { $0.id.uuidString == conversation.taskID }
    }

    @ViewBuilder
    private var rail: some View {
        if let session = railSession {
            let facts = model.taskRailFacts[conversation.taskID]
            RemoteTaskRail(
                session: session, projectName: projectName, options: settingsOptions, outputs: outputs,
                hostName: model.name, facts: facts,
                fallbackAccountName: facts?.accountName ?? task?.accountName,
                connectors: model.composerStates[conversation.taskID]?.connectorList,
                suggestions: conversation.openSuggestions,
                hostActions: model.railActions(conversation.taskID, harness: session.harness, openChanges: { openSidePanel(TaskSurface.diff.rawValue) },
                    draftFix: { text in
                        let typed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.text = typed.isEmpty ? text : draft.text + "\n\n" + text
                    }),
                preferences: railPreferences, folds: $railFolds,
                choose: { [model, taskID = conversation.taskID] in model.chooseTaskSetting(taskID, $0) },
                prepareSettings: { [model, taskID = conversation.taskID] in await model.readTaskSettings(taskID, prepare: true) },
                open: { open($0, .viewer) }, openInItsApp: { open($0, .itsApp) }, revealInFinder: { open($0, .finder) })
        }
    }

    /// The side panel's tab, as the local task's: the launcher, Review, Files or the browser, each served by the host.
    @ViewBuilder
    private var sidePanel: some View {
        switch panels.trailingSurfaceID {
        case TaskSurfaceNavigationProjection.launcherID?:
            SidePanelLauncher(workspaceURL: nil, choices: sidePanelChoices, tasks: { [] }, onOpen: openSidePanel,
                              onClose: { closeSidePanelTab(TaskSurfaceNavigationProjection.launcherID) })
        case TaskSurface.diff.rawValue?:
            RemoteReviewPane(model: model, taskID: conversation.taskID, review: $review,
                             onClose: { closeSidePanelTab(TaskSurface.diff.rawValue) })
        case "subtask"?:
            if let activity = selectedSubtask, let session = railSession {
                HarnessSubtaskPane(activity: activity, session: session, readingPosition: subtaskReading,
                    actions: actions.readOnlyChild, load: { HarnessSubtaskTranscript(entries: [], isTruncated: false) },
                    onClose: { panels.trailingSurfaceID = subtaskReturnSurface; selectedSubtask = nil },
                    loadPresented: { try await model.readSubtask(taskID: conversation.taskID, activityID: activity.id) },
                    hostWorkspace: true)
                    .id(activity.id)
            }
        case "files"?:
            RemoteFilesPane(model: model, taskID: conversation.taskID, onClose: { closeSidePanelTab("files") })
                .id(conversation.taskID)
        case let id? where Self.isBrowserTab(id):
            RemoteBrowserPanel(model: model)
                .task(id: id) { if model.browser.tabID.map({ "browser:" + $0 }) != id { selectBrowserTab(id) } }
        case TaskSurfaceNavigationProjection.terminalID? where model.offersTerminals:
            terminal(inSidePanel: true)
        default:
            EmptyView()
        }
    }

    /// The host's browser tabs of the task, as the strip lists them (`RemoteBrowserModel.surfaceTabs`).
    private var browserTabs: [WorkSurfaceTab] { model.browser.surfaceTabs(for: conversation.taskID) }
    private var browserTabIDs: [String] { browserTabs.map(\.id) }

    /// The browser tab the host watches for this task now, by its strip ID.
    private var watchedSurfaceID: String? {
        guard showsBrowser, let tabID = model.browser.tabID else { return nil }
        return "browser:" + tabID
    }

    private static func isBrowserTab(_ id: String) -> Bool { id.hasPrefix("browser:") }

    private func followHostTabs(_ listed: [String]) {
        typealias Navigation = TaskSurfaceNavigationProjection
        var next = panels
        let gone = next.trailingTabs.filter { Self.isBrowserTab($0) && !listed.contains($0) }
        if !gone.isEmpty { next = Navigation.closingTrailingTabs(gone, in: next) }
        let front = model.browser.tabs(for: conversation.taskID).first { $0.active == true }.map { "browser:" + $0.tabId }
        for id in (front.map { [$0] } ?? []) + listed.filter({ $0 != front }) {
            guard let key = Navigation.browserKey(inTab: id) else { continue }
            next = Navigation.addingBrowserTab(key, after: nil, in: next)
        }
        if next != panels { panels = next }
    }

    /// The launcher's and the strip's + choices, as the local task's, each available where the host serves it. The
    /// terminal and a side chat are not served from another Mac yet.
    private var sidePanelChoices: [WorkSurfaceTab] {
        TaskSidePanelTabs.choices(canOpenSideChat: false, offersReview: model.offersReview).map { choice in
            var choice = choice
            switch choice.id {
            case TaskSurface.diff.rawValue: choice.isAvailable = model.offersReview
            case "files": choice.isAvailable = model.offersWorkspaceFiles
            // A new tab is opened on the host, which a host that only shows its tabs does not take.
            case TaskSurface.browser.rawValue: choice.isAvailable = model.offersBrowser && model.browser.canControlTabs
            case TaskSurface.terminal.rawValue: choice.isAvailable = model.offersTerminals
            default: break
            }
            return choice
        }
    }

    /// The panels the title bar's buttons cannot show here.
    private var unavailableSurfaces: Set<TaskSurface> {
        var surfaces: Set<TaskSurface> = []
        if !model.offersTerminals { surfaces.insert(.terminal) }
        if !model.offersReview { surfaces.insert(.diff) }
        return surfaces
    }

    /// The task's shell on the host, below the conversation or in the side panel as Settings place the terminal: the
    /// local terminal panel over the host's shell, its links opened as the conversation's are, a selection attached to
    /// the composer as the local terminal attaches it.
    private func terminal(inSidePanel: Bool) -> some View {
        RemoteTerminalPane(
            model: model, taskID: conversation.taskID,
            onAttachSelection: { [draft] selection, title in TerminalSelectionText.attach(selection, from: title, to: draft) },
            onOpenLink: { url in _ = openLink(url) },
            isInSidePanel: inSidePanel,
            onClose: closeTerminal)
            .id(conversation.taskID)
    }

    private func closeTerminal() {
        panels = TaskSurfaceNavigationProjection.hidingTerminal(panels)
    }

    /// The strip as the local task's: the panel's own tabs, then the host's browser tabs, which come from the host's
    /// list rather than the panel's state, so a tab the host has not closed (a page that asked before leaving, a
    /// refused close) stays.
    private var sidePanelNavigation: WorkSurfaceNavigation {
        WorkSurfaceNavigation(
            tabs: panels.trailingTabs.filter { !Self.isBrowserTab($0) }.compactMap { TaskSidePanelTabs.tab($0, selectedFilePath: nil) }
                + browserTabs,
            activeID: panels.trailingSurfaceID,
            choices: sidePanelChoices,
            select: { id in Self.isBrowserTab(id) ? selectBrowserTab(id) : showSidePanelTab(id) },
            open: { id in openSidePanel(id) },
            closeTab: { id in closeSidePanelTab(id) },
            closeTabs: { ids in
                model.browser.closeSurfaceTabs(ids.filter(Self.isBrowserTab), taskID: conversation.taskID)
                for id in ids where !Self.isBrowserTab(id) { closeSidePanelTab(id) }
            },
            closePanel: { closeSidePanel() })
    }

    private var fileChangesAction: (@MainActor @Sendable (String) -> Void)? {
        guard model.offersReview else { return nil }
        return { path in showChanges(path) }
    }

    private func showChanges(_ path: String) {
        guard model.offersReview, RemoteConversationFileLink.url(path) != nil else { return }
        let ticket = UUID()
        changesSelectionID = ticket
        // Provider turn diffs are task-relative; git scopes use repository-relative paths.
        if review.scope == .lastTurn {
            review.selectedPath = path
            showSidePanelTab(TaskSurface.diff.rawValue)
            return
        }
        let previousReview = review
        let previousSurface = panels.trailingSurfaceID
        Task {
            let target = try? await RemoteReviewFileTarget.read(path: path,
                reader: RemoteGitDiffReading(model: model, taskID: conversation.taskID))
            // Do not overwrite a file, scope or panel the person picked while metadata was read.
            guard changesSelectionID == ticket, review == previousReview,
                  panels.trailingSurfaceID == previousSurface else { return }
            if let target { review.repositoryPath = target.repository }
            review.selectedPath = target?.path ?? path
            showSidePanelTab(TaskSurface.diff.rawValue)
        }
    }

    private func openSidePanel(_ id: String) {
        guard sidePanelChoices.first(where: { $0.id == id })?.isAvailable != false
                || id == TaskSurfaceNavigationProjection.launcherID else { return }
        if id == TaskSurface.terminal.rawValue {
            // The terminal opens where Settings put it; a launcher it was chosen from has done its job.
            if panels.trailingSurfaceID == TaskSurfaceNavigationProjection.launcherID {
                panels = TaskSurfaceNavigationProjection.closingTrailingTab(TaskSurfaceNavigationProjection.launcherID, in: panels)
            }
            panels = TaskSurfaceNavigationProjection.showingTerminal(in: panels,
                                                                     at: TerminalLocation(rawValue: terminalLocation) ?? .bottom)
            return
        }
        if id == TaskSurface.browser.rawValue {
            // A new tab on the host, which shows in the strip once the host lists it.
            if panels.trailingSurfaceID == TaskSurfaceNavigationProjection.launcherID {
                panels = TaskSurfaceNavigationProjection.closingTrailingTab(TaskSurfaceNavigationProjection.launcherID, in: panels)
            }
            model.browser.newSurfaceTab(taskID: conversation.taskID)
            return
        }
        showSidePanelTab(id)
    }

    /// A browser tab shown in the panel, watched on the host.
    private func selectBrowserTab(_ id: String) {
        model.browser.selectSurfaceTab(id, taskID: conversation.taskID)
        showSidePanelTab(id)
    }

    private func showSidePanelTab(_ id: String) {
        panels = TaskSurfaceNavigationProjection.showing(id, in: panels)
    }

    /// A browser tab is closed on the host and leaves the strip once the host's list does; the panel's own tabs close
    /// here.
    private func closeSidePanelTab(_ id: String) {
        if Self.isBrowserTab(id) {
            model.browser.closeSurfaceTab(id, taskID: conversation.taskID)
        } else {
            panels = TaskSurfaceNavigationProjection.closingTrailingTab(id, in: panels)
        }
    }

    private func closeSidePanel() {
        panels.trailingSurfaceID = nil
    }

    private var conversationColumn: some View {
        VStack(spacing: 0) {
            ConversationTimeline(source: .presented(presentation), readingPosition: readingPosition,
                                 actions: actions, isLoading: !conversation.isLoaded, diagnosticID: nil,
                                 renderState: renderState)
                .environment(\.conversationFind, find)
                .overlay(alignment: .topTrailing) {
                    ConversationFindBar(find: find)
                        .padding(.top, 8)
                        .padding(.horizontal, 16)
                        .clearOfFloatingPanel()
                }
            if let notices = task?.notices {
                RemoteTaskNoticeLines(notices: notices, harness: task.flatMap { HarnessKind(rawValue: $0.harness) } ?? .claudeCode,
                                      cancelAccountMove: { model.send(.cancelAccountMove(taskID: conversation.taskID)) })
                    .clearOfFloatingPanel()
            }
            if let editing {
                ConversationEditBanner(canCancel: true) {
                    draft.text = editing.previousText
                    draft.attachments = editing.previousAttachments
                    self.editing = nil
                }
                .clearOfFloatingPanel()
            }
            VStack(alignment: .leading, spacing: 8) {
                if let error = model.commandError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let name = model.files.reading {
                    Text(L10n.format("Reading %@ from %@…", name, model.name))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                RemoteComposer(model: model, taskID: conversation.taskID, draft: draft, queued: conversation.queued,
                               editing: $editing)
            }
            // Where the local composer sits under its conversation.
            .conversationColumn()
            .padding(.top, 6)
            .padding(.bottom, 16)
            .clearOfFloatingPanel()
        }
        .confirmationDialog(
            L10n.string("Allow and save this rule?"),
            isPresented: Binding(get: { standingAnswer != nil }, set: { if !$0 { standingAnswer = nil } })
        ) {
            Button(standingAnswer?.action.label ?? "") {
                if let standingAnswer { respond(standingAnswer.requestID, .providerAction(standingAnswer.action)) }
                standingAnswer = nil
            }
            Button(L10n.string("Cancel"), role: .cancel) { standingAnswer = nil }
        } message: {
            Text(L10n.format("This answer stays in effect on %@ after this request.", model.name))
        }
    }

    /// The window owns returning keyboard work to the conversation; the host owns task mutations.
    private var headerActions: TaskHeaderActions {
        var actions = model.taskHeaderActions
        actions.onBackToConversation = { _ in panels = TaskSurfaceNavigationProjection.closingAllPanels(panels) }
        return actions
    }

    @ViewBuilder
    private var header: some View {
        if let session = model.sidebar.sessions.first(where: { $0.id.uuidString == conversation.taskID }) {
            TaskHeaderIdentity(session: session, actions: headerActions)
        }
        // The window moves from its top row, not from a header under the tab bar.
        if titleBar.tabs == nil {
            WindowDragRegion().frame(minWidth: 8, maxWidth: .infinity)
        } else {
            Color.clear.frame(minWidth: 8, maxWidth: .infinity)
        }
        TaskSurfaceControls(showsSessionRail: showsRail, onToggleSessionRail: { showsRail.toggle() }, panelState: $panels,
                            unavailableSurfaces: unavailableSurfaces, find: find)
    }

    private var actions: ConversationActions {
        var actions = ConversationActions()
        let nextTurnID = conversation.presentation.turns.last?.id
        actions.decide = { id, decision in respond(id, .decision(decision)) }
        actions.chooseOption = { id, action in
            if action.kind == RemoteTurnProjection.Route.standing {
                standingAnswer = (id, action)
            } else {
                respond(id, .providerAction(action))
            }
        }
        actions.answer = { id, answer in respond(id, .answer(answer)) }
        actions.respondToCodexRequest = { id, response in respond(id, .codex(response)) }
        actions.loadMoreCodexTurns = { [model, taskID = conversation.taskID] in model.loadOlder(taskID) }
        actions.loadLineDetail = { [model, taskID = conversation.taskID] itemID in model.loadDetail(taskID, itemID: itemID) }
        if model.taskControls {
            // A turn's edit and fork, as the host's turn offers them (§15.23).
            actions.editTurnMessage = { turnID, text in beginEdit(turnID: turnID, text: text) }
            actions.branch = { [model, taskID = conversation.taskID] point in
                if case let .turn(turnID) = point { model.fork(taskID, turnID: turnID) } else { model.fork(taskID, turnID: nil) }
            }
        }
        // A subagent's child thread is the host's task it runs in (§15.24).
        actions.openCodexSubagent = { [model] taskID in model.select(.task(taskID)) }
        if model.nextSteps, model.isConnected {
            // As the local task offers them: once the task is idle, with nothing queued and no message being edited.
            if model.offersRetry(in: conversation, isEditing: editing != nil) {
                actions.retryTurn = { turnID in model.send(.nextStep(taskID: conversation.taskID, turnID: turnID, action: .retry)) }
                actions.implementCodexPlan = { _ in sendNextStep(.implementPlan, turnID: nextTurnID) }
                actions.answerQuestion = { sendNextStep(.answer, turnID: nextTurnID, text: $0) }
            }
            actions.answerQuestionWhileWorking = { sendNextStep(.answerWhileWorking, turnID: nextTurnID, text: $0) }
        }
        if model.offersFileRewind, task?.harness == "claude-code", let session = railSession {
            actions.rewind = model.fileRewindActions(taskID: conversation.taskID, session: session)
        }
        if model.offersSubtasks {
            actions.subtaskControls = HarnessActivityActions(open: { activity in
                if panels.trailingSurfaceID != "subtask" { subtaskReturnSurface = panels.trailingSurfaceID }
                selectedSubtask = activity; panels.trailingSurfaceID = "subtask"
            }, stop: { activity in stopSubtask = activity },
                isStopping: { stoppingSubtasks.contains($0) }, error: { subtaskErrors[$0] })
        }
        actions.providerNotices = model.limitNotices(for: conversation)
        return actions
    }

    private func sendNextStep(_ action: RemoteNextStep, turnID: String?, text: String? = nil) {
        guard let turnID else { return }
        model.send(.nextStep(taskID: conversation.taskID, turnID: turnID, action: action, text: text))
    }

    private func requestSubtaskStop(_ activity: HarnessActivity) {
        guard stoppingSubtasks.insert(activity.id).inserted else { return }
        subtaskErrors[activity.id] = nil
        Task {
            let response = await model.response(to: .subtask(taskID: conversation.taskID, activityID: activity.id, stop: true))
            if !response.ok {
                stoppingSubtasks.remove(activity.id)
                subtaskErrors[activity.id] = RemoteHostModel.message(for: response.error, host: model.name)
            }
        }
    }

    private func respond(_ requestID: String, _ route: ConversationRequestRoute) {
        model.respond(taskID: conversation.taskID, requestID: requestID, route: route)
    }

    /// The chips' Start, Do it here and ✕, sent to the host (§15.9); what became of each is the host's.
    /// Options draws the local popover from the host's choices where the host reads them for another device;
    /// an older host starts a suggestion with its own.
    private var suggestionActions: TaskSuggestionActions {
        let taskID = conversation.taskID
        let model = model, conversation = conversation
        func act(_ id: String, _ action: RemoteSuggestionAction) {
            model.send(.actOnSuggestion(taskID: taskID, suggestionID: id, action: action))
        }
        let offersOptions = model.offersSuggestionOptions
        return TaskSuggestionActions(
            resolution: { conversation.suggestions[$0].flatMap(RemoteSuggestionState.resolution) },
            progress: { id in conversation.suggestions[id].flatMap { RemoteSuggestionState.progress($0, host: model.name) } },
            start: { act($0.id, .start) },
            doHere: { act($0.id, .here) },
            optionsContext: { suggestion in
                guard offersOptions else { return nil }
                let options = RemoteSuggestionOptions(host: model, taskID: taskID, suggestion: suggestion)
                Task { await options.read() }
                return options
            },
            optionsUnavailable: offersOptions ? nil : L10n.format("It starts with the choices set on %@.", model.name),
            dismiss: { act($0, .dismiss) },
            openTask: { model.select(.task($0.uuidString)) },
            canOpenTask: { model.task($0.uuidString) != nil })
    }

    /// A link in the conversation: a file is read from the host where it serves files, and never opened at
    /// the same path on this Mac; a task the host lists opens here; a web page on the host's own address (a server the
    /// task runs) in the host's browser, any other in this Mac's default browser.
    private func openLink(_ url: URL) -> OpenURLAction.Result {
        if url.scheme == "yardlet-remote-file" {
            guard let path = RemoteConversationFileLink.path(url), model.offersTaskFiles else { return .discarded }
            open(path: path, .viewer)
            return .handled
        }
        switch ConversationLinkKind(url) {
        case .file:
            guard model.offersTaskFiles else { return .discarded }
            open(url, .viewer)
            return .handled
        case let .task(.task(id)), let .task(.conversation(id)):
            guard model.task(id.uuidString) != nil else { return .discarded }
            // ⌘-click opens it in a new tab, as the local window's link and sidebar row do.
            if RemoteHostView.isCommandClick(NSApp.currentEvent) {
                titleBar.openInNewTab(.session(id))
            } else {
                model.select(.task(id.uuidString))
            }
            return .handled
        case .task, .place:
            return .discarded
        case .web:
            return model.openHostBrowserLink(url, taskID: conversation.taskID) ? .handled : .systemAction
        case .other:
            return .systemAction
        }
    }

    private func open(_ url: URL, _ opening: RemoteFileOpening) {
        if url.scheme == "yardlet-remote-file" {
            guard let path = RemoteConversationFileLink.path(url) else { return }
            open(path: path, opening)
        } else {
            open(path: url.path(percentEncoded: false), opening)
        }
    }

    private func open(path: String, _ opening: RemoteFileOpening) {
        guard !path.isEmpty else { return }
        let taskID = conversation.taskID
        Task {
            switch await model.files.copy(taskID: taskID, path: path) {
            case let .success(copy):
                switch opening {
                case .viewer: preview = copy
                // A program is only shown: its own app would run it.
                case .itsApp where !FileElsewhereButtons.runs(copy): NSWorkspace.shared.open(copy)
                case .itsApp, .finder: NSWorkspace.shared.activateFileViewerSelecting([copy])
                }
            case let .failure(failure):
                model.commandError = RemoteFileOpening.message(failure, host: model.name)
            }
        }
    }

    /// When the outputs are read again: the task's state, and its last activity once it rests.
    private var outputsMoment: String {
        guard let task else { return "" }
        return "\(task.attention.rawValue)-\(task.running)-\(task.running ? 0 : task.lastActivityAt)"
    }

    /// The message goes into the composer to edit, as the local turn's Edit message puts it there; what the composer
    /// held waits to come back if the edit is cancelled.
    private func beginEdit(turnID: String, text: String) {
        let previous = editing.map { ($0.previousText, $0.previousAttachments) } ?? (draft.text, draft.attachments)
        editing = RemoteMessageEdit(turnID: turnID, previousText: previous.0, previousAttachments: previous.1)
        draft.text = text
        draft.attachments = []
        draft.notice = nil
    }
}
