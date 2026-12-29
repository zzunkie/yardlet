import Foundation
import Observation
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
@Observable
final class TaskAgentControls {
    private var states: [String: HarnessActivityControlState] = [:]
    private let patience: Duration

    init(patience: Duration = .seconds(10)) {
        self.patience = patience
    }

    func state(in task: String) -> HarnessActivityControlState {
        states[task] ?? HarnessActivityControlState()
    }

    func stop(_ key: String, in task: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard begin(key, in: task, \.stopping) else { return }
        Task {
            do {
                try await work()
                try? await Task.sleep(for: patience)
                end(key, in: task, \.stopping, error: nil)
            } catch {
                end(key, in: task, \.stopping, error: error)
            }
        }
    }

    func moveToBackground(_ key: String, in task: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard begin(key, in: task, \.movingToBackground) else { return }
        Task {
            do {
                try await work()
                end(key, in: task, \.movingToBackground, error: nil)
            } catch {
                end(key, in: task, \.movingToBackground, error: error)
            }
        }
    }

    private typealias Mark = WritableKeyPath<HarnessActivityControlState, Set<String>>

    private func begin(_ key: String, in task: String, _ mark: Mark) -> Bool {
        var state = state(in: task)
        guard !state.stopping.contains(key), !state.movingToBackground.contains(key) else { return false }
        state[keyPath: mark].insert(key)
        state.errors[key] = nil
        states[task] = state
        return true
    }

    private func end(_ key: String, in task: String, _ mark: Mark, error: (any Swift.Error)?) {
        var state = state(in: task)
        state[keyPath: mark].remove(key)
        state.errors[key] = error?.localizedDescription
        states[task] = state
    }
}

@MainActor
struct TaskAgentDoors {
    let model: AppModel
    let conversations: TaskConversations
    let controls: TaskAgentControls
    let root: @MainActor () -> FrameworkElement?

    var details: TaskDetailPanes {
        TaskDetailPanes(model: model, controls: controls) { [conversations] request, response, session in
            conversations.answer(request, response, in: session)
        }
    }

    func actions(for session: SessionRecord, in window: UUID,
                 open: @escaping @MainActor (TaskSideDetail) -> Void) -> ConversationAgentActions {
        let id = session.id, model = model, controls = controls
        let current: @MainActor () -> SessionRecord? = { model.store.sessions.first { $0.id == id } }
        var actions = ConversationAgentActions()
        actions.openThread = { threadID in
            guard let session = current() else { return }
            Task { await model.openCodexSubagent(threadID: threadID, from: session, askedIn: window) }
        }
        actions.openSubtask = { open(.subtask(activityID: $0.id, title: $0.title)) }
        actions.stopSubtask = { stopSubtask($0, in: id) }
        actions.runInBackground = { activity in
            controls.moveToBackground(activity.id, in: id.uuidString) {
                guard let session = current() else { return }
                try await model.backgroundClaudeSubtask(activityID: activity.id, from: session)
            }
        }
        actions.controlsSubtasks = { model.isAttached(id) }
        actions.state = { controls.state(in: id.uuidString) }
        actions.run = { model.sessionTools.run(agentID: $0, prompt: $1, hostTaskID: id) }
        actions.openRun = { open(.panel(.agentRun($0, title: $1))) }
        actions.stopRun = { run in Task { await model.stopAgentRun(run) } }
        actions.modelNames = {
            let connection = (current() ?? session).connection
            return HarnessModelNames(harness: session.harness,
                                     claude: model.modelCatalogs.claudeModels(for: connection),
                                     codex: model.modelCatalogs.codexModels(for: connection),
                                     threadModel: model.modelCatalogs.codexThreads[id]?.model)
        }
        return actions
    }

    func connect(_ conversation: TaskConversationPane, open: @escaping @MainActor (TaskSideDetail) -> Void) {
        let tray = conversation.backgroundTasks
        tray.controls = { [weak conversation] in
            conversation?.sessionID.map { controls.state(in: $0.uuidString) } ?? HarnessActivityControlState()
        }
        tray.open = open
        tray.stop = { [weak conversation] activity in
            if let id = conversation?.sessionID { stopSubtask(activity, in: id) }
        }
        tray.stopAll = { confirmStopAll($0) }
    }

    func stopSubtask(_ activity: HarnessActivity, in id: SessionRecord.ID) {
        controls.stop(activity.id, in: id.uuidString) { [model] in
            guard let session = model.store.sessions.first(where: { $0.id == id }) else { return }
            try await model.stopClaudeSubtask(activityID: activity.id, from: session)
        }
    }

    func confirmStopAll(_ stop: @escaping @MainActor () -> Void) {
        guard let root = root() else { return }
        let dialog = ContentDialog()
        dialog.title = L10n.string("Stop all running tasks?")
        dialog.primaryButtonText = L10n.string("Stop all")
        dialog.closeButtonText = L10n.string("Keep running")
        dialog.defaultButton = .close
        dialog.place(over: root.xamlRoot)
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            stop()
        }
    }
}

extension SessionRailAgents.Agent {
    var controlKey: String {
        if case let .harnessSubtask(activity) = kind { activity.id } else { id }
    }
}
