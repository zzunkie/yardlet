import Foundation
import YardletRemote

enum ConversationTurnLayout {
    static func arrange(_ items: [ConversationItem]) -> (work: [ConversationItem], answers: [ConversationItem]) {
        let closing = closingAnswerIndex(in: items)
        var work: [ConversationItem] = []
        var answers: [ConversationItem] = []
        for (index, item) in items.enumerated() {
            if index == closing || isProposedPlan(item) { answers.append(item) } else { work.append(item) }
        }
        return (work, answers)
    }

    static func closingAnswerIndex(in items: [ConversationItem]) -> Int? {
        for index in items.indices.reversed() {
            let item = items[index]
            if leavesAnswerLast(item) { continue }
            guard case .answer = item.kind else { return nil }
            return item.isSentWhileWorking ? nil : index
        }
        return nil
    }

    static func leavesAnswerLast(_ item: ConversationItem) -> Bool {
        switch item.kind {
        case .reasoning where item.phase == .completed, .proposedPlan: true
        default: false
        }
    }

    static func answerText<Items: BidirectionalCollection<ConversationItem>>(
        _ items: Items, limit: Int = RemoteText.assistantLimit
    ) -> String? {
        var said: [String] = []
        var bytes = 0
        for item in items.reversed() {
            if item.isPersonMessage { break }
            guard case let .answer(text, _) = item.kind, !item.isSentWhileWorking else { continue }
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { continue }
            said.append(words)
            bytes += words.utf8.count + 2
            if bytes >= limit { break }
        }
        guard !said.isEmpty else { return nil }
        let text = said.reversed().joined(separator: "\n\n")
        guard text.utf8.count > limit else { return text }
        let mark = "…"
        guard limit > mark.utf8.count else { return limit == mark.utf8.count ? mark : "" }
        let utf8 = text.utf8
        var start = utf8.index(utf8.endIndex, offsetBy: -(limit - mark.utf8.count))
        while start < utf8.endIndex, start.samePosition(in: text) == nil { utf8.formIndex(after: &start) }
        return mark + String(text[start...])
    }

    static func isAnswer(_ item: ConversationItem) -> Bool {
        guard case let .answer(text, _) = item.kind, !item.isSentWhileWorking, !item.isUnmarkedAnswer
        else { return false }
        return item.phase == .completed || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isFinishedAnswer(_ item: ConversationItem) -> Bool {
        guard case let .answer(text, _) = item.kind, !item.isSentWhileWorking, !item.isUnmarkedAnswer
        else { return false }
        return item.phase == .completed && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isProposedPlan(_ item: ConversationItem) -> Bool {
        if case .proposedPlan = item.kind { return true }
        return false
    }
}

extension ConversationTurn {
    var foldsWork: Bool {
        guard !prompt.isEmpty, status != .interrupted else { return false }
        if work.contains(where: { item in
            guard item.phase == .running else { return false }
            if status.isTerminal { return true }
            if case .subagent = item.kind { return true }
            return false
        }) { return false }
        return answers.contains(where: ConversationTurnLayout.isAnswer) || work.contains(where: ConversationTurnLayout.isAnswer)
    }

    var showsWorkTime: Bool {
        status != .running && (!timing.isApproximate || timing.durationMilliseconds != nil)
    }

    func drawsHeader(foldsWork: Bool) -> Bool {
        showsHeader && (showsWorkTime || (foldsWork && opensFoldedWork))
    }

    var opensFoldedWork: Bool {
        guard hasWorkDetails else { return false }
        if (plan != nil && status != .running) || hasMoreItems { return true }
        let answered = finishedAnswerIndex
        return work.indices.contains { !keepsInViewWhenFolded(work[$0], at: $0, answered: answered) }
    }

    var workTimeTitle: String {
        CodexTurnProgressProjection.finishedTitle(
            status: CodexTurnStatus(status),
            duration: CodexTurnProgressProjection.completedDuration(
                durationMilliseconds: timing.durationMilliseconds, startedAt: timing.startedAt,
                completedAt: timing.completedAt
            )
        )
    }

    var workKeptWhenFolded: [ConversationItem] {
        let answered = finishedAnswerIndex
        return work.enumerated().compactMap { index, item in
            keepsInViewWhenFolded(item, at: index, answered: answered) ? item : nil
        }
    }

    var workStretches: [ConversationWorkStretch] { workStretches(in: ConversationFoldedPart(whole: self)) }

    func workStretches(in part: ConversationFoldedPart) -> [ConversationWorkStretch] {
        var stretches: [ConversationWorkStretch] = []
        var message: ConversationItem?, start = 0, kept: [ConversationItem] = []
        for (index, item) in work.enumerated()
        where keepsInViewWhenFolded(item, at: index, answered: part.answered, isAnswered: part.isAnswered) {
            if item.isSentIntoTurn || ConversationTurnLayout.isAnswer(item) {
                stretches.append(ConversationWorkStretch(message: message, work: work[start..<index], kept: kept))
                message = item
                start = index + 1
                kept = []
            } else {
                kept.append(item)
            }
        }
        stretches.append(ConversationWorkStretch(message: message, work: work[start...], kept: kept))
        return stretches
    }

    var fullResponseAnswerID: String? {
        guard status.isTerminal else { return nil }
        var last: String?
        for item in [answers.reversed(), work.reversed()].joined() {
            if item.isPersonMessage { return nil }
            guard case let .answer(text, _) = item.kind, !item.isSentWhileWorking,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if last != nil { return last }
            last = item.id
        }
        return nil
    }

    struct MessagePlace: Equatable {
        let isRequest: Bool
        let endsTurn: Bool
        let copiesFullResponse: Bool
    }

    func place(of item: ConversationItem) -> MessagePlace {
        let answer = answers.last?.id, isRequest = item.id == prompt.first(where: \.isPersonMessage)?.id
        let isAnswer = if case .answer = item.kind { true } else { false }
        return MessagePlace(isRequest: isRequest, endsTurn: answer.map { $0 == item.id } ?? isRequest,
                            copiesFullResponse: isAnswer && item.id == fullResponseAnswerID)
    }

    var fullResponseText: String? {
        ConversationTurnLayout.answerText(work + answers, limit: .max)
    }

    var finishedAnswerIndex: Int {
        answers.contains(where: ConversationTurnLayout.isFinishedAnswer)
            ? work.count : work.lastIndex(where: ConversationTurnLayout.isFinishedAnswer) ?? -1
    }

    private func keepsInViewWhenFolded(_ item: ConversationItem, at index: Int, answered: Int,
                                       isAnswered: Bool? = nil) -> Bool {
        if status == .running, isAnswered ?? (answered >= 0), index > answered { return true }
        if status == .running, item.phase == .running, ConversationWorkSummary.category(of: item) != nil { return true }
        if item.wasRefusedForApproval { return true }
        if item.isReadByQuestionCard { return false }
        switch item.kind {
        case .answer:
            return ConversationTurnLayout.isAnswer(item)
        case .userMessage where item.isPersonMessage || item.taskMessage != nil:
            return true
        case .scheduledTaskMessage where NewDesign.isOn:
            return true
        case .userMessage, .scheduledTaskMessage:
            return index >= answered
        case .taskSuggestion, .scheduleCreated, .settingChanged, .outcome:
            return true
        case let .tool(tool) where tool.drawsView:
            return true
        case let .request(request):
            return request.isQuestion
        default:
            return false
        }
    }
}

struct ConversationWorkStretch: Identifiable {
    var message: ConversationItem?
    var work: ArraySlice<ConversationItem>
    var kept: [ConversationItem]

    var id: String { message.map { "stretch-" + $0.id } ?? "stretch" }

    var hidesWork: Bool { kept.count < work.count }

    var hidden: [ConversationItem] {
        let keptIDs = Set(kept.map(\.id))
        return work.filter { !keptIDs.contains($0.id) }
    }

    func foldTitle(harness: HarnessKind) -> String? {
        Self.foldTitle(hiding: hidden, harness: harness)
    }

    static func foldTitle(hiding hidden: [ConversationItem], harness: HarnessKind) -> String? {
        let calls = hidden.filter { ConversationWorkSummary.category(of: $0) != nil }
        return calls.isEmpty ? nil : ConversationWorkSummary.title(for: calls, harness: harness)
    }

    var opensWithAnswer: Bool {
        if case .answer = message?.kind { return true }
        return false
    }
}

private extension ConversationItem {
    var isSentIntoTurn: Bool {
        switch kind {
        case .userMessage, .scheduledTaskMessage: true
        default: false
        }
    }
}
