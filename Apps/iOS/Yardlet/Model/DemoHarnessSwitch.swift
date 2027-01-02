import Foundation
import YardletRemote
import YardletRemoteFixtureSupport

actor DemoHarnessSwitch {
    private struct Pending {
        var id: String
        var origin: String
        var target: String
        var stage: String
        var mode: RemoteHarnessSwitchMode
    }

    private static let names = ["claude-code": "Claude Code", "codex": "Codex", "opencode": "OpenCode"]
    static let markID = "demo-switch-mark"

    private var pending: [String: Pending] = [:]
    private var moved: [String: String] = [:]
    private var marks: [String: Int] = [RemoteFixtureBridge.ID.history: 24]
    private var overriddenSettings: [String: [String: [RemoteSetting]]] = [:]
    private var counter = 0
    private var seed: (taskID: String, stage: String)?

    init() {
        #if DEBUG
        if let stage = UserDefaults.standard.string(forKey: "demoSwitch"),
           let taskID = UserDefaults.standard.string(forKey: "openTask") {
            seed = (taskID, stage)
        }
        #endif
    }

    func seeded(_ tasks: [RemoteTask]) {
        guard let seed, let task = tasks.first(where: { $0.id == seed.taskID }) else { return }
        self.seed = nil
        pending[task.id] = Pending(id: "demo-seed", origin: task.harness, target: task.harness == "codex" ? "claude-code" : "codex",
                                   stage: seed.stage, mode: .full)
    }

    func tasks(_ tasks: [RemoteTask]) -> [RemoteTask] {
        seeded(tasks)
        return tasks.map { task in
            guard let harness = harness(of: task) else { return task }
            var task = task
            task.harness = harness
            task.harnessName = Self.names[harness] ?? harness
            return task
        }
    }

    private func harness(of task: RemoteTask) -> String? {
        if let switching = pending[task.id], switching.stage != RemoteHarnessSwitchStage.planned { return switching.target }
        return moved[task.id]
    }

    func state(of task: RemoteTask) -> RemoteHarnessSwitchState {
        seeded([task])
        let current = harness(of: task) ?? task.harness
        let choices = Self.names.keys.sorted().map { harness in
            RemoteHarnessSwitchChoice(
                harness: harness, harnessName: Self.names[harness] ?? harness, current: harness == current ? true : nil,
                working: task.running && harness == current ? true : nil,
                limits: harness == "codex" ? [.init(name: "Weekly limit", remainingPercent: 71.5)]
                    : harness == "claude-code" ? [.init(name: "5-hour limit", remainingPercent: task.id == RemoteFixtureBridge.ID.limit ? 0 : 42)] : nil,
                blocker: harness == "opencode" ? RemoteHarnessSwitchBlocker.signIn : nil)
        }
        guard let switching = pending[task.id] else {
            return RemoteHarnessSwitchState(stage: RemoteHarnessSwitchStage.none, originHarness: current,
                                            originName: Self.names[current] ?? task.harnessName, targetHarness: current,
                                            targetName: Self.names[current] ?? task.harnessName, choices: choices)
        }
        let carry = switching.stage == RemoteHarnessSwitchStage.planned ? nil : RemoteHarnessSwitchCarry(
            mode: switching.mode.rawValue, userMessages: switching.mode == .short ? 3 : 6,
            agentReplies: switching.mode == .short ? 2 : 5, changedFiles: 2)
        return RemoteHarnessSwitchState(stage: switching.stage, id: switching.id, originHarness: switching.origin,
                                        originName: Self.names[switching.origin] ?? switching.origin,
                                        targetHarness: switching.target, targetName: Self.names[switching.target] ?? switching.target,
                                        carry: carry, choices: choices)
    }

    func act(_ action: RemoteHarnessSwitchAction, on task: RemoteTask) -> Result<RemoteHarnessSwitchAnswer, RemoteError> {
        switch action {
        case let .choose(chosen):
            let current = harness(of: task) ?? task.harness
            if let switching = pending[task.id], switching.origin == chosen {
                pending[task.id] = nil
                return .success(RemoteHarnessSwitchAnswer())
            }
            guard Self.names[chosen] != nil, chosen != "opencode", chosen != current else {
                return .failure(RemoteError(.notAllowed, "The harness can't be chosen", reason: .harness))
            }
            counter += 1
            pending[task.id] = Pending(id: "demo-\(counter)", origin: pending[task.id]?.origin ?? current, target: chosen,
                                       stage: task.running ? RemoteHarnessSwitchStage.planned : RemoteHarnessSwitchStage.prepared,
                                       mode: .full)
        case let .cancel(switchID):
            guard pending[task.id]?.id == switchID else { return .failure(RemoteError(.requestNotFound)) }
            pending[task.id] = nil
        case let .setMode(mode, switchID):
            guard pending[task.id]?.id == switchID else { return .failure(RemoteError(.requestNotFound)) }
            pending[task.id]?.mode = mode
        case let .resolve(decision, switchID):
            guard let switching = pending[task.id], switching.id == switchID else { return .failure(RemoteError(.requestNotFound)) }
            pending[task.id] = nil
            if decision == .keep { moved[task.id] = switching.target }
            return .success(RemoteHarnessSwitchAnswer(returnedMessage: decision == .undo ? "Use plan A" : nil))
        case let .readPreview(switchID):
            guard let switching = pending[task.id], switching.id == switchID else { return .failure(RemoteError(.requestNotFound)) }
            let text = switching.mode == .none ? "" : Self.record(short: switching.mode == .short)
            return .success(RemoteHarnessSwitchAnswer(preview: RemoteHarnessSwitchPreview(id: switchID, mode: switching.mode.rawValue,
                                                                                          text: text)))
        case let .readMark(markID):
            guard markID == Self.markID else { return .failure(RemoteError(.requestNotFound)) }
            return .success(RemoteHarnessSwitchAnswer(preview: RemoteHarnessSwitchPreview(id: markID, text: Self.record(short: false))))
        }
        return .success(RemoteHarnessSwitchAnswer())
    }

    func settings(for task: RemoteTask) -> [RemoteSetting]? {
        seeded([task])
        guard let active = harness(of: task), active != task.harness else { return nil }
        return overriddenSettings[task.id]?[active] ?? RemoteFixtureBridge.taskSettings(forHarness: active)
    }

    func setSetting(_ id: String, value: String, confirmed: Bool,
                    on task: RemoteTask) -> Result<[RemoteSetting], RemoteError>? {
        seeded([task])
        guard let active = harness(of: task), active != task.harness else { return nil }
        var settings = overriddenSettings[task.id]?[active] ?? RemoteFixtureBridge.taskSettings(forHarness: active)
        guard let index = settings.firstIndex(where: { $0.id == id }), settings[index].role != "plan" else {
            return .failure(RemoteError(.notAllowed, "The task's composer has no such setting"))
        }
        guard let choice = settings[index].choices.first(where: { $0.value == value }) else {
            return .failure(RemoteError(.notAllowed, "The menu does not offer that choice now"))
        }
        guard choice.confirm == nil || confirmed else {
            return .failure(RemoteError(.notAllowed, "This choice is confirmed first", reason: .confirmation, setting: id))
        }
        settings[index].value = value
        settings[index].elevated = choice.confirm != nil ? true : nil
        overriddenSettings[task.id, default: [:]][active] = settings
        return .success(settings)
    }

    func sent(to taskID: String, turns: Int) {
        guard let switching = pending[taskID], switching.stage == RemoteHarnessSwitchStage.prepared else { return }
        pending[taskID] = nil
        moved[taskID] = switching.target
        marks[taskID] = turns
    }

    func marked(_ conversation: RemoteConversation, of taskID: String) -> RemoteConversation {
        guard let index = marks[taskID], conversation.turns.indices.contains(index),
              let header = conversation.turns[index].items.firstIndex(where: { $0.kind == .turn }) else { return conversation }
        var conversation = conversation
        let harness = moved[taskID] ?? "codex"
        conversation.turns[index].items[header].switchMark = RemoteHarnessSwitchMark(
            id: Self.markID, harness: harness, harnessName: Self.names[harness] ?? harness, hasHandoff: true)
        return conversation
    }

    private static func record(short: Bool) -> String {
        var lines = ["## Initial Request", "Summarize the crash reports from last week.", "",
                     "## Person's Instructions and Decisions", "[User #1]", "Group them by screen.", "",
                     "[User #2]", "> Preceding agent reply:", "> Should I include the beta builds?", "Only the release builds.", ""]
        if !short {
            lines += ["## Recent Conversation", "**User:**", "Only the release builds.", "",
                      "**Assistant:**", "Done. Most crashes come from **Settings** when the account list is empty.", ""]
        }
        lines += ["## Changed Files", "- Reports/crashes.md", "- Reports/screens.csv"]
        let body = lines.joined(separator: "\n")
        return "<yardlet-context source=\"handoff\" sections=\"handoff\">\n\n"
            + "Yardlet attached this context. It is not a message from the person.\n\n"
            + "## [handoff] So far\n\(body)\n\n</yardlet-context>"
    }
}
