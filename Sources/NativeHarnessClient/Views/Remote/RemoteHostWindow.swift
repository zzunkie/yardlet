import QuickLook
import SwiftUI
import YardletRemote

struct RemoteHostWindow: View {
    static let sceneID = "remote-host"

    let hostID: String?
    let directory: RemoteHostDirectory
    var onOpenLocalSettings: RemoteLocalSettingsAction? = nil
    @State private var model: RemoteHostModel?

    var body: some View {
        Group {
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
        .onDisappear {
            if let hostID {
                Self.unregister(window: nil, forHostID: hostID)
                if !directory.isAutoConnecting { directory.close(hostID) }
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

    @MainActor
    @discardableResult
    static func bringForward(hostID: String?) -> NSWindow? {
        guard let window = openWindow(hostID: hostID) else { return nil }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return window
    }

    @MainActor
    static func openWindow(hostID: String?) -> NSWindow? {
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
        return window
    }
}

struct RemoteLocalSettingsAction: Equatable {
    let open: @MainActor () -> Void

    @MainActor func callAsFunction() { open() }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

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

struct RemoteHostView: View {
    let model: RemoteHostModel
    let directory: RemoteHostDirectory
    @State var drafts: RemoteComposerDrafts
    @State var shell = RemoteHostShell()
    @State private var windowWidth: CGFloat?
    @AppStorage(SidebarGrouping.defaultsKey, store: .yardlet) private var grouping = SidebarGrouping.project
    @State private var windowSize: CGSize = .zero
    @State private var sidebarOrderHold = SidebarOrderHold()
    @State private var isPointerOverSidebarList = false
    @State private var isPresentingCommandPalette = false
    @State private var sheetFocusBookmark: WindowFocusBookmark?
    @State private var pendingCommand: CommandPaletteItem?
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
        .background(WindowChromeAlignmentAnchor(rowHeight: windowTopRowHeight))
        .ignoresSafeArea(.container, edges: .top)
        .tint(Color.primary)
        .environment(\.calendarCenter, model.calendar)
        .environment(\.mailbox, model.mailbox)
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
            restoreSheetFocus { command?.action() }
        }) {
            let palette = RemoteCommandPalette(model: model, commands: taskCommands, showsRail: shownRail)
            CommandPaletteView(items: palette.items, tasks: palette.tasks, onSelect: { pendingCommand = $0 })
        }
        .focusedSceneValue(\.yardletTaskCommands, taskCommands)
        .focusedSceneValue(\.yardletSplitCommands, splitCommands)
        .focusedSceneValue(\.yardletCommandPalettePresented, model.showsSettings ? nil : $isPresentingCommandPalette)
        .onChange(of: windowSelection) { old, new in
            shell.follow(new, from: old)
            shell.noteVisit(new, from: old)
            holdSidebarOrder()
        }
        .background(MouseNavigationMonitor(goBack: hasPresentedSheet ? nil : goBack,
                                           goForward: hasPresentedSheet ? nil : goForward))
        .overlay { WindowDragPreviewLayer(drag: windowDrag) }
        .environment(\.windowDrag, windowDrag)
        .onAppear { windowDrag.perform = { subject, target in performWindowDrop(subject, on: target) } }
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

    private var shownDraft: TaskComposerDraft {
        if case let .task(id) = model.selection { return drafts.draft(for: id) }
        return drafts.newTask
    }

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

    private var listedSidebar: RemoteSidebarMirror {
        var mirror = model.sidebar
        mirror.groups = mirror.groups.map {
            WorkspaceGroup(workspaceURL: $0.workspaceURL, sessions: sidebarOrderHold.listing($0.sessions), project: $0.project)
        }
        mirror.chats = sidebarOrderHold.listing(mirror.chats)
        return mirror
    }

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

    private func plainDetail(showsRefusal: Bool = true, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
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

    private var titleBarHistory: TitleBarHistory? {
        guard !showsMail, !showsCalendar else { return nil }
        return TitleBarHistory(goBack: goBack, goForward: goForward)
    }

    private func isVisitable(_ item: WindowItem) -> Bool {
        switch item {
        case let .session(id): model.task(id.uuidString) != nil
        case .home: model.newTask != nil
        case .split, .personalAgent, .remoteTask: false
        }
    }

    private var goBack: (() -> Void)? {
        guard !showsMail, !showsCalendar else { return nil }
        let closesSchedules = model.showsSchedules
        guard closesSchedules || shell.canGoBack(from: windowSelection, isVisitable: isVisitable) else { return nil }
        return {
            if closesSchedules {
                model.showsSchedules = false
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

    private var hasPresentedSheet: Bool { model.showsSettings || isPresentingCommandPalette }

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

    private var windowTopRowHeight: CGFloat {
        tabStrip == nil ? ParityTheme.titleBarHeight : ParityTheme.windowTabBarHeight
    }

    private var tabStrip: TitleBarTabs? {
        guard shell.tabs.count > 1, !showsMail, !showsCalendar, !model.showsSchedules else { return nil }
        let mirror = model.sidebar
        return TitleBarTabs(
            tabs: WindowTabProjection.tabs(shell.tabs, sessions: mirror.sessions, splits: [], details: mirror.details),
            selection: windowSelection, onSelect: selectTab, onClose: closeTab, onCloseOthers: closeOtherTabs,
            onNewTab: newTab, onOpenTask: { id, before in openInNewTab(.session(id), before: before) },
            onCloseToRight: closeTabs(toTheRightOf:), onReopenClosed: reopenClosedTab,
            canReopenClosed: shell.canReopenClosedTab(from: windowSelection, isVisitable: isVisitable))
    }

    private func newTab() { openInNewTab(.home, before: nil) }

    private func openInNewTab(_ item: WindowItem, before: WindowItem?) {
        if shell.tabs.isEmpty { shell.tabs = [windowSelection] }
        shell.tabs.removeAll { $0 == item && $0 != windowSelection }
        if !shell.tabs.contains(item) {
            let index = before.flatMap { shell.tabs.firstIndex(of: $0) }
                ?? shell.tabs.firstIndex(of: windowSelection).map { $0 + 1 } ?? shell.tabs.endIndex
            shell.tabs.insert(item, at: index)
        }
        selectTab(item)
    }

    private func closeTab(_ item: WindowItem) {
        guard shell.tabs.count > 1, let index = shell.tabs.firstIndex(of: item) else { return }
        shell.closeTabs([item])
        if item == windowSelection { selectTab(shell.tabs[min(index, shell.tabs.count - 1)]) }
        if shell.tabs.count == 1 { shell.tabs = [] }
    }

    private func closeOtherTabs(_ item: WindowItem) {
        shell.closeTabs(shell.tabs.filter { $0 != item })
        shell.tabs = []
        selectTab(item)
    }

    private func closeTabs(toTheRightOf item: WindowItem) {
        guard let index = shell.tabs.firstIndex(of: item) else { return }
        let closing = Array(shell.tabs[(index + 1)...])
        guard !closing.isEmpty else { return }
        let closesShown = closing.contains(windowSelection)
        shell.closeTabs(closing)
        if closesShown { selectTab(item) }
        if shell.tabs.count == 1 { shell.tabs = [] }
    }

    private func reopenClosedTab() {
        guard let item = shell.reopenClosedTab(shown: windowSelection, isVisitable: isVisitable) else { return }
        activate(item)
    }

    private func selectTab(_ item: WindowItem) {
        if item != windowSelection { shell.switchingTab(to: item) }
        activate(item)
    }

    private func selectTab(by offset: Int) {
        guard let index = shell.tabs.firstIndex(of: windowSelection), !shell.tabs.isEmpty else { return }
        selectTab(shell.tabs[(index + offset + shell.tabs.count) % shell.tabs.count])
    }

    private var splitCommands: YardletSplitCommandSet {
        var commands = YardletSplitCommandSet()
        commands.selection = windowSelection
        commands.pinnedRows = sidebarLayout(model.sidebar).rows.filter(\.isPinned).prefix(9).compactMap { row in
            guard case let .session(session) = row.content else { return nil }
            return PinnedRowMenuItem(id: row.id, title: session.title)
        }
        commands.activate = activate
        commands.tabs.canCloseTab = tabStrip != nil
        commands.tabs.canSelectTab = tabStrip != nil
        commands.tabs.canReopenClosedTab = shell.canReopenClosedTab(from: windowSelection, isVisitable: isVisitable)
        commands.tabs.newTab = newTab
        commands.tabs.closeTab = { closeTab(windowSelection) }
        commands.tabs.selectNextTab = { selectTab(by: 1) }
        commands.tabs.selectPreviousTab = { selectTab(by: -1) }
        commands.tabs.reopenClosedTab = reopenClosedTab
        return commands
    }

    private var windowSelection: WindowItem {
        if case let .task(id) = model.selection, let uuid = UUID(uuidString: id) { return .session(uuid) }
        return .home
    }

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
        case .split, .personalAgent, .remoteTask: break
        }
    }

    private func activateRow(_ item: WindowItem) {
        if RemoteHostView.isCommandClick(NSApp.currentEvent) { return openInNewTab(item, before: nil) }
        activate(item)
    }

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

    private func togglePanel(_ taskID: String, _ targetID: String) {
        shell.panels[taskID] = TaskSurfaceNavigationProjection.toggledPanelState(
            current: shell.panels[taskID] ?? .init(), targetID: targetID, terminalLocation: TerminalLocation.current())
    }

    private func toggleSidebar() {
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) { shell.isSidebarVisible.toggle() }
    }

    private var isActivityShown: Bool {
        shell.isSidebarVisible && shell.isShowingActivity && !model.showsSchedules && !model.showsArchive && !showsMail && !showsCalendar
    }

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
    var railShown: [String: Bool] = [:]
    var defaultShowsRail = true
    @ObservationIgnored private var railShownTaskIDs: Set<String> = []
    var panels: [String: TaskSurfaceNavigationProjection.PanelState] = [:]
    var workspaceLayout = TaskWorkspacePreferences()
    var reviews: [String: DiffReviewPreferences] = [:]
    var railFolds = SessionRailFolds()
    let railPreferences = SessionRailPreferenceStore()

    func showsRail(_ taskID: String) -> Bool { railShown[taskID] ?? defaultShowsRail }

    func noteRailShown(_ taskID: String) { railShownTaskIDs.insert(taskID) }

    func setShowsRail(_ shown: Bool, for taskID: String) {
        if shown != defaultShowsRail {
            for id in railShownTaskIDs where id != taskID && railShown[id] == nil { railShown[id] = defaultShowsRail }
        }
        railShown[taskID] = shown
        defaultShowsRail = shown
    }
    let projects = ProjectStore()
    var tabs: [WindowItem] = []
    private(set) var closedTabs: [ClosedWindowTab] = []
    var section: ShellSection = .tasks
    let calendarWindow = CalendarWindowState()
    let mailWindow = MailWindowState()
    let id = UUID()

    func follow(_ shown: WindowItem, from old: WindowItem) {
        guard !tabs.isEmpty, !tabs.contains(shown), let index = tabs.firstIndex(of: old) else { return }
        tabs[index] = shown
    }

    func moveTab(_ item: WindowItem, before: WindowItem?) {
        guard item != before, let from = tabs.firstIndex(of: item) else { return }
        tabs.remove(at: from)
        tabs.insert(item, at: before.flatMap { tabs.firstIndex(of: $0) } ?? tabs.endIndex)
    }

    private(set) var histories: [WindowItem: WindowTabHistory] = [:]
    @ObservationIgnored private var stepping: WindowItem?
    @ObservationIgnored private var switching: WindowItem?

    func canReopenClosedTab(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> Bool {
        closedTabs.contains { $0.slot.item != shown && isVisitable($0.slot.item) }
    }

    func switchingTab(to item: WindowItem) { switching = item }

    func noteVisit(_ new: WindowItem, from old: WindowItem) {
        defer {
            stepping = nil
            switching = nil
        }
        guard new != old, new != switching else { return }
        var history = histories.removeValue(forKey: old) ?? WindowTabHistory()
        if new == stepping {
            histories[new] = history
            return
        }
        if !tabs.isEmpty, tabs.contains(old) {
            histories[old] = history
            return
        }
        history.noteVisit(from: old)
        histories[new] = history
    }

    func canGoBack(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> Bool {
        (histories[shown]?.backItems ?? []).contains { self.isVisitable($0, from: shown, isVisitable) }
    }

    func canGoForward(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> Bool {
        (histories[shown]?.forwardItems ?? []).contains { self.isVisitable($0, from: shown, isVisitable) }
    }

    func goBack(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        step(forward: false, from: shown, isVisitable: isVisitable)
    }

    func goForward(from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        step(forward: true, from: shown, isVisitable: isVisitable)
    }

    private func isVisitable(_ item: WindowItem, from shown: WindowItem, _ isVisitable: (WindowItem) -> Bool) -> Bool {
        item != shown && !tabs.contains(item) && isVisitable(item)
    }

    private func step(forward: Bool, from shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        var history = histories[shown] ?? WindowTabHistory()
        let target = history.step(forward: forward, from: shown) { self.isVisitable($0, from: shown, isVisitable) }
        histories[shown] = history
        stepping = target
        return target
    }

    func closeTabs(_ items: [WindowItem]) {
        let closed = items.compactMap { item in
            tabs.firstIndex(of: item).map {
                ClosedWindowTab(slot: WindowTabSlot(item: item, history: histories[item] ?? WindowTabHistory()), index: $0)
            }
        }
        ClosedWindowTab.remember(closed, in: &closedTabs)
        let removed = Set(items)
        tabs.removeAll { removed.contains($0) }
        for item in items { histories[item] = nil }
    }

    func reopenClosedTab(shown: WindowItem, isVisitable: (WindowItem) -> Bool) -> WindowItem? {
        while let closed = closedTabs.popLast() {
            let item = closed.slot.item
            guard item != shown, isVisitable(item) else { continue }
            if !tabs.contains(item) {
                if tabs.isEmpty { tabs = [shown] }
                tabs.insert(item, at: min(closed.index, tabs.count))
                histories[item] = closed.slot.history
            }
            switching = item
            return item
        }
        return nil
    }
}

struct RemoteTitleBarContext {
    var isSidebarVisible: Bool
    var toggleSidebar: () -> Void
    var newTask: () -> Void
    var banner: AnyView
    var tabs: TitleBarTabs?
    var history: TitleBarHistory? = nil
    var openInNewTab: (WindowItem) -> Void = { _ in }
    var hostBadge: AnyView? = nil
    var pane: Pane? = nil
    var openTask: ((String) -> Void)? = nil

    struct Pane {
        var height: CGFloat
        var isTitleBar: Bool
        var wrap: (AnyView) -> AnyView
    }

    var rowHeight: CGFloat { tabs == nil ? ParityTheme.titleBarHeight : ParityTheme.areaHeaderHeight }

    @MainActor
    func areaHeader<Content: View>(@ViewBuilder _ content: () -> Content) -> TaskAreaHeader {
        if let pane {
            return TaskAreaHeader(height: pane.height, isTitleBar: pane.isTitleBar,
                                  content: pane.wrap(AnyView(HStack(spacing: 8) { content() })))
        }
        return TaskAreaHeader(height: rowHeight, isTitleBar: tabs == nil,
                              content: AnyView(RemoteTitleBar(context: self) { content() }))
    }
}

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

struct RemotePresence: ViewModifier {
    let model: RemoteHostModel
    @Environment(\.controlActiveState) private var activeState
    @State private var viewer = UUID()

    static let idleLimit: Double = 120
    static let checkInterval: Duration = .seconds(30)

    func body(content: Content) -> some View {
        content
            .task(id: activeState == .key) {
                let front = activeState == .key
                while !Task.isCancelled {
                    model.setPresence(front && UserIdleTime.seconds < Self.idleLimit, front: front, for: viewer)
                    try? await Task.sleep(for: Self.checkInterval)
                }
            }
            .onDisappear {
                model.setPresence(false, front: false, for: viewer)
            }
    }
}

extension RemoteHostView {
    var schedulePlaceholder: some View {
        ScheduledTaskEmptyDetail(hasSchedules: model.schedules.list?.isEmpty == false,
                                 actions: model.schedules.actions)
    }

}

struct RemoteDraftAutosave: View {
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

    private var feedbackContext: PrivateFeedbackContext {
        switch model.connection {
        case .unreachable:
            .problem(surface: .remoteHost, harness: nil, failure: .init(kind: "remoteConnection", code: "unreachable"),
                     message: model.connectionFailure)
        case .removed:
            .problem(surface: .remoteHost, harness: nil, failure: .init(kind: "remoteConnection", code: "removed"))
        case .connecting, .connected, .stopped:
            .feedback(surface: .remoteHost)
        }
    }

    @ViewBuilder private var usageSection: some View {
        let items = usageItems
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

    var usageItems: [SidebarAccountMenu.Item] {
        SidebarAccountMenu.make(settingsSections: model.hostSettingsSections, usage: model.remoteConnections.usageLines(),
                                usageToday: model.hostUsageToday).items.filter {
            switch $0.destination {
            case .usage, .accountUsage, .settingsSection(.usage): true
            default: false
            }
        }
    }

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


struct RemoteTaskView: View {
    let model: RemoteHostModel
    let conversation: RemoteConversationModel
    let draft: TaskComposerDraft
    @Binding var editing: RemoteMessageEdit?
    let titleBar: RemoteTitleBarContext
    let find: ConversationFindModel
    let readingPosition: TranscriptReadingPosition
    let renderState: ConversationRenderState
    @Binding var showsRail: Bool
    @Binding var railFolds: SessionRailFolds
    let railPreferences: SessionRailPreferenceStore
    @Binding var panels: TaskSurfaceNavigationProjection.PanelState
    @Binding var layout: TaskWorkspacePreferences
    @Binding var review: DiffReviewPreferences
    @State private var standingAnswer: (requestID: String, action: PermissionRequestAction)?
    @AppStorage(TerminalLocation.key) private var terminalLocation = TerminalLocation.bottom.rawValue
    @State private var width: CGFloat = 0
    @State private var preview: URL?
    @State private var changesSelectionID = UUID()
    @State private var selectedSubtask: HarnessActivity?
    @State private var stoppingSubtasks: Set<String> = []
    @State private var subtaskErrors: [String: String] = [:]
    @State private var subtaskReading = TranscriptReadingPosition()
    @State private var subtaskReturnSurface: String?
    @State private var stopSubtask: HarnessActivity?

    private var task: RemoteTask? { model.task(conversation.taskID) }

    private var settingsOptions: ComposerSessionOptions? {
        model.railComposerOptions(conversation.taskID)
    }

    private var projectName: String {
        guard let projectID = task?.projectId else { return L10n.string("Chats") }
        return model.projects.first { $0.id == projectID && $0.kind != .chats }?.name ?? L10n.string("Chats")
    }

    private var outputs: [RemoteOutput] { model.offersTaskFiles ? model.files.outputs[conversation.taskID] ?? [] : [] }

    private var showsBrowser: Bool { model.browser.taskID == conversation.taskID }

    private var presentation: ConversationPresentation {
        guard showsBrowser, let handed = model.browser.watchedTab?.requestId else { return conversation.presentation }
        return conversation.presentation.withoutRequest(handed)
    }

    var body: some View {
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
        .environment(\.taskAreaHeader, titleBar.areaHeader { header })
        .onChange(of: watchedSurfaceID, initial: true) { _, watched in
            if let watched, panels.trailingSurfaceID != watched { showSidePanelTab(watched) }
        }
        .onChange(of: browserTabIDs, initial: true) { _, listed in followHostTabs(listed) }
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
        .environment(\.transcriptOpensLocalFiles, false)
        .environment(\.openTaskFileChanges, fileChangesAction)
        .transformEnvironment(\.conversationLinkPlaces) { [taskPlace, browserPanel, fileElsewhere] places in
            places.fileElsewhere = fileElsewhere
            places.task = taskPlace
            places.taskPlaces = [.newTab]
            places.browserPanel = browserPanel
        }
        .environment(\.openURL, OpenURLAction(handler: openLink))
        .quickLookPreview($preview)
        .task(id: outputsMoment) {
            if model.offersTaskFiles { model.files.loadOutputs(conversation.taskID) }
        }
    }

    private var taskPlace: @MainActor (TaskLink, URL, TaskLinkPlace) -> Void {
        { [model, titleBar] link, _, place in
            guard place == .newTab, let id = Self.taskID(of: link), model.task(id.uuidString) != nil else { return }
            titleBar.openInNewTab(.session(id))
        }
    }

    private var browserPanel: (@MainActor (URL) -> Void)? {
        guard model.offersBrowser, model.browser.canControlTabs else { return nil }
        return { [model, taskID = conversation.taskID] url in model.openInHostBrowser(url, taskID: taskID) }
    }

    static func taskID(of link: TaskLink) -> UUID? {
        switch link {
        case let .task(id), let .conversation(id): id
        default: nil
        }
    }

    private var fileElsewhere: (@MainActor (URL) -> Void)? {
        guard model.offersTaskFiles else { return nil }
        return { url in open(url, .viewer) }
    }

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
                fallbackAccountName: task?.accountName,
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

    private var browserTabs: [WorkSurfaceTab] { model.browser.surfaceTabs(for: conversation.taskID) }
    private var browserTabIDs: [String] { browserTabs.map(\.id) }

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

    private var sidePanelChoices: [WorkSurfaceTab] {
        TaskSidePanelTabs.choices(canOpenSideChat: false, offersReview: model.offersReview).map { choice in
            var choice = choice
            switch choice.id {
            case TaskSurface.diff.rawValue: choice.isAvailable = model.offersReview
            case "files": choice.isAvailable = model.offersWorkspaceFiles
            case TaskSurface.browser.rawValue: choice.isAvailable = model.offersBrowser && model.browser.canControlTabs
            case TaskSurface.terminal.rawValue: choice.isAvailable = model.offersTerminals
            default: break
            }
            return choice
        }
    }

    private var unavailableSurfaces: Set<TaskSurface> {
        var surfaces: Set<TaskSurface> = []
        if !model.offersTerminals { surfaces.insert(.terminal) }
        if !model.offersReview { surfaces.insert(.diff) }
        return surfaces
    }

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

    private var sidePanelNavigation: WorkSurfaceNavigation {
        WorkSurfaceNavigation(
            tabs: panels.trailingTabs.filter { !Self.isBrowserTab($0) }.compactMap { TaskSidePanelTabs.tab($0) }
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
            if panels.trailingSurfaceID == TaskSurfaceNavigationProjection.launcherID {
                panels = TaskSurfaceNavigationProjection.closingTrailingTab(TaskSurfaceNavigationProjection.launcherID, in: panels)
            }
            panels = TaskSurfaceNavigationProjection.showingTerminal(in: panels,
                                                                     at: TerminalLocation(rawValue: terminalLocation) ?? .bottom)
            return
        }
        if id == TaskSurface.browser.rawValue {
            if panels.trailingSurfaceID == TaskSurfaceNavigationProjection.launcherID {
                panels = TaskSurfaceNavigationProjection.closingTrailingTab(TaskSurfaceNavigationProjection.launcherID, in: panels)
            }
            model.browser.newSurfaceTab(taskID: conversation.taskID)
            return
        }
        showSidePanelTab(id)
    }

    private func selectBrowserTab(_ id: String) {
        model.browser.selectSurfaceTab(id, taskID: conversation.taskID)
        showSidePanelTab(id)
    }

    private func showSidePanelTab(_ id: String) {
        panels = TaskSurfaceNavigationProjection.showing(id, in: panels)
    }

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

    private var headerActions: TaskHeaderActions {
        var actions = model.taskHeaderActions
        actions.onBackToConversation = { _ in panels = TaskSurfaceNavigationProjection.closingAllPanels(panels) }
        return actions
    }

    @ViewBuilder
    private var header: some View {
        if let session = model.sidebar.sessions.first(where: { $0.id.uuidString == conversation.taskID }) {
            TaskHeaderIdentity(session: session, actions: headerActions, compact: titleBar.pane?.isTitleBar == false)
        }
        if let badge = titleBar.hostBadge { badge }
        if titleBar.tabs == nil, titleBar.pane?.isTitleBar != false {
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
            actions.editTurnMessage = { turnID, text in beginEdit(turnID: turnID, text: text) }
            actions.branch = { [model, taskID = conversation.taskID] point in
                if case let .turn(turnID) = point { model.fork(taskID, turnID: turnID) } else { model.fork(taskID, turnID: nil) }
            }
        }
        actions.openCodexSubagent = { [model, open = titleBar.openTask] taskID in
            if let open { open(taskID) } else { model.select(.task(taskID)) }
        }
        if model.nextSteps, model.isConnected {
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
            openTask: { [open = titleBar.openTask] id in
                if let open { open(id.uuidString) } else { model.select(.task(id.uuidString)) }
            },
            canOpenTask: { model.task($0.uuidString) != nil })
    }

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
            if RemoteHostView.isCommandClick(NSApp.currentEvent) {
                titleBar.openInNewTab(.session(id))
            } else if let open = titleBar.openTask {
                open(id.uuidString)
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
                case .itsApp where !FileElsewhereButtons.runs(copy): NSWorkspace.shared.open(copy)
                case .itsApp, .finder: NSWorkspace.shared.activateFileViewerSelecting([copy])
                }
            case let .failure(failure):
                model.commandError = RemoteFileOpening.message(failure, host: model.name)
            }
        }
    }

    private var outputsMoment: String {
        guard let task else { return "" }
        return "\(task.attention.rawValue)-\(task.running)-\(task.running ? 0 : task.lastActivityAt)"
    }

    private func beginEdit(turnID: String, text: String) {
        let previous = editing.map { ($0.previousText, $0.previousAttachments) } ?? (draft.text, draft.attachments)
        editing = RemoteMessageEdit(turnID: turnID, previousText: previous.0, previousAttachments: previous.1)
        draft.text = text
        draft.attachments = []
        draft.notice = nil
    }
}
