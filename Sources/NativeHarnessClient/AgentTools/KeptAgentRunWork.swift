import Foundation
import Observation

struct KeptCodexTurn: Codable, Equatable, Sendable {
    struct Step: Codable, Equatable, Sendable {
        var id: String
        var text: String
        var status: String
    }

    var id: String
    var status: String
    var startedAt: Date?
    var completedAt: Date?
    var durationMilliseconds: Int64?
    var planExplanation: String?
    var planSteps: [Step]?
    var tokenUsage: CodexThreadTokenUsage?
    var error: JSONValue?
    var diff: String?
    var items: [CodexPersistedTimelineItem]

    init(_ turn: CodexTurnState) {
        id = turn.id
        status = switch turn.status {
        case .completed: "completed"
        case .failed: "failed"
        case .inProgress, .interrupted: "interrupted"
        case let .unknown(word): word
        }
        startedAt = turn.startedAt
        completedAt = turn.completedAt
        durationMilliseconds = turn.durationMilliseconds
        planExplanation = turn.plan?.explanation
        planSteps = turn.plan?.steps.map { step in
            let status = switch step.status {
            case .pending: "pending"
            case .inProgress: "inProgress"
            case .completed: "completed"
            case let .unknown(word): word
            }
            return Step(id: step.id, text: step.text, status: status)
        }
        tokenUsage = turn.tokenUsage
        error = turn.error
        diff = turn.diff
        items = turn.items.map { CodexPersistedTimelineItem(turnID: turn.id, item: $0) }
    }

    var state: CodexTurnState {
        let ended: CodexTurnStatus = switch status {
        case "completed": .completed
        case "failed": .failed
        case "interrupted": .interrupted
        default: .unknown(status)
        }
        let plan = planSteps.map { steps in
            CodexPlanState(explanation: planExplanation, steps: steps.map { step in
                let status: CodexPlanStepStatus = switch step.status {
                case "pending": .pending
                case "inProgress": .inProgress
                case "completed": .completed
                default: .unknown(step.status)
                }
                return CodexPlanStep(id: step.id, text: step.text, status: status)
            })
        }
        return CodexTurnState(id: id, status: ended, startedAt: startedAt, completedAt: completedAt,
                              durationMilliseconds: durationMilliseconds, itemsView: .full,
                              items: items.map(\.pageEntry.item), itemsNextCursor: nil, plan: plan,
                              tokenUsage: tokenUsage, error: error, raw: .null, diff: diff)
    }
}

extension KeptAgentRun {
    var codexState: CodexTaskState? {
        guard let codexTurns, !codexTurns.isEmpty,
              var thread = CodexTaskDecoder().thread(from: .object(["id": .string(id.uuidString)])) else { return nil }
        thread.turns = codexTurns.map(\.state)
        return CodexTaskState(thread: thread)
    }

    func presentation() -> ConversationPresentation? {
        if let codexState {
            return CodexConversationProjection.presentation(
                codexState, workspaceURL: URL(filePath: workspacePath, directoryHint: .isDirectory), historySelection: nil)
        }
        guard !entries.isEmpty else { return nil }
        return TranscriptConversationProjection.presentation(
            from: entries, harness: HarnessKind(rawValue: harness), status: .ready, latestTurnIsComplete: state == "completed")
    }
}

@MainActor
@Observable
final class AgentRunPage {
    private(set) var isMissing = false
    private var kept: ConversationPresentation?
    @ObservationIgnored private var last: (finishes: Int, shown: ConversationPresentation)?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private let id: UUID
    @ObservationIgnored private let hostTaskID: UUID
    @ObservationIgnored private let center: SessionToolCenter

    init(_ id: UUID, hostTaskID: UUID, center: SessionToolCenter) {
        self.id = id
        self.hostTaskID = hostTaskID
        self.center = center
    }

    func presentation() -> ConversationPresentation? {
        let run = center.run(id)
        if let run, !run.hasLetGoOfTranscript {
            let shown = run.presentation()
            last = run.state.isFinished ? (finishes: run.finishes, shown: shown) : nil
            return shown
        }
        if let last, run == nil || run?.finishes == last.finishes { return last.shown }
        if let kept { return kept }
        read()
        return last?.shown
    }

    private func read() {
        guard reading == nil, !isMissing else { return }
        reading = Task { [weak self, center, id, hostTaskID] in
            let run = await center.readKeptRun(id, hostTaskID: hostTaskID)
            let kept = await Task.detached(priority: .userInitiated) { run?.presentation() }.value
            guard let self else { return }
            self.reading = nil
            self.kept = kept
            self.isMissing = kept == nil
        }
    }
}
