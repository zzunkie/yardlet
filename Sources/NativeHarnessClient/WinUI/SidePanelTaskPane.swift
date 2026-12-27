import Foundation
import Observation
import UWP
import WinUI

@MainActor
struct SidePanelTasks {
    var record: @MainActor (UUID) -> SessionRecord?
    var choices: @MainActor () -> [SessionRecord]
    var projectName: @MainActor (SessionRecord) -> String
    var pane: @MainActor () -> SidePanelTaskPane?
    var isRestoring: @MainActor () -> Bool = { false }

    func goneTab(in panels: TaskSurfaceNavigationProjection.PanelState) -> String? {
        guard let shown = panels.trailingSurfaceID, let task = TaskSurfaceNavigationProjection.taskID(inTab: shown),
              record(task) == nil, !isRestoring() else { return nil }
        return shown
    }

    func tabs(besides owner: UUID, limit: Int? = nil) -> [WorkSurfaceTab] {
        let tasks = choices().filter { $0.id != owner }
        return (limit.map { Array(tasks.prefix($0)) } ?? tasks).map {
            TaskSidePanelTabs.taskTab($0, project: projectName($0))
        }
    }
}

extension SidePanelTasks {
    init(model: AppModel, pane: @escaping @MainActor () -> SidePanelTaskPane?) {
        self.init(record: { id in model.store.sessions.first { $0.id == id } },
                  choices: { model.sidebarSessions.sorted { $0.updatedAt > $1.updatedAt } },
                  projectName: { model.projects.displayName(for: $0) }, pane: pane,
                  isRestoring: { model.isRestoringIndex })
    }
}

@MainActor
final class SidePanelTaskPane {
    struct Reading: Equatable {
        struct Identity: Equatable {
            var harness: HarnessKind
            var projectName: String
        }

        var taskID: SessionRecord.ID
        var identity: Identity
        var isElsewhere = false
        var isUnread = false

        @MainActor
        init?(of id: SessionRecord.ID, in model: AppModel, splits: SplitStore) {
            guard let task = model.store.sessions.first(where: { $0.id == id }) else { return nil }
            taskID = id
            identity = Identity(harness: task.harness, projectName: model.projects.displayName(for: task))
            isElsewhere = splits.activeSplit?.pane(hosting: id) != nil
            isUnread = task.hasUnreadUpdate
        }
    }

    let view = Grid()
    private let model: AppModel
    private let splits: SplitStore
    private let conversation: TaskConversationPane
    private let screen: FrameworkElement
    private let openTask: @MainActor (SessionRecord.ID) -> Void
    private let identity = StackPanel()
    private let slot = Border()
    private let open = SidePanelParts.headerButton("\u{E8A7}", "Open task")
    private lazy var goToPane = ConversationStyle.grayButton(L10n.string("Go to Pane")) { [weak self] in self?.openShown() }
    private var taskID: SessionRecord.ID?
    private var shown: Reading?
    private var reads = 0
    private var wantsKeyboard = false

    var headerActions: [FrameworkElement] { [open] }

    init(model: AppModel, splits: SplitStore, conversation: TaskConversationPane, screen: FrameworkElement,
         openTask: @escaping @MainActor (SessionRecord.ID) -> Void) {
        self.model = model
        self.splits = splits
        self.conversation = conversation
        self.screen = screen
        self.openTask = openTask
        for height in [SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        identity.margin = Thickness(left: 20, top: 6, right: 20, bottom: 6)
        view.children.append(identity)
        try? Grid.setRow(slot, 1)
        view.children.append(slot)
        open.click.addHandler { [weak self] _, _ in self?.openShown() }
        goToPane.horizontalAlignment = .center
        view.loaded.addHandler { [weak self] _, _ in self?.giveKeyboard() }
        conversation.onResume = { [weak self] in self?.markRead() }
    }

    func show(_ id: SessionRecord.ID?) {
        guard id != taskID else { return }
        taskID = id
        wantsKeyboard = false
        read()
    }

    func takeKeyboard() {
        wantsKeyboard = true
        giveKeyboard()
    }

    private func openShown() {
        if let taskID { openTask(taskID) }
    }

    private func read() {
        reads += 1
        let read = reads
        guard let taskID else { return draw(nil) }
        let next = withObservationTracking {
            Reading(of: taskID, in: model, splits: splits)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.read()
            }
        }
        draw(next)
    }

    private func draw(_ next: Reading?) {
        guard next != shown else { return }
        let before = shown
        shown = next
        if next?.identity != before?.identity { drawIdentity(next?.identity) }
        let task = next.flatMap { $0.isElsewhere ? nil : $0.taskID }
        if task != conversation.sessionID { conversation.show(task) }
        if task != nil {
            slot.child = screen
            markRead()
        } else {
            slot.child = next == nil ? nil : elsewhere()
        }
        giveKeyboard()
    }

    private func markRead() {
        guard let shown, shown.isUnread, !shown.isElsewhere, !conversation.isPaused else { return }
        if let window = TaskKeys.window(of: view), !WindowsSight.isSeen(window) {
            return WindowsSight.shared.whenSeen(window, .panel, shown.taskID) { [weak self] in self?.markRead() }
        }
        Task { await model.store.markRead(id: shown.taskID) }
    }

    private func drawIdentity(_ next: Reading.Identity?) {
        identity.children.clear()
        guard let next else { return }
        let icon = HarnessIcon.element(for: next.harness, size: 14)
        icon?.verticalAlignment = .center
        let words = [(next.harness.displayName, WindowsTheme.secondaryText), ("·", WindowsTheme.tertiaryText),
                     (next.projectName, WindowsTheme.secondaryText)].map { words, color in
            ComposerParts.label(words, size: 12, color: color, weight: 400)
        }
        let parts: [FrameworkElement] = (icon.map { [$0] } ?? []) + words
        identity.children.append(ConversationStyle.row(parts, shortening: parts.count - 1))
    }

    private func elsewhere() -> UIElement {
        (goToPane.parent as? StackPanel)?.children.clear()
        let stack = SidePanelParts.emptyState(title: L10n.string("Showing in another pane"), detail: nil, glyph: nil)
        stack.children.append(goToPane)
        return stack
    }

    private func giveKeyboard() {
        guard wantsKeyboard, view.isLoaded, let shown else { return }
        wantsKeyboard = false
        guard !shown.isElsewhere else {
            _ = try? goToPane.focus(.programmatic)
            return
        }
        try? view.updateLayout()
        conversation.composer.focus()
    }
}
