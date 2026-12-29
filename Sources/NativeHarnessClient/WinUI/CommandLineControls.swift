import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class CommandLineControls {
    let buttons: [UIElement]

    private struct State: Equatable {
        var isOffered = false
        var isMoving = false
        var isStopping = false
        var error: String?
    }

    private static let pause = Duration.milliseconds(300)
    private let activityID: String
    private let agents: ConversationAgentActions
    private let background: Button?
    private let stop: Button?
    private let error = ConversationWorkLines.errorText("")
    private var shown: State?
    private var generation = 0

    static func make(_ item: ConversationItem, _ command: ConversationCommand,
                     context: ConversationLineContext) -> CommandLineControls? {
        guard item.phase == .running, let task = command.task, task.reference.taskID != nil, let agents = context.agents,
              agents.stopSubtask != nil || agents.runInBackground != nil else { return nil }
        let activity = HarnessActivity(id: task.activityID, kind: "Bash", title: command.description ?? command.command,
                                       subtask: task.reference)
        return CommandLineControls(activity, agents: agents,
                                   canMove: !command.isBackground && task.reference.toolUseID?.isEmpty == false)
    }

    private init(_ activity: HarnessActivity, agents: ConversationAgentActions, canMove: Bool) {
        activityID = activity.id
        self.agents = agents
        background = !canMove ? nil : agents.runInBackground.map { run in
            ConversationWorkLines.markButton(ConversationWorkLines.mark(ConversationStyle.Glyph.compact),
                                             title: L10n.string("Run in background")) {
                if !Self.isBusy(activity.id, agents) { run(activity) }
            }
        }
        stop = agents.stopSubtask.map { stop in
            ConversationWorkLines.markButton(ConversationWorkLines.mark(ComposerParts.Glyph.stop),
                                             title: L10n.string("Stop task")) {
                if !Self.isBusy(activity.id, agents) { stop(activity) }
            }
        }
        buttons = [background, stop].compactMap { $0 }
        show(read())
    }

    func under(_ line: UIElement) -> UIElement {
        let stack = StackPanel()
        stack.spacing = 2
        stack.children.append(line)
        stack.children.append(error)
        stack.loaded.addHandler { _, _ in self.follow() }
        stack.onLeavingPage { self.generation += 1 }
        return stack
    }

    private static func isBusy(_ id: String, _ agents: ConversationAgentActions) -> Bool {
        let state = agents.state()
        return state.movingToBackground.contains(id) || state.stopping.contains(id)
    }

    private func read() -> State {
        guard agents.controlsSubtasks() else { return State() }
        let state = agents.state()
        return State(isOffered: true, isMoving: state.movingToBackground.contains(activityID),
                     isStopping: state.stopping.contains(activityID), error: state.errors[activityID])
    }

    private func follow() {
        generation += 1
        let current = generation
        show(withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: Self.pause)
                guard let self, self.generation == current else { return }
                self.follow()
            }
        })
    }

    private func show(_ state: State) {
        guard state != shown else { return }
        shown = state
        let isBusy = state.isMoving || state.isStopping
        if let background {
            update(background, title: state.isMoving ? "Moving to background" : "Run in background", state, isBusy: isBusy)
        }
        if let stop { update(stop, title: state.isStopping ? "Stop requested" : "Stop task", state, isBusy: isBusy) }
        WholeWords.show(state.error ?? "", in: error)
        error.visibility = state.error == nil ? .collapsed : .visible
    }

    private func update(_ button: Button, title: String, _ state: State, isBusy: Bool) {
        let title = L10n.string(title)
        PressUnderWay.show(isBusy, on: button)
        button.visibility = state.isOffered ? .visible : .collapsed
        try? AutomationProperties.setName(button, title)
        try? ToolTipService.setToolTip(button, title)
    }
}
