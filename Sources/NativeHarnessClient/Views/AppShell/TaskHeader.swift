import AppKit
import SwiftUI

/// What a task's header offers besides its panel buttons. The window draws one header for each task
/// it shows: the title bar is the header of the task or the new-task screen the tab shows, and in a
/// split view each pane's header is its task's header, as the Claude app gives each split pane its own
/// header (`paneIndex`); there the title bar is only the window's tabs, when it has two or more.
struct TaskHeaderActions {
    var canManageTask = true
    var managesWorkspace = true
    var accountName: ((SessionRecord) -> String?)? = nil
    var hasOriginalConversation: ((SessionRecord) -> Bool)? = nil
    var hasProviderSession: ((SessionRecord) -> Bool)? = nil
    var isAttached: (SessionRecord) -> Bool = { _ in false }
    var onResume: (SessionRecord) -> Void = { _ in }
    var onRename: (SessionRecord) -> Void = { _ in }
    /// "Rename from Recent Conversation"; nil leaves the item out (`TaskSidebar.onRenameFromConversation`).
    var onRenameFromConversation: ((SessionRecord) -> Void)? = nil
    var onTogglePinned: (SessionRecord) -> Void = { _ in }
    var onArchive: (SessionRecord) -> Void = { _ in }
    var onBackToConversation: (SessionRecord) -> Void = { _ in }
    /// The project a task is listed under, by its project ID first, so a moved task names its new one.
    var projectName: (SessionRecord) -> String = { $0.workspaceURL.lastPathComponent }
    /// The projects a task can move to and whether it can go back to Chats (`TaskProjectMove`).
    var projectMoveOptions: (SessionRecord) -> TaskProjectMove.Options = { _ in .none }
    var onMoveToProject: (SessionRecord, Project?) -> Void = { _, _ in }
    /// Makes a chat a project of its own folder (`AppModel.makeProject(from:)`); nil leaves the item out.
    var onMakeProject: ((SessionRecord) -> Void)? = nil
    var onChooseAccount: ((SessionRecord) -> Void)? = nil
    var canOpenOriginalConversation: (SessionRecord) -> Bool = { _ in false }
    var onOpenOriginalConversation: ((SessionRecord) -> Void)? = nil
    /// The pull request the task made (`TaskPullRequestMonitor`), shown beside the harness.
    var pullRequest: (SessionRecord) -> TaskPullRequest? = { _ in nil }
    var onOpenPullRequest: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// The ports the task's processes listen on (`TaskResourceMonitor.servers(of:)`), after its pull
    /// request; read in the header's body, so a server starting redraws only that header.
    var servers: (SessionRecord) -> [TaskServerPort] = { _ in [] }
    /// Opens a server in the task's browser.
    var onOpenServer: (SessionRecord, TaskServerPort) -> Void = { _, _ in }
}

/// A task's title, which opens the task's actions, its harness, its pull request and its state.
struct TaskHeaderIdentity: View {
    let session: SessionRecord
    let actions: TaskHeaderActions
    /// A split pane's header, smaller than the title bar's.
    var compact = false
    /// The harness's name beside its mark; a header short of room leaves it to the title.
    var showsHarnessName = true
    /// The header's empty part moves the window, so the pane drags by its harness (`SplitPaneHeader`).
    var dragsByHarness = false

    var body: some View {
        HStack(spacing: ParitySpace.s8) {
            // The title is offered its width before the status's servers (`TaskServersLink`), and the status
            // keeps the room its harness and pull request need, as before.
            TaskTitleMenu(session: session, actions: actions, type: compact ? .caption : .control)
                .layoutPriority(1)
            TaskHeaderStatus(session: session, actions: actions, compact: compact, showsHarnessName: showsHarnessName,
                             dragsByHarness: dragsByHarness)
        }
    }
}

/// The task's title, which opens its actions: in its header, and in the window tab that shows it. The
/// title takes its own width, so the header's empty part beside it stays free (the window's title bar
/// moves the window there; a split pane's header moves the pane, or the window at the window's top).
extension EnvironmentValues {
    /// Set on a split pane's header whose pane is not focused: its task's title shows faded (`TaskTitleMenu`).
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

    /// A faded title still reads at 4.5:1 on the theme's canvas (`ThemeContrast.fadedTextOpacity`).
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

/// What a task's header shows after its title: its harness, its pull request and its state. In the
/// title bar with the window's tabs, the shown tab carries the harness's mark and this sits beside the
/// task's buttons.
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
            // The status takes the room the title leaves (`TaskHeaderIdentity`): in a narrow header the
            // servers' list goes first, then the address, and the harness and pull request stay.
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

/// The servers a task's processes run, after its pull request, as plain text: "localhost:3000",
/// which opens it in the task's browser (the Claude app names its preview's server "localhost:3000"
/// the same way). With more than one, "and 1 more" beside it lists them all, each with the process
/// listening. Nothing shows without one, or with Settings › General's "Show servers that tasks start" off.
struct TaskServersLink: View {
    /// All of them (the first and the list), the first alone, or none, by the header's room.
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
                // SwiftUI draws the label, so it reads as the address beside it.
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

    /// Each server and the process listening on it, then what pressing does.
    private var help: String {
        let lines = servers.map { "\(Self.line($0)) (PID \($0.processID))" }
        return (lines + [L10n.string("Opens in this task's browser")]).joined(separator: "\n")
    }

    /// "localhost:3000 · node", or the address alone when the process's name could not be read.
    static func line(_ server: TaskServerPort) -> String {
        server.processName.isEmpty ? server.address : "\(server.address) · \(server.processName)"
    }
}

/// Running, waiting for approval, or failed, beside the task's harness.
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
                // Failure in red; a waiting request in the secondary colour, as the conversation's
                // progress line is the one place a task's view marks it in orange.
                .foregroundStyle(status == .failed ? Color.red : Color.secondary)
                .accessibilityLabel(status.displayName)
                .help(status.displayName)
        case .ready, .completed:
            EmptyView()
        }
    }
}

/// Where a header's panel buttons go: beside the title while the header has room for both, otherwise
/// into a "More" menu, as the Claude app folds a narrow header's pane buttons and rail toggle into its
/// overflow menu (`hiddenCount`, `railToggleFolded`).
enum TaskHeaderFold {
    /// The header's width below which the buttons fold: room for a short title, the harness, the
    /// four buttons, and in a pane the close button.
    static func folds(headerWidth: CGFloat, interfaceScale: CGFloat = 1) -> Bool {
        headerWidth < 362 * interfaceScale
    }

    /// The part of that width for a short title and the harness.
    static let titleRoom: CGFloat = 180
}

/// A split view's name in the window tab that shows it, which opens its sidebar row's actions. A split
/// view has no header of its own: each pane's header heads its task.
struct SplitViewTitleMenu: View {
    let title: String
    let isPinned: Bool
    var rename: () -> Void = {}
    var togglePinned: () -> Void = {}
    var dissolve: () -> Void = {}
    var archive: () -> Void = {}

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Menu {
            Button(L10n.string("Rename split view…"), action: rename)
            Button(L10n.string(isPinned ? "Unpin split view" : "Pin split view"), action: togglePinned)
            Button(L10n.string("End split view"), action: dissolve)
            Divider()
            Button(L10n.string("Archive tasks…"), role: .destructive, action: archive)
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

/// A split pane's header: its task's header (title, harness, state, the panel buttons that act on
/// this pane's task), Maximize pane and Close pane, or for an empty pane what fills it. Pressing it focuses
/// the pane.
///
/// With no tab bar over the split view, the panes reach the window's top and the top ones stand in for
/// the title bar, so they read as windows side by side: such a header has the title bar's height and
/// lines up with the sidebar's row, and its empty part moves the window as a title bar's does. The
/// pane then drags by its harness beside its title, as the shown tab drags by its mark.
struct SplitPaneHeader<Identity: View, Controls: View>: View {
    static var height: CGFloat { SplitLayoutMetrics.paneHeaderHeight }
    /// The room Back and Forward take ahead of the header part, with the hairline after them.
    static var historyWidth: CGFloat { TitleBarHistoryNavigation.width + ParitySpace.s8 + 1 }

    let isFocused: Bool
    let onFocus: () -> Void
    let onClose: () -> Void
    /// The pane is shown alone over its split view for now; its button shows the split view again.
    var isMaximized = false
    var onToggleMaximized: (() -> Void)? = nil
    /// The pane's task: dragging the header moves the pane beside another, onto another's middle to swap
    /// the two, or onto the window's tabs to give the task a tab of its own (`WindowDragState`). An empty
    /// pane does not drag.
    var dragged: (task: UUID, preview: WindowDragPreview)? = nil
    /// The header stands at the window's top, with no title bar above it.
    var isAtWindowTop = false
    /// The title bar's part for the window's buttons and the sidebar button
    /// (`TitleBarSidebarPart`), ahead of the top-left pane while the sidebar is hidden.
    var windowLead: AnyView? = nil
    /// Back and Forward, in the top-left pane's header of a split view with no tab bar over it, where the
    /// title bar has them for one task. They stand outside the pane's header part: a press on them neither
    /// focuses nor drags the pane, and the header's width leaves them out.
    var history: TitleBarHistory? = nil
    @ViewBuilder let identity: (_ isFolded: Bool) -> Identity
    /// The pane's buttons, folded into a menu when the header is narrow.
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

    /// The window's chrome ahead of the header part: the sidebar part and Back and Forward. It keeps its tone
    /// whichever pane has the focus (the unfocused pane's wash leaves it out), so while the pane is unfocused
    /// hairlines along its side and bottom part it from the washed pane; while focused a short hairline sets
    /// Back and Forward apart from the title, as on the tab bar.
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
        // The room of the close button, and of Maximize pane with its spacing, comes out of what the title and the
        // buttons share.
        let trailingRoom: CGFloat = onToggleMaximized != nil ? 60 : 24
        let isFolded = TaskHeaderFold.folds(headerWidth: width - trailingRoom * interfaceScale, interfaceScale: interfaceScale)
        return HStack(spacing: ParitySpace.s8) {
            identity(isFolded)
                .frame(minWidth: 60, maxWidth: isAtWindowTop ? nil : .infinity, alignment: .leading)
                .layoutPriority(1)
                // The header stands on the pane's canvas, as one task's title bar does; the panes other than the
                // focused one show their titles faded, as a window behind others does. The harness and the rest
                // of the line, already secondary, stay as they are.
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
            // ⌃⌘W closes the focused pane only.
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
