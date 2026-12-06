import AppKit
import SwiftUI

private struct ShellBusyTaskIDsKey: EnvironmentKey {
    static let defaultValue: Set<UUID> = []
}

private struct TaskAttentionDetailsKey: EnvironmentKey {
    static let defaultValue: [UUID: TaskAttentionDetail] = [:]
}

private struct ScheduledTaskIDsKey: EnvironmentKey {
    static let defaultValue: Set<UUID> = []
}

private struct RenamingTaskIDsKey: EnvironmentKey {
    static let defaultValue: Set<UUID> = []
}

/// Opens a sidebar row's item in a new window tab (the row menu's "Open in New Tab"). The window
/// hands down one action, so its redraws leave the rows that read it alone.
struct WindowItemNewTabAction: Equatable {
    let open: @MainActor (WindowItem) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct OpenWindowItemInNewTabKey: EnvironmentKey {
    static let defaultValue: WindowItemNewTabAction? = nil
}

extension EnvironmentValues {
    var openWindowItemInNewTab: WindowItemNewTabAction? {
        get { self[OpenWindowItemInNewTabKey.self] }
        set { self[OpenWindowItemInNewTabKey.self] = newValue }
    }
}

/// Opens a sidebar task row's task beside the focused pane (the row menu's "Open in Split View",
/// the Claude app's "Open in split view"). One action from the window, as for new tabs.
struct TaskSplitViewAction: Equatable {
    let open: @MainActor (UUID) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct OpenTaskInSplitViewKey: EnvironmentKey {
    static let defaultValue: TaskSplitViewAction? = nil
}

extension EnvironmentValues {
    var openTaskInSplitView: TaskSplitViewAction? {
        get { self[OpenTaskInSplitViewKey.self] }
        set { self[OpenTaskInSplitViewKey.self] = newValue }
    }
}

/// Opens a sidebar task row's conversation as a tab in the side panel of the task the window shows
/// (the row menu's "Open in Side Panel"). One action from the window, as for split views.
struct TaskSidePanelAction: Equatable {
    let open: @MainActor (UUID) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct OpenTaskInSidePanelKey: EnvironmentKey {
    static let defaultValue: TaskSidePanelAction? = nil
}

extension EnvironmentValues {
    var openTaskInSidePanel: TaskSidePanelAction? {
        get { self[OpenTaskInSidePanelKey.self] }
        set { self[OpenTaskInSidePanelKey.self] = newValue }
    }
}

private struct PrefetchTaskConversationKey: EnvironmentKey {
    static let defaultValue = TaskConversationPrefetch()
}

/// Reads a task's saved conversation before it is opened (`AppModel.prefetchSavedConversation`).
/// The same model's prefetch is one value, so a window redraw that hands it down again leaves
/// every sidebar row that reads it alone.
struct TaskConversationPrefetch: Equatable {
    private let owner: ObjectIdentifier?
    private let read: @MainActor (UUID) -> Void

    init() {
        owner = nil
        read = { _ in }
    }

    init(model: AppModel) {
        owner = ObjectIdentifier(model)
        read = { [weak model] id in model?.prefetchSavedConversation(of: id) }
    }

    @MainActor func callAsFunction(_ id: UUID) { read(id) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.owner == rhs.owner }
}

extension EnvironmentValues {
    /// Tasks running a bash-mode command, which the sidebar shows as running.
    var shellBusyTaskIDs: Set<UUID> {
        get { self[ShellBusyTaskIDsKey.self] }
        set { self[ShellBusyTaskIDsKey.self] = newValue }
    }

    /// What each task's latest turn waits on and how it ended (`AppModel.taskAttentionDetails`).
    var taskAttentionDetails: [UUID: TaskAttentionDetail] {
        get { self[TaskAttentionDetailsKey.self] }
        set { self[TaskAttentionDetailsKey.self] = newValue }
    }

    /// Tasks a schedule's run started, which the sidebar marks with a clock as the Claude app does.
    var scheduledTaskIDs: Set<UUID> {
        get { self[ScheduledTaskIDsKey.self] }
        set { self[ScheduledTaskIDsKey.self] = newValue }
    }

    /// Tasks being renamed from their recent conversation (`AppModel.renamingFromConversationIDs`),
    /// which their row shows at work and their menus offer no second time.
    var renamingTaskIDs: Set<UUID> {
        get { self[RenamingTaskIDsKey.self] }
        set { self[RenamingTaskIDsKey.self] = newValue }
    }

    /// The pointer rests on a task's row: its saved conversation can be read before it is opened
    /// (`AppModel.prefetchSavedConversation`).
    var prefetchTaskConversation: TaskConversationPrefetch {
        get { self[PrefetchTaskConversationKey.self] }
        set { self[PrefetchTaskConversationKey.self] = newValue }
    }
}

/// The sidebar's activity view (the Codex app's priority threads): one list of the tasks that are
/// waiting, unread or working, across projects and chats, in place of the task list.
struct SidebarActivity {
    /// The listed tasks, in attention order (`TaskAttentionProjection.activityList`).
    var sessions: [SessionRecord]
    /// The task the window shows (the focused pane's in a split view).
    var selectedSessionID: UUID?
    /// The project or "Chats" line under each task's title.
    var subtitle: (SessionRecord) -> String = { _ in "" }
    var onMarkAllRead: () -> Void = {}

    var rows: [SidebarRow] { sessions.map { SidebarRow(content: .session($0)) } }

    /// The rows arrow keys and Previous/Next task move through while the view is open.
    var layout: SidebarProjection.Layout { .list(rows) }

    var selection: WindowItem {
        guard let selectedSessionID, sessions.contains(where: { $0.id == selectedSessionID }) else { return .home }
        return .session(selectedSessionID)
    }

    var canMarkAllRead: Bool { sessions.contains(where: \.hasUnreadUpdate) }
}

/// The sidebar's geometry. Rows are the Codex app's (ChatGPT.app `app.asar`, `.sidebar-navigation`):
/// 30pt with 10pt corners and 1pt between them, the harness mark centred in a 32pt leading gutter,
/// and 8pt under an expanded project. Since 2026-10-16 (the person asked for it) a project is a
/// faint, small label over its tasks, and its tasks sit flush under it with the mark in the same
/// gutter as in Pinned and Chats, as the Claude app's Code list groups sessions
/// (`[data-sidebar-group-label]`: 12px muted text, `--df-row-indent: 0`).
enum SidebarMetrics {
    static let rowHeight: CGFloat = 30
    /// A row with its project under the title, as the activity view lists tasks.
    static let twoLineRowHeight: CGFloat = 42
    static let rowCornerRadius: CGFloat = 10
    static let rowSpacing: CGFloat = 1
    static let gutterWidth: CGFloat = 32
    static let rowTrailingPadding: CGFloat = 8
    /// A task row's harness mark.
    static let nestedIconSize: CGFloat = 16
    /// The space each row keeps from the sidebar's edges.
    static let rowInset: CGFloat = 4
    /// A project's label: the Claude app's group label (`--df-group-font` 12px, a row's height,
    /// 8px above it — here 4 above, as an expanded project already leaves 8 under its rows), its
    /// text where the section titles start.
    static let projectHeaderHeight: CGFloat = 28
    static let projectHeaderTopSpacing: CGFloat = 4
    static let projectHeaderFontSize: CGFloat = 12
    static let projectHeaderLeading: CGFloat = 13
    /// Space under an expanded project's rows (Codex `pb-2`).
    static let groupBottomSpacing: CGFloat = 8
    /// The "No chats" and "Show more" lines (Codex `py-1` around a 20pt line).
    static let secondaryLineHeight: CGFloat = 28
    /// How far a task started from another sits in from it (Claude `--df-row-indent`, 20 px), and
    /// the guide joining them (Claude `.df-family:after`: 10 px across, 6 px corner).
    static let familyIndent: CGFloat = 20
    static let familyGuideLength: CGFloat = 10
    static let familyGuideRadius: CGFloat = 6

    static func rowShape() -> RoundedRectangle {
        RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
    }
}

/// Where the task list was read, kept by the window while another list takes its place (personal
/// agents, scheduled tasks, archived tasks) so it comes back as it was left: scrolled to the same
/// place, and not moved to the shown task or opening its project again unless another task is shown.
/// Not observed: the list reads it when it appears and writes it as it scrolls.
@MainActor final class SidebarListPlace {
    var offset: CGFloat?
    var selection: WindowItem?
}

/// Actions a split view's sidebar row offers, and the drops that create or grow one.
struct SidebarSplitActions {
    var togglePinned: (SplitGroup) -> Void = { _ in }
    var rename: (SplitGroup) -> Void = { _ in }
    var dissolve: (SplitGroup) -> Void = { _ in }
    var archive: (SplitGroup) -> Void = { _ in }
    /// A task dropped on another task's row: `(dropped, target)`. Nil where the window has no split views.
    var combine: ((UUID, UUID) -> Void)? = nil
    /// A task dropped on a split view's row.
    var add: (UUID, SplitGroup) -> Void = { _, _ in }
}

struct TaskSidebar: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let layout: SidebarProjection.Layout
    let allGroups: [WorkspaceGroup]
    let isRestoring: Bool
    /// The row the window shows. A task inside a split selects the split's row.
    let selection: WindowItem
    @Binding var searchText: String
    /// How the list groups its rows, chosen in the menu beside the search field; nil leaves the menu
    /// out. The layout above already groups them so.
    var grouping: Binding<SidebarGrouping>? = nil
    let onNewTask: () -> Void
    /// Opens the scheduled tasks in the task list's place.
    var onShowSchedules: (() -> Void)? = nil
    /// Which top-level section the window currently shows in its detail area.
    var section: ShellSection = .tasks
    /// Whether Home is the active destination in the Tasks section.
    var isHomeSelected = false
    /// Switches the detail surface to Mail, Calendar, or Personal agents; nil leaves those rows out.
    var onSelectSection: ((ShellSection) -> Void)? = nil
    let onActivate: (WindowItem) -> Void
    let onNewTaskInProject: (URL) -> Void
    var onAddProject: (() -> Void)? = nil
    @Bindable var projects: ProjectStore
    let onEditProject: (WorkspaceGroup) -> Void
    let onArchiveProjectChats: (WorkspaceGroup) -> Void
    var onArchiveMissingFolderTasks: ((WorkspaceGroup) -> Void)? = nil
    let onRemoveProject: (WorkspaceGroup) -> Void
    let onTogglePinned: (SessionRecord) -> Void
    let onArchive: (SessionRecord) -> Void
    /// A row action the window cannot take (another Mac's window, for what its host does not take from it) is nil, and
    /// its menu item shows dimmed.
    let onDelete: ((SessionRecord) -> Void)?
    let onRename: ((SessionRecord) -> Void)?
    /// "Rename from Recent Conversation", for a task whose harness offers it; nil where the window
    /// cannot take it, and the item is left out.
    var onRenameFromConversation: ((SessionRecord) -> Void)? = nil
    var onChooseAccount: ((SessionRecord) -> Void)? = nil
    let onMarkRead: ((SessionRecord) -> Void)?
    var onMarkUnread: ((SessionRecord) -> Void)? = { _ in }
    /// Moves a task to a project, or back to Chats (nil), from its row's context menu.
    var onMoveToProject: ((SessionRecord, Project?) -> Void)? = { _, _ in }
    /// Makes a chat a project of its own folder (`AppModel.makeProject(from:)`), from its row's
    /// "Move to project" menu; nil where the window cannot, and the item is left out.
    var onMakeProject: ((SessionRecord) -> Void)? = nil
    /// Moves a task in the sidebar's families, under another task or to the top level (nil), from
    /// its row's menu or a drop on a row (`TaskNesting`).
    var onNest: ((UUID, UUID?) -> Void)? = { _, _ in }
    /// Starts a new task nested under the chosen sidebar task, from its row's context menu.
    var onNewNestedTask: ((SessionRecord) -> Void)? = nil
    /// Archiving the tasks nested under a task whose pull requests merged (`SidebarMergedNestedTasks`),
    /// from its row's context menu; nil where the window cannot, and the item is left out.
    var mergedNestedArchive: SidebarMergedNestedArchive? = nil
    /// The projects' own actions (pin, edit, Show in Finder, archive chats, remove) change this Mac's projects and
    /// folders. Another Mac's window lists its host's, which only the host changes: they show dimmed there.
    var managesProjects = true
    var onRemoteProjectPin: ((WorkspaceGroup) -> Void)? = nil
    var canArchiveRemoteProject = false
    var remoteProjectMoveOptions: ((SessionRecord) -> TaskProjectMove.Options)? = nil
    /// What the sidebar ends with in place of its footer: another Mac's window names its host there.
    var footer: AnyView? = nil
    var splitActions = SidebarSplitActions()
    /// The footer's account button, Settings and Feedback, and the app-wide places the account menu opens.
    var accountMenu = SidebarAccountMenuContext()
    /// Collapsed projects and "Show more"; the layout above already reflects it.
    var disclosure: SidebarDisclosureStore? = nil
    /// The activity view, shown in place of the task list while it is on.
    var activity: SidebarActivity? = nil
    /// The person's cloud tasks, listed under Cloud after the tasks (`SidebarCloudItem`).
    var cloudItems: [SidebarCloudItem] = []
    /// Opens a cloud task: a Codex Cloud task's page, a dot's task in Personal agents; nil leaves the
    /// Cloud section out.
    var onOpenCloudItem: ((SidebarCloudItem) -> Void)? = nil
    /// Told when the list comes to its top or leaves it, where the shown task's place is held
    /// (`SidebarOrderHold`).
    var onListAtTopChange: (Bool) -> Void = { _ in }
    /// Told when the pointer comes onto the list or leaves it, where every row's place is held
    /// (`SidebarOrderHold.holdAll`): a row stays where the person saw it until the click.
    var onPointerOverList: (Bool) -> Void = { _ in }
    /// Where the list was left, if the window keeps it.
    var place: SidebarListPlace? = nil
    @FocusState private var isTaskListFocused: Bool
    @State private var position = ScrollPosition()
    /// The row last picked in the list, which is in view: the list does not scroll to it.
    @State private var pickedInList: WindowItem?
    /// The families as drawn, for the rows' menus and drops.
    @State private var nesting = SidebarNesting()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sidebarHoverCard) private var hoverCard
    @Environment(\.sidebarChatDrag) private var chatDrag
    /// Where the list's content is in the window, for the rows' hover cards.
    @State private var listOrigin = SidebarListOrigin()

    /// The shown row and whether it is pinned, which moves it between the pinned rows and its project.
    private struct ShownRowPin: Equatable {
        let item: WindowItem
        let isPinned: Bool?
    }

    private var shownRowPin: ShownRowPin {
        ShownRowPin(item: selection, isPinned: layout.rows.first { $0.id == selection }?.isPinned)
    }

    /// The rows arrow keys move through and the row Return opens: the activity list's while it is on.
    private var navigationLayout: SidebarProjection.Layout { activity?.layout ?? layout }
    private var navigationSelection: WindowItem { activity?.selection ?? selection }

    var body: some View {
        VStack(spacing: 0) {
            SidebarPlacesHeader(onHome: onNewTask, onShowSchedules: onShowSchedules, section: section,
                                isHomeSelected: isHomeSelected, onSelectSection: onSelectSection)

            HStack(spacing: 4) {
                SidebarSearchField(placeholder: L10n.string("Search tasks"), text: $searchText)
                if let grouping {
                    // The activity view lists its tasks in place of the grouped list.
                    SidebarGroupingMenu(grouping: grouping)
                        .disabled(activity != nil)
                }
            }
            .padding(.horizontal, SidebarMetrics.rowInset)
            .padding(.top, 8)
            .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 1)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: SidebarMetrics.rowSpacing) {
                        if isRestoring {
                            ParitySectionTitle(title: L10n.string("Projects"), trailingAction: onAddProject ?? onNewTask,
                                trailingLabel: L10n.string(onAddProject == nil ? "New task" : "Add project…"))
                                .padding(.horizontal, 13)

                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(L10n.string("Restoring tasks…"))
                                    .font(.yardlet(.caption, scale: interfaceScale))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 13)
                            .accessibilityElement(children: .combine)
                        } else if let activity {
                            activityEntry(activity)
                        } else if grouping?.wrappedValue == .state {
                            pinnedEntry()
                            ForEach(layout.states) { section in
                                stateEntry(section)
                            }
                            if layout.states.isEmpty, layout.pinned.isEmpty, !searchText.isEmpty, cloudRows.all.isEmpty {
                                Text(L10n.string("No matching tasks."))
                                    .font(.yardlet(.caption, scale: interfaceScale))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 13)
                            }
                            cloudEntry()
                        } else {
                            pinnedEntry()

                            if let chats = layout.chats {
                                chatsEntry(chats)
                            }

                            SidebarProjectsTitle(
                                isListed: !layout.sections.isEmpty || (layout.pinned.isEmpty && layout.chats == nil),
                                onAdd: onAddProject ?? onNewTask,
                                addLabel: L10n.string(onAddProject == nil ? "New task" : "Add project…"),
                                topPadding: layout.pinned.isEmpty && layout.chats == nil ? 0 : 16,
                                taskToMakeProject: taskToMakeProject, onMakeProject: onMakeProject,
                                chatDrag: onMakeProject == nil ? nil : chatDrag)

                            if layout.sections.isEmpty, layout.pinned.isEmpty, layout.chats == nil, !searchText.isEmpty,
                               cloudRows.all.isEmpty {
                                Text(L10n.string("No matching tasks."))
                                    .font(.yardlet(.caption, scale: interfaceScale))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 13)
                            } else {
                                ForEach(layout.sections) { section in
                                    projectEntry(section)
                                }
                            }
                            cloudEntry()
                        }
                    }
                    .padding(.top, 16)
                    .padding(.bottom, 12)
                    // The rows' frames are read in the content, which scrolling leaves as they are.
                    .coordinateSpace(.named(SidebarListOrigin.contentSpace))
                    .modifier(SidebarChatDragTracking(chatDrag: onMakeProject == nil ? nil : chatDrag,
                                                      takes: { taskToMakeProject($0) != nil }))
                }
                .scrollPosition($position)
                .environment(\.sidebarListOrigin, listOrigin)
                // Rows passing under a pointer at rest take it once the list rests.
                .restsHoverWhileScrolling()
                .onGeometryChange(for: CGPoint.self) {
                    $0.frame(in: .named(SidebarHoverCardMetrics.space)).origin
                } action: { listOrigin.scrollView = $0 }
                // A row's hover card closes as the list scrolls under it.
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { old, new in
                    listOrigin.offset = new
                    // A list made again first reports where it starts, which is not where it was left.
                    guard old != new else { return }
                    hoverCard?.sidebarScrolled()
                    place?.offset = new
                }
                .onScrollGeometryChange(for: Bool.self) {
                    $0.contentOffset.y + $0.contentInsets.top <= 1
                } action: { _, atTop in
                    onListAtTopChange(atTop)
                }
                .onHover { onPointerOverList($0) }
                // A list hidden or replaced under the pointer hears no pointer leave it.
                .onDisappear { onPointerOverList(false) }
                .focusable()
                .focusEffectDisabled()
                .focused($isTaskListFocused)
                .onMacKeyPress(.nextItem) {
                    moveSelection(by: 1)
                    return .handled
                }
                .onMacKeyPress(.previousItem) {
                    moveSelection(by: -1)
                    return .handled
                }
                .onMacKeyPress(.chooseItem) {
                    guard navigationSelection != .home else { return .ignored }
                    onActivate(navigationSelection)
                    return .handled
                }
                // The list follows a task shown from elsewhere (the keyboard, a notification, a tab). A row
                // picked in the list is in view already, and scrolling to it moved the list under the
                // pointer: the lazy list scrolls to its estimate of the row's place first.
                .onChange(of: selection, initial: true) { old, item in
                    let picked = pickedInList
                    pickedInList = nil
                    // Coming back to the task shown when the list was left: the list is where it was.
                    // Made again for another task, the old place is no longer the list's.
                    if old == item, place?.selection == item, let offset = place?.offset {
                        position.scrollTo(y: offset)
                        return
                    }
                    if old == item { place?.offset = nil }
                    if item != .home, item != picked { proxy.scrollTo(item) }
                }
                // Going to a task in a collapsed project opens the project, as the Codex app does
                // when its sidebar sees a new current chat (also when the sidebar appears); a
                // project collapsed around the shown task stays so until another task is shown.
                // A state the list is grouped by opens the same way.
                .onChange(of: selection, initial: true) { old, item in
                    defer { place?.selection = item }
                    guard old != item || place?.selection != item else { return }
                    guard let disclosure, item != .home,
                          let key = SidebarProjection.disclosureKey(holding: item, in: layout),
                          disclosure.isCollapsed(key) else { return }
                    disclosure.expand(key)
                }
                // Pinning or unpinning the shown row moves it: the list follows it there. Another row
                // shown is the selection's to follow, or not.
                .onChange(of: shownRowPin) { old, new in
                    guard new.item != .home, old.item == new.item, old.isPinned != nil, new.isPinned != nil else { return }
                    proxy.scrollTo(new.item)
                }
                .onChange(of: searchText) { _, _ in
                    let ids = navigationLayout.rows.map(\.id)
                    let target = ids.contains(navigationSelection) ? navigationSelection : ids.first
                    if let target { proxy.scrollTo(target) }
                }
                // The rows' menus and drops read the families as drawn when the person acts on a row.
                .onChange(of: layout, initial: true) { _, layout in
                    nesting.layout = layout
                    nesting.nest = onNest ?? { _, _ in }
                }
            }

            Rectangle().fill(ParityTheme.separator).frame(height: 1)

            // A staged build ready to install, over the footer as the Claude app's update strip is.
            if let update = accountMenu.update() {
                SidebarUpdateStrip(line: update) { accountMenu.onSelect(.installUpdate) }
                    .padding(.horizontal, 4)
                    .padding(.top, 6)
            }
            // The person on this Mac, whose menu holds Settings, the accounts, archived tasks and the
            // other app-wide places, then Settings and Feedback as icons.
            Group {
                if let footer {
                    footer
                } else {
                    SidebarFooter(context: accountMenu)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 5)
            .accessibilitySortPriority(ParityAccessibility.secondary)
        }
        .background(ParityTheme.sidebar)
        .focusSection()
    }

    /// A project's label and, while it is expanded, its task rows flush under it, the "No chats"
    /// line when it has none, and "Show more" when it holds more than it lists.
    @ViewBuilder
    private func projectEntry(_ section: SidebarSection) -> some View {
        let group = section.group
        let completeGroup = allGroups.first { $0.workspaceURL == group.workspaceURL } ?? group
        ProjectTaskHeader(
            group: group,
            completeGroup: completeGroup,
            nestedSessions: section.allRows.flatMap(\.familySessions),
            isCollapsed: section.isCollapsed,
            projects: projects,
            managesProject: managesProjects,
            remotePin: onRemoteProjectPin.map { action in { action(completeGroup) } },
            canArchiveRemoteProject: canArchiveRemoteProject,
            onToggle: { toggle(section.disclosureKey) },
            onNewTask: { onNewTaskInProject(group.workspaceURL) },
            onEditProject: { onEditProject(completeGroup) },
            onArchiveChats: { onArchiveProjectChats(completeGroup) },
            onArchiveMissingFolderTasks: onArchiveMissingFolderTasks.map { action in { action(completeGroup) } },
            onRemoveProject: { onRemoveProject(completeGroup) },
            taskToMove: { id in completeGroup.project.flatMap { taskToMove(id, to: $0) } },
            onMoveTask: completeGroup.project.flatMap { project in
                onMoveToProject.map { move in { move($0, project) } }
            }
        )
        if !section.isCollapsed {
            ForEach(section.rows) { row in
                familyEntry(row, under: completeGroup)
            }
            if section.showsEmptyState {
                SidebarNestedLine {
                    Text(L10n.string("No chats"))
                        .foregroundStyle(.secondary)
                        .opacity(0.5)
                }
            }
            if section.hiddenRowCount > 0 {
                SidebarShowMoreButton { disclosure?.showMore(section.disclosureKey) }
                    .padding(.horizontal, 4)
            }
            Color.clear
                .frame(height: SidebarMetrics.groupBottomSpacing - SidebarMetrics.rowSpacing)
                .accessibilityHidden(true)
        }
    }

    /// The listed task with `id` and the moves its row's "Move to project" menu offers, for a drop.
    private func listedTask(_ id: UUID) -> (session: SessionRecord, moves: TaskProjectMove.Options)? {
        for row in layout.rows {
            guard case let .session(session) = row.content, session.id == id else { continue }
            return (session, remoteProjectMoveOptions?(session) ?? TaskProjectMove.options(
                for: session, visibleProjects: allGroups.compactMap(\.project), projects: projects.projects))
        }
        return nil
    }

    /// The listed task with `id`, when a drop on Projects can make it a project of its own folder
    /// (`TaskProjectMove.Options.canMakeProject`).
    private func taskToMakeProject(_ id: UUID) -> SessionRecord? {
        listedTask(id).flatMap { $0.moves.canMakeProject ? $0.session : nil }
    }

    /// The listed task with `id`, when a drop on `project`'s row can move it there.
    private func taskToMove(_ id: UUID, to project: Project) -> SessionRecord? {
        listedTask(id).flatMap { $0.moves.allows(project) ? $0.session : nil }
    }

    /// The Chats section, above the projects as in the Codex app: its rows read and act like the
    /// rows under a project, with "Show more" when it holds more than it lists.
    @ViewBuilder
    private func chatsEntry(_ chats: SidebarChats) -> some View {
        ParitySectionTitle(title: L10n.string("Chats"))
            .padding(.horizontal, 13)
            .padding(.top, layout.pinned.isEmpty ? 0 : 16)
            .padding(.bottom, 2)
        ForEach(chats.rows) { row in
            familyEntry(row, under: nil, inChats: true)
        }
        if chats.hiddenRowCount > 0 {
            SidebarShowMoreButton { disclosure?.showMore(SidebarChats.disclosureKey) }
                .padding(.horizontal, 4)
        }
    }

    /// The cloud tasks a search keeps, and the first few of them until "Show more" lists more, as
    /// Chats lists its rows.
    private var cloudRows: (all: [SidebarCloudItem], shown: [SidebarCloudItem]) {
        guard onOpenCloudItem != nil else { return ([], []) }
        let all = SidebarCloudItem.matching(cloudItems, search: searchText)
        let limit = disclosure?.disclosure.limit(for: CodexCloudTasks.disclosureKey)
        return (all, limit.map { Array(all.prefix($0)) } ?? all)
    }

    /// The Cloud section after the tasks, a group of its own as the Codex app's sidebar keeps its cloud
    /// group: the person's Codex Cloud tasks and the Codex tasks their dots started.
    @ViewBuilder
    private func cloudEntry() -> some View {
        let rows = cloudRows
        if let onOpenCloudItem, !rows.all.isEmpty {
            ParitySectionTitle(title: L10n.string("Cloud"))
                .padding(.horizontal, 13)
                .padding(.top, 16)
                .padding(.bottom, 2)
            ForEach(rows.shown) { item in
                SidebarCloudTaskRow(item: item) { onOpenCloudItem(item) }
                    .equatable()
                    .padding(.horizontal, 4)
                    .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 2)
            }
            if rows.all.count > rows.shown.count {
                SidebarShowMoreButton { disclosure?.showMore(CodexCloudTasks.disclosureKey) }
                    .padding(.horizontal, 4)
            }
        }
    }

    /// The pinned rows under their title, above the projects or the states.
    @ViewBuilder
    private func pinnedEntry() -> some View {
        if !layout.pinned.isEmpty {
            ParitySectionTitle(title: L10n.string("Pinned"))
                .padding(.horizontal, 13)
                .padding(.bottom, 2)
            ForEach(layout.pinned) { row in
                familyEntry(row, under: nil)
            }
        }
    }

    /// A state's label and, while it is expanded, its rows, each with its project under its title,
    /// and "Show more" when it holds more than it lists, as a project lists its rows.
    @ViewBuilder
    private func stateEntry(_ section: SidebarStateSection) -> some View {
        SidebarStateHeader(title: section.title, isCollapsed: section.isCollapsed,
                           isFirst: section.id == layout.states.first?.id && layout.pinned.isEmpty) {
            toggle(section.disclosureKey)
        }
        if !section.isCollapsed {
            ForEach(section.rows) { row in
                familyEntry(row, under: nil)
            }
            if section.hiddenRowCount > 0 {
                SidebarShowMoreButton { disclosure?.showMore(section.disclosureKey) }
                    .padding(.horizontal, 4)
            }
            Color.clear
                .frame(height: SidebarMetrics.groupBottomSpacing - SidebarMetrics.rowSpacing)
                .accessibilityHidden(true)
        }
    }

    private func toggle(_ key: String) {
        guard let disclosure else { return }
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            disclosure.toggle(key)
        }
    }

    /// A row and the tasks nested under it (`SidebarRow.children`), as the Claude app lists a
    /// family: each nested task a level in from the task it was started from
    /// (`SidebarRow.familyPlace`), joined by a guide, and, while the family is collapsed, a line
    /// counting the nested tasks it hides that opens it again.
    @ViewBuilder
    private func familyEntry(_ row: SidebarRow, under group: WorkspaceGroup?, inChats: Bool = false) -> some View {
        rowEntry(row, under: group, title: inChats ? SidebarProjection.chatRowTitle(for: row) : nil)
        ForEach(row.children) { child in
            rowEntry(child, under: group, title: inChats ? SidebarProjection.chatRowTitle(for: child) : nil)
        }
        if !row.hiddenChildren.isEmpty, case let .session(parent) = row.content {
            SidebarFamilySummaryLine(
                hidden: row.hiddenChildren, showsMore: !row.children.isEmpty,
                onExpand: { toggleFamily(of: parent.id) }
            )
            .padding(.horizontal, 4)
            .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 2)
        }
    }

    private func toggleFamily(of sessionID: UUID) {
        guard let disclosure else { return }
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            disclosure.toggle(SidebarProjection.familyKey(for: sessionID))
        }
    }

    /// "Hide nested sessions" or "Show nested sessions" on a row with tasks nested under it.
    private func familyToggle(for row: SidebarRow) -> SidebarFamilyToggle? {
        guard row.hasFamily, disclosure != nil, case let .session(session) = row.content else { return nil }
        let collapsed = disclosure?.isCollapsed(SidebarProjection.familyKey(for: session.id)) ?? false
        return SidebarFamilyToggle(isCollapsed: collapsed) { toggleFamily(of: session.id) }
    }

    /// A task or split row; under a project when `group` is set, in Pinned, Chats or a state
    /// otherwise. `title` replaces the row's own title where a section names it differently (Chats).
    /// A row listed by state names its project or Chats under its title, a nested row by its family.
    @ViewBuilder
    private func rowEntry(_ row: SidebarRow, under group: WorkspaceGroup?, title: String? = nil) -> some View {
        let listed = listedProject(of: row)
        Group {
            switch row.content {
            case let .session(session):
                SidebarTaskEntry(
                    session: session,
                    title: title ?? listed?.title
                        ?? group.map { SidebarProjection.rowTitle(for: session, under: $0) } ?? session.title,
                    subtitle: row.isNestedChild ? nil : listed?.subtitle,
                    projectName: listed == nil ? group.map { $0.project?.name } ?? projectName(of: session)
                        : listed?.projectName,
                    familyPlace: row.familyPlace,
                    familyToggle: familyToggle(for: row),
                    nestedTaskIDs: row.nestedSessions.map(\.id),
                    isSelected: section == .tasks && selection == row.id,
                    onSelect: { pick(row.id) },
                    onTogglePinned: onTogglePinned,
                    onArchive: onArchive,
                    onDelete: onDelete,
                    onRename: onRename,
                    onRenameFromConversation: onRenameFromConversation,
                    onChooseAccount: onChooseAccount,
                    onMarkRead: onMarkRead,
                    onMarkUnread: onMarkUnread,
                    projectMove: remoteProjectMoveOptions?(session) ?? TaskProjectMove.options(
                        for: session, visibleProjects: allGroups.compactMap(\.project),
                        projects: projects.projects),
                    onMoveToProject: onMoveToProject.map { move in { move(session, $0) } },
                    onMakeProject: onMakeProject.map { make in { make(session) } },
                    onDropTask: splitActions.combine.map { combine in { dropped in combine(dropped, session.id) } },
                    // A task moves among the families of its project's list, which the states mix.
                    nesting: onNest == nil || row.project != nil ? nil : nesting,
                    onNewNestedTask: onNewNestedTask,
                    mergedNestedArchive: mergedNestedArchive
                )
                .equatable()
            case let .split(split, members):
                SidebarSplitEntry(
                    split: split,
                    members: members,
                    title: title ?? listed?.title ?? group.map { SidebarProjection.rowTitle(for: row, under: $0) } ?? row.title,
                    isSelected: section == .tasks && selection == row.id,
                    onSelect: { pick(row.id) },
                    actions: splitActions
                )
            }
        }
        .padding(.horizontal, 4)
        .id(row.id)
        .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 2)
    }

    /// What a row listed by state shows of where it belongs: its title there, the project's name or
    /// Chats under it, and the project's name for its hover card.
    private struct ListedProject {
        let title: String
        let subtitle: String
        let projectName: String?
    }

    private func listedProject(of row: SidebarRow) -> ListedProject? {
        switch row.project {
        case nil:
            return nil
        case .chats:
            return ListedProject(title: SidebarProjection.chatRowTitle(for: row), subtitle: L10n.string("Chats"),
                                 projectName: nil)
        case let .project(key):
            guard let group = allGroups.first(where: { $0.workspaceURL.standardizedFileURL == key }) else { return nil }
            return ListedProject(title: SidebarProjection.rowTitle(for: row, under: group), subtitle: group.displayName,
                                 projectName: group.project?.name)
        }
    }

    /// The project a task listed outside its project's section belongs to (a pinned row, the activity
    /// view); nil for a chat.
    private func projectName(of session: SessionRecord) -> String? {
        allGroups.first { $0.sessions.contains { $0.id == session.id } }?.project?.name
    }

    /// Shows a row the person picked in the list.
    private func pick(_ item: WindowItem) {
        pickedInList = item
        onActivate(item)
    }

    private func moveSelection(by offset: Int) {
        guard let target = SidebarProjection.targetRow(
            in: navigationLayout, selected: navigationSelection, offset: offset
        ) else { return }
        onActivate(target)
    }

    /// The activity view: the "Priority" heading with its options, then one row per task, each
    /// with its project under the title, as the Codex app's priority list has them.
    @ViewBuilder
    private func activityEntry(_ activity: SidebarActivity) -> some View {
        SidebarActivityHeader(canMarkAllRead: activity.canMarkAllRead, onMarkAllRead: activity.onMarkAllRead)
            .padding(.leading, 13)
            .padding(.trailing, 8)
            .padding(.bottom, 2)
        if activity.sessions.isEmpty {
            Text(L10n.string(searchText.isEmpty ? "Nothing needs attention" : "No matching tasks."))
                .font(.yardlet(.callout, scale: interfaceScale))
                .foregroundStyle(.secondary)
                .opacity(searchText.isEmpty ? 0.7 : 1)
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
        }
        ForEach(activity.sessions) { session in
            let subtitle = activity.subtitle(session)
            SidebarTaskEntry(
                session: session,
                title: activityTitle(for: session),
                subtitle: subtitle.isEmpty ? nil : subtitle,
                projectName: projectName(of: session),
                isSelected: section == .tasks && activity.selectedSessionID == session.id,
                onSelect: { pick(.session(session.id)) },
                onTogglePinned: onTogglePinned,
                onArchive: onArchive,
                onDelete: onDelete,
                onRename: onRename,
                onRenameFromConversation: onRenameFromConversation,
                onChooseAccount: onChooseAccount,
                onMarkRead: onMarkRead,
                onMarkUnread: onMarkUnread,
                projectMove: remoteProjectMoveOptions?(session) ?? TaskProjectMove.options(
                    for: session, visibleProjects: allGroups.compactMap(\.project),
                    projects: projects.projects),
                onMoveToProject: onMoveToProject.map { move in { move(session, $0) } },
                onMakeProject: onMakeProject.map { make in { make(session) } },
                onDropTask: splitActions.combine.map { combine in { dropped in combine(dropped, session.id) } }
            )
            .equatable()
            .padding(.horizontal, 4)
            .id(WindowItem.session(session.id))
            .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 2)
        }
    }

    /// The title the task has in the task list: without its project's name, which the line under
    /// it shows.
    private func activityTitle(for session: SessionRecord) -> String {
        if let group = allGroups.first(where: { $0.sessions.contains { $0.id == session.id } }) {
            return SidebarProjection.rowTitle(for: session, under: group)
        }
        return SidebarProjection.chatRowTitle(for: SidebarRow(content: .session(session)))
    }
}

/// The activity view's heading, the Codex app's "Priority" with its options menu, which here
/// holds only "Mark all as read".
private struct SidebarActivityHeader: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let canMarkAllRead: Bool
    let onMarkAllRead: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(L10n.string("Priority"))
                .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Menu {
                Button(L10n.string("Mark all as read"), action: onMarkAllRead)
                    .disabled(!canMarkAllRead)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .parityPointer()
            .help(L10n.string("Activity view options"))
            .accessibilityLabel(L10n.string("Activity view options"))
        }
    }
}

/// The task list's grouping beside its search field, the Claude app's "Group by" (in the filter button
/// at the head of its Code list): by project, the list as it always was, or by state.
private struct SidebarGroupingMenu: View {
    @Binding var grouping: SidebarGrouping
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Menu {
            Section(L10n.string("Group by")) {
                Picker(L10n.string("Group by"), selection: $grouping) {
                    ForEach(SidebarGrouping.allCases, id: \.self) { grouping in
                        Text(Self.title(grouping)).tag(grouping)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 12 * interfaceScale, weight: .semibold))
                .foregroundStyle(isEnabled ? .secondary : .tertiary)
                .frame(width: 28 * interfaceScale, height: SidebarMetrics.rowHeight * interfaceScale)
                .background(isHovering && isEnabled ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
                .contentShape(Rectangle())
        }
        // SwiftUI draws the label, so the whole slot beside the search field opens the menu.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .parityPointer()
        .onHover { isHovering = $0 }
        // Only the activity view turns it off (`TaskSidebar`), which lists its tasks ungrouped.
        .help(L10n.string(isEnabled ? "Group by" : "Turn off the activity view to group tasks"))
        .accessibilityLabel(L10n.string("Group by"))
        .accessibilityValue(Self.title(grouping))
    }

    static func title(_ grouping: SidebarGrouping) -> String {
        switch grouping {
        case .project: L10n.string("Project")
        case .state: L10n.string("State")
        }
    }
}

/// A state's label over its rows in a list grouped by state, drawn as a project's label is: faint and
/// small, collapsing and expanding the rows under it, with a caret after it while collapsed or hovered.
private struct SidebarStateHeader: View {
    let title: String
    let isCollapsed: Bool
    /// Nothing is listed above it, so it leaves no space above.
    let isFirst: Bool
    let onToggle: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: SidebarMetrics.projectHeaderFontSize * interfaceScale))
                    .foregroundStyle(isHovering ? .primary : .secondary)
                    .lineLimit(1)
                DisclosureCaret(isOpen: !isCollapsed, size: 8 * interfaceScale)
                    .foregroundStyle(.secondary)
                    .opacity(isCollapsed || isHovering ? 1 : 0)
                Spacer(minLength: 4)
            }
            .padding(.leading, SidebarMetrics.projectHeaderLeading - SidebarMetrics.rowInset)
            .padding(.trailing, SidebarMetrics.rowTrailingPadding)
            .frame(height: SidebarMetrics.projectHeaderHeight * interfaceScale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .onRestingHover { isHovering = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(L10n.string(isCollapsed ? "Collapsed" : "Expanded"))
        .accessibilityAddTraits(.isHeader)
        .padding(.top, isFirst ? 0 : SidebarMetrics.projectHeaderTopSpacing)
        .padding(.horizontal, SidebarMetrics.rowInset)
        .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 2)
    }
}

/// A project's label over its tasks, faint and small as the Claude app's Code list labels a group
/// (2026-10-16, the person's request). Clicking it collapses or expands the tasks under it, as in
/// the Codex app, and a caret after the name shows which; hovering brightens it and shows its
/// summary and the options and New task actions. A collapsed project keeps its tasks' running and
/// unread marks at its end.
private struct ProjectTaskHeader: View {
    let group: WorkspaceGroup
    let completeGroup: WorkspaceGroup
    /// The tasks nested under the project, shown or not.
    let nestedSessions: [SessionRecord]
    let isCollapsed: Bool
    @Bindable var projects: ProjectStore
    /// The project's own actions change this Mac's projects and folders (`TaskSidebar.managesProjects`).
    let managesProject: Bool
    var remotePin: (() -> Void)? = nil
    var canArchiveRemoteProject = false
    let onToggle: () -> Void
    let onNewTask: () -> Void
    let onEditProject: () -> Void
    let onArchiveChats: () -> Void
    var onArchiveMissingFolderTasks: (() -> Void)? = nil
    let onRemoveProject: () -> Void
    /// The listed task with a dragged task's ID, when it can move to this project: a drop on the row
    /// moves it here, as its "Move to project" menu does.
    var taskToMove: (UUID) -> SessionRecord? = { _ in nil }
    /// Nil where the window cannot move a task, and the row takes no drop.
    var onMoveTask: ((SessionRecord) -> Void)? = nil
    @State private var isHovering = false
    /// A task that can move to this project is dragged over its row.
    @State private var isDropTargeted = false
    @Environment(\.shellBusyTaskIDs) private var shellBusyTaskIDs
    @Environment(\.taskAttentionDetails) private var attentionDetails
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(TaskResourceMonitor.self) private var resources: TaskResourceMonitor?

    private var displayName: String { completeGroup.displayName }

    /// A collapsed project keeps its busy tasks' CPU on its own row, as it keeps their state.
    private var collapsedCPUPercent: Int? {
        guard isCollapsed, let resources else { return nil }
        let ids = nestedSessions.map(\.id)
        return SidebarTaskIndicatorProjection.cpuPercent(for: ids, busyCPU: resources.busyCPU(of: ids))
    }

    private var helpText: String {
        var lines = [summary]
        if let collapsedStatus { lines.append(collapsedStatus.help) }
        if let collapsedCPUPercent { lines.append(SidebarCPUIndicatorView.help(collapsedCPUPercent)) }
        return lines.joined(separator: "\n")
    }

    private var accessibilityStatus: String {
        var parts = [L10n.string(isCollapsed ? "Collapsed" : "Expanded"), taskSummary]
        if let collapsedStatus { parts.append(collapsedStatus.accessibilityName) }
        if let collapsedCPUPercent { parts.append(L10n.format("CPU %lld%%", collapsedCPUPercent)) }
        return parts.joined(separator: ", ")
    }

    private var isPinned: Bool { completeGroup.project?.isPinned ?? false }

    private func togglePinned() {
        if let remotePin { remotePin(); return }
        guard let id = completeGroup.project?.id else { return }
        projects.togglePinned(id)
    }

    private var activeTaskCount: Int {
        completeGroup.sessions.count {
            $0.status == .running || $0.status == .waitingForApproval || shellBusyTaskIDs.contains($0.id)
        }
    }

    private var taskSummary: String {
        L10n.format("%lld tasks · %lld active", completeGroup.sessions.count, activeTaskCount)
    }

    /// The summary the Codex app shows in the project's hover card: name, counts, folders.
    private var summary: String {
        let roots = completeGroup.roots.map { ProjectSidebarPresentation.abbreviatedPath(for: $0) }
        return ([displayName, taskSummary] + roots).joined(separator: "\n")
    }

    /// A collapsed project shows its most urgent task's state, as the Codex app's collapsed project
    /// shows a running or unread mark for the chats under it.
    private var collapsedStatus: SidebarTaskStatus? {
        guard isCollapsed else { return nil }
        return SidebarTaskIndicatorProjection.summary(of: nestedSessions, details: attentionDetails,
                                                      shellBusy: shellBusyTaskIDs)
    }

    private var trailingItems: [SidebarRowTrailingItem] {
        SidebarTaskIndicatorProjection.trailingItems(cpuPercent: collapsedCPUPercent, status: collapsedStatus)
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            Button(action: onToggle) {
                HStack(spacing: 4) {
                    Text(displayName)
                        .font(.system(size: SidebarMetrics.projectHeaderFontSize * interfaceScale, weight: .semibold))
                        .foregroundStyle(isHovering ? .primary : .secondary)
                        .lineLimit(1)
                    // The Claude app's caret after the name: shown while collapsed, and on hover
                    // turned down while open.
                    DisclosureCaret(isOpen: !isCollapsed, size: 8 * interfaceScale)
                        .foregroundStyle(.secondary)
                        .opacity(isCollapsed || isHovering ? 1 : 0)
                    Spacer(minLength: 4)
                    if !isHovering {
                        SidebarRowTrailingItemsView(items: trailingItems)
                    }
                }
                .padding(.leading, SidebarMetrics.projectHeaderLeading - SidebarMetrics.rowInset)
                .padding(.trailing, isHovering ? 58 : SidebarMetrics.rowTrailingPadding)
                .frame(height: SidebarMetrics.projectHeaderHeight * interfaceScale)
                .background(isHovering ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .parityPointer()
            .help(helpText)
            .accessibilityLabel(L10n.format("Project %@", displayName))
            .accessibilityValue(accessibilityStatus)
            .accessibilityHint(L10n.string(isCollapsed ? "Expand folder" : "Collapse folder"))
            .accessibilityAddTraits(.isHeader)

            if isHovering {
                HStack(spacing: 0) {
                    Menu {
                        projectOptions
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11 * interfaceScale, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .parityPointer()
                    .accessibilityLabel(L10n.string("Project options"))

                    ProjectHoverActionButton(
                        systemName: "square.and.pencil",
                        label: L10n.string("New task in project"),
                        action: onNewTask
                    )
                }
                .padding(.trailing, 3)
            }
        }
        .onRestingHover { isHovering = $0 }
        .contextMenu {
            projectOptions
        }
        .background(isDropTargeted ? ParityTheme.selectedFill : .clear, in: SidebarMetrics.rowShape())
        .padding(.top, SidebarMetrics.projectHeaderTopSpacing)
        .padding(.horizontal, SidebarMetrics.rowInset)
        .modifier(SidebarProjectDropModifier(take: taskToMove, perform: onMoveTask, isTargeted: $isDropTargeted))
        .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 2)
    }

    @ViewBuilder
    private var projectOptions: some View {
        Button(isPinned ? L10n.string("Unpin project") : L10n.string("Pin project"), action: togglePinned)
            .disabled(completeGroup.project == nil || (!managesProject && remotePin == nil))
        Button(L10n.string("Edit project"), action: onEditProject)
            .disabled(completeGroup.project == nil || !managesProject)
        Divider()
        Button(L10n.string("Show in Finder")) {
            NSWorkspace.shared.activateFileViewerSelecting([group.workspaceURL])
        }
        .disabled(!managesProject)
        Divider()
        Button(L10n.string("Archive chats"), action: onArchiveChats)
            .disabled(completeGroup.sessions.isEmpty || (!managesProject && !canArchiveRemoteProject))
        if let onArchiveMissingFolderTasks {
            Button(L10n.string("Archive tasks with missing folders…"), action: onArchiveMissingFolderTasks)
                .disabled(completeGroup.sessions.isEmpty)
        }
        Divider()
        Button(L10n.string("Remove project"), role: .destructive, action: onRemoveProject)
            .disabled(completeGroup.project == nil || !managesProject)
    }
}

/// A line under a project's label where its rows' titles start: "No chats".
private struct SidebarNestedLine<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 0) {
            content
                .font(.parity(.control, scale: interfaceScale))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, SidebarMetrics.rowInset + SidebarRowLeading<EmptyView>.titleLeading())
        .frame(height: SidebarMetrics.secondaryLineHeight * interfaceScale)
    }
}

/// "Show more" under a project that holds more rows than it lists (Codex draws it in tertiary at regular weight;
/// Yardlet keeps it secondary so it reads before the pointer reaches it), where the rows' titles start. Each press lists ten more until the project is collapsed.
private struct SidebarShowMoreButton: View {
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Text(L10n.string("Show more"))
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(isHovering ? .primary : .secondary)
                Spacer(minLength: 0)
            }
            .padding(.leading, SidebarRowLeading<EmptyView>.titleLeading())
            .frame(height: SidebarMetrics.secondaryLineHeight * interfaceScale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .onRestingHover { isHovering = $0 }
        .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 2)
    }
}

/// A row's tasks keep using a lot of CPU (Task Resource Usage): a CPU mark and their recent CPU,
/// before the running and unread marks, as quiet as they are. Shown only while busy.
struct SidebarCPUIndicatorView: View {
    let percent: Int
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "cpu")
                .font(.system(size: 10 * interfaceScale, weight: .medium))
            Text(verbatim: "\(percent)%")
                .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
        }
        .foregroundStyle(.secondary)
        .fixedSize()
        .padding(.horizontal, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.format("CPU %lld%%", percent))
    }

    /// The line a row's help adds while it shows the mark.
    static func help(_ percent: Int) -> String {
        L10n.format("Processes are using %lld%% CPU (10-second average)", percent)
    }
}

/// The marks at a row's end, drawn in the order `SidebarTaskIndicatorProjection.trailingItems`
/// gives them.
struct SidebarRowTrailingItemsView: View {
    let items: [SidebarRowTrailingItem]
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            switch item {
            case .scheduled:
                Image(systemName: "clock")
                    .font(.system(size: 10 * interfaceScale, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 14 * interfaceScale, height: 14 * interfaceScale)
                    .accessibilityHidden(true)
            case .worktree:
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 10 * interfaceScale, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 14 * interfaceScale, height: 14 * interfaceScale)
                    .accessibilityHidden(true)
            case let .pullRequest(mark):
                // The Claude app's 12 pt state glyph, without the number.
                Image(systemName: mark.glyph.systemName)
                    .font(.system(size: 10 * interfaceScale, weight: .semibold))
                    .foregroundStyle(TaskPullRequestBadgeView.color(mark.tone))
                    .frame(width: 14 * interfaceScale, height: 14 * interfaceScale)
                    .accessibilityHidden(true)
            case let .cpu(percent):
                SidebarCPUIndicatorView(percent: percent)
            case let .status(status):
                SidebarTaskStatusView(status: status)
            }
        }
    }
}

/// A task's state at a row's end, as the Claude app's Code session list marks it at the row's end:
/// a 6 pt dot (`status-dot`) — green for an approval and amber for a question (the Claude app draws
/// both waiting states amber; Yardlet keeps its green for an approval so the two stay apart), a
/// gray dot that blinks while a turn runs (`dframe-dot-blink`, still with Reduce Motion), the blue
/// unread dot — and, in place of a dot, the Claude app's red warning mark for a failed turn and its
/// usage gauge for a plan limit. Every mark is the same 14 pt wide, so a title is never cut for it.
struct SidebarTaskStatusView: View {
    let status: SidebarTaskStatus
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    /// The dot's diameter, the Claude app's `.status-dot` (6 px).
    static let dotSize: CGFloat = 6

    var body: some View {
        content
            .frame(width: 14 * interfaceScale, height: 14 * interfaceScale)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status.accessibilityName)
    }

    @ViewBuilder
    private var content: some View {
        switch status {
        case .awaitingApproval:
            SidebarStatusDot(color: ParityTheme.statusSuccess)
        case .needsInput:
            SidebarStatusDot(color: ParityTheme.statusWarning)
        case .waitingInBrowser:
            // The browser's globe, in the color of a question waiting for the person.
            Image(systemName: "globe")
                .font(.system(size: 10 * interfaceScale, weight: .semibold))
                .foregroundStyle(ParityTheme.statusWarning)
        case .failed:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 10 * interfaceScale, weight: .semibold))
                .foregroundStyle(.red)
        case .usageLimit:
            Image(systemName: "gauge.with.dots.needle.100percent")
                .font(.system(size: 10 * interfaceScale, weight: .medium))
                .foregroundStyle(ParityTheme.statusWarning)
        case .running:
            SidebarStatusDot(color: .secondary, blinks: true)
        case .reconnecting:
            Image(systemName: "network.slash")
                .font(.system(size: 10 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondary)
        case .unread:
            SidebarStatusDot(color: ParityTheme.accent)
        }
    }
}

/// The Claude app's status dot. A working dot fades to 30% and back every 1.2 s (`BlinkingDot`), and
/// holds still with Reduce Motion.
private struct SidebarStatusDot: View {
    let color: Color
    var blinks = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let diameter = SidebarTaskStatusView.dotSize * interfaceScale
        if blinks, !reduceMotion {
            BlinkingDot(color: color, diameter: diameter)
        } else {
            Circle()
                .fill(color)
                .frame(width: diameter, height: diameter)
        }
    }
}

private struct ProjectHoverActionButton: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Equal when it would show the same row: its actions are bound to the same task and window, so a
/// window redraw that changed nothing the row shows does not redraw it.
struct SidebarTaskEntry: View, @MainActor Equatable {
    let session: SessionRecord
    /// The title the row shows; under a project, without the project's name.
    let title: String
    /// A second line under the title: the project, in the activity view.
    var subtitle: String? = nil
    /// The project the task belongs to, for its hover card; nil for a chat. A value rather than a
    /// lookup the window hands down, so a window update that changes no name draws no row again.
    var projectName: String? = nil
    /// Where the row sits in the family it is nested in, when it is a task started from another.
    var familyPlace: SidebarFamilyPlace? = nil
    /// Hiding or showing the tasks nested under this one, when it has any.
    var familyToggle: SidebarFamilyToggle? = nil
    /// Every task nested under this one, shown or hidden, for its menu to offer archiving those whose
    /// pull requests merged.
    var nestedTaskIDs: [UUID] = []
    let isSelected: Bool
    let onSelect: () -> Void
    let onTogglePinned: (SessionRecord) -> Void
    let onArchive: (SessionRecord) -> Void
    let onDelete: ((SessionRecord) -> Void)?
    let onRename: ((SessionRecord) -> Void)?
    var onRenameFromConversation: ((SessionRecord) -> Void)? = nil
    var onChooseAccount: ((SessionRecord) -> Void)? = nil
    let onMarkRead: ((SessionRecord) -> Void)?
    let onMarkUnread: ((SessionRecord) -> Void)?
    /// The projects the task can move to and whether it can go back to Chats.
    let projectMove: TaskProjectMove.Options
    let onMoveToProject: ((Project?) -> Void)?
    /// Makes the task a project of its own folder, from "Move to project"; nil leaves the item out.
    var onMakeProject: (() -> Void)? = nil
    /// A task dropped on the row outside the families, which joins it in a split view; nil where there are none.
    let onDropTask: ((UUID) -> Void)?
    /// The sidebar's families, for a row listed in them: its menu's moves, and a task dropped on it
    /// going under or beside it (`TaskNesting`). Without it (the activity view) a task dropped on the
    /// row joins it in a split view.
    var nesting: SidebarNesting? = nil
    var onNewNestedTask: ((SessionRecord) -> Void)? = nil
    /// Archiving the nested tasks whose pull requests merged; nil leaves the item out.
    var mergedNestedArchive: SidebarMergedNestedArchive? = nil
    @State private var isDropTargeted = false
    /// Where a task dragged over the row would go.
    @State private var nestDrop: TaskNesting.Drop?
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(TaskPullRequestMonitor.self) private var pullRequests: TaskPullRequestMonitor?
    @Environment(\.openWindowItemInNewTab) private var openInNewTab
    @Environment(\.openTaskInSplitView) private var openInSplitView
    @Environment(\.openTaskInSidePanel) private var openInSidePanel

    /// The pull request the row marks, whose number and link its menu offers.
    private var pullRequestMark: TaskPullRequestRowMark? {
        pullRequests?.pullRequest(for: session.id).flatMap(TaskPullRequestRowMark.init)
    }

    private var chooseAccount: ((SessionRecord) -> Void)? {
        TaskAccountSwitch.supports(session.harness) ? onChooseAccount : nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session && lhs.title == rhs.title && lhs.subtitle == rhs.subtitle
            && lhs.projectName == rhs.projectName && lhs.familyPlace == rhs.familyPlace && lhs.familyToggle?.isCollapsed == rhs.familyToggle?.isCollapsed
            && lhs.isSelected == rhs.isSelected && lhs.projectMove == rhs.projectMove
            && lhs.nesting === rhs.nesting
            && (lhs.onRename != nil) == (rhs.onRename != nil)
            && (lhs.onRenameFromConversation != nil) == (rhs.onRenameFromConversation != nil)
            && (lhs.chooseAccount != nil) == (rhs.chooseAccount != nil)
            && (lhs.onDelete != nil) == (rhs.onDelete != nil)
            && (lhs.onMarkRead != nil) == (rhs.onMarkRead != nil)
            && (lhs.onMarkUnread != nil) == (rhs.onMarkUnread != nil)
            && (lhs.onMoveToProject != nil) == (rhs.onMoveToProject != nil)
            && (lhs.onMakeProject != nil) == (rhs.onMakeProject != nil)
            && (lhs.onNewNestedTask != nil) == (rhs.onNewNestedTask != nil)
            && lhs.nestedTaskIDs == rhs.nestedTaskIDs
            && (lhs.mergedNestedArchive != nil) == (rhs.mergedNestedArchive != nil)
    }

    @ViewBuilder var menuContents: some View {
            if let openInNewTab {
                Button(L10n.string("Open in New Tab")) { openInNewTab.open(.session(session.id)) }
            }
            if let openInSplitView {
                Button(L10n.string("Open in Split View")) { openInSplitView.open(session.id) }
            }
            if let openInSidePanel {
                Button(L10n.string("Open in Side Panel")) { openInSidePanel.open(session.id) }
            }
            if let onNewNestedTask {
                Button(L10n.string("New nested task")) { onNewNestedTask(session) }
            }
            if openInNewTab != nil || openInSplitView != nil || openInSidePanel != nil || onNewNestedTask != nil {
                Divider()
            }
            Button(session.isPinned ? L10n.string("Unpin") : L10n.string("Pin")) {
                onTogglePinned(session)
            }
            Button(L10n.string("Rename…")) { onRename?(session) }
                .disabled(onRename == nil)
            if let onRenameFromConversation {
                RenameFromConversationMenuItem(session: session, action: onRenameFromConversation)
            }
            if let chooseAccount {
                Button(L10n.string("Choose account…")) { chooseAccount(session) }
            }
            if session.hasUnreadUpdate {
                Button(L10n.string("Mark task as read")) { onMarkRead?(session) }
                    .disabled(onMarkRead == nil)
            } else {
                Button(L10n.string("Mark task as unread")) { onMarkUnread?(session) }
                    .disabled(onMarkUnread == nil)
            }
            if let familyToggle {
                Button(familyToggle.title, action: familyToggle.action)
            }
            if let nesting {
                SidebarNestMenuItems(taskID: session.id, nesting: nesting)
            }
            if let pullRequestMark {
                Button(pullRequestMark.openTitle) { NSWorkspace.shared.open(pullRequestMark.url) }
            }
            TaskProjectMoveMenuItems(options: projectMove, onMove: { onMoveToProject?($0) },
                                     onMakeProject: onMakeProject)
                .disabled(onMoveToProject == nil)
            Button(L10n.string("Archive"), role: .destructive) { onArchive(session) }
            if let mergedNestedArchive, !nestedTaskIDs.isEmpty {
                ArchiveMergedNestedTasksMenuItem(nestedTaskIDs: nestedTaskIDs, archive: mergedNestedArchive)
            }
            Button(L10n.string("Delete task"), role: .destructive) { onDelete?(session) }
                .disabled(onDelete == nil)

    }

    var body: some View {
        TaskRow(
            session: session,
            title: title,
            subtitle: subtitle,
            projectName: projectName,
            familyPlace: familyPlace,
            familyToggle: familyToggle,
            isSelected: isSelected || isDropTargeted,
            onSelect: onSelect,
            onNewNestedTask: onNewNestedTask.map { action in { action(session) } }
        ) {
            menuContents
        }
        .contextMenu { menuContents }
        // Dragged onto a task's row in the sidebar's families, a task goes under it or beside it;
        // onto a split view's row or a pane, it joins the split view.
        .draggable(SidebarNesting.dragging(session.id)) {
            Label {
                Text(title)
            } icon: {
                HarnessIdentityIcon(harness: session.harness, size: SidebarMetrics.nestedIconSize)
            }
            .padding(6)
        }
        .overlay {
            if let nestDrop {
                SidebarNestDropMark(place: nestDrop, depth: familyPlace?.depth ?? 0)
            }
        }
        .zIndex(nestDrop == nil ? 0 : 1)
        .modifier(SidebarTaskDropModifier(
            sessionID: session.id, rowHeight: SidebarMetrics.rowHeight * interfaceScale, nesting: nesting,
            nestDrop: $nestDrop, isDropTargeted: $isDropTargeted, onDropTask: onDropTask))
        // AppKit can retain the previous context menu when a row moves between sections (pinning,
        // or moving to another project or to Chats) or its family is hidden or shown. Refresh its
        // host while the outer scroll target keeps the task's stable identity.
        .id("\(session.id):\(session.isPinned):"
            + "\(session.projectID?.uuidString ?? (session.isMovedToChats ? "chats" : "-")):"
            + "\(session.parentTaskID?.uuidString ?? "-"):\(chooseAccount != nil):"
            + (familyToggle.map { $0.isCollapsed ? "hidden" : "shown" } ?? "-"))
    }
}

/// "Rename from Recent Conversation" in a task's row menu and title menu: offered for a harness that
/// can name a task (`RecentConversationTitle`), and dimmed while the task is being renamed.
struct RenameFromConversationMenuItem: View {
    let session: SessionRecord
    var isDisabled = false
    let action: (SessionRecord) -> Void
    @Environment(\.renamingTaskIDs) private var renamingTaskIDs

    var body: some View {
        if RecentConversationTitle.isOffered(for: session.harness) {
            Button(L10n.string("Rename from Recent Conversation")) { action(session) }
                .disabled(isDisabled || renamingTaskIDs.contains(session.id))
        }
    }
}

/// What a row menu needs to offer "Archive N tasks with merged pull requests…": whether something
/// holds a nested task back from being archived now (`AppModel.isArchiveHeld(_:)`), and the window's
/// confirmation, which archives the tasks the item names.
struct SidebarMergedNestedArchive {
    let isHeld: (UUID) -> Bool
    let confirm: ([UUID]) -> Void
}

/// "Archive N tasks with merged pull requests…" in the row menu of a task with tasks nested under
/// it (`SidebarMergedNestedTasks`), left out while none of them has a merged pull request and nothing
/// holding it back. It reads the pull requests itself, so a nested task's answer from GitHub redraws
/// the item, not the row.
struct ArchiveMergedNestedTasksMenuItem: View {
    let nestedTaskIDs: [UUID]
    let archive: SidebarMergedNestedArchive
    @Environment(TaskPullRequestMonitor.self) private var pullRequests: TaskPullRequestMonitor?

    var body: some View {
        if let pullRequests,
           let merged = SidebarMergedNestedTasks(nested: nestedTaskIDs, pullRequest: { pullRequests.pullRequest(for: $0) },
                                                 isHeld: archive.isHeld) {
            Button(merged.title, role: .destructive) { archive.confirm(merged.taskIDs) }
        }
    }
}

/// The leading part every task-like row shares, harness or not, wherever it is listed (Pinned,
/// Chats, under a project, the activity view): the mark centred in the 32pt gutter, the title after
/// it. A task started from another sits one family indent further in.
struct SidebarRowLeading<Mark: View>: View {
    /// A task started from another sits a family indent further in for each level it is nested.
    var nestingDepth = 0
    @ViewBuilder let mark: Mark
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        mark.frame(width: SidebarMetrics.nestedIconSize * interfaceScale,
                   height: SidebarMetrics.nestedIconSize * interfaceScale)
            .frame(width: SidebarMetrics.gutterWidth)
            .padding(.leading, Self.indent(nestingDepth: nestingDepth))
    }

    /// How far a row's gutter sits in from the row's start: a family indent per level nested.
    nonisolated static func indent(nestingDepth: Int) -> CGFloat {
        CGFloat(nestingDepth) * SidebarMetrics.familyIndent
    }

    /// Where a row's title starts, from the row's start.
    static func titleLeading(nestingDepth: Int = 0) -> CGFloat {
        indent(nestingDepth: nestingDepth) + SidebarMetrics.gutterWidth
    }

    /// Where the family guide's line for a level runs down: under the middle of the mark of the row
    /// a level out (level 1 under the family's top task).
    nonisolated static func guideX(level: Int) -> CGFloat { indent(nestingDepth: level - 1) + SidebarMetrics.gutterWidth / 2 }
}

/// A row that acts above or below a list of tasks (Home, Scheduled tasks, Mail, Calendar, Personal
/// agents, Back, Import): its symbol in the rows' gutter and its words where task titles start, in
/// the rows' size, inset from the sidebar's edges as the rows are, so every row's symbol and words
/// share one column.
struct SidebarActionRow<Trailing: View>: View {
    let systemName: String
    let title: String
    var symbolWeight: Font.Weight = .medium
    var titleWeight: Font.Weight = .regular
    var height: CGFloat = SidebarMetrics.rowHeight
    var isFilled = false
    var isSelected = false
    let trailing: Trailing
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    init(systemName: String, title: String, symbolWeight: Font.Weight = .medium,
         titleWeight: Font.Weight = .regular, height: CGFloat = SidebarMetrics.rowHeight,
         isFilled: Bool = false, isSelected: Bool = false,
         @ViewBuilder trailing: () -> Trailing) {
        self.systemName = systemName
        self.title = title
        self.symbolWeight = symbolWeight
        self.titleWeight = titleWeight
        self.height = height
        self.isFilled = isFilled
        self.isSelected = isSelected
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 0) {
            SidebarRowLeading {
                Image(systemName: systemName)
                    .font(.system(size: 12 * interfaceScale, weight: isSelected ? .semibold : symbolWeight))
                    .foregroundStyle(isSelected ? AnyShapeStyle(ParityTheme.accentText) : AnyShapeStyle(.secondary))
            }
            Text(title)
                .font(.parity(.control, weight: isSelected ? .semibold : titleWeight, scale: interfaceScale))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: SidebarMetrics.rowTrailingPadding)
            trailing
                .padding(.trailing, SidebarMetrics.rowTrailingPadding)
        }
        .frame(height: height * interfaceScale)
        .contentShape(Rectangle())
        .background(backgroundFill, in: SidebarMetrics.rowShape())
        .overlay {
            if isSelected {
                SidebarMetrics.rowShape()
                    .strokeBorder(ParityTheme.separator, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .onHover { isHovering = $0 }
    }

    private var backgroundFill: AnyShapeStyle {
        if isSelected { return AnyShapeStyle(ParityTheme.selectedFill) }
        if isFilled || isHovering { return AnyShapeStyle(ParityTheme.hoverFill) }
        return AnyShapeStyle(.clear)
    }
}

extension SidebarActionRow where Trailing == EmptyView {
    init(systemName: String, title: String, symbolWeight: Font.Weight = .medium,
         titleWeight: Font.Weight = .regular, height: CGFloat = SidebarMetrics.rowHeight,
         isFilled: Bool = false, isSelected: Bool = false) {
        self.init(systemName: systemName, title: title, symbolWeight: symbolWeight,
                  titleWeight: titleWeight, height: height, isFilled: isFilled,
                  isSelected: isSelected) { EmptyView() }
    }
}

/// The top navigation of the sidebar: Home, Scheduled tasks, and—when enabled or offered—Mail,
/// Calendar, and Personal agents as compact vertical rows. Projects and Chats stay visible below
/// regardless of which place is active.
struct SidebarPlacesHeader: View {
    let onHome: () -> Void
    var onShowSchedules: (() -> Void)?
    /// Which section the detail surface currently shows.
    var section: ShellSection = .tasks
    /// Whether Home itself is active in the Tasks section.
    var isHomeSelected = false
    /// Switches the detail surface; nil leaves Mail, Calendar, and Personal agents out.
    var onSelectSection: ((ShellSection) -> Void)?

    @Environment(\.personalAgentWatch) private var personalAgentWatch
    @Environment(\.mailbox) private var mailbox
    @Environment(\.calendarCenter) private var calendar
    @Environment(\.offersPersonalAgents) private var offersPersonalAgents

    private var showsMail: Bool { mailbox?.isEnabled == true || section == .mail }
    private var showsCalendar: Bool { calendar?.isEnabled == true || section == .calendar }
    private var showsPersonalAgents: Bool { offersPersonalAgents || section == .personalAgents }

    var body: some View {
        VStack(spacing: 1.5) {
            // The new task's page is the home: its projects, the tasks that wait and the composer.
            // ⌘N and the title bar's button keep the name New task.
            Button(action: onHome) {
                SidebarActionRow(systemName: isHomeSelected ? "house.fill" : "house",
                                 title: L10n.string("Home"),
                                 symbolWeight: .semibold, titleWeight: .medium, height: 28,
                                 isSelected: isHomeSelected)
            }
            .buttonStyle(.borderless)
            .parityPointer()
            .accessibilityLabel(L10n.string("Home"))
            .accessibilityAddTraits(isHomeSelected ? .isSelected : [])
            .accessibilitySortPriority(ParityAccessibility.sidebarPrimary)

            if let onShowSchedules {
                Button(action: onShowSchedules) {
                    SidebarActionRow(systemName: "clock", title: L10n.string("Scheduled tasks"), height: 27)
                }
                .buttonStyle(.borderless)
                .parityPointer()
                .accessibilityLabel(L10n.string("Scheduled tasks"))
                .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 0.5)
            }

            if let onSelectSection {
                if showsMail {
                    let isSelected = section == .mail
                    Button { if !isSelected { onSelectSection(.mail) } } label: {
                        SidebarActionRow(systemName: isSelected ? "envelope.fill" : "envelope",
                                         title: L10n.string("Mail"), height: 27, isSelected: isSelected) {
                            if let mailbox { MailUnseenMark(mailbox: mailbox) }
                        }
                    }
                    .buttonStyle(.borderless)
                    .parityPointer()
                    .accessibilityLabel(L10n.string("Mail"))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityValue(mailbox?.hasUnseenMail == true ? L10n.string("Unread") : "")
                    .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 0.65)
                }

                if showsCalendar {
                    let isSelected = section == .calendar
                    Button { if !isSelected { onSelectSection(.calendar) } } label: {
                        SidebarActionRow(systemName: "calendar",
                                         title: L10n.string("Calendar"), height: 27, isSelected: isSelected)
                    }
                    .buttonStyle(.borderless)
                    .parityPointer()
                    .accessibilityLabel(L10n.string("Calendar"))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 0.70)
                }

                if showsPersonalAgents {
                    let isSelected = section == .personalAgents
                    Button { if !isSelected { onSelectSection(.personalAgents) } } label: {
                        SidebarActionRow(systemName: "circle.dotted",
                                         title: L10n.string("Personal agents"), height: 27, isSelected: isSelected) {
                            if let personalAgentWatch { PersonalAgentUnreadMark(watch: personalAgentWatch) }
                        }
                    }
                    .buttonStyle(.borderless)
                    .parityPointer()
                    .accessibilityLabel(L10n.string("Personal agents"))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityValue(personalAgentWatch?.hasUnread == true ? L10n.string("Unread") : "")
                    .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 0.75)
                }
            }
        }
        .padding(.horizontal, SidebarMetrics.rowInset)
    }
}

/// A list's search field, its magnifier in the rows' gutter and its text where task titles start.
struct SidebarSearchField: View {
    let placeholder: String
    @Binding var text: String
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 0) {
            SidebarRowLeading {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12 * interfaceScale, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.parity(.control, scale: interfaceScale))
                .accessibilityLabel(placeholder)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12 * interfaceScale))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .parityPointer()
                .help(L10n.string("Clear search"))
                .accessibilityLabel(L10n.string("Clear search"))
            }
        }
        .padding(.trailing, SidebarMetrics.rowTrailingPadding)
        .frame(height: SidebarMetrics.rowHeight * interfaceScale)
        .background(ParityTheme.elevated.opacity(0.65), in: SidebarMetrics.rowShape())
        .overlay {
            SidebarMetrics.rowShape()
                .strokeBorder(ParityTheme.separator, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// The lines joining a nested task to its family (Claude `.df-family:after`): at the task's level,
/// down from the row above, then across toward the task's mark with a rounded corner, carried on
/// down when more of that level follows; at each level further out whose line runs on to a later
/// row, straight through (`SidebarFamilyPlace.continuingLevels`).
struct SidebarFamilyGuide: Shape {
    let place: SidebarFamilyPlace

    /// A stronger line than a separator, as the Claude app draws it (`--cds-border-strong`).
    static let color = Color.primary.opacity(0.22)

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = SidebarMetrics.familyGuideRadius
        let midY = rect.midY
        let top = rect.minY - SidebarMetrics.rowSpacing
        for level in place.continuingLevels where level < place.depth {
            let x = SidebarRowLeading<EmptyView>.guideX(level: level)
            path.move(to: CGPoint(x: x, y: top))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        let x = SidebarRowLeading<EmptyView>.guideX(level: place.depth)
        path.move(to: CGPoint(x: x, y: top))
        path.addLine(to: CGPoint(x: x, y: midY - radius))
        path.addQuadCurve(to: CGPoint(x: x + radius, y: midY), control: CGPoint(x: x, y: midY))
        path.addLine(to: CGPoint(x: x + SidebarMetrics.familyGuideLength, y: midY))
        if place.continuingLevels.contains(place.depth) {
            path.move(to: CGPoint(x: x, y: midY - radius))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        return path
    }
}

/// The row menu item that hides or shows the tasks nested under a task, in the Claude app's words.
struct SidebarFamilyToggle {
    let isCollapsed: Bool
    let action: () -> Void

    var title: String { L10n.string(isCollapsed ? "Show nested sessions" : "Hide nested sessions") }
}

/// The line under a collapsed family, as the Claude app's `df-family-stub`: how many nested tasks
/// it hides, and of those how many failed, have something new and are working, "more" when some
/// stay listed (those waiting on the person and the one shown). Pressing it shows them again.
struct SidebarFamilySummaryLine: View {
    let hidden: [SessionRecord]
    /// Some nested tasks are still listed above the line.
    let showsMore: Bool
    let onExpand: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.shellBusyTaskIDs) private var shellBusyTaskIDs
    @Environment(\.taskAttentionDetails) private var attentionDetails

    /// One line of text, so it is cut once at its end: the count first, then the details, with the
    /// unread dot before what is new.
    private func summaryText(counts: SidebarFamilySummary, details: (failed: String?, new: String?, working: String?))
        -> Text {
        var text = Text(SidebarFamilySummary.sessionsText(counts.sessions, more: showsMore))
        if let failed = details.failed { text = text + Text(verbatim: " · ") + Text(failed) }
        if let new = details.new {
            text = text + Text(verbatim: " · ")
                // Raised onto the words' middle: a small glyph inline rests on the baseline.
                + Text(Image(systemName: "circle.fill")).font(.system(size: 6 * interfaceScale))
                    .baselineOffset(2 * interfaceScale)
                    .foregroundStyle(ParityTheme.accent)
                + Text(verbatim: " ") + Text(new)
        }
        if let working = details.working { text = text + Text(verbatim: " · ") + Text(working) }
        return text
    }

    var body: some View {
        let counts = SidebarFamilySummary.counts(of: hidden, details: attentionDetails, shellBusy: shellBusyTaskIDs)
        let details = SidebarFamilySummary.detailTexts(counts)
        Button(action: onExpand) {
            HStack(spacing: 5) {
                summaryText(counts: counts, details: details)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if counts.failed > 0 {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 10 * interfaceScale, weight: .semibold))
                        .foregroundStyle(.red)
                        .frame(width: 14, height: 14)
                }
            }
            .font(.parity(.caption, scale: interfaceScale))
            .foregroundStyle(isHovering ? .primary : .secondary)
            .lineLimit(1)
            // Clear of the guide's end at every interface scale: the words start where a nested
            // row's icon does at 100%, and do not move onto the guide as a larger icon would.
            .padding(.leading, SidebarMetrics.familyIndent
                     + (SidebarMetrics.gutterWidth - SidebarMetrics.nestedIconSize) / 2)
            .padding(.trailing, SidebarMetrics.rowTrailingPadding)
            .frame(height: SidebarMetrics.secondaryLineHeight * interfaceScale)
            .contentShape(Rectangle())
            .background(alignment: .leading) {
                SidebarFamilyGuide(place: SidebarFamilyPlace(depth: 1))
                    .stroke(SidebarFamilyGuide.color, style: StrokeStyle(lineWidth: 1, lineCap: .round))
            }
            .background(isHovering ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .onRestingHover { isHovering = $0 }
        .help(SidebarFamilySummary.help(counts, more: showsMore))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SidebarFamilySummary.accessibilityLabel(counts, more: showsMore))
        .accessibilityAddTraits(.isButton)
    }
}

/// A split view's row. It reads like a task row: the tasks' titles (or the name the user gave),
/// the same running and unread marks, and the same pin and archive actions.
private struct SidebarSplitEntry: View {
    let split: SplitGroup
    let members: [SessionRecord]
    let title: String
    let isSelected: Bool
    let onSelect: () -> Void
    let actions: SidebarSplitActions
    @State private var isHovering = false
    @State private var isDropTargeted = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.shellBusyTaskIDs) private var shellBusyTaskIDs
    @Environment(\.taskAttentionDetails) private var attentionDetails
    @Environment(TaskResourceMonitor.self) private var resources: TaskResourceMonitor?
    @Environment(\.openWindowItemInNewTab) private var openInNewTab

    private var hasUnreadUpdate: Bool { members.contains(where: \.hasUnreadUpdate) }

    private var cpuPercent: Int? {
        guard let resources else { return nil }
        let ids = members.map(\.id)
        return SidebarTaskIndicatorProjection.cpuPercent(for: ids, busyCPU: resources.busyCPU(of: ids))
    }

    private func memberStatus(_ member: SessionRecord) -> SidebarTaskStatus? {
        SidebarTaskIndicatorProjection.status(of: member, detail: attentionDetails[member.id],
                                              isShellBusy: shellBusyTaskIDs.contains(member.id))
    }

    private var helpText: String {
        var lines = [split.customName ?? members.map(\.title).joined(separator: " + ")]
        lines += members.map { member in
            ([member.title, member.harness.displayName] + [memberStatus(member)?.accessibilityName].compactMap { $0 })
                .joined(separator: " · ")
        }
        if let cpuPercent { lines.append(SidebarCPUIndicatorView.help(cpuPercent)) }
        return lines.joined(separator: "\n")
    }

    private var accessibilityStatus: String {
        var parts = members.map { memberStatus($0)?.accessibilityName ?? $0.status.displayName }
        if let cpuPercent { parts.append(L10n.format("CPU %lld%%", cpuPercent)) }
        return parts.joined(separator: ", ")
    }

    /// The split row shows its most urgent task's state, as a collapsed project does.
    private var trailingItems: [SidebarRowTrailingItem] {
        SidebarTaskIndicatorProjection.trailingItems(
            cpuPercent: cpuPercent,
            status: SidebarTaskIndicatorProjection.summary(of: members, details: attentionDetails,
                                                           shellBusy: shellBusyTaskIDs)
        )
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            Button(action: onSelect) {
                HStack(spacing: 0) {
                    SidebarRowLeading {
                        Image(systemName: splitSymbol)
                            .font(.system(size: 11 * interfaceScale, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(title)
                        .font(.parity(.control, weight: hasUnreadUpdate ? .semibold : .regular, scale: interfaceScale))
                        .lineLimit(1)
                    Spacer(minLength: 3)
                    if !isHovering {
                        SidebarRowTrailingItemsView(items: trailingItems)
                    }
                }
                .padding(.trailing, isHovering ? 53 : SidebarMetrics.rowTrailingPadding)
                .frame(height: SidebarMetrics.rowHeight * interfaceScale)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .parityPointer()
            .help(helpText)
            .accessibilityLabel(L10n.format("Split view: %@", members.map(\.title).joined(separator: ", ")))
            .accessibilityValue(accessibilityStatus)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if isHovering {
                HStack(spacing: 1) {
                    TaskRowActionButton(
                        systemName: split.isPinned ? "pin.fill" : "pin",
                        label: split.isPinned ? L10n.string("Unpin") : L10n.string("Pin"),
                        action: { actions.togglePinned(split) }
                    )
                    TaskRowActionButton(
                        systemName: "archivebox",
                        label: L10n.string("Archive"),
                        action: { actions.archive(split) }
                    )
                }
                .padding(.trailing, 4)
            }
        }
        .frame(height: SidebarMetrics.rowHeight * interfaceScale)
        .contentShape(Rectangle())
        .background(
            isSelected || isDropTargeted ? ParityTheme.selectedFill : (isHovering ? ParityTheme.hoverFill : .clear),
            in: SidebarMetrics.rowShape()
        )
        .onRestingHover { isHovering = $0 }
        .contextMenu {
            if let openInNewTab {
                Button(L10n.string("Open in New Tab")) { openInNewTab.open(.split(split.id)) }
                Divider()
            }
            Button(split.isPinned ? L10n.string("Unpin") : L10n.string("Pin")) { actions.togglePinned(split) }
            Button(L10n.string("Rename split view…")) { actions.rename(split) }
            Button(L10n.string("End split view")) { actions.dissolve(split) }
            Button(L10n.string("Archive tasks…"), role: .destructive) { actions.archive(split) }
        }
        .dropDestination(for: TaskDragItem.self) { items, _ in
            guard let dropped = items.first?.sessionID, !split.sessionIDs.contains(dropped) else { return false }
            actions.add(dropped, split)
            return true
        } isTargeted: { isDropTargeted = $0 }
    }

    private var splitSymbol: String {
        if case let .branch(axis, _, _) = split.root, axis == .vertical { return "rectangle.split.1x2" }
        return "rectangle.split.2x1"
    }
}

/// One task's row, the same for every harness: the harness shows only as the small mark before
/// the title. A task in a linked worktree adds the worktree mark the Codex app puts at the row's
/// end; its name is in the row's help and accessibility value.
private struct TaskRow<Options: View>: View {
    let session: SessionRecord
    let title: String
    /// A second line under the title (the project, in the activity view).
    var subtitle: String? = nil
    /// The project the task belongs to, for its hover card; nil for a chat.
    var projectName: String? = nil
    /// Where the row sits in its family, when it is nested under the task it was started from.
    var familyPlace: SidebarFamilyPlace? = nil
    /// Hiding or showing the tasks nested under this one, when it has any.
    var familyToggle: SidebarFamilyToggle? = nil
    let isSelected: Bool
    let onSelect: () -> Void
    /// Starting a task nested under this one, where the row is listed in the sidebar's families.
    var onNewNestedTask: (() -> Void)? = nil
    /// The row's menu, which its hover button opens as its context menu does.
    @ViewBuilder let options: () -> Options
    @State private var isPointerOver = false
    /// Reads the task's saved conversation once the pointer has rested on the row a moment.
    @State private var prefetch: Task<Void, Never>?
    @Environment(\.prefetchTaskConversation) private var prefetchConversation
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.shellBusyTaskIDs) private var shellBusyTaskIDs
    @Environment(\.taskAttentionDetails) private var attentionDetails
    @Environment(\.scheduledTaskIDs) private var scheduledTaskIDs
    @Environment(\.renamingTaskIDs) private var renamingTaskIDs
    @Environment(TaskResourceMonitor.self) private var resources: TaskResourceMonitor?
    @Environment(TaskPullRequestMonitor.self) private var pullRequests: TaskPullRequestMonitor?
    @Environment(AccountAssignmentLog.self) private var accountAssignments: AccountAssignmentLog?
    @Environment(\.sidebarHoverCard) private var hoverCard
    @Environment(\.sidebarListOrigin) private var listOrigin
    @Environment(\.scrollHoverRest) private var listScroll
    /// Where the row is in the list's content, which the list's scrolling leaves as it is.
    @State private var place = SidebarRowPlace()

    /// While a script captures the showcase, the row shows no hover (`HoverRevealedActionsCapture`).
    private static var ignoresHover: Bool {
#if DEBUG
        HoverRevealedActionsCapture.hidesActions
#else
        false
#endif
    }

    private var isScheduledRun: Bool { scheduledTaskIDs.contains(session.id) }
    /// Renaming from the recent conversation: the row shows it at work in place of its marks and its
    /// hover buttons, as an archived row being restored does.
    private var isRenaming: Bool { renamingTaskIDs.contains(session.id) }
    private var isHovering: Bool {
#if DEBUG
        if HoverRevealedActionsCapture.hoveredSidebarTaskIDs.contains(session.id) { return true }
#endif
        return isPointerOver
    }
    private var showsHoverActions: Bool { isHovering && !isRenaming }
    /// The family caret after the title: while the nested tasks are hidden, and on hover.
    private var showsFamilyCaret: Bool { familyToggle?.isCollapsed == true || showsHoverActions }
    /// Room the hover buttons take at the row's end: 21 pt each, 1 pt between, 4 pt from the edge,
    /// and 6 pt before them.
    private var hoverActionsWidth: CGFloat {
        let count: CGFloat = onNewNestedTask == nil ? 1 : 2
        return count * 21 + (count - 1) + 4 + 6
    }

    private var cpuPercent: Int? {
        resources.flatMap { SidebarTaskIndicatorProjection.cpuPercent(for: [session.id], busyCPU: $0.busyCPU(of: [session.id])) }
    }

    private var pullRequestMark: TaskPullRequestRowMark? {
        pullRequests?.pullRequest(for: session.id).flatMap(TaskPullRequestRowMark.init)
    }

    private var status: SidebarTaskStatus? {
        SidebarTaskIndicatorProjection.status(of: session, detail: attentionDetails[session.id],
                                              isShellBusy: shellBusyTaskIDs.contains(session.id))
    }

    private var trailingItems: [SidebarRowTrailingItem] {
        SidebarTaskIndicatorProjection.trailingItems(isScheduledRun: isScheduledRun,
                                                     isWorktree: worktreeDetail != nil, pullRequest: pullRequestMark,
                                                     cpuPercent: cpuPercent, status: status)
    }

    private var rowHeight: CGFloat {
        (subtitle == nil ? SidebarMetrics.rowHeight : SidebarMetrics.twoLineRowHeight) * interfaceScale
    }

    /// What the row's hover card shows (`SidebarHoverCardView`), which the row's help showed before.
    private var hoverContent: SidebarHoverCardContent {
        SidebarHoverCardContent(session: session, projectName: projectName, status: status,
                                isScheduledRun: isScheduledRun, cpuPercent: cpuPercent, pullRequest: pullRequestMark,
                                accountAssignment: accountAssignments?.assignment(for: session.id))
    }

    /// The row's state in the words its mark stands for, and "Unread" when a result is unread
    /// whatever the mark shows.
    private var accessibilityStatus: String {
        var parts = [status.map(\.accessibilityName) ?? session.status.displayName]
        if isRenaming { parts.append(L10n.string("Renaming…")) }
        if session.hasUnreadUpdate, status != .unread { parts.append(SidebarTaskStatus.unread.accessibilityName) }
        if let subtitle { parts.append(subtitle) }
        if isScheduledRun { parts.append(L10n.string("Scheduled task")) }
        if familyPlace != nil { parts.append(L10n.string("Nested session")) }
        if let worktreeDetail { parts.append(L10n.format("Worktree %@", worktreeDetail)) }
        if let pullRequestMark { parts.append(pullRequestMark.accessibilityName) }
        if let cpuPercent { parts.append(L10n.format("CPU %lld%%", cpuPercent)) }
        return parts.joined(separator: ", ")
    }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.sidebarRow)
#endif
        ZStack(alignment: .trailing) {
            Button {
                hoverCard?.dismiss()
                onSelect()
            } label: {
                HStack(spacing: 0) {
                    SidebarRowLeading(nestingDepth: familyPlace?.depth ?? 0) {
                        HarnessIdentityIcon(harness: session.harness,
                                            size: SidebarMetrics.nestedIconSize * interfaceScale)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 0) {
                            Text(title)
                                .font(.parity(.control, weight: session.hasUnreadUpdate ? .semibold : .regular,
                                              scale: interfaceScale))
                                .lineLimit(1)
                            if let familyToggle, showsFamilyCaret {
                                familyCaret(familyToggle)
                            }
                        }
                        if let subtitle {
                            Text(subtitle)
                                .font(.parity(.caption, scale: interfaceScale))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 3)
                    if isRenaming {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 14, height: 14)
                            .help(L10n.string("Renaming…"))
                            // The row's value says it.
                            .accessibilityHidden(true)
                    } else if !isHovering {
                        SidebarRowTrailingItemsView(items: trailingItems)
                    }
                }
                .padding(.trailing, showsHoverActions ? hoverActionsWidth : SidebarMetrics.rowTrailingPadding)
                .frame(height: rowHeight)
                .contentShape(Rectangle())
                .background(alignment: .leading) {
                    if let familyPlace {
                        SidebarFamilyGuide(place: familyPlace)
                            .stroke(SidebarFamilyGuide.color, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    }
                }
            }
            // Plain, not borderless: a borderless button keeps the press, and the row's drag
            // (`SidebarTaskEntry`) never starts. A plain button's press gives way to the drag once it
            // passes the system's threshold, and a click still selects the row. Under the window's tint
            // both draw the same.
            .buttonStyle(.plain)
            .parityPointer()
            .accessibilityLabel("\(title), \(session.harness.displayName)")
            .accessibilityValue(accessibilityStatus)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            // The caret is drawn inside the row's button, which reads as one element.
            .accessibilityActions {
                if let familyToggle {
                    Button(familyToggle.title, action: familyToggle.action)
                }
            }

            if showsHoverActions {
                // The project label's pair: its menu, and a new task under it.
                HStack(spacing: 1) {
                    TaskRowMenuButton(options: options)
                    if let onNewNestedTask {
                        TaskRowActionButton(
                            systemName: "plus",
                            label: L10n.string("New nested task"),
                            action: { hoverCard?.dismiss(); onNewNestedTask() }
                        )
                    }
                }
                .padding(.trailing, 4)
            }
        }
        .frame(height: rowHeight)
        .contentShape(Rectangle())
        .background(
            isSelected ? ParityTheme.selectedFill : (isHovering ? ParityTheme.hoverFill : .clear),
            in: SidebarMetrics.rowShape()
        )
        .overlay {
            if isSelected {
                SidebarMetrics.rowShape()
                    .strokeBorder(ParityTheme.separator, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarListOrigin.contentSpace)) } action: { frame in
#if DEBUG
            ViewBodyCensus.note(.sidebarRowPlaced)
#endif
            place.frame = frame
            if isHovering { hoverCard?.rowMoved(session.id, to: frameInWindow) }
        }
        // The Codex app's row: its hover card opens after a rest, or at once at the row's end, where
        // its buttons are.
        .onContinuousHover(coordinateSpace: .local) { phase in
            guard let hoverCard, !Self.ignoresHover else { return }
            switch phase {
            case let .active(location):
                // The list scrolling under the pointer opens no card (`SidebarHoverCardState.sidebarScrolled`).
                guard listScroll?.isScrolling != true else { return }
                let frame = frameInWindow
                hoverCard.rowHovered(hoverContent, frame: frame,
                                     atEnd: location.x >= frame.width - SidebarHoverCardMetrics.immediateWidth)
            case .ended:
                hoverCard.rowLeft(session.id)
            }
        }
        .onChange(of: hoverContent) { _, content in hoverCard?.rowChanged(content) }
        .onDisappear { hoverCard?.rowLeft(session.id) }
        .onRestingHover { hovering in
            isPointerOver = hovering && !Self.ignoresHover
            prefetch?.cancel()
            prefetch = nil
            guard hovering, !isSelected else { return }
            let id = session.id, read = prefetchConversation
            prefetch = Task {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                read(id)
            }
        }
        // A row in view counts as on screen for its pull request; a row scrolled away does not.
        .onAppear { pullRequests?.showRow(TaskPullRequestTarget(session: session)) }
        .onChange(of: TaskPullRequestTarget(session: session)) { _, target in pullRequests?.showRow(target) }
        .onDisappear { pullRequests?.hideRow(session.id) }
    }

    private var worktreeDetail: String? {
        SidebarWorktreeProjection.detail(for: session)
    }

    /// The caret after the title, as the Claude app's session family and the project's label show it:
    /// while the nested tasks are hidden, and on hover turned down while they are shown. It hides or
    /// shows them and leaves the row's selection alone.
    private func familyCaret(_ toggle: SidebarFamilyToggle) -> some View {
        Button {
            hoverCard?.dismiss()
            toggle.action()
        } label: {
            DisclosureCaret(isOpen: !toggle.isCollapsed, size: 8 * interfaceScale)
                .foregroundStyle(.secondary)
                .frame(width: 18 * interfaceScale, height: 22 * interfaceScale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(toggle.title)
        .accessibilityHidden(true)
    }

    /// The row's frame in the window (`SidebarHoverCardMetrics.space`), where its hover card goes.
    private var frameInWindow: CGRect {
        listOrigin?.inWindow(place.frame) ?? place.frame
    }
}

/// A row's frame in the list's content, which the row reads when the pointer comes onto it. A class,
/// so a new layout updates it without drawing the row again.
private final class SidebarRowPlace {
    var frame: CGRect = .zero
}

/// Where the list's content is in the window (`SidebarHoverCardMetrics.space`): its scroll view's
/// origin there, less how far it has scrolled. A row keeps its frame in the content and works its
/// frame in the window out from this when the pointer is on it. A row's frame in the window changed
/// on every frame of a scroll, for every row in view; how far the list has scrolled is one number a
/// frame. A class no view observes, so the list's scrolling draws nothing again.
@MainActor
final class SidebarListOrigin {
    /// Names the list's content, inside its scroll view.
    nonisolated static let contentSpace = "SidebarListContent"

    var scrollView = CGPoint.zero
    var offset: CGFloat = 0

    func inWindow(_ frame: CGRect) -> CGRect {
        frame.offsetBy(dx: scrollView.x, dy: scrollView.y - offset)
    }
}

private struct SidebarListOriginKey: EnvironmentKey {
    static let defaultValue: SidebarListOrigin? = nil
}

extension EnvironmentValues {
    /// The sidebar list a row is in (`SidebarListOrigin`).
    var sidebarListOrigin: SidebarListOrigin? {
        get { self[SidebarListOriginKey.self] }
        set { self[SidebarListOriginKey.self] = newValue }
    }
}

/// A task row's menu on hover, drawn as its other hover buttons are.
private struct TaskRowMenuButton<Options: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @ViewBuilder let options: () -> Options
    @State private var isHovering = false

    var body: some View {
        Menu {
            options()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 21, height: 22)
                .contentShape(Rectangle())
                .background(
                    isHovering ? ParityTheme.hoverFill : .clear,
                    in: RoundedRectangle(cornerRadius: ParityRadius.control)
                )
                .accessibilityElement(children: .ignore)
        }
        // SwiftUI draws the label, in the size and tone of the row's other buttons; as an AppKit
        // pop-up button it drew its own.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(L10n.string("Task options"))
        .accessibilityLabel(L10n.string("Task options"))
    }
}

private struct TaskRowActionButton: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let systemName: String
    let label: String
    var shortcut: KeyboardShortcut? = nil
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 21, height: 22)
                .contentShape(Rectangle())
                .background(
                    isHovering ? ParityTheme.hoverFill : .clear,
                    in: RoundedRectangle(cornerRadius: ParityRadius.control)
                )
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(ShortcutHelp.text(label, shortcut))
        .accessibilityLabel(label)
    }
}

/// What a task dropped on a task row does: in the sidebar's families it goes under the row's task or
/// beside it (`SidebarRowDrop`); elsewhere (the activity view) it joins the row's task in a split view.
private struct SidebarTaskDropModifier: ViewModifier {
    let sessionID: UUID
    let rowHeight: CGFloat
    let nesting: SidebarNesting?
    @Binding var nestDrop: TaskNesting.Drop?
    @Binding var isDropTargeted: Bool
    let onDropTask: ((UUID) -> Void)?

    func body(content: Content) -> some View {
        if let nesting {
            content.onDrop(of: [.yardletTaskReference], delegate: SidebarRowDrop(
                target: sessionID, rowHeight: rowHeight, nesting: nesting, place: $nestDrop))
        } else if let onDropTask {
            content.dropDestination(for: TaskDragItem.self) { items, _ in
                guard let dropped = items.first?.sessionID, dropped != sessionID else { return false }
                onDropTask(dropped)
                return true
            } isTargeted: { isDropTargeted = $0 }
        } else {
            content
        }
    }
}

/// The Projects title over the projects, which takes a chat dropped on it and makes it a project of its own
/// folder. With no projects it is listed only while a chat that can become one is dragged (`SidebarChatDrag`),
/// so the sidebar stays as it is until then. It keeps to itself whether a chat it can take is over it, as a
/// project's row does, so a drag coming over it or leaving draws the title again and not the sidebar.
private struct SidebarProjectsTitle: View {
    /// Whether the title is listed whatever is dragged: there are projects, or nothing else is listed.
    let isListed: Bool
    let onAdd: () -> Void
    let addLabel: String
    let topPadding: CGFloat
    /// The listed task with a dragged task's ID, when it can become a project of its own folder.
    let taskToMakeProject: (UUID) -> SessionRecord?
    /// Nil where the window cannot make a project, and the title takes no drop.
    let onMakeProject: ((SessionRecord) -> Void)?
    /// The drag that lists the title while it lasts; nil where the window makes no project.
    var chatDrag: SidebarChatDrag?
    /// A chat that can become a project is dragged over the title.
    @State private var isDropTargeted = false

    var body: some View {
        if isListed || chatDrag?.isDragging == true {
            ParitySectionTitle(title: L10n.string("Projects"), trailingAction: onAdd, trailingLabel: addLabel)
                .padding(.horizontal, 9)
                .background(isDropTargeted ? ParityTheme.selectedFill : .clear, in: SidebarMetrics.rowShape())
                .padding(.horizontal, 4)
                .padding(.top, topPadding)
                .modifier(SidebarProjectDropModifier(take: taskToMakeProject, perform: onMakeProject,
                                                     isTargeted: $isDropTargeted))
        }
    }
}

/// A chat that can become a project of its own folder, dragged in the window's sidebar: from the drag's
/// start to its end, Projects is listed to take it even when there are no projects. SwiftUI tells a view
/// when the drags it starts begin and end from macOS 26 (`SidebarChatDragTracking`); on macOS 15 nothing
/// is told, so the title stays as the projects list it, and the chat's menu still offers New project.
@MainActor
@Observable
final class SidebarChatDrag {
    /// Whether such a chat is being dragged.
    private(set) var isDragging = false

    func setDragging(_ dragging: Bool) {
        // Only a change draws the title again.
        if isDragging != dragging { isDragging = dragging }
    }
}

private struct SidebarChatDragKey: EnvironmentKey {
    static let defaultValue: SidebarChatDrag? = nil
}

extension EnvironmentValues {
    /// The window's drag of a chat that Projects can take (`SidebarChatDrag`); nil where there is none.
    var sidebarChatDrag: SidebarChatDrag? {
        get { self[SidebarChatDragKey.self] }
        set { self[SidebarChatDragKey.self] = newValue }
    }
}

/// Tells `chatDrag` whether a drag that starts in the list is of a chat Projects can take, and when the
/// drag ends, from the drag's phases, which reach the list from macOS 26.
private struct SidebarChatDragTracking: ViewModifier {
    let chatDrag: SidebarChatDrag?
    /// Whether the listed task with a dragged task's ID can become a project of its own folder.
    let takes: (UUID) -> Bool

    func body(content: Content) -> some View {
        if let chatDrag {
            if #available(macOS 26, *) {
                content.onDragSessionUpdated { session in
                    switch session.phase {
                    // Decided once, as the drag starts: its row has just named the task it drags.
                    case .initial: chatDrag.setDragging(SidebarNesting.draggedTaskID.map(takes) ?? false)
                    case .ended, .dataTransferCompleted: chatDrag.setDragging(false)
                    default: break
                    }
                }
            } else {
                content
            }
        } else {
            content
        }
    }
}

/// A task dragged over Projects or a project's row goes there when dropped, if `take` finds it listed and able
/// to: on Projects a chat whose folder no listed project holds becomes a project of its own folder
/// once the person confirms it (`NewProjectSheet`), and on a project's row a task moves to that project (`AppModel.moveTask`),
/// as the task's "Move to project" menu offers. The title or row shows it can take the task while it can.
/// Without `perform` (a window that cannot) nothing is taken.
private struct SidebarProjectDropModifier: ViewModifier {
    /// The listed task with a dragged task's ID, when it can go here.
    let take: (UUID) -> SessionRecord?
    let perform: ((SessionRecord) -> Void)?
    @Binding var isTargeted: Bool

    func body(content: Content) -> some View {
        if let perform {
            content.onDrop(of: [.yardletTaskReference], delegate: SidebarProjectDrop(
                take: take, perform: perform, isTargeted: $isTargeted))
        } else {
            content
        }
    }
}

private struct SidebarProjectDrop: DropDelegate {
    let take: (UUID) -> SessionRecord?
    let perform: (SessionRecord) -> Void
    /// Whether the dragged task can go here, decided once as it comes over: `take` looks through the
    /// listed rows, which do not change while the task moves over the title or row.
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.yardletTaskReference]) }

    /// The task coming over is the one whose drag started last.
    func dropEntered(info: DropInfo) { isTargeted = SidebarNesting.draggedTaskID.flatMap(take) != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: isTargeted ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) { isTargeted = false }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard let provider = info.itemProviders(for: [.yardletTaskReference]).first else { return false }
        let take = take, perform = perform
        Task { @MainActor in
            let taskID: UUID? = await withCheckedContinuation { continuation in
                _ = provider.loadTransferable(type: TaskDragItem.self) { result in
                    continuation.resume(returning: try? result.get().sessionID)
                }
            }
            // The item dropped, which may have come from another window's sidebar.
            if let session = taskID.flatMap(take) { perform(session) }
        }
        return true
    }
}
