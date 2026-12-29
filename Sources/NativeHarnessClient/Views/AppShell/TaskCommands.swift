import AppKit
import SwiftUI

struct YardletTaskCommandSet: Equatable {
    var owner: AnyHashable? = nil
    var targets = TaskCommandTargets()
    var isSidebarVisible = true
    @CommandAction var activate: (WindowItem) -> Void = { _ in }
    @CommandAction var toggleSidebar: () -> Void = {}
    var isActivityShown = false
    @CommandAction var toggleActivity: () -> Void = {}
    @OfferedCommandAction var stop: (() -> Void)? = nil
    @CommandAction var togglePinned: (TaskCommandTargets.PinTarget) -> Void = { _ in }
    @CommandAction var markUnread: (UUID) -> Void = { _ in }
    @CommandAction var archive: (UUID) -> Void = { _ in }
    @OfferedCommandAction var showArchivedTasks: (() -> Void)? = {}
    @OfferedCommandAction var newTask: (() -> Void)? = nil
    @OfferedCommandAction var newNote: (() -> Void)? = nil
    var sessionRail: SessionRailWindowState? = nil
    var shownTaskID: UUID? = nil
    var sessionRailTitle: String? = nil
    @CommandAction var toggleSessionRail: () -> Void = {}
    var panels: TaskSurfaceNavigationProjection.PanelState? = nil
    @CommandAction var toggleSidePanel: () -> Void = {}
    @OfferedCommandAction var toggleTerminal: (() -> Void)? = nil
    @OfferedCommandAction var openModelMenu: (() -> Void)? = nil
    @OfferedCommandAction var goBack: (() -> Void)? = nil
    @OfferedCommandAction var goForward: (() -> Void)? = nil
    @OfferedCommandAction var renameTask: (() -> Void)? = nil
}

private struct YardletTaskCommandsKey: FocusedValueKey {
    typealias Value = YardletTaskCommandSet
}

extension FocusedValues {
    var yardletTaskCommands: YardletTaskCommandSet? {
        get { self[YardletTaskCommandsKey.self] }
        set { self[YardletTaskCommandsKey.self] = newValue }
    }
}

enum TaskCommandTitle {
    static func pin(_ target: TaskCommandTargets.PinTarget?) -> String {
        switch target {
        case let .split(_, isPinned):
            L10n.string(isPinned ? "Unpin split view" : "Pin split view")
        case let .session(_, isPinned):
            L10n.string(isPinned ? "Unpin task" : "Pin task")
        case nil:
            L10n.string("Pin task")
        }
    }

    static func sidebar(isVisible: Bool) -> String {
        L10n.string(isVisible ? "Hide sidebar" : "Show sidebar")
    }

    static func activity(isShown: Bool) -> String {
        ActivityViewToggle.title(isShown: isShown)
    }

    static func sidePanel(isShown: Bool) -> String {
        L10n.string(isShown ? "Hide side panel" : "Show side panel")
    }

    static func terminal(isShown: Bool) -> String {
        L10n.string(isShown ? "Hide terminal" : "Show terminal")
    }
}

struct TerminalToggleKey: NSViewRepresentable {
    let isEnabled: Bool
    let toggle: () -> Void

    static func matches(_ event: NSEvent) -> Bool {
        MacShortcut.terminalAlternate.matches(MacShortcutEvent(event))
    }

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.toggle = isEnabled ? toggle : nil
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        view.stopWatching()
    }

    final class KeyView: NSView {
        var toggle: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopWatching()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, !event.isARepeat,
                      let toggle = self.toggle, TerminalToggleKey.matches(event) else { return event }
                toggle()
                return nil
            }
        }

        func stopWatching() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct YardletTaskCommands: Commands {
    @FocusedValue(\.yardletTaskCommands) private var task
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L10n.string("New task")) { task?.newTask?() }
                .keyboardShortcut(MacShortcut.newTask.menuBinding)
                .disabled(task?.newTask == nil)
            if NewDesign.isOn {
                Button(L10n.string("New note")) { task?.newNote?() }
                    .keyboardShortcut(NoteShortcut.newNote)
                    .disabled(task?.newNote == nil)
            }
            Button(L10n.string("New Window")) { openWindow(id: "main") }
        }
        CommandGroup(replacing: .sidebar) {
            Button(TaskCommandTitle.sidebar(isVisible: task?.isSidebarVisible ?? true)) {
                task?.toggleSidebar()
            }
            .keyboardShortcut(MacShortcut.toggleSidebar.menuBinding)
            .disabled(task == nil)
            Button(task?.sessionRail?.toggleTitle(for: task?.shownTaskID) ?? task?.sessionRailTitle
                   ?? L10n.string("Show session rail")) {
                task?.toggleSessionRail()
            }
            .keyboardShortcut(MacShortcut.toggleSessionRail.menuBinding)
            .disabled(task?.shownTaskID == nil)
            Button(TaskCommandTitle.sidePanel(isShown: task?.panels?.trailingSurfaceID != nil)) {
                task?.toggleSidePanel()
            }
            .keyboardShortcut(MacShortcut.toggleSidePanel.menuBinding)
            .disabled(task?.panels == nil)
            Button(TaskCommandTitle.terminal(isShown: task?.panels?.showsTerminal == true)) {
                task?.toggleTerminal?()
            }
            .keyboardShortcut(MacShortcut.toggleTerminal.menuBinding)
            .disabled(task?.panels == nil || task?.toggleTerminal == nil)

            if NewDesign.isOn {
                Divider()
                SidebarTabMenuItems()
            }

            Divider()

            Button(L10n.string("Back")) { task?.goBack?() }
                .keyboardShortcut(MacShortcut.back.menuBinding)
                .disabled(task?.goBack == nil)
            Button(L10n.string("Forward")) { task?.goForward?() }
                .keyboardShortcut(MacShortcut.forward.menuBinding)
                .disabled(task?.goForward == nil)
        }
        CommandMenu(Text(L10n.string("Task"))) {
            Button(L10n.string("Previous task")) {
                if let row = task?.targets.previousRow { task?.activate(row) }
            }
            .keyboardShortcut(MacShortcut.previousTask.menuBinding)
            .disabled(task?.targets.previousRow == nil)
            Button(L10n.string("Next task")) {
                if let row = task?.targets.nextRow { task?.activate(row) }
            }
            .keyboardShortcut(MacShortcut.nextTask.menuBinding)
            .disabled(task?.targets.nextRow == nil)
            Button(L10n.string("Next task needing attention")) {
                if let id = task?.targets.sessionNeedingAttention { task?.activate(.session(id)) }
            }
            .keyboardShortcut(MacShortcut.nextTaskNeedingAttention.menuBinding)
            .disabled(task?.targets.sessionNeedingAttention == nil)
            Button(TaskCommandTitle.activity(isShown: task?.isActivityShown ?? false)) { task?.toggleActivity() }
                .keyboardShortcut(MacShortcut.toggleActivityView.menuBinding)
                .disabled(task == nil)
            Button(L10n.string("Select model")) { task?.openModelMenu?() }
                .keyboardShortcut(MacShortcut.openModelMenu.menuBinding)
                .disabled(task?.openModelMenu == nil)
            Button(L10n.string("Stop")) { task?.stop?() }
                .disabled(task?.stop == nil)

            Divider()

            Button(L10n.string("Rename task")) { task?.renameTask?() }
                .disabled(task?.renameTask == nil)
            Button(TaskCommandTitle.pin(task?.targets.pin)) {
                if let target = task?.targets.pin { task?.togglePinned(target) }
            }
            .keyboardShortcut(MacShortcut.togglePinned.menuBinding)
            .disabled(task?.targets.pin == nil)
            Button(L10n.string("Mark task as unread")) {
                if let id = task?.targets.markUnread { task?.markUnread(id) }
            }
            .keyboardShortcut(MacShortcut.markUnread.menuBinding)
            .disabled(task?.targets.markUnread == nil)
            Button(L10n.string("Archive task")) {
                if let id = task?.targets.archive { task?.archive(id) }
            }
            .keyboardShortcut(MacShortcut.archive.menuBinding)
            .disabled(task?.targets.archive == nil)

            Divider()

            Button(L10n.string("Archived tasks")) { task?.showArchivedTasks?() }
                .disabled(task?.showArchivedTasks == nil)
        }
    }
}
