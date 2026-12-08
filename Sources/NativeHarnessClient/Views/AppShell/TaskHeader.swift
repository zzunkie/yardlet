import AppKit
import SwiftUI

struct TaskHeaderActions {
    var canManageTask = true
    var managesWorkspace = true
    var accountName: ((SessionRecord) -> String?)? = nil
    var hasOriginalConversation: ((SessionRecord) -> Bool)? = nil
    var hasProviderSession: ((SessionRecord) -> Bool)? = nil
    var isAttached: (SessionRecord) -> Bool = { _ in false }
    var onResume: (SessionRecord) -> Void = { _ in }
    var onRename: (SessionRecord) -> Void = { _ in }
    var onRenameFromConversation: ((SessionRecord) -> Void)? = nil
    var onTogglePinned: (SessionRecord) -> Void = { _ in }
    var onArchive: (SessionRecord) -> Void = { _ in }
    var onBackToConversation: (SessionRecord) -> Void = { _ in }
    var projectName: (SessionRecord) -> String = { $0.workspaceURL.lastPathComponent }
    var projectMoveOptions: (SessionRecord) -> TaskProjectMove.Options = { _ in .none }
    var onMoveToProject: (SessionRecord, Project?) -> Void = { _, _ in }
    var onMakeProject: ((SessionRecord) -> Void)? = nil
    var onChooseAccount: ((SessionRecord) -> Void)? = nil
    var canOpenOriginalConversation: (SessionRecord) -> Bool = { _ in false }
    var onOpenOriginalConversation: ((SessionRecord) -> Void)? = nil
    var pullRequest: (SessionRecord) -> TaskPullRequest? = { _ in nil }
    var onOpenPullRequest: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var servers: (SessionRecord) -> [TaskServerPort] = { _ in [] }
    var onOpenServer: (SessionRecord, TaskServerPort) -> Void = { _, _ in }
}

struct TaskHeaderIdentity: View {
    let session: SessionRecord
    let actions: TaskHeaderActions
    var compact = false
    var showsHarnessName = true
    var dragsByHarness = false

    var body: some View {
        HStack(spacing: ParitySpace.s8) {
            TaskTitleMenu(session: session, actions: actions, type: compact ? .caption : .control)
                .layoutPriority(1)
            TaskHeaderStatus(session: session, actions: actions, compact: compact, showsHarnessName: showsHarnessName,
                             dragsByHarness: dragsByHarness)
        }
    }
}

extension EnvironmentValues {
    @Entry var taskTitleFaded = false
}

struct TaskTitleMenu: View {
    let session: SessionRecord
    let actions: TaskHeaderActions
    var type: ParityType = .control
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.taskTitleFaded) private var isFaded
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.yardletColorTheme) private var theme

    @FocusState private var taskInfoFocused: Bool

    var body: some View {
        Menu { menuContents } label: {
            Text(session.title)
                .font(.parity(type, weight: .medium, scale: interfaceScale))
                .lineLimit(1)
                .truncationMode(.tail)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .foregroundStyle(.primary)
        .opacity(isFaded ? fadedOpacity : 1)
        .parityPointer()
        .focused($taskInfoFocused)
        .taskFocus(.taskActions, isFocused: $taskInfoFocused)
        .accessibilityLabel(L10n.string("Task actions"))
        .accessibilityValue([session.title, actions.projectName(session),
                             session.status.displayName].joined(separator: ", "))
        .help(actions.managesWorkspace ? "\(session.title)\n\(session.workspaceURL.path(percentEncoded: false))" : session.title)
    }

    private var fadedOpacity: Double {
        var environment = EnvironmentValues()
        environment.colorScheme = colorScheme
        environment.yardletColorTheme = theme
        return ThemeContrast.fadedTextOpacity(0.7, in: environment)
    }

    @ViewBuilder var menuContents: some View {
        if let name = actions.accountName?(session) ?? session.connection?.name {
            Text(L10n.format("Account: %@", name))
        }
        if TaskAccountSwitch.supports(session.harness), let onChooseAccount = actions.onChooseAccount {
            Button(L10n.string("Choose account…")) { onChooseAccount(session) }
            Divider()
        }
        Button(L10n.string("Rename task")) { actions.onRename(session) }.disabled(!actions.canManageTask)
        if let onRenameFromConversation = actions.onRenameFromConversation {
            RenameFromConversationMenuItem(session: session, isDisabled: !actions.canManageTask,
                                           action: onRenameFromConversation)
        }
        Button(L10n.string(session.isPinned ? "Unpin" : "Pin")) { actions.onTogglePinned(session) }
        TaskProjectMoveMenuItems(options: actions.projectMoveOptions(session),
                                 onMove: { actions.onMoveToProject(session, $0) },
                                 onMakeProject: actions.onMakeProject.map { make in { make(session) } })
            .disabled(!actions.canManageTask)
        Button(L10n.string("Archive")) { actions.onArchive(session) }
        if actions.hasOriginalConversation?(session) ?? (session.harness == .claudeCode && session.inheritedContext?.nativeConversationOrigin != nil),
           let onOpenOriginalConversation = actions.onOpenOriginalConversation {
            OriginalConversationMenuItem(canOpen: actions.canOpenOriginalConversation(session),
                onOpen: { onOpenOriginalConversation(session) })
        }
        Divider()
        Button(L10n.string("Show in Finder")) {
            NSWorkspace.shared.activateFileViewerSelecting([session.workspaceURL])
        }.disabled(!actions.managesWorkspace)
        Button(L10n.string("Back to conversation")) {
            actions.onBackToConversation(session)
        }
        if actions.canManageTask && !actions.isAttached(session) && session.status != .running && session.status != .waitingForApproval {
            Divider()
            Button(L10n.string((actions.hasProviderSession?(session) ?? (session.providerSessionID != nil)) ? "Resume" : "Retry")) {
                actions.onResume(session)
            }
        }

    }

}

struct TaskHeaderStatus: View {
    let session: SessionRecord
    let actions: TaskHeaderActions
    var compact = false
    var showsHarness = true
    var showsHarnessName = true
    var dragsByHarness = false
    @AppStorage(TaskServersPreference.key) private var showsServers = true
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let servers = showsServers ? actions.servers(session) : []
        if servers.isEmpty {
            row(servers: servers, extent: .none)
        } else {
            ViewThatFits(in: .horizontal) {
                row(servers: servers, extent: .all)
                row(servers: servers, extent: .first)
                row(servers: servers, extent: .none)
            }
        }
    }

    private func row(servers: [TaskServerPort], extent: TaskServersLink.Extent) -> some View {
        HStack(spacing: ParitySpace.s8) {
            if showsHarness {
                HarnessIdentityLabel(harness: session.harness, size: (compact ? 13 : 14) * interfaceScale, showsName: showsHarnessName)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .overlay {
                        if dragsByHarness {
                            TabDragHandle().background(WindowMoveExclusion()).help(session.harness.displayName)
                        }
                    }
            }
            if let pullRequest = actions.pullRequest(session) {
                TaskPullRequestBadgeView(badge: TaskPullRequestBadge(pullRequest), onOpen: actions.onOpenPullRequest)
            }
            if extent != .none {
                TaskServersLink(servers: servers, listsOthers: extent == .all, compact: compact) {
                    actions.onOpenServer(session, $0)
                }
            }
            TaskHeaderActivity(status: session.status)
        }
    }
}

struct TaskServersLink: View {
    enum Extent { case all, first, none }

    let servers: [TaskServerPort]
    var listsOthers = true
    var compact = false
    let onOpen: (TaskServerPort) -> Void

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @State private var isHovered = false

    var body: some View {
        if let first = servers.first {
            links(first)
        }
    }

    private func links(_ first: TaskServerPort) -> some View {
        HStack(spacing: ParitySpace.s8) {
            Button { onOpen(first) } label: { label(first) }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
                .parityPointer()
                .help(help)
                .accessibilityLabel(L10n.format("Open %@ in this task's browser", first.address))
                .accessibilityAddTraits(.isLink)
            if listsOthers, servers.count > 1 {
                Menu {
                    ForEach(servers, id: \.port) { server in
                        Button(Self.line(server)) { onOpen(server) }
                    }
                } label: {
                    HStack(spacing: ParitySpace.s4) {
                        Text(L10n.format("and %lld more", servers.count - 1))
                            .font(.parity(.caption, scale: interfaceScale))
                        Image(systemName: "chevron.down")
                            .font(.system(size: (compact ? 8 : 8.5) * interfaceScale, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .parityPointer()
                .help(help)
                .accessibilityLabel(L10n.string("This task's servers"))
            }
        }
        .fixedSize()
    }

    private func label(_ first: TaskServerPort) -> some View {
        HStack(spacing: ParitySpace.s4) {
            Image(systemName: "globe")
                .font(.system(size: (compact ? 10 : 10.5) * interfaceScale))
            Text(first.address)
                .font(.parity(.caption, scale: interfaceScale))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(isHovered ? .primary : .secondary)
        .contentShape(Rectangle())
    }

    private var help: String {
        let lines = servers.map { "\(Self.line($0)) (PID \($0.processID))" }
        return (lines + [L10n.string("Opens in this task's browser")]).joined(separator: "\n")
    }

    static func line(_ server: TaskServerPort) -> String {
        server.processName.isEmpty ? server.address : "\(server.address) · \(server.processName)"
    }
}

struct TaskHeaderActivity: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let status: SessionStatus

    var body: some View {
        switch status {
        case .running:
            ProgressView().controlSize(.mini)
                .accessibilityLabel(status.displayName)
                .help(status.displayName)
        case .waitingForApproval, .failed:
            Image(systemName: status == .failed ? "exclamationmark.triangle" : "exclamationmark.shield")
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(status == .failed ? Color.red : Color.secondary)
                .accessibilityLabel(status.displayName)
                .help(status.displayName)
        case .ready, .completed:
            EmptyView()
        }
    }
}

enum TaskHeaderFold {
    static func folds(headerWidth: CGFloat, interfaceScale: CGFloat = 1) -> Bool {
        headerWidth < 362 * interfaceScale
    }

    static let titleRoom: CGFloat = 180
}

struct SplitViewTitleMenu: View {
    let title: String
    let isPinned: Bool
    var rename: () -> Void = {}
    var togglePinned: () -> Void = {}
    var dissolve: () -> Void = {}
    var archive: (() -> Void)? = nil

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Menu {
            Button(L10n.string("Rename split view…"), action: rename)
            Button(L10n.string(isPinned ? "Unpin split view" : "Pin split view"), action: togglePinned)
            Button(L10n.string("End split view"), action: dissolve)
            Divider()
            Button(L10n.string("Archive tasks…"), role: .destructive) { archive?() }.disabled(archive == nil)
        } label: {
            Text(title)
                .font(.parity(.control, weight: .medium, scale: interfaceScale))
                .lineLimit(1)
                .truncationMode(.tail)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.primary)
        .parityPointer()
        .accessibilityLabel(L10n.format("Split view: %@", title))
        .help(title)
    }
}

struct SplitPaneHeader<Identity: View, Controls: View>: View {
    static var height: CGFloat { SplitLayoutMetrics.paneHeaderHeight }
    static var historyWidth: CGFloat { TitleBarHistoryNavigation.width + ParitySpace.s8 + 1 }

    let isFocused: Bool
    let onFocus: () -> Void
    let onClose: () -> Void
    var isMaximized = false
    var onToggleMaximized: (() -> Void)? = nil
    var dragged: (task: UUID, preview: WindowDragPreview)? = nil
    var isAtWindowTop = false
    var windowLead: AnyView? = nil
    var history: TitleBarHistory? = nil
    @ViewBuilder let identity: (_ isFolded: Bool) -> Identity
    @ViewBuilder let controls: (_ isFolded: Bool) -> Controls

    @State private var width: CGFloat = .infinity
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 0) {
            if windowLead != nil || history != nil {
                windowChrome
            }
            header
        }
        .frame(height: isAtWindowTop ? ParityTheme.titleBarHeight : Self.height)
    }

    private var windowChrome: some View {
        HStack(spacing: 0) {
            if let windowLead {
                windowLead
                Rectangle().fill(ParityTheme.separator).frame(width: 1)
            }
            if let history {
                TitleBarHistoryNavigation(history: history)
                    .padding(.trailing, ParitySpace.s8)
                    .frame(maxHeight: .infinity)
                    .background(ParityTheme.canvas)
                Rectangle().fill(ParityTheme.separator).frame(width: 1, height: isFocused ? 16 : nil)
            }
        }
        .overlay(alignment: .bottom) {
            if !isFocused { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
        }
    }

    private var header: some View {
        let trailingRoom: CGFloat = onToggleMaximized != nil ? 60 : 24
        let isFolded = TaskHeaderFold.folds(headerWidth: width - trailingRoom * interfaceScale, interfaceScale: interfaceScale)
        return HStack(spacing: ParitySpace.s8) {
            identity(isFolded)
                .frame(minWidth: 60, maxWidth: isAtWindowTop ? nil : .infinity, alignment: .leading)
                .layoutPriority(1)
                .environment(\.taskTitleFaded, !isFocused)
            if isAtWindowTop {
                WindowDragRegion(onPress: onFocus).frame(minWidth: ParitySpace.s8, maxWidth: .infinity)
            }
            controls(isFolded)
            if let onToggleMaximized {
                ParityHeaderButton(
                    systemName: isMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    help: SplitCommandTitle.maximize(isMaximized: isMaximized),
                    shortcut: isFocused ? MacShortcut.maximizePane.binding : nil,
                    isOn: isMaximized,
                    action: onToggleMaximized)
            }
            ParityTabCloseButton(help: ShortcutHelp.text(L10n.string("Close pane"),
                                                         isFocused ? MacShortcut.closePane.binding : nil),
                                 accessibilityLabel: L10n.string("Close pane"), action: onClose)
        }
        .padding(.horizontal, ParitySpace.s8)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(perform: onFocus)
        .windowDraggable(dragged.map { .pane(sessionID: $0.task) }, preview: dragged?.preview)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measuredWidth in
            if width != measuredWidth { width = measuredWidth }
        }
    }
}
