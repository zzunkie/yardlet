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
    var shellBusyTaskIDs: Set<UUID> {
        get { self[ShellBusyTaskIDsKey.self] }
        set { self[ShellBusyTaskIDsKey.self] = newValue }
    }

    var taskAttentionDetails: [UUID: TaskAttentionDetail] {
        get { self[TaskAttentionDetailsKey.self] }
        set { self[TaskAttentionDetailsKey.self] = newValue }
    }

    var scheduledTaskIDs: Set<UUID> {
        get { self[ScheduledTaskIDsKey.self] }
        set { self[ScheduledTaskIDsKey.self] = newValue }
    }

    var renamingTaskIDs: Set<UUID> {
        get { self[RenamingTaskIDsKey.self] }
        set { self[RenamingTaskIDsKey.self] = newValue }
    }

    var prefetchTaskConversation: TaskConversationPrefetch {
        get { self[PrefetchTaskConversationKey.self] }
        set { self[PrefetchTaskConversationKey.self] = newValue }
    }
}

struct SidebarActivity {
    var sessions: [SessionRecord]
    var selectedSessionID: UUID?
    var subtitle: (SessionRecord) -> String = { _ in "" }
    var onMarkAllRead: () -> Void = {}

    var rows: [SidebarRow] { sessions.map { SidebarRow(content: .session($0)) } }

    var layout: SidebarProjection.Layout { .list(rows) }

    var selection: WindowItem {
        guard let selectedSessionID, sessions.contains(where: { $0.id == selectedSessionID }) else { return .home }
        return .session(selectedSessionID)
    }

    var canMarkAllRead: Bool { sessions.contains(where: \.hasUnreadUpdate) }
}

enum SidebarMetrics {
    static var rowHeight: CGFloat { NewDesign.isOn ? DesignMetrics.line : 30 }
    static var twoLineRowHeight: CGFloat { NewDesign.isOn ? DesignMetrics.twoLine : 42 }
    static let rowCornerRadius: CGFloat = 10
    static let rowSpacing: CGFloat = 1
    static let gutterWidth: CGFloat = 32
    static let rowTrailingPadding: CGFloat = 8
    static let nestedIconSize: CGFloat = 16
    static let rowInset: CGFloat = 4
    static let projectHeaderHeight: CGFloat = 28
    static let projectHeaderTopSpacing: CGFloat = 4
    static let projectHeaderFontSize: CGFloat = 12
    static let projectHeaderLeading: CGFloat = 13
    static let groupBottomSpacing: CGFloat = 8
    static let secondaryLineHeight: CGFloat = 28
    static let familyIndent: CGFloat = 20
    static let familyGuideLength: CGFloat = 10
    static let familyGuideRadius: CGFloat = 6

    static func rowShape() -> RoundedRectangle {
        RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
    }
}

@MainActor final class SidebarListPlace {
    var offset: CGFloat?
    var selection: WindowItem?
}

struct SidebarSplitActions {
    var togglePinned: (SplitGroup) -> Void = { _ in }
    var rename: (SplitGroup) -> Void = { _ in }
    var dissolve: (SplitGroup) -> Void = { _ in }
    var archive: (SplitGroup) -> Void = { _ in }
    var combine: ((UUID, UUID) -> Void)? = nil
    var add: (UUID, SplitGroup) -> Void = { _, _ in }
}

struct TaskSidebar: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let layout: SidebarProjection.Layout
    let allGroups: [WorkspaceGroup]
    let isRestoring: Bool
    let selection: WindowItem
    @Binding var searchText: String
    var grouping: Binding<SidebarGrouping>? = nil
    let onNewTask: () -> Void
    var onShowSchedules: (() -> Void)? = nil
    var section: ShellSection = .tasks
    var isHomeSelected = false
    var homeCount = 0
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
    let onDelete: ((SessionRecord) -> Void)?
    let onRename: ((SessionRecord) -> Void)?
    var onRenameFromConversation: ((SessionRecord) -> Void)? = nil
    var onChooseAccount: ((SessionRecord) -> Void)? = nil
    let onMarkRead: ((SessionRecord) -> Void)?
    var onMarkUnread: ((SessionRecord) -> Void)? = { _ in }
    var onMoveToProject: ((SessionRecord, Project?) -> Void)? = { _, _ in }
    var onMakeProject: ((SessionRecord) -> Void)? = nil
    var onNest: ((UUID, UUID?) -> Void)? = { _, _ in }
    var onNewNestedTask: ((SessionRecord) -> Void)? = nil
    var mergedNestedArchive: SidebarMergedNestedArchive? = nil
    var managesProjects = true
    var onRemoteProjectPin: ((WorkspaceGroup) -> Void)? = nil
    var canArchiveRemoteProject = false
    var remoteProjectMoveOptions: ((SessionRecord) -> TaskProjectMove.Options)? = nil
    var footer: AnyView? = nil
    var splitActions = SidebarSplitActions()
    var accountMenu = SidebarAccountMenuContext()
    var personalAgents: AnyView? = nil
    var disclosure: SidebarDisclosureStore? = nil
    var activity: SidebarActivity? = nil
    var onListAtTopChange: (Bool) -> Void = { _ in }
    var onPointerOverList: (Bool) -> Void = { _ in }
    var place: SidebarListPlace? = nil
    var hosts: MultiHostSidebarContext? = nil
    @FocusState private var isTaskListFocused: Bool
    @State private var position = ScrollPosition()
    @State private var pickedInList: WindowItem?
    @State private var nesting = SidebarNesting()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sidebarHoverCard) private var hoverCard
    @Environment(\.sidebarChatDrag) private var chatDrag
    @State private var listOrigin = SidebarListOrigin()

    private struct ShownRowPin: Equatable {
        let item: WindowItem
        let isPinned: Bool?
    }

    private var shownRowPin: ShownRowPin {
        ShownRowPin(item: selection, isPinned: layout.rows.first { $0.id == selection }?.isPinned)
    }

    private var navigationLayout: SidebarProjection.Layout { activity?.layout ?? layout }
    private var navigationSelection: WindowItem { activity?.selection ?? selection }

    var body: some View {
        VStack(spacing: 0) {
            SidebarPlacesHeader(onHome: onNewTask, onShowSchedules: onShowSchedules, section: section,
                                isHomeSelected: isHomeSelected, homeCount: homeCount, onSelectSection: onSelectSection)

            if let personalAgents { personalAgents }

            if !NewDesign.isOn {
                HStack(spacing: 4) {
                    SidebarSearchField(placeholder: L10n.string("Search tasks"), text: $searchText)
                    if let grouping {
                        SidebarGroupingMenu(grouping: grouping)
                            .disabled(activity != nil)
                    }
                }
                .padding(.horizontal, SidebarMetrics.rowInset)
                .padding(.top, 8)
                .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 1)
            }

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
                                    .foregroundStyle(.secondaryText)
                            }
                            .padding(.horizontal, 13)
                            .accessibilityElement(children: .combine)
                        } else if let activity {
                            activityEntry(activity)
                        } else if let hosts, hosts.showsHostSections {
                            pinnedEntry()
                            RemotePinnedSidebarRows(context: hosts, showsTitle: layout.pinned.isEmpty, searchText: searchText)
                            LocalHostSidebarHeader(disclosure: hosts.disclosure, isFirst: layout.pinned.isEmpty,
                                                   accessory: headerGroupingMenu) {
                                hosts.actions.newTask(.local)
                            }
                            if !hosts.disclosure.isCollapsed(DesktopHostID.local.disclosureKey)
                                || isSearching && !layout.rows.isEmpty {
                                localEntries
                            }
                            ForEach(hosts.hostIDs, id: \.self) { hostID in
                                RemoteHostSidebarSection(hostID: hostID, context: hosts, searchText: searchText)
                            }
                            ConnectAnotherComputerRow(action: hosts.actions.connectAnother)
                        } else {
                            pinnedEntry()
                            localEntries
                        }
                    }
                    .padding(.top, 16)
                    .padding(.bottom, 12)
                    .coordinateSpace(.named(SidebarListOrigin.contentSpace))
                    .modifier(SidebarChatDragTracking(chatDrag: onMakeProject == nil ? nil : chatDrag,
                                                      takes: { taskToMakeProject($0) != nil }))
                }
                .scrollPosition($position)
                .environment(\.sidebarListOrigin, listOrigin)
                .restsHoverWhileScrolling()
                .onGeometryChange(for: CGPoint.self) {
                    $0.frame(in: .named(SidebarHoverCardMetrics.space)).origin
                } action: { listOrigin.scrollView = $0 }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { old, new in
                    listOrigin.offset = new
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
                .onChange(of: selection, initial: true) { old, item in
                    let picked = pickedInList
                    pickedInList = nil
                    if old == item, place?.selection == item, let offset = place?.offset {
                        position.scrollTo(y: offset)
                        return
                    }
                    if old == item { place?.offset = nil }
                    if item != .home, item != picked { proxy.scrollTo(item) }
                }
                .onChange(of: selection, initial: true) { old, item in
                    defer { place?.selection = item }
                    guard old != item || place?.selection != item else { return }
                    guard let disclosure, item != .home,
                          let key = SidebarProjection.disclosureKey(holding: item, in: layout),
                          disclosure.isCollapsed(key) else { return }
                    disclosure.expand(key)
                }
                .onChange(of: shownRowPin) { old, new in
                    guard new.item != .home, old.item == new.item, old.isPinned != nil, new.isPinned != nil else { return }
                    proxy.scrollTo(new.item)
                }
                .onChange(of: searchText) { _, _ in
                    let ids = navigationLayout.rows.map(\.id)
                    let target = ids.contains(navigationSelection) ? navigationSelection : ids.first
                    if let target { proxy.scrollTo(target) }
                }
                .background(SidebarNestingFeed(nesting: nesting, layout: layout, nest: onNest ?? { _, _ in }))
            }

            Rectangle().fill(ParityTheme.separator).frame(height: 1)

            if let update = accountMenu.update() {
                SidebarUpdateStrip(line: update) { accountMenu.onSelect(.installUpdate) }
                    .padding(.horizontal, 4)
                    .padding(.top, 6)
            }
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
        .sidebarSurface()
        .focusSection()
    }

    private var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var headerGroupingMenu: AnyView? {
        guard NewDesign.isOn, let grouping else { return nil }
        return AnyView(SidebarGroupingMenu(grouping: grouping, isCompact: true))
    }

    @ViewBuilder
    private var localEntries: some View {
        if grouping?.wrappedValue == .state {
            if layout.states.isEmpty, let headerGroupingMenu {
                SidebarProjectsTitle(
                    isListed: true, onAdd: onAddProject ?? onNewTask,
                    addLabel: L10n.string(onAddProject == nil ? "New task" : "Add project…"),
                    topPadding: layout.pinned.isEmpty ? 0 : 16,
                    taskToMakeProject: taskToMakeProject, onMakeProject: nil, accessory: headerGroupingMenu)
            }
            ForEach(layout.states) { section in
                stateEntry(section)
            }
            if layout.states.isEmpty, layout.pinned.isEmpty, !searchText.isEmpty {
                Text(L10n.string("No matching tasks."))
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .padding(.horizontal, 13)
            }
        } else {
            if let chats = layout.chats {
                chatsEntry(chats)
            }

            SidebarProjectsTitle(
                isListed: !layout.sections.isEmpty || (layout.pinned.isEmpty && layout.chats == nil)
                    || (NewDesign.isOn && grouping != nil),
                onAdd: onAddProject ?? onNewTask,
                addLabel: L10n.string(onAddProject == nil ? "New task" : "Add project…"),
                topPadding: layout.pinned.isEmpty && layout.chats == nil ? 0 : 16,
                taskToMakeProject: taskToMakeProject, onMakeProject: onMakeProject,
                chatDrag: onMakeProject == nil ? nil : chatDrag, accessory: headerGroupingMenu)

            if layout.sections.isEmpty, layout.pinned.isEmpty, layout.chats == nil, !searchText.isEmpty {
                Text(L10n.string("No matching tasks."))
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .padding(.horizontal, 13)
            } else {
                ForEach(layout.sections) { section in
                    projectEntry(section)
                }
            }
        }
    }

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
                        .foregroundStyle(.secondaryText)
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

    private func listedTask(_ id: UUID) -> (session: SessionRecord, moves: TaskProjectMove.Options)? {
        for row in layout.rows {
            guard case let .session(session) = row.content, session.id == id else { continue }
            return (session, remoteProjectMoveOptions?(session) ?? TaskProjectMove.options(
                for: session, visibleProjects: allGroups.compactMap(\.project), projects: projects.projects))
        }
        return nil
    }

    private func taskToMakeProject(_ id: UUID) -> SessionRecord? {
        listedTask(id).flatMap { $0.moves.canMakeProject ? $0.session : nil }
    }

    private func taskToMove(_ id: UUID, to project: Project) -> SessionRecord? {
        listedTask(id).flatMap { $0.moves.allows(project) ? $0.session : nil }
    }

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

    @ViewBuilder
    private func stateEntry(_ section: SidebarStateSection) -> some View {
        SidebarStateHeader(title: section.title, isCollapsed: section.isCollapsed,
                           isFirst: section.id == layout.states.first?.id && layout.pinned.isEmpty,
                           accessory: section.id == layout.states.first?.id ? headerGroupingMenu : nil) {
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

    private func familyToggle(for row: SidebarRow) -> SidebarFamilyToggle? {
        guard row.hasFamily, disclosure != nil, case let .session(session) = row.content else { return nil }
        let collapsed = disclosure?.isCollapsed(SidebarProjection.familyKey(for: session.id)) ?? false
        return SidebarFamilyToggle(isCollapsed: collapsed) { toggleFamily(of: session.id) }
    }

    @ViewBuilder
    private func rowEntry(_ row: SidebarRow, under group: WorkspaceGroup?, title: String? = nil) -> some View {
        let listed = SidebarProjection.listedPlace(of: row, in: allGroups)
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

    private func projectName(of session: SessionRecord) -> String? {
        allGroups.first { $0.sessions.contains { $0.id == session.id } }?.project?.name
    }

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

    @ViewBuilder
    private func activityEntry(_ activity: SidebarActivity) -> some View {
        SidebarActivityHeader(canMarkAllRead: activity.canMarkAllRead, onMarkAllRead: activity.onMarkAllRead)
            .padding(.leading, 13)
            .padding(.trailing, 8)
            .padding(.bottom, 2)
        if activity.sessions.isEmpty {
            Text(L10n.string(searchText.isEmpty ? "Nothing needs attention" : "No matching tasks."))
                .font(.yardlet(.callout, scale: interfaceScale))
                .foregroundStyle(.secondaryText)
                .opacity(searchText.isEmpty ? 0.7 : 1)
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
        }
        ForEach(activity.sessions) { session in
            let subtitle = activity.subtitle(session)
            SidebarTaskEntry(
                session: session,
                title: SidebarProjection.taskTitle(of: session, in: allGroups),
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
}

private struct SidebarActivityHeader: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let canMarkAllRead: Bool
    let onMarkAllRead: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(L10n.string("Priority"))
                .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                .foregroundStyle(.secondaryText)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Menu {
                Button(L10n.string("Mark all as read"), action: onMarkAllRead)
                    .disabled(!canMarkAllRead)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                    .foregroundStyle(.secondaryText)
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

private struct SidebarGroupingMenu: View {
    @Binding var grouping: SidebarGrouping
    var isCompact = false
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Menu {
            Section(L10n.string("Group by")) {
                Picker(L10n.string("Group by"), selection: $grouping) {
                    ForEach(SidebarGrouping.allCases, id: \.self) { grouping in
                        Text(grouping.title).tag(grouping)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 12 * interfaceScale, weight: .semibold))
                .foregroundStyle(isEnabled ? .secondaryText : .tertiaryText)
                .opacity(NewDesign.isOn && !isEnabled ? 0.4 : 1)
                .frame(width: (isCompact ? 22 : 28) * interfaceScale,
                       height: isCompact ? 22 : SidebarMetrics.rowHeight * interfaceScale)
                .background(isHovering && isEnabled ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(L10n.string(isEnabled ? "Group by" : "Turn off the activity view to group tasks"))
        .accessibilityLabel(L10n.string("Group by"))
        .accessibilityValue(grouping.title)
    }
}

struct SidebarStateHeader: View {
    let title: String
    let isCollapsed: Bool
    let isFirst: Bool
    var accessory: AnyView? = nil
    let onToggle: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        if let accessory {
            header.overlay(alignment: .trailing) {
                accessory.padding(.trailing, SidebarMetrics.rowInset + SidebarMetrics.rowTrailingPadding - 4)
                    .padding(.top, isFirst ? 0 : SidebarMetrics.projectHeaderTopSpacing)
            }
        } else {
            header
        }
    }

    private var header: some View {
        Button(action: onToggle) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: SidebarMetrics.projectHeaderFontSize * interfaceScale))
                    .foregroundStyle(isHovering ? AnyShapeStyle(.primary) : .secondaryText)
                    .lineLimit(1)
                DisclosureCaret(isOpen: !isCollapsed, size: 8 * interfaceScale)
                    .foregroundStyle(.secondaryText)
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

private struct ProjectTaskHeader: View {
    let group: WorkspaceGroup
    let completeGroup: WorkspaceGroup
    let nestedSessions: [SessionRecord]
    let isCollapsed: Bool
    @Bindable var projects: ProjectStore
    let managesProject: Bool
    var remotePin: (() -> Void)? = nil
    var canArchiveRemoteProject = false
    let onToggle: () -> Void
    let onNewTask: () -> Void
    let onEditProject: () -> Void
    let onArchiveChats: () -> Void
    var onArchiveMissingFolderTasks: (() -> Void)? = nil
    let onRemoveProject: () -> Void
    var taskToMove: (UUID) -> SessionRecord? = { _ in nil }
    var onMoveTask: ((SessionRecord) -> Void)? = nil
    @State private var isHovering = false
    @State private var isDropTargeted = false
    @Environment(\.shellBusyTaskIDs) private var shellBusyTaskIDs
    @Environment(\.taskAttentionDetails) private var attentionDetails
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(TaskResourceMonitor.self) private var resources: TaskResourceMonitor?

    private var displayName: String { completeGroup.displayName }

    private var collapsedCPUPercent: Int? {
        guard isCollapsed, let resources else { return nil }
        let ids = nestedSessions.map(\.id)
        return SidebarTaskIndicatorProjection.cpuPercent(for: ids, busyCPU: resources.busyCPU(of: ids))
    }

    private var helpText: String {
        var lines = [summary]
        if let collapsedStatus { lines.append(collapsedStatus.help) }
        if let collapsedCPUPercent { lines.append(SidebarCPUWords.help(collapsedCPUPercent)) }
        return lines.joined(separator: "\n")
    }

    private var accessibilityStatus: String {
        var parts = [L10n.string(isCollapsed ? "Collapsed" : "Expanded"), taskSummary]
        if let collapsedStatus { parts.append(collapsedStatus.accessibilityName) }
        if let collapsedCPUPercent { parts.append(SidebarCPUWords.spoken(collapsedCPUPercent)) }
        return parts.joined(separator: ", ")
    }

    private var isPinned: Bool { completeGroup.project?.isPinned ?? false }

    private func togglePinned() {
        if let remotePin { remotePin(); return }
        guard let id = completeGroup.project?.id else { return }
        projects.togglePinned(id)
    }

    private var taskSummary: String {
        ProjectSidebarPresentation.taskSummary(of: completeGroup.sessions, shellBusy: shellBusyTaskIDs)
    }

    private var summary: String {
        let roots = completeGroup.roots.map { ProjectSidebarPresentation.abbreviatedPath(for: $0) }
        return ([displayName, taskSummary] + roots).joined(separator: "\n")
    }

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
                        .foregroundStyle(isHovering ? AnyShapeStyle(.primary) : .secondaryText)
                        .lineLimit(1)
                    DisclosureCaret(isOpen: !isCollapsed, size: 8 * interfaceScale)
                        .foregroundStyle(.secondaryText)
                        .opacity(isCollapsed || isHovering ? 1 : 0)
                    Spacer(minLength: 4)
                    if !isHovering {
                        if NewDesign.isOn {
                            SidebarRowMarkView(mark: isCollapsed ? SidebarRowMarkProjection.mark(
                                of: nestedSessions, details: attentionDetails, shellBusy: shellBusyTaskIDs) : nil)
                        } else {
                            SidebarRowTrailingItemsView(items: trailingItems)
                        }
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
                            .foregroundStyle(.secondaryText)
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

struct SidebarShowMoreButton: View {
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Text(L10n.string("Show more"))
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(isHovering ? AnyShapeStyle(.primary) : .secondaryText)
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
        .foregroundStyle(.secondaryText)
        .fixedSize()
        .padding(.horizontal, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SidebarCPUWords.spoken(percent))
    }
}

struct SidebarRowTrailingItemsView: View {
    let items: [SidebarRowTrailingItem]
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            switch item {
            case .scheduled:
                Image(systemName: "clock")
                    .font(.system(size: 10 * interfaceScale, weight: .medium))
                    .foregroundStyle(.secondaryText)
                    .frame(width: 14 * interfaceScale, height: 14 * interfaceScale)
                    .accessibilityHidden(true)
            case .worktree:
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 10 * interfaceScale, weight: .medium))
                    .foregroundStyle(.secondaryText)
                    .frame(width: 14 * interfaceScale, height: 14 * interfaceScale)
                    .accessibilityHidden(true)
            case let .pullRequest(mark):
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

struct SidebarTaskStatusView: View {
    let status: SidebarTaskStatus
    @Environment(\.yardletInterfaceScale) private var interfaceScale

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
            Image(systemName: "globe")
                .font(.system(size: 10 * interfaceScale, weight: .semibold))
                .foregroundStyle(ParityTheme.statusWarning)
        case .failed:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 10 * interfaceScale, weight: .semibold))
                .foregroundStyle(.badTint)
        case .usageLimit:
            Image(systemName: "gauge.with.dots.needle.100percent")
                .font(.system(size: 10 * interfaceScale, weight: .medium))
                .foregroundStyle(ParityTheme.statusWarning)
        case .running:
            SidebarStatusDot(color: ParityTheme.text2, blinks: true)
        case .reconnecting:
            Image(systemName: "network.slash")
                .font(.system(size: 10 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondaryText)
        case .unread:
            SidebarStatusDot(color: ParityTheme.accent)
        }
    }
}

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
                .foregroundStyle(.secondaryText)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(label)
        .accessibilityLabel(label)
    }
}

struct SidebarTaskEntry: View, @MainActor Equatable {
    let session: SessionRecord
    let title: String
    var subtitle: String? = nil
    var projectName: String? = nil
    var familyPlace: SidebarFamilyPlace? = nil
    var familyToggle: SidebarFamilyToggle? = nil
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
    let projectMove: TaskProjectMove.Options
    let onMoveToProject: ((Project?) -> Void)?
    var onMakeProject: (() -> Void)? = nil
    let onDropTask: ((UUID) -> Void)?
    var nesting: SidebarNesting? = nil
    var onNewNestedTask: ((SessionRecord) -> Void)? = nil
    var mergedNestedArchive: SidebarMergedNestedArchive? = nil
    var changesList = true
    @State private var isDropTargeted = false
    @State private var nestDrop: TaskNesting.Drop?
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(TaskPullRequestMonitor.self) private var pullRequests: TaskPullRequestMonitor?
    @Environment(\.openWindowItemInNewTab) private var openInNewTab
    @Environment(\.openTaskInSplitView) private var openInSplitView
    @Environment(\.openTaskInSidePanel) private var openInSidePanel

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
            && lhs.nesting === rhs.nesting && lhs.changesList == rhs.changesList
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
            .disabled(!changesList)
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
                .disabled(!changesList)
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
        .id("\(session.id):\(session.isPinned):"
            + "\(session.projectID?.uuidString ?? (session.isMovedToChats ? "chats" : "-")):"
            + "\(session.parentTaskID?.uuidString ?? "-"):\(chooseAccount != nil):"
            + (familyToggle.map { $0.isCollapsed ? "hidden" : "shown" } ?? "-"))
    }
}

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

struct SidebarMergedNestedArchive {
    let isHeld: (UUID) -> Bool
    let confirm: ([UUID]) -> Void
}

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

struct SidebarRowLeading<Mark: View>: View {
    var nestingDepth = 0
    @ViewBuilder let mark: Mark
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        mark.frame(width: SidebarMetrics.nestedIconSize * interfaceScale,
                   height: SidebarMetrics.nestedIconSize * interfaceScale)
            .frame(width: SidebarMetrics.gutterWidth)
            .padding(.leading, Self.indent(nestingDepth: nestingDepth))
    }

    nonisolated static func indent(nestingDepth: Int) -> CGFloat {
        CGFloat(nestingDepth) * SidebarMetrics.familyIndent
    }

    static func titleLeading(nestingDepth: Int = 0) -> CGFloat {
        indent(nestingDepth: nestingDepth) + SidebarMetrics.gutterWidth
    }

    nonisolated static func guideX(level: Int) -> CGFloat { indent(nestingDepth: level - 1) + SidebarMetrics.gutterWidth / 2 }
}

struct SidebarActionRow<Trailing: View>: View {
    let systemName: String
    let title: String
    var symbolWeight: Font.Weight = .medium
    var titleWeight: Font.Weight = .regular
    var height: CGFloat = SidebarMetrics.rowHeight
    var isFilled = false
    var isSelected = false
    var accentsSymbol = false
    let trailing: Trailing
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    init(systemName: String, title: String, symbolWeight: Font.Weight = .medium,
         titleWeight: Font.Weight = .regular, height: CGFloat = SidebarMetrics.rowHeight,
         isFilled: Bool = false, isSelected: Bool = false, accentsSymbol: Bool = false,
         @ViewBuilder trailing: () -> Trailing) {
        self.systemName = systemName
        self.title = title
        self.symbolWeight = symbolWeight
        self.titleWeight = titleWeight
        self.height = height
        self.isFilled = isFilled
        self.isSelected = isSelected
        self.accentsSymbol = accentsSymbol
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 0) {
            SidebarRowLeading {
                Image(systemName: systemName)
                    .font(.system(size: 12 * interfaceScale, weight: isSelected ? .semibold : symbolWeight))
                    .foregroundStyle(isSelected ? AnyShapeStyle(ParityTheme.accentText)
                                     : accentsSymbol ? AnyShapeStyle(ParityTheme.accent) : AnyShapeStyle.secondaryText)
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
        .modifier(SidebarRowSurface(isSelected: isSelected, fill: isFilled || isHovering ? ParityTheme.hoverFill : .clear))
        .onHover { isHovering = $0 }
    }
}

extension SidebarActionRow where Trailing == EmptyView {
    init(systemName: String, title: String, symbolWeight: Font.Weight = .medium,
         titleWeight: Font.Weight = .regular, height: CGFloat = SidebarMetrics.rowHeight,
         isFilled: Bool = false, isSelected: Bool = false, accentsSymbol: Bool = false) {
        self.init(systemName: systemName, title: title, symbolWeight: symbolWeight,
                  titleWeight: titleWeight, height: height, isFilled: isFilled,
                  isSelected: isSelected, accentsSymbol: accentsSymbol) { EmptyView() }
    }
}

struct SidebarPlacesHeader: View {
    let onHome: () -> Void
    var onShowSchedules: (() -> Void)?
    var section: ShellSection = .tasks
    var isHomeSelected = false
    var homeCount = 0
    var onSelectSection: ((ShellSection) -> Void)?

    @Environment(\.mailbox) private var mailbox
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.calendarCenter) private var calendar

    private var showsMail: Bool { mailbox?.isEnabled == true || section == .mail }
    private var showsCalendar: Bool { calendar?.isEnabled == true || section == .calendar }

    var body: some View {
        VStack(spacing: 1.5) {
            Button(action: onHome) {
                if NewDesign.isOn, homeCount > 0 {
                    SidebarActionRow(systemName: isHomeSelected ? "house.fill" : "house",
                                     title: L10n.string("Home"),
                                     symbolWeight: .semibold, titleWeight: .medium, height: 28,
                                     isSelected: isHomeSelected, accentsSymbol: true) {
                        Text(homeCount, format: .number)
                            .font(.parity(.caption, weight: .medium, scale: interfaceScale))
                            .monospacedDigit()
                            .foregroundStyle(ParityTheme.text2)
                    }
                } else {
                    SidebarActionRow(systemName: isHomeSelected ? "house.fill" : "house",
                                     title: L10n.string("Home"),
                                     symbolWeight: .semibold, titleWeight: .medium, height: 28,
                                     isSelected: isHomeSelected, accentsSymbol: NewDesign.isOn)
                }
            }
            .buttonStyle(.borderless)
            .parityPointer()
            .accessibilityLabel(NewDesign.isOn && homeCount > 0
                ? L10n.string("Home") + ", " + L10n.format("%lld need attention", homeCount) : L10n.string("Home"))
            .accessibilityAddTraits(isHomeSelected ? .isSelected : [])
            .accessibilitySortPriority(ParityAccessibility.sidebarPrimary)

            if let onShowSchedules {
                Button(action: onShowSchedules) {
                    SidebarActionRow(systemName: "clock", title: L10n.string("Scheduled tasks"), height: 27,
                                     accentsSymbol: NewDesign.isOn)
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
                    let title = NewDesign.isOn ? L10n.string("Calendar (sidebar)") : L10n.string("Calendar")
                    Button { if !isSelected { onSelectSection(.calendar) } } label: {
                        SidebarActionRow(systemName: "calendar", title: title, height: 27, isSelected: isSelected)
                    }
                    .buttonStyle(.borderless)
                    .parityPointer()
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 0.70)
                }
            }
        }
        .padding(.horizontal, SidebarMetrics.rowInset)
    }
}

struct SidebarSearchField: View {
    let placeholder: String
    @Binding var text: String
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 0) {
            SidebarRowLeading {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12 * interfaceScale, weight: .medium))
                    .foregroundStyle(.secondaryText)
            }
            TextField(designPrompt: placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.parity(.control, scale: interfaceScale))
                .accessibilityLabel(placeholder)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12 * interfaceScale))
                        .foregroundStyle(.secondaryText)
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

struct SidebarFamilyGuide: Shape {
    let place: SidebarFamilyPlace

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

struct SidebarFamilyToggle {
    let isCollapsed: Bool
    let action: () -> Void

    var title: String { L10n.string(isCollapsed ? "Show nested sessions" : "Hide nested sessions") }
}

struct SidebarFamilySummaryLine: View {
    let hidden: [SessionRecord]
    let showsMore: Bool
    let onExpand: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.shellBusyTaskIDs) private var shellBusyTaskIDs
    @Environment(\.taskAttentionDetails) private var attentionDetails

    private func summaryText(counts: SidebarFamilySummary, details: (failed: String?, new: String?, working: String?))
        -> Text {
        var text = Text(SidebarFamilySummary.sessionsText(counts.sessions, more: showsMore))
        if let failed = details.failed { text = text + Text(verbatim: " · ") + Text(failed) }
        if let new = details.new {
            text = text + Text(verbatim: " · ")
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
                        .foregroundStyle(.badTint)
                        .frame(width: 14, height: 14)
                }
            }
            .font(.parity(.caption, scale: interfaceScale))
            .foregroundStyle(isHovering ? AnyShapeStyle(.primary) : .secondaryText)
            .lineLimit(1)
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
        if let cpuPercent { lines.append(SidebarCPUWords.help(cpuPercent)) }
        return lines.joined(separator: "\n")
    }

    private var accessibilityStatus: String {
        var parts = members.map { memberStatus($0)?.accessibilityName ?? $0.status.displayName }
        if let cpuPercent { parts.append(SidebarCPUWords.spoken(cpuPercent)) }
        return parts.joined(separator: ", ")
    }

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
                            .foregroundStyle(.secondaryText)
                    }
                    Text(title)
                        .font(.parity(.control, weight: hasUnreadUpdate ? .semibold : .regular, scale: interfaceScale))
                        .lineLimit(1)
                    Spacer(minLength: 3)
                    if !isHovering {
                        if NewDesign.isOn {
                            SidebarRowMarkView(mark: SidebarRowMarkProjection.mark(
                                of: members, details: attentionDetails, shellBusy: shellBusyTaskIDs))
                        } else {
                            SidebarRowTrailingItemsView(items: trailingItems)
                        }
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

    private var splitSymbol: String { split.isVertical ? "rectangle.split.1x2" : "rectangle.split.2x1" }
}

private struct TaskRow<Options: View>: View {
    let session: SessionRecord
    let title: String
    var subtitle: String? = nil
    var projectName: String? = nil
    var familyPlace: SidebarFamilyPlace? = nil
    var familyToggle: SidebarFamilyToggle? = nil
    let isSelected: Bool
    let onSelect: () -> Void
    var onNewNestedTask: (() -> Void)? = nil
    @ViewBuilder let options: () -> Options
    @State private var isPointerOver = false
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

    private static var ignoresHover: Bool {
#if DEBUG
        HoverRevealedActionsCapture.hidesActions
#else
        false
#endif
    }

    private var isScheduledRun: Bool { scheduledTaskIDs.contains(session.id) }
    private var isRenaming: Bool { renamingTaskIDs.contains(session.id) }
    private var isHovering: Bool {
#if DEBUG
        if HoverRevealedActionsCapture.hoveredSidebarTaskIDs.contains(session.id) { return true }
#endif
        return isPointerOver
    }
    private var showsHoverActions: Bool { isHovering && !isRenaming }
    private var showsFamilyCaret: Bool { familyToggle?.isCollapsed == true || showsHoverActions }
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

    private var hoverContent: SidebarHoverCardContent {
        SidebarHoverCardContent(session: session, projectName: projectName, status: status,
                                isScheduledRun: isScheduledRun, cpuPercent: cpuPercent, pullRequest: pullRequestMark,
                                accountAssignment: accountAssignments?.assignment(for: session.id))
    }

    private var accessibilityStatus: String {
        var parts = [status.map(\.accessibilityName) ?? session.status.displayName]
        if isRenaming { parts.append(L10n.string("Renaming…")) }
        if session.hasUnreadUpdate, status != .unread { parts.append(SidebarTaskStatus.unread.accessibilityName) }
        if let subtitle { parts.append(subtitle) }
        if isScheduledRun { parts.append(L10n.string("Scheduled task")) }
        if familyPlace != nil { parts.append(L10n.string("Nested session")) }
        if let worktreeDetail { parts.append(L10n.format("Worktree %@", worktreeDetail)) }
        if let pullRequestMark { parts.append(pullRequestMark.accessibilityName) }
        if let cpuPercent { parts.append(SidebarCPUWords.spoken(cpuPercent)) }
        return parts.joined(separator: ", ")
    }

    private var rowMark: SidebarRowMark? {
        SidebarRowMarkProjection.mark(of: session, detail: attentionDetails[session.id],
                                      isShellBusy: shellBusyTaskIDs.contains(session.id), pullRequest: pullRequestMark)
    }

    private var titleWeight: Font.Weight {
        guard NewDesign.isOn else { return session.hasUnreadUpdate ? .semibold : .regular }
        let mark = rowMark
        if mark == .needsAnswer || mark == .newReply || session.hasUnreadUpdate { return .semibold }
        return isSelected ? .medium : .regular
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
                                .font(.parity(.control, weight: titleWeight, scale: interfaceScale))
                                .lineLimit(1)
                            if let familyToggle, showsFamilyCaret {
                                familyCaret(familyToggle)
                            }
                        }
                        if let subtitle {
                            Text(subtitle)
                                .font(.parity(.caption, scale: interfaceScale))
                                .foregroundStyle(.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 3)
                    if isRenaming {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 14, height: 14)
                            .help(L10n.string("Renaming…"))
                            .accessibilityHidden(true)
                    } else if !isHovering {
                        if NewDesign.isOn {
                            SidebarRowMarkView(mark: rowMark)
                        } else {
                            SidebarRowTrailingItemsView(items: trailingItems)
                        }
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
            .buttonStyle(.plain)
            .parityPointer()
            .accessibilityLabel("\(title), \(session.harness.displayName)")
            .accessibilityValue(accessibilityStatus)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityActions {
                if let familyToggle {
                    Button(familyToggle.title, action: familyToggle.action)
                }
            }

            if showsHoverActions {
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
        .modifier(SidebarRowSurface(isSelected: isSelected, fill: isHovering ? ParityTheme.hoverFill : .clear))
        .modifier(SidebarPointedRow(
            takesPointer: { hoverCard != nil && !Self.ignoresHover && listScroll?.isScrolling != true },
            onPoint: { location, frame in
                hoverCard?.rowHovered(hoverContent, frame: inWindow(frame),
                                      atEnd: location.x >= frame.width - SidebarHoverCardMetrics.immediateWidth)
            },
            onMove: { hoverCard?.rowMoved(session.id, to: inWindow($0)) },
            onLeave: { hoverCard?.rowLeft(session.id) }))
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
        .onAppear { pullRequests?.showRow(TaskPullRequestTarget(session: session)) }
        .onChange(of: TaskPullRequestTarget(session: session)) { _, target in pullRequests?.showRow(target) }
        .onDisappear { pullRequests?.hideRow(session.id) }
    }

    private var worktreeDetail: String? {
        SidebarWorktreeProjection.detail(for: session)
    }

    private func familyCaret(_ toggle: SidebarFamilyToggle) -> some View {
        Button {
            hoverCard?.dismiss()
            toggle.action()
        } label: {
            DisclosureCaret(isOpen: !toggle.isCollapsed, size: 8 * interfaceScale)
                .foregroundStyle(.secondaryText)
                .frame(width: 18 * interfaceScale, height: 22 * interfaceScale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(toggle.title)
        .accessibilityHidden(true)
    }

    private func inWindow(_ frame: CGRect) -> CGRect {
        listOrigin?.inWindow(frame) ?? frame
    }
}

struct SidebarPointedRow: ViewModifier {
    let takesPointer: () -> Bool
    let onPoint: (_ location: CGPoint, _ frame: CGRect) -> Void
    let onMove: (CGRect) -> Void
    let onLeave: () -> Void
    @State private var isPointed = false
    @State private var place = Place()

    private final class Place {
        var frame: CGRect?
        var unplacedPointer: CGPoint?
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect?.self) { [isPointed] geometry in
                isPointed ? geometry.frame(in: .named(SidebarListOrigin.contentSpace)) : nil
            } action: { frame in
                placed(at: frame)
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case let .active(location): point(at: location)
                case .ended: leave()
                }
            }
            .onDisappear {
                place.unplacedPointer = nil
                if isPointed { isPointed = false }
            }
    }

    private func placed(at frame: CGRect?) {
#if DEBUG
        ViewBodyCensus.note(.sidebarRowPlaced)
#endif
        place.frame = frame
        guard let frame else { return }
        if let location = place.unplacedPointer {
            place.unplacedPointer = nil
            onPoint(location, frame)
        } else {
            onMove(frame)
        }
    }

    private func point(at location: CGPoint) {
        guard takesPointer() else { return }
        if !isPointed { isPointed = true }
        if let frame = place.frame {
            onPoint(location, frame)
        } else {
            place.unplacedPointer = location
        }
    }

    private func leave() {
        place.unplacedPointer = nil
        if isPointed { isPointed = false }
        onLeave()
    }
}

@MainActor
final class SidebarListOrigin {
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
    var sidebarListOrigin: SidebarListOrigin? {
        get { self[SidebarListOriginKey.self] }
        set { self[SidebarListOriginKey.self] = newValue }
    }
}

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
                .foregroundStyle(.secondaryText)
                .frame(width: 21, height: 22)
                .contentShape(Rectangle())
                .background(
                    isHovering ? ParityTheme.hoverFill : .clear,
                    in: RoundedRectangle(cornerRadius: ParityRadius.control)
                )
                .accessibilityElement(children: .ignore)
        }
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
                .foregroundStyle(.secondaryText)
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

private struct SidebarProjectsTitle: View {
    let isListed: Bool
    let onAdd: () -> Void
    let addLabel: String
    let topPadding: CGFloat
    let taskToMakeProject: (UUID) -> SessionRecord?
    let onMakeProject: ((SessionRecord) -> Void)?
    var chatDrag: SidebarChatDrag?
    var accessory: AnyView? = nil
    @State private var isDropTargeted = false

    var body: some View {
        if isListed || chatDrag?.isDragging == true {
            ParitySectionTitle(title: L10n.string("Projects"), trailingAction: onAdd, trailingLabel: addLabel,
                               accessory: accessory)
                .padding(.horizontal, 9)
                .background(isDropTargeted ? ParityTheme.selectedFill : .clear, in: SidebarMetrics.rowShape())
                .padding(.horizontal, 4)
                .padding(.top, topPadding)
                .modifier(SidebarProjectDropModifier(take: taskToMakeProject, perform: onMakeProject,
                                                     isTargeted: $isDropTargeted))
        }
    }
}

@MainActor
@Observable
final class SidebarChatDrag {
    private(set) var isDragging = false

    func setDragging(_ dragging: Bool) {
        if isDragging != dragging { isDragging = dragging }
    }
}

private struct SidebarChatDragKey: EnvironmentKey {
    static let defaultValue: SidebarChatDrag? = nil
}

extension EnvironmentValues {
    var sidebarChatDrag: SidebarChatDrag? {
        get { self[SidebarChatDragKey.self] }
        set { self[SidebarChatDragKey.self] = newValue }
    }
}

private struct SidebarChatDragTracking: ViewModifier {
    let chatDrag: SidebarChatDrag?
    let takes: (UUID) -> Bool

    func body(content: Content) -> some View {
        if let chatDrag {
            if #available(macOS 26, *) {
                content.onDragSessionUpdated { session in
                    switch session.phase {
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

private struct SidebarProjectDropModifier: ViewModifier {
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
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.yardletTaskReference]) }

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
            if let session = taskID.flatMap(take) { perform(session) }
        }
        return true
    }
}
