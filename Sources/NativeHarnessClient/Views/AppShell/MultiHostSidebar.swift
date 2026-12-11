import AppKit
import SwiftUI
import SystemConfiguration
import YardletRemote

enum RemoteTaskOpenPlace {
    case here
    case newTab
    case splitView
}

struct MultiHostSidebarActions {
    var open: (RemoteTaskRef, RemoteTaskOpenPlace) -> Void = { _, _ in }
    var newTask: (DesktopHostID) -> Void = { _ in }
    var connectAnother: () -> Void = {}
    var openInNewWindow: (String) -> Void = { _ in }
    var showHostSettings: (String) -> Void = { _ in }
    var showArchivedTasks: (String) -> Void = { _ in }
    var remove: (String) -> Void = { _ in }
}

@MainActor
struct MultiHostSidebarContext {
    let directory: RemoteHostDirectory
    let disclosure: SidebarDisclosureStore
    var shownRemote: RemoteTaskRef?
    var actions = MultiHostSidebarActions()

    var showsHostSections: Bool { !directory.hosts.isEmpty }
    var hostIDs: [String] { directory.hosts.map(\.id) }
}

@MainActor
enum HostDisclosure {
    static func openedKey(_ host: DesktopHostID) -> String { host.disclosureKey + ":open" }

    static func collapsed(_ host: DesktopHostID, in store: SidebarDisclosureStore) -> [String: Bool] {
        let key = host.disclosureKey
        if store.isCollapsed(key) { return [key: true] }
        if store.isCollapsed(openedKey(host)) { return [key: false] }
        return [:]
    }

    static func toggle(_ host: DesktopHostID, isCollapsed: Bool, in store: SidebarDisclosureStore) {
        if isCollapsed {
            store.expand(host.disclosureKey)
            store.collapse(openedKey(host))
        } else {
            store.collapse(host.disclosureKey)
            store.expand(openedKey(host))
        }
    }
}

enum LocalHostName {
    static let current: String = {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?).flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
    }()
}

extension DesktopHostOS {
    var systemImage: String {
        switch self {
        case .mac, .unknown: "desktopcomputer"
        case .windows: "pc"
        case .linux: "server.rack"
        }
    }
}

extension DesktopHostConnectionState {
    var dotColor: Color {
        switch self {
        case .connected: .green
        case .reconnecting: .orange
        case .offline: Color.secondary.opacity(0.6)
        }
    }

    var title: String {
        switch self {
        case .connected: L10n.string("Connected")
        case .reconnecting: L10n.string("Reconnecting…")
        case .offline: L10n.string("Offline")
        }
    }
}

struct HostSidebarHeader: View {
    let section: MultiHostSidebarProjection.Section
    var subtitle: String? = nil
    var isFirst = false
    let onToggle: () -> Void
    var onNewTask: (() -> Void)? = nil
    var menu: AnyView? = nil
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var isRemote: Bool { section.host != .local }

    var body: some View {
        ZStack(alignment: .trailing) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    Image(systemName: section.os.systemImage)
                        .font(.system(size: 11 * interfaceScale, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 16 * interfaceScale)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 5) {
                            Text(section.host == .local ? L10n.string("This Mac") : section.name)
                                .font(.system(size: SidebarMetrics.projectHeaderFontSize * interfaceScale, weight: .semibold))
                                .foregroundStyle(isHovering ? .primary : .secondary)
                                .lineLimit(1)
                            if isRemote {
                                Circle()
                                    .fill(section.connection.dotColor)
                                    .frame(width: 6 * interfaceScale, height: 6 * interfaceScale)
                                    .accessibilityHidden(true)
                            }
                            DisclosureCaret(isOpen: !section.isCollapsed, size: 8 * interfaceScale)
                                .foregroundStyle(.secondary)
                                .opacity(section.isCollapsed || isHovering ? 1 : 0)
                        }
                        if let subtitle {
                            Text(subtitle)
                                .font(.system(size: 11 * interfaceScale))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if !isHovering { counts }
                }
                .padding(.leading, SidebarMetrics.projectHeaderLeading - SidebarMetrics.rowInset - 2)
                .padding(.trailing, isHovering ? 58 : SidebarMetrics.rowTrailingPadding)
                .frame(minHeight: (subtitle == nil ? SidebarMetrics.projectHeaderHeight : 36) * interfaceScale)
                .background(isHovering ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .parityPointer()
            .help(helpText)
            .accessibilityLabel(section.host == .local ? L10n.string("This Mac") : section.name)
            .accessibilityValue(accessibilityValue)
            .accessibilityAddTraits(.isHeader)

            if isHovering {
                HStack(spacing: 0) {
                    if let menu {
                        Menu { menu } label: {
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
                        .accessibilityLabel(L10n.string("Computer options"))
                    }
                    if let onNewTask {
                        Button(action: onNewTask) {
                            Image(systemName: "plus")
                                .font(.system(size: 11 * interfaceScale, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .parityPointer()
                        .help(L10n.format("New task on %@", section.name))
                        .accessibilityLabel(L10n.format("New task on %@", section.name))
                    }
                }
                .padding(.trailing, 3)
            }
        }
        .onRestingHover { isHovering = $0 }
        .contextMenu { if let menu { menu } }
        .padding(.top, isFirst ? 0 : 12)
        .padding(.horizontal, SidebarMetrics.rowInset)
        .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 2)
    }

    @ViewBuilder private var counts: some View {
        if isRemote, section.isConnected {
            if section.attentionCount > 0 {
                Text("\(section.attentionCount)")
                    .font(.system(size: 11 * interfaceScale, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.orange)
            } else if section.unreadCount > 0 {
                Text("\(section.unreadCount)")
                    .font(.system(size: 11 * interfaceScale).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var helpText: String {
        guard isRemote else { return subtitle ?? L10n.string("This Mac") }
        return [section.name, section.connection.title].joined(separator: "\n")
    }

    private var accessibilityValue: String {
        var parts = [L10n.string(section.isCollapsed ? "Collapsed" : "Expanded")]
        if isRemote {
            parts.append(section.connection.title)
            if section.isConnected, section.attentionCount > 0 {
                parts.append(L10n.format("%lld need attention", section.attentionCount))
            }
            if section.isConnected, section.unreadCount > 0 {
                parts.append(L10n.format("%lld unread", section.unreadCount))
            }
        }
        return parts.joined(separator: ", ")
    }
}

struct LocalHostSidebarHeader: View {
    let disclosure: SidebarDisclosureStore
    var isFirst = true
    let onNewTask: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var section: MultiHostSidebarProjection.Section {
        MultiHostSidebarProjection.Section(
            host: .local, name: LocalHostName.current, os: .mac, connection: .connected, autoConnect: true,
            isCollapsed: disclosure.isCollapsed(DesktopHostID.local.disclosureKey), unreadCount: 0, attentionCount: 0,
            canStartTasks: true, hasHostSettings: true, layout: .init(), sessions: [])
    }

    var body: some View {
        let section = section
        HostSidebarHeader(section: section, subtitle: LocalHostName.current, isFirst: isFirst, onToggle: {
            withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
                HostDisclosure.toggle(.local, isCollapsed: section.isCollapsed, in: disclosure)
            }
        }, onNewTask: onNewTask)
    }
}

struct RemoteHostSidebarSection: View {
    let hostID: String
    let context: MultiHostSidebarContext
    let searchText: String
    @State private var confirmsRemoval = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var directory: RemoteHostDirectory { context.directory }

    var body: some View {
        if let host = directory.sidebarHost(hostID) {
            let section = MultiHostSidebarProjection.section(
                for: host, collapsed: HostDisclosure.collapsed(.remote(hostID), in: context.disclosure))
            HostSidebarHeader(
                section: section,
                subtitle: subtitle(section),
                onToggle: { toggle(section) },
                onNewTask: section.offersNewTask ? { context.actions.newTask(section.host) } : nil,
                menu: AnyView(menu(section)))
                .confirmationDialog(L10n.format("Remove %@ from this Mac?", section.name), isPresented: $confirmsRemoval) {
                    Button(L10n.string("Remove from This Mac"), role: .destructive) { context.actions.remove(hostID) }
                    Button(L10n.string("Cancel"), role: .cancel) {}
                } message: {
                    Text(L10n.format("To connect again, pair with a new link from %@'s Settings › Remote.", section.name))
                }
            if !section.isCollapsed || isSearching {
                if section.connection == .offline, !section.isCollapsed {
                    RemoteHostOfflineLine { directory.reconnectNow(hostID: hostID) }
                        .padding(.horizontal, SidebarMetrics.rowInset)
                }
                RemoteHostSidebarRows(hostID: hostID, host: host, context: context, searchText: searchText,
                                      hidesEmpty: section.isCollapsed)
                    .opacity(section.connection == .offline ? 0.55 : 1)
            }
        }
    }

    private var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func subtitle(_ section: MultiHostSidebarProjection.Section) -> String? {
        switch section.connection {
        case .connected: nil
        case .reconnecting: L10n.string("Reconnecting…")
        case .offline: section.autoConnect ? L10n.string("Offline") : L10n.string("Offline · Auto-connect off")
        }
    }

    private func toggle(_ section: MultiHostSidebarProjection.Section) {
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            HostDisclosure.toggle(section.host, isCollapsed: section.isCollapsed, in: context.disclosure)
        }
    }

    @ViewBuilder private func menu(_ section: MultiHostSidebarProjection.Section) -> some View {
        if section.offersHostSettings {
            Button(L10n.string("Host settings…")) { context.actions.showHostSettings(hostID) }
        }
        if section.isConnected, directory.liveModel(hostID)?.taskActions == true {
            Button(L10n.string("Archived tasks")) { context.actions.showArchivedTasks(hostID) }
        }
        Button(L10n.string("Open in New Window")) { context.actions.openInNewWindow(hostID) }
        Divider()
        Button(L10n.string("Reconnect")) { directory.reconnectNow(hostID: hostID) }
            .disabled(section.isConnected)
        Button(L10n.string(section.autoConnect ? "Turn off auto-connect" : "Turn on auto-connect")) {
            directory.setAutoConnect(!section.autoConnect, for: hostID)
        }
        Divider()
        Button(L10n.string("Remove computer…"), role: .destructive) { confirmsRemoval = true }
    }
}

private struct RemoteHostOfflineLine: View {
    let reconnect: () -> Void
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 4) {
            Text(L10n.string("Offline"))
                .foregroundStyle(.secondary)
            Text("·").foregroundStyle(.tertiary)
            Button(L10n.string("Reconnect"), action: reconnect)
                .buttonStyle(.link)
                .parityPointer()
            Spacer(minLength: 0)
        }
        .font(.parity(.control, scale: interfaceScale))
        .lineLimit(1)
        .padding(.leading, SidebarRowLeading<EmptyView>.titleLeading())
        .frame(height: SidebarMetrics.secondaryLineHeight * interfaceScale)
    }
}

struct RemoteHostSidebarRows: View {
    let hostID: String
    let host: MultiHostSidebarProjection.RemoteHost
    let context: MultiHostSidebarContext
    let searchText: String
    var hidesEmpty = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var mirror: RemoteSidebarMirror { host.sidebar }

    static func chatsKey(_ hostID: String) -> String { DesktopHostID.remote(hostID).disclosureKey + ":chats" }

    static func disclosure(_ hostID: String, in store: SidebarDisclosureStore) -> SidebarDisclosure {
        var disclosure = store.disclosure
        disclosure.revealedPages[SidebarChats.disclosureKey] = disclosure.revealedPages[chatsKey(hostID)]
        return disclosure
    }

    static func layout(_ mirror: RemoteSidebarMirror, hostID: String, searchText: String,
                       disclosure store: SidebarDisclosureStore,
                       selection: WindowItem? = nil, waiting: Set<UUID> = []) -> SidebarProjection.Layout {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = Dictionary(mirror.groups.map { ($0.workspaceURL, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        return SidebarProjection.layout(
            visibleGroups: query.isEmpty ? mirror.groups
                : TaskNavigationProjection.filteredGroups(in: mirror.groups, query: query, projectNames: names),
            allGroups: mirror.groups,
            chats: query.isEmpty ? mirror.chats : TaskNavigationProjection.filteredSessions(mirror.chats, query: query),
            allChats: mirror.chats,
            splits: [],
            isFiltering: !query.isEmpty,
            disclosure: disclosure(hostID, in: store),
            selection: selection,
            waiting: waiting)
    }

    private var layout: SidebarProjection.Layout {
        let live = host.connection == .connected
        return Self.layout(
            mirror, hostID: hostID, searchText: searchText, disclosure: context.disclosure,
            selection: context.shownRemote.flatMap { $0.hostID == hostID ? .session($0.taskID) : nil },
            waiting: live ? Set(mirror.sessions.filter {
                TaskAttentionProjection.waitingRequest(of: $0, detail: mirror.details[$0.id]) != nil
            }.map(\.id)) : [])
    }

    var body: some View {
        let layout = layout
        let model = host.connection == .connected ? context.directory.liveModel(hostID) : nil
        let rows = RemoteSidebarRowActions(hostID: hostID, model: model, mirror: mirror, context: context)
        Group {
            if let chats = layout.chats {
                SidebarStateHeader(title: L10n.string("Chats"), isCollapsed: false, isFirst: true, onToggle: {})
                    .allowsHitTesting(false)
                ForEach(chats.rows) { row in
                    rows.entries(row, under: nil, inChats: true)
                }
                if chats.hiddenRowCount > 0 {
                    SidebarShowMoreButton { context.disclosure.showMore(Self.chatsKey(hostID)) }
                        .padding(.horizontal, 4)
                }
            }
            ForEach(layout.sections) { section in
                SidebarStateHeader(title: section.group.displayName, isCollapsed: section.isCollapsed, isFirst: false) {
                    withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
                        context.disclosure.toggle(section.disclosureKey)
                    }
                }
                if !section.isCollapsed {
                    ForEach(section.rows) { row in
                        rows.entries(row, under: section.group)
                    }
                    if section.hiddenRowCount > 0 {
                        SidebarShowMoreButton { context.disclosure.showMore(section.disclosureKey) }
                            .padding(.horizontal, 4)
                    }
                }
            }
            if layout.chats == nil, layout.sections.isEmpty, !hidesEmpty {
                Text(L10n.string(searchText.isEmpty ? "No tasks yet" : "No matching tasks."))
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(.secondary)
                    .padding(.leading, SidebarMetrics.rowInset + SidebarRowLeading<EmptyView>.titleLeading())
                    .frame(height: SidebarMetrics.secondaryLineHeight * interfaceScale, alignment: .leading)
            }
        }
        .environment(\.taskAttentionDetails, host.connection == .connected ? mirror.details : [:])
        .environment(\.openWindowItemInNewTab, rows.newTabAction)
        .environment(\.openTaskInSplitView, rows.splitViewAction)
        .environment(\.openTaskInSidePanel, nil)
    }
}

struct RemotePinnedSidebarRows: View {
    let context: MultiHostSidebarContext
    let showsTitle: Bool
    var searchText = ""
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let hosts = context.hostIDs.compactMap { id in context.directory.sidebarHost(id).map { (id, $0) } }
        let pinned = hosts.map { id, host -> (String, MultiHostSidebarProjection.RemoteHost, [SidebarRow]) in
            let layout = RemoteHostSidebarRows.layout(host.sidebar, hostID: id, searchText: searchText,
                                                      disclosure: context.disclosure)
            return (id, host, layout.pinned)
        }.filter { !$0.2.isEmpty }
        if !pinned.isEmpty {
            if showsTitle {
                ParitySectionTitle(title: L10n.string("Pinned"))
                    .padding(.horizontal, 13)
                    .padding(.bottom, 2)
            }
            ForEach(pinned, id: \.0) { id, host, rows in
                let model = host.connection == .connected ? context.directory.liveModel(id) : nil
                let actions = RemoteSidebarRowActions(hostID: id, model: model, mirror: host.sidebar, context: context,
                                                      badge: host.name)
                ForEach(rows) { row in
                    actions.entries(row, under: nil, inChats: true)
                }
                .opacity(host.connection == .offline ? 0.55 : 1)
                .environment(\.taskAttentionDetails, host.connection == .connected ? host.sidebar.details : [:])
                .environment(\.openWindowItemInNewTab, actions.newTabAction)
                .environment(\.openTaskInSplitView, actions.splitViewAction)
                .environment(\.openTaskInSidePanel, nil)
            }
            if showsTitle { Color.clear.frame(height: 12).accessibilityHidden(true) }
        }
    }
}

struct ConnectAnotherComputerRow: View {
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 10 * interfaceScale, weight: .semibold))
                    .frame(width: 16 * interfaceScale)
                Text(L10n.string("Connect another computer…"))
                    .font(.system(size: SidebarMetrics.projectHeaderFontSize * interfaceScale))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isHovering ? .primary : .secondary)
            .padding(.leading, SidebarMetrics.projectHeaderLeading - SidebarMetrics.rowInset - 2)
            .frame(height: SidebarMetrics.projectHeaderHeight * interfaceScale)
            .background(isHovering ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .onRestingHover { isHovering = $0 }
        .padding(.top, 12)
        .padding(.horizontal, SidebarMetrics.rowInset)
        .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 3)
    }
}

@MainActor
private struct RemoteSidebarRowActions {
    let hostID: String
    let model: RemoteHostModel?
    let mirror: RemoteSidebarMirror
    let context: MultiHostSidebarContext
    var badge: String? = nil

    func ref(_ id: UUID) -> RemoteTaskRef { RemoteTaskRef(hostID: hostID, taskID: id) }

    var newTabAction: WindowItemNewTabAction {
        WindowItemNewTabAction { [context, hostID] item in
            if case let .session(id) = item { context.actions.open(RemoteTaskRef(hostID: hostID, taskID: id), .newTab) }
        }
    }

    var splitViewAction: TaskSplitViewAction {
        TaskSplitViewAction { [context, hostID] id in
            context.actions.open(RemoteTaskRef(hostID: hostID, taskID: id), .splitView)
        }
    }

    @ViewBuilder
    func entries(_ row: SidebarRow, under group: WorkspaceGroup?, inChats: Bool = false) -> some View {
        entry(row, under: group, inChats: inChats)
        ForEach(row.children) { child in
            entry(child, under: group, inChats: inChats)
        }
    }

    @ViewBuilder
    private func entry(_ row: SidebarRow, under group: WorkspaceGroup?, inChats: Bool) -> some View {
        if case let .session(session) = row.content {
            let place = mirror.place(of: session)
            SidebarTaskEntry(
                session: session,
                title: inChats ? SidebarProjection.chatRowTitle(for: row)
                    : group.map { SidebarProjection.rowTitle(for: session, under: $0) } ?? session.title,
                subtitle: badge.map { name in [name, place].compactMap { $0 }.joined(separator: " · ") },
                familyPlace: row.familyPlace,
                isSelected: context.shownRemote == ref(session.id),
                onSelect: { open(session.id) },
                onTogglePinned: { session in
                    model?.send(.setPinned(taskID: session.id.uuidString, pinned: !session.isPinned))
                },
                onArchive: { session in model?.send(.archiveTask(taskID: session.id.uuidString)) },
                onDelete: model?.taskActions == true ? { model?.deleteTask = $0 } : nil,
                onRename: model?.taskActions == true ? { session in
                    model?.renameTitle = session.title
                    model?.renameTask = session
                } : nil,
                onMarkRead: model.map { model in { model.send(.markRead(taskID: $0.id.uuidString)) } },
                onMarkUnread: model?.taskActions == true ? { model?.taskAction($0, .init(.markUnread)) } : nil,
                projectMove: model?.projectMoveOptions(session) ?? .none,
                onMoveToProject: model?.taskActions == true ? { [model] project in
                    model?.taskAction(session, .init(.move, value: project?.id.uuidString))
                } : nil,
                onDropTask: nil,
                changesList: model != nil
            )
            .equatable()
            .padding(.horizontal, 4)
            .id(WindowItem.remoteTask(ref(session.id)))
            .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 2)
        }
    }

    private func open(_ id: UUID) {
        let place: RemoteTaskOpenPlace = RemoteHostView.isCommandClick(NSApp.currentEvent) ? .newTab : .here
        context.actions.open(ref(id), place)
    }
}

@MainActor
struct NewTaskHostPickerContext {
    let directory: RemoteHostDirectory
    var selected: DesktopHostID
    var select: (DesktopHostID) -> Void

    var choices: [MultiHostSidebarProjection.HostChoice] {
        let local = MultiHostSidebarProjection.LocalHost(name: LocalHostName.current, os: .mac, layout: .init(), sessions: [])
        return MultiHostSidebarProjection.layout(local: local, remotes: directory.sidebarHosts).newTaskHosts
    }

    static func make(directory: RemoteHostDirectory, selected: DesktopHostID,
                     select: @escaping (DesktopHostID) -> Void) -> NewTaskHostPickerContext? {
        guard !directory.hosts.isEmpty else { return nil }
        return NewTaskHostPickerContext(directory: directory, selected: selected, select: select)
    }
}

private struct NewTaskHostPickerKey: EnvironmentKey {
    static var defaultValue: NewTaskHostPickerContext? { nil }
}

extension EnvironmentValues {
    var newTaskHostPicker: NewTaskHostPickerContext? {
        get { self[NewTaskHostPickerKey.self] }
        set { self[NewTaskHostPickerKey.self] = newValue }
    }
}

struct NewTaskHostPicker: View {
    let context: NewTaskHostPickerContext
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private func title(_ choice: MultiHostSidebarProjection.HostChoice) -> String {
        choice.host == .local ? L10n.string("This Mac") : choice.name
    }

    private var selectedTitle: String {
        context.choices.first { $0.host == context.selected }.map(title) ?? L10n.string("This Mac")
    }

    private func reason(_ unavailable: MultiHostSidebarProjection.HostChoice.Unavailable) -> String {
        switch unavailable {
        case .offline: L10n.string("Offline")
        case .reconnecting: L10n.string("Reconnecting…")
        case .cannotStartTasks: L10n.string("Can't start tasks from this computer")
        }
    }

    var body: some View {
        let choices = context.choices
        Menu {
            ForEach(choices) { choice in
                Button {
                    context.select(choice.host)
                } label: {
                    if let unavailable = choice.unavailable {
                        Text(title(choice))
                        Text(reason(unavailable))
                    } else if choice.host == context.selected {
                        Label(title(choice), systemImage: "checkmark")
                    } else {
                        Text(title(choice))
                    }
                }
                .disabled(!choice.isAvailable)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: choices.first { $0.host == context.selected }?.os.systemImage ?? "desktopcomputer")
                Text(L10n.format("On %@", selectedTitle))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9 * interfaceScale, weight: .semibold))
            }
            .font(.parity(.control, scale: interfaceScale))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .parityPointer()
        .accessibilityLabel(L10n.string("Computer"))
        .accessibilityValue(selectedTitle)
    }
}
