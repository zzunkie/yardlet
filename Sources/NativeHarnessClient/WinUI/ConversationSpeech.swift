import Foundation

struct ConversationSpeech {
    struct Part: Equatable {
        let id: String
        let words: String
    }

    struct Moment: Equatable {
        var isRunning = false
        var isCompleted = false
        var harness = ""
        var failure: Part?
        var notice: Part?
        var request: Part?
    }

    private var last: Moment?
    private var hasRun = false
    private var told: String?

    mutating func words(for now: Moment) -> [String] {
        let before = last
        last = now
        if now.isRunning {
            if before?.isRunning != true { told = nil }
            hasRun = true
        } else if now.failure == nil, now.notice == nil {
            told = nil
        }
        var words: [String] = []
        if let before {
            let failure = hasRun && now.failure?.id != before.failure?.id ? now.failure : nil
            let notice = now.notice?.id != before.notice?.id ? now.notice : nil
            if let problem = failure ?? notice {
                if problem.id != told { words.append(problem.words) }
                told = problem.id
            } else if before.isRunning, now.isCompleted, now.failure == nil {
                words.append(L10n.format("%@ finished.", now.harness))
            }
        }
        if let request = now.request, request.id != before?.request?.id { words.append(request.words) }
        return words
    }
}

@MainActor
extension ConversationSpeech.Moment {
    init(_ presentation: ConversationPresentation, request: ConversationRequest?, notice: String?) {
        let harness = presentation.harness, turn = presentation.turns.last
        isRunning = turn?.status == .running
        isCompleted = turn?.status == .completed
        self.harness = harness.displayName
        switch turn?.outcome {
        case let .error(error)?: failure = Self.problem(error.title, error.message, harness)
        case let .usageLimit(limit, entryID)?:
            failure = .init(id: entryID.uuidString, words: ProviderNoticeText.limitHeadline(limit))
        case nil: break
        }
        if let notice, !notice.isEmpty { self.notice = Self.problem(nil, notice, harness) }
        if let request, request.state == .pending {
            self.request = .init(id: request.id, words: "\(request.stateTitle), \(request.title)")
        } else if let turn, case let waiting = CodexQuestionSkips.shared.unskipped(turn.actions.questionsToAnswer),
                  let first = waiting.first {
            self.request = .init(id: first.itemID, words: "\(L10n.string("Answer required")), \(L10n.string("Questions"))")
        }
    }

    private static func problem(_ title: String?, _ message: String, _ harness: HarnessKind) -> ConversationSpeech.Part {
        let summary = TranscriptRecoveryProjection.errorCardSummary(message, harness: harness)
        let title = TranscriptRecoveryProjection.errorCardTitle(title, message: message, harness: harness)
        return .init(id: summary, words: "\(title), \(summary)")
    }
}
