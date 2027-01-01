import Foundation
import WinUI
import YardletRemote

@MainActor
struct CommandPaletteCommands {
    let source: TaskSource
    let actions: TaskActions
    let splitter: SidebarSplitter
    let sidebar: TaskSidebar
    var shown: SessionRecord?
    var panel: TaskSidePanel?
    var rail: RailFrame?
    var splits: SplitCommandItems?
    var shownTab: WindowTab?
    var togglePinTab: @MainActor () -> Void = {}
    var reopenClosedTab: (@MainActor () -> Void)?
    var newTask: (@MainActor () -> Void)?
    var newWindow: (@MainActor () -> Void)?
    var addProject: (@MainActor () -> Void)?
    var showTask: @MainActor (UUID) -> Void
    var showArchived: (@MainActor () -> Void)?
    var showResourceUsage: (@MainActor () -> Void)?
    var importConversation: (@MainActor () -> Void)?
    var importFromOtherApps: (@MainActor () -> Void)?
    var showSettings: (@MainActor (SettingsSection?) -> Void)?
    var owner: FrameworkElement?
#if DEBUG
    var showNotes: (@MainActor () -> Void)?
#endif

    var items: [CommandPaletteItem] {
        var items: [CommandPaletteItem] = []
        if let newTask {
            items.append(CommandPaletteItem(id: "new-task", title: L10n.string("New task"),
                                            subtitle: L10n.string("Choose a project and harness to start a task."),
                                            systemName: "square.and.pencil", keys: WindowsShortcut.newTask.keys, action: { newTask() }))
        }
        if let newWindow {
            items.append(CommandPaletteItem(id: "new-window", title: L10n.string("New window"),
                                            subtitle: L10n.string("Work on other tasks in a window of its own."),
                                            systemName: "macwindow.badge.plus", keys: WindowsShortcut.newWindow.keys,
                                            action: { newWindow() }))
        }
        if let addProject {
            items.append(CommandPaletteItem(id: "add-project", title: L10n.string("Add project…"),
                                            subtitle: L10n.string("Projects"), systemName: "folder.badge.plus",
                                            action: { addProject() }))
        }
        items.append(CommandPaletteItem(id: "toggle-sidebar",
                                        title: L10n.string(splitter.isShown ? "Hide sidebar" : "Show sidebar"),
                                        subtitle: L10n.string("Change the task navigation layout."),
                                        systemName: "sidebar.left", keys: WindowsShortcut.toggleSidebar.keys, action: { splitter.toggle() }))
        items.append(CommandPaletteItem(
            id: "toggle-activity",
            title: ActivityViewToggle.title(isShown: splitter.isShown && sidebar.showsActivity),
            subtitle: L10n.string("Turn the sidebar activity view on or off"), systemName: "bell", keys: WindowsShortcut.toggleActivityView.keys,
            action: { sidebar.toggleActivity(in: splitter) }))
        if let rail {
            items.append(CommandPaletteItem(
                id: "toggle-session-rail", title: rail.toggleTitle,
                subtitle: L10n.string("The task's environment, settings, context, changes and progress beside the conversation."),
                systemName: "list.bullet.rectangle", keys: WindowsShortcut.toggleSessionRail.keys, action: { rail.toggle() }))
        }
        if let panel { items += panelItems(panel) }
        if let splits { items += splits.items }
        if let shownTab { items.append(Self.pinTab(shownTab, toggle: togglePinTab)) }
        if let reopenClosedTab {
            items.append(CommandPaletteItem(id: "reopen-closed-tab", title: L10n.string("Reopen Closed Tab"),
                                            subtitle: L10n.string("Open the tab you closed last again."),
                                            systemName: "arrow.uturn.backward", keys: WindowsShortcut.reopenClosedTab.keys,
                                            action: { reopenClosedTab() }))
        }
        if let showArchived {
            items.append(CommandPaletteItem(id: "archived-tasks", title: L10n.string("Archived tasks"),
                                            subtitle: L10n.string("Show archived tasks, read them and restore them."),
                                            systemName: "archivebox", action: { showArchived() }))
        }
        if case let .local(model) = source {
            items.append(CommandPaletteItem(id: "archive-missing-folders",
                                            title: L10n.string("Archive tasks with missing folders…"),
                                            subtitle: L10n.string("Tasks"), systemName: "archivebox",
                                            action: { actions.archiveMissingFolderTasks(in: model.sidebarSessions) }))
        }
        if let showResourceUsage {
            items.append(CommandPaletteItem(id: "task-resource-usage", title: L10n.string("Task Resource Usage"),
                                            subtitle: L10n.string("See how much CPU and memory each task's processes use."),
                                            systemName: "cpu", action: { showResourceUsage() }))
        }
        if let importConversation {
            items.append(CommandPaletteItem(id: "import-conversation", title: L10n.string("Import conversation…"),
                                            subtitle: L10n.string("Continue a conversation started in another app or CLI."),
                                            systemName: "square.and.arrow.down", action: { importConversation() }))
        }
        if let importFromOtherApps {
            items.append(CommandPaletteItem(id: "import-other-apps", title: L10n.string("Import Conversations from Other Apps…"),
                                            subtitle: L10n.string("Bring in the conversations open in the Claude and Codex apps."),
                                            systemName: "square.and.arrow.down.on.square", action: { importFromOtherApps() }))
        }
        if let showSettings, case let .remote(model) = source {
            items.append(CommandPaletteItem(id: "settings", title: L10n.string("Settings"),
                                            subtitle: L10n.format("Change %@'s settings.", model.name),
                                            systemName: "gearshape.2", keys: WindowsShortcut.settings.keys, action: { showSettings(nil) }))
            let sections = model.hostSettingsSections
            for section in [SettingsSection.usage, .accounts] where sections.contains(section) {
                items.append(CommandPaletteItem(id: "settings-\(section.rawValue)", title: section.title,
                                                subtitle: L10n.format("Change %@'s settings.", model.name),
                                                systemName: section.systemName, action: { showSettings(section) }))
            }
        } else if let showSettings {
            items.append(CommandPaletteItem(id: "harnesses", title: L10n.string("Harnesses"),
                                            subtitle: L10n.string("Connect harnesses and check account status."),
                                            systemName: "square.grid.2x2", action: { showSettings(.harnesses) }))
            items.append(CommandPaletteItem(id: "settings", title: L10n.string("Settings"),
                                            subtitle: L10n.string("Change appearance, notifications, and app preferences."),
                                            systemName: "gearshape.2", keys: WindowsShortcut.settings.keys, action: { showSettings(nil) }))
        }
        for (id, name, symbol, shortcut, act) in Self.zoom {
            items.append(CommandPaletteItem(id: id, title: L10n.string(name), subtitle: YardletSetting.interfaceSize.title,
                                            systemName: symbol, keys: shortcut.keys, action: { act(InterfaceScale.shared) }))
        }
#if DEBUG
        if let showNotes {
            items.append(CommandPaletteItem(id: "notes", title: L10n.string("Notes"), subtitle: YardletProduct.name,
                                            systemName: "note.text", action: { showNotes() }))
        }
#endif
        if let owner { items += helpItems(owner) }
        if let shown { items += taskItems(shown) }
        return items
    }

    var tasks: [CommandPaletteItem] { dated.sorted { $0.date > $1.date }.map(\.item) }

    var dated: [(date: Date, item: CommandPaletteItem)] {
        let lists = source.lists()
        let placed = lists.groups.flatMap { group in group.sessions.map { ($0, group.displayName) } }
            + lists.chats.map { ($0, L10n.string("Chats")) }
        return placed.filter { $0.0.id != shown?.id }.map { session, place in
            (session.updatedAt, CommandPaletteItem(id: "task-\(session.id)", title: session.title, subtitle: place,
                                                   systemName: "text.bubble", isTask: true,
                                                   harness: session.harness, date: session.updatedAt,
                                                   action: { showTask(session.id) }))
        }
    }

    static func pinTab(_ tab: WindowTab, toggle: @escaping @MainActor () -> Void) -> CommandPaletteItem {
        CommandPaletteItem(id: "pin-tab", title: L10n.string(tab.isPinned ? "Unpin Tab" : "Pin Tab"), subtitle: tab.title,
                           systemName: tab.isPinned ? "pin.slash" : "pin", keys: WindowsShortcut.togglePinTab.keys,
                           action: { toggle() })
    }

    private func helpItems(_ owner: FrameworkElement) -> [CommandPaletteItem] {
        let help = L10n.string("Yardlet Help")
        return [
            CommandPaletteItem(id: "help", title: help, subtitle: YardletProduct.name, systemName: "questionmark.circle",
                               keys: WindowsShortcut.help.keys,
                               action: { _ = WindowsBrowser.open(YardletProduct.helpURL) }),
            CommandPaletteItem(id: "send-feedback", title: L10n.string("Send Feedback…"), subtitle: help, systemName: "bubble.left",
                               action: { FeedbackDialog.open(.feedback(surface: .other), from: owner) }),
            CommandPaletteItem(id: "report-problem", title: L10n.string("Report a Problem…"), subtitle: help,
                               systemName: "exclamationmark.bubble", action: { WindowsProblemReport.open() }),
            CommandPaletteItem(id: "diagnostic-logs", title: L10n.string("Show Diagnostic Logs"), subtitle: help,
                               systemName: "doc.text.magnifyingglass", action: { DiagnosticLogs.show(from: owner) })
        ]
    }

    private static let zoom: [(String, String, String, WindowsShortcut, @MainActor (InterfaceScale) -> Void)] = [
        ("zoom-in", "Zoom In", "plus.magnifyingglass", .zoomIn, { $0.zoomIn() }),
        ("zoom-out", "Zoom Out", "minus.magnifyingglass", .zoomOut, { $0.zoomOut() }),
        ("actual-size", "Actual Size", "1.magnifyingglass", .actualSize, { $0.actualSize() })
    ]

    private func panelItems(_ panel: TaskSidePanel) -> [CommandPaletteItem] {
        let terminal = panel.terminal.map { terminal in
            CommandPaletteItem(id: "panel-terminal", title: L10n.string(terminal.isShown ? "Hide terminal" : "Show terminal"),
                               subtitle: L10n.string(TerminalLocation.current() == .right
                                                     ? "A shell in the task's folder in the side panel."
                                                     : "A shell in the task's folder below the conversation."),
                               systemName: "terminal", keys: WindowsShortcut.toggleTerminal.keys, action: { terminal.toggle() })
        }
        let words = L10n.string("Review, browser, files and side chat beside the conversation.")
        let side = CommandPaletteItem(id: "toggle-side-panel",
                                      title: L10n.string(panel.state.mode == nil ? "Show side panel" : "Hide side panel"),
                                      subtitle: words, systemName: "sidebar.right", keys: WindowsShortcut.toggleSidePanel.keys,
                                      action: { panel.takesKeyboard(after: { panel.toggle() }) })
        let modes = panel.state.offered.filter { $0 != panel.state.mode }.map { mode in
            let (id, title, systemName, keys) = Self.panelCommand(mode)
            return CommandPaletteItem(id: id, title: L10n.string(title), subtitle: words, systemName: systemName, keys: keys,
                                      action: { panel.takesKeyboard(after: { panel.toggle(mode) }) })
        }
        return (terminal.map { [$0] } ?? []) + (panel.state.offered.isEmpty ? [] : [side]) + modes
    }

    private static func panelCommand(_ mode: TaskSidePanel.Mode) -> (id: String, title: String, systemName: String, keys: String?) {
        switch mode {
        case .review: ("toggle-review", "Review", "doc.text.magnifyingglass", WindowsShortcut.surfaceReview.keys)
        case .browser: ("toggle-browser", "Browser", "globe", WindowsShortcut.surfaceBrowser.keys)
        case .files, .file, .launcher, .terminal, .task, .detail: ("toggle-files", "Files", "folder", nil)
        case .sideChat: ("toggle-side-chat", "Side chat", "bubble.left.and.bubble.right", nil)
        }
    }

    private func taskItems(_ session: SessionRecord) -> [CommandPaletteItem] {
        let id = session.id
        func item(_ name: String, _ title: String, _ systemName: String, subtitle: String? = nil, keys: String? = nil,
                  action: @escaping @MainActor () -> Void) -> CommandPaletteItem {
            CommandPaletteItem(id: "\(name)-\(id)", title: title, subtitle: subtitle ?? session.title,
                               systemName: systemName, keys: keys, action: { action() })
        }
        var items: [CommandPaletteItem] = []
        if case .local = source {
            items.append(.harnessSettings(for: session) { actions.showHarnessSettings(id) })
        }
        if session.status == .running || session.status == .waitingForApproval {
            items.append(item("interrupt", L10n.string("Stop"), "stop.circle") { actions.stop(id) })
        } else if source.resumeTitle(of: session) != nil {
            items.append(item("resume", L10n.string("Resume task"), "play.circle") { actions.resume(id) })
        }
        items.append(item("mark-read", L10n.string("Mark task as read"), "checkmark.circle") { actions.markRead(id) })
        if source.managesTasks, !session.hasUnreadUpdate {
            items.append(item("mark-unread", L10n.string("Mark task as unread"), "circlebadge", keys: WindowsShortcut.markUnread.keys) {
                actions.markUnread(id)
            })
        }
        if source.canFork(session) {
            items.append(item("fork", L10n.string("Fork task"), "arrow.triangle.branch",
                              subtitle: L10n.string("Create a new task from this conversation.")) { actions.fork(id) })
        }
        if source.originalConversation(of: session).canOpen {
            items.append(item("original", L10n.string("Open original conversation"), "arrow.uturn.backward") {
                actions.openOriginal(id)
            })
        }
        if source.managesProjects {
            let folder = session.workspaceURL
            items.append(item("folder", L10n.string("Show in File Explorer"), "folder", subtitle: ProjectSidebarPresentation.displayPath(for: folder)) {
                WindowsFileExplorer.reveal(folder)
            })
        }
        if source.managesTasks {
            for command in TaskProjectMove.commands(source.projectMoves(of: session)) {
                let systemName = switch command.target {
                case .project: "folder"
                case .newProject: "folder.badge.plus"
                case .chats: "bubble.left"
                }
                items.append(item(command.id, command.title, systemName) {
                    if command.target == .newProject { actions.makeProject(from: id) } else { actions.move(id, to: command.destination) }
                })
            }
        }
        return items
    }
}
