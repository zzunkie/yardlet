import Foundation
import YardletAgentTools

enum CodexConversationProjection {
    struct TurnInput: Equatable, Sendable {
        let turn: CodexTurnState
        let workspaceURL: URL
        let showsTurnLabel: Bool
        let isLatest: Bool
        let isEditable: Bool
        let canRetry: Bool
        let approvals: [CodexApprovalState]
        let serverRequests: [CodexServerRequestState]
        let history: HistoryMatch
        var asksQuestions = false
        var nextMessage: String? = nil
        var startsWithQuestionReply = false
        var repliesToQuestionsAbove = false
    }

    enum HistoryMatch: Equatable, Sendable {
        case none
        case item(turnID: String, itemID: String)
        case query(String)
    }

    struct TurnInputs: ConversationTurnInputs {
        struct Shared: Equatable {
            let workspaceURL: URL
            let showsTurnLabel: Bool
            let history: HistoryMatch
            var connectorLabels = ConnectorToolLabels.shared.generation
        }

        let turns: [CodexTurnState]
        let shared: Shared
        let latestTurnID: String?
        let editableTurnID: String?
        let retryableTurnID: String?
        let approvals: [String: [CodexApprovalState]]
        let serverRequests: [String: [CodexServerRequestState]]

        var count: Int { turns.count }

        func id(at index: Int) -> String { turns[index].id }

        func input(at index: Int) -> TurnInput {
            let turn = turns[index]
            let asksQuestions = !askedQuestions(in: turn).questions.isEmpty
            let startsWithQuestionReply = firstUserItem(in: turn).map(isReadableQuestionReply) ?? false
            return TurnInput(
                turn: turn,
                workspaceURL: shared.workspaceURL,
                showsTurnLabel: shared.showsTurnLabel,
                isLatest: turn.id == latestTurnID,
                isEditable: turn.id == editableTurnID,
                canRetry: turn.id == retryableTurnID,
                approvals: approvals(of: turn),
                serverRequests: serverRequests(of: turn),
                history: shared.history,
                asksQuestions: asksQuestions,
                nextMessage: asksQuestions ? nextMessage(after: index) : nil,
                startsWithQuestionReply: startsWithQuestionReply,
                repliesToQuestionsAbove: startsWithQuestionReply && repliesToQuestions(before: index)
            )
        }

        func keeps(_ previous: TurnInput, at index: Int) -> Bool {
            let turn = turns[index]
            return previous.turn == turn
                && previous.isLatest == (turn.id == latestTurnID)
                && previous.isEditable == (turn.id == editableTurnID)
                && previous.canRetry == (turn.id == retryableTurnID)
                && previous.approvals == approvals(of: turn)
                && previous.serverRequests == serverRequests(of: turn)
                && previous.nextMessage == (previous.asksQuestions ? nextMessage(after: index) : nil)
                && previous.repliesToQuestionsAbove
                    == (previous.startsWithQuestionReply && repliesToQuestions(before: index))
        }

        private func repliesToQuestions(before index: Int) -> Bool {
            guard index > 0, let first = firstUserItem(in: turns[index]) else { return false }
            let asked = askedQuestions(in: turns[index - 1])
            return asked.reply == nil && isQuestionReply(first, readBy: asked.questions)
        }

        private func approvals(of turn: CodexTurnState) -> [CodexApprovalState] {
            approvals.isEmpty ? [] : approvals[turn.id] ?? []
        }

        private func serverRequests(of turn: CodexTurnState) -> [CodexServerRequestState] {
            serverRequests.isEmpty ? [] : serverRequests[turn.id] ?? []
        }

        private func nextMessage(after index: Int) -> String? {
            turns.indices.contains(index + 1) ? firstMessage(in: turns[index + 1]) : nil
        }
    }

    static func presentation(
        _ state: CodexTaskState,
        workspaceURL: URL,
        historySelection: CodexHistorySearchSelection?
    ) -> ConversationPresentation {
        presentation(state, workspaceURL: workspaceURL, historySelection: historySelection) { inputs in
            (0..<inputs.count).map { turn(inputs.input(at: $0)) }
        }
    }

    static func presentation(
        _ state: CodexTaskState,
        workspaceURL: URL,
        historySelection: CodexHistorySearchSelection?,
        projectTurns: (TurnInputs) -> [ConversationTurn]
    ) -> ConversationPresentation {
        guard let thread = state.thread else { return ConversationPresentation(harness: .codex, turns: []) }
        return ConversationPresentation(
            harness: .codex,
            turns: projectTurns(turnInputs(state, thread: thread, workspaceURL: workspaceURL,
                                           historySelection: historySelection)),
            earlier: thread.turnsNextCursor.map { .provider(cursor: $0) } ?? .none,
            pendingRequestIDs: pendingRequestIDs(in: state),
            tokenUsage: thread.turns.last?.tokenUsage
        )
    }

    static func turnInputs(
        _ state: CodexTaskState,
        thread: CodexThreadState,
        workspaceURL: URL,
        historySelection: CodexHistorySearchSelection?
    ) -> TurnInputs {
        let latestTurnID = thread.turns.last?.id
        let (approvals, serverRequests) = requestsByTurn(state)
        return TurnInputs(
            turns: thread.turns,
            shared: TurnInputs.Shared(
                workspaceURL: workspaceURL,
                showsTurnLabel: thread.turns.count > 1,
                history: historyMatch(in: thread, selection: historySelection)
            ),
            latestTurnID: latestTurnID,
            editableTurnID: CodexTurnLayout.editableTurnID(in: thread),
            retryableTurnID: latestTurnID.flatMap { CodexTurnRecoveryProjection.canRetry($0, in: state) ? $0 : nil },
            approvals: approvals,
            serverRequests: serverRequests
        )
    }

    static func pendingRequestIDs(in state: CodexTaskState) -> Set<String> {
        Set(state.approvalsByID.values.filter { $0.turnID != nil && $0.resolution == .pending }.map(\.id))
            .union(state.serverRequestsByID.values.filter { $0.turnID != nil && $0.resolution == .pending }.map(\.id))
    }

    static func requestsByTurn(_ state: CodexTaskState)
        -> (approvals: [String: [CodexApprovalState]], serverRequests: [String: [CodexServerRequestState]]) {
        func byID(_ lhs: String, _ rhs: String) -> Bool { lhs.compare(rhs, options: [.numeric, .literal]) == .orderedAscending }
        var approvals: [String: [CodexApprovalState]] = [:]
        for approval in state.approvalsByID.values.sorted(by: { byID($0.id, $1.id) }) {
            if let turnID = approval.turnID { approvals[turnID, default: []].append(approval) }
        }
        var serverRequests: [String: [CodexServerRequestState]] = [:]
        for request in state.serverRequestsByID.values.sorted(by: { byID($0.id, $1.id) }) {
            if let turnID = request.turnID { serverRequests[turnID, default: []].append(request) }
        }
        return (approvals, serverRequests)
    }

    static func requests(
        in turn: CodexTurnState, approvals: [CodexApprovalState], serverRequests: [CodexServerRequestState]
    ) -> [ConversationRequest] {
        guard !approvals.isEmpty || !serverRequests.isEmpty else { return [] }
        var itemPositions: [String: Int] = [:]
        for (index, item) in turn.items.enumerated() where itemPositions[item.id] == nil { itemPositions[item.id] = index }
        return (approvals
            .filter { approval in !serverRequests.contains { $0.id == approval.id } }
            .map(CodexRequestResponseProjection.request)
            + serverRequests.map(CodexRequestResponseProjection.request))
            .sorted { ConversationRequest.providerOrder($0, $1, itemPositions: itemPositions) }
    }

    static func pendingRequests(in state: CodexTaskState) -> [ConversationRequest] {
        guard let thread = state.thread else { return [] }
        let waitingTurnIDs = Set(state.approvalsByID.values.filter { $0.resolution == .pending }.compactMap(\.turnID))
            .union(state.serverRequestsByID.values.filter { $0.resolution == .pending }.compactMap(\.turnID))
        guard !waitingTurnIDs.isEmpty else { return [] }
        let (approvals, serverRequests) = requestsByTurn(state)
        return thread.turns.filter { waitingTurnIDs.contains($0.id) }.flatMap { turn in
            requests(in: turn, approvals: approvals[turn.id] ?? [], serverRequests: serverRequests[turn.id] ?? [])
                .filter { $0.state == .pending }
        }
    }

    private static func latestWork(in state: CodexTaskState, workspaceURL: URL)
        -> (turn: CodexTurnState, items: [CodexItemState], shown: (CodexItemState) -> ConversationItem?)? {
        guard let turn = state.thread?.turns.last else { return nil }
        let isFinished = turn.status.isTerminal
        let inHeartbeatTurn = isHeartbeatTurn(turn)
        let workIDs = Set(CodexTurnLayout(turn: turn).workItems.map(\.id)).union(steeredMessageIDs(in: turn))
        return (turn, turn.items.filter { workIDs.contains($0.id) }, { item in
            shownItem(item, turnID: turn.id, isTurnFinished: isFinished, workspaceURL: workspaceURL, changes: [],
                      isHistoryMatch: false, inHeartbeatTurn: inHeartbeatTurn, copiesDetails: false)
        })
    }

    static func latestAnswer(in state: CodexTaskState, workspaceURL: URL) -> String? {
        guard case let (_, items, shown)? = latestWork(in: state, workspaceURL: workspaceURL) else { return nil }
        return ConversationTurnLayout.answerText(items.compactMap { item -> ConversationItem? in
            switch item.content {
            case .agentMessage, .userMessage: shown(item)
            default: nil
            }
        })
    }

    static func lastItem(in state: CodexTaskState, workspaceURL: URL) -> ConversationItem? {
        guard case let (turn, items, shown)? = latestWork(in: state, workspaceURL: workspaceURL) else { return nil }
        let asked = askedQuestions(in: turn)
        let readByCard = asked.replyItem.flatMap { isQuestionReply($0, readBy: asked.questions) ? $0.id : nil }
        var lastShown: ConversationItem?
        var closing: (index: Int, item: ConversationItem)?
        for index in items.indices.reversed() {
            guard items[index].id != readByCard, let item = shown(items[index]) else { continue }
            if lastShown == nil { lastShown = item }
            if ConversationTurnLayout.leavesAnswerLast(item) { continue }
            if case .answer = item.kind, !item.isSentWhileWorking { closing = (index, item) }
            break
        }
        let lastPlan = items.lastIndex { if case .plan = $0.content { true } else { false } }
        if let lastPlan, lastPlan > closing?.index ?? -1 { return shown(items[lastPlan]) }
        if let closing { return closing.item }
        let (approvals, serverRequests) = requestsByTurn(state)
        let answered = requests(in: turn, approvals: approvals[turn.id] ?? [],
                                serverRequests: serverRequests[turn.id] ?? []).filter { $0.state != .pending }
        guard !answered.isEmpty else { return lastShown }
        let workIDs = Set(items.filter { item in
            guard case .agentMessage = item.content else { return true }
            return shown(item) != nil
        }.map(\.id))
        let atEnd = answered.filter { request in request.toolCallID.map { !workIDs.contains($0) } ?? true }
        let placed = atEnd.isEmpty ? answered.filter { $0.toolCallID != nil && $0.toolCallID == lastShown?.id } : atEnd
        guard let request = placed.last else { return lastShown }
        return placingAnsweredRequests([request], in: [], turnID: turn.id).last
    }

    struct ItemInput: Equatable {
        let item: CodexItemState
        let isTurnFinished: Bool
        let workspaceURL: URL
        let isHistoryMatch: Bool
        let inHeartbeatTurn: Bool
    }

    static func turn(_ input: TurnInput, items: CodexItemMemo? = nil) -> ConversationTurn {
        let turn = input.turn
        let layout = CodexTurnLayout(turn: turn)
        let isFinished = turn.status.isTerminal
        let historyItemIDs = historyItemIDs(in: turn, match: input.history)
        var turnChanges: [CodexChangeHandoff]?
        func changes(for item: CodexItemState) -> [CodexChangeHandoff] {
            guard case .fileChange = item.content else { return [] }
            if let turnChanges { return turnChanges }
            let changes = CodexWorkSurfaceProjection.changes(in: turn, workspaceURL: input.workspaceURL)
            turnChanges = changes
            return changes
        }
        let inHeartbeatTurn = isHeartbeatTurn(turn)
        var kept = CodexItemMemo.Turn()
        defer { items?.keep(kept, for: turn.id) }
        func project(_ codexItems: [CodexItemState]) -> [ConversationItem] {
            codexItems.compactMap { codexItem in
                let itemInput = ItemInput(
                    item: codexItem, isTurnFinished: isFinished, workspaceURL: input.workspaceURL,
                    isHistoryMatch: historyItemIDs.contains(codexItem.id), inHeartbeatTurn: inHeartbeatTurn
                )
                if let shown = items?.item(itemInput, in: turn.id) {
                    kept[codexItem.id] = (itemInput, shown)
                    return shown
                }
                let shown = shownItem(
                    codexItem, turnID: turn.id, isTurnFinished: isFinished, workspaceURL: input.workspaceURL,
                    changes: changes(for: codexItem), isHistoryMatch: itemInput.isHistoryMatch,
                    inHeartbeatTurn: inHeartbeatTurn
                )
                items?.projected += 1
                kept[codexItem.id] = (itemInput, shown)
                return shown
            }
        }

        var result = ConversationTurn(
            id: turn.id,
            status: status(turn.status),
            timing: ConversationTurnTiming(
                startedAt: turn.startedAt, completedAt: turn.completedAt,
                durationMilliseconds: turn.durationMilliseconds, isApproximate: false
            )
        )
        let steered = steeredMessageIDs(in: turn)
        let asked = askedQuestions(in: turn)
        var readByCard: Set<String> = []
        if input.repliesToQuestionsAbove, let opening = firstUserItem(in: turn) { readByCard.insert(opening.id) }
        if let reply = asked.replyItem, isQuestionReply(reply, readBy: asked.questions) { readByCard.insert(reply.id) }
        func marked(_ items: [ConversationItem]) -> [ConversationItem] {
            guard !readByCard.isEmpty else { return items }
            return items.map { item in
                var item = item
                if readByCard.contains(item.id) { item.isReadByQuestionCard = true }
                return item
            }
        }
        result.prompt = marked(project(layout.userItems.filter { !steered.contains($0.id) }))
        result.notices = project(layout.noticeItems)
        result.plan = turn.plan.map(ConversationPlan.init(codex:))
        let workIDs = Set(layout.workItems.map(\.id)).union(steered)
        let arranged = ConversationTurnLayout.arrange(marked(project(turn.items.filter { workIDs.contains($0.id) })))
        result.answers = arranged.answers
        if let startedAt = turn.startedAt, let first = result.prompt.indices.first,
           result.prompt[first].recordedAt == nil {
            result.prompt[first].recordedAt = startedAt
        }
        if let completedAt = turn.completedAt, let last = result.answers.indices.last,
           result.answers[last].recordedAt == nil, case .answer = result.answers[last].kind {
            result.answers[last].recordedAt = completedAt
        }
        let requests = requests(in: turn, approvals: input.approvals, serverRequests: input.serverRequests)
        result.requests = requests.filter { $0.state == .pending }
        result.work = placingAnsweredRequests(requests.filter { $0.state != .pending }, in: arranged.work, turnID: turn.id)
        result.outcome = outcome(turn)
        let hasAgentOutput = layout.hasAgentOutput
            && (result.work + result.answers).contains(where: \.isVisibleAgentOutput)
        if turn.status == .inProgress, let reconnecting = CodexTurnErrorPresentation.reconnectStatus(turn.retryingError) {
            result.progress = .reconnecting(reconnecting)
        } else if CodexTurnProgressProjection.showsThinking(status: turn.status, hasAgentOutput: hasAgentOutput),
                  result.requests.isEmpty {
            result.progress = .thinking
        }
        result.hasWorkDetails = turn.plan != nil || !result.work.isEmpty || turn.itemsNextCursor != nil
        result.hasMoreItems = turn.itemsNextCursor.map { !$0.isEmpty } ?? false
        result.showsHeader = CodexTurnLayout.showsHeader(
            turn, showsTurnLabel: input.showsTurnLabel, hasUserMessage: layout.hasUserMessage,
            hasWorkDetails: result.hasWorkDetails
        )
        let isReplyTurn = firstMessage(in: turn).map { CodexAsyncQuestionReply.answers(in: $0) != nil } ?? false
        let isNoticeTurn = firstMessage(in: turn).map { YardletSystemNotice.parse($0) != nil } ?? false
        let editDraft = inHeartbeatTurn || isReplyTurn || isNoticeTurn ? nil : turn.userInputDraft
        let reply = asked.reply ?? input.nextMessage
        let replyAnswers = reply.flatMap { answers(to: asked.questions, in: $0) }
        result.actions = ConversationTurnActions(
            editDraft: editDraft,
            canEdit: input.isEditable && !inHeartbeatTurn && !isNoticeTurn,
            canFork: isFinished,
            canRetry: input.canRetry,
            planToImplement: input.isLatest ? CodexPlanImplementation.offeredPlan(in: turn) : nil,
            questionsToAnswer: !input.isLatest ? [] : isFinished ? (reply == nil ? asked.questions : [])
                : pendingQuestions(in: turn),
            answeredQuestions: replyAnswers.map { ConversationAnsweredAsyncQuestions(questions: asked.questions, answers: $0) },
            editsTurnInComposer: editDraft != nil
        )
        return result
    }

    static func shownItem(
        _ item: CodexItemState,
        turnID: String,
        isTurnFinished: Bool,
        workspaceURL: URL,
        changes: [CodexChangeHandoff],
        isHistoryMatch: Bool,
        inHeartbeatTurn: Bool,
        copiesDetails: Bool = true
    ) -> ConversationItem? {
        var projected = self.item(
            item, turnID: turnID, isTurnFinished: isTurnFinished, workspaceURL: workspaceURL, changes: changes,
            isHistoryMatch: isHistoryMatch, copiesDetails: copiesDetails
        )
        guard case let .agentMessage(message) = item.content else { return projected }
        let isStreaming = item.lifecycle == .inProgress && !isTurnFinished
        let source = message.questions.isEmpty ? message.text : message.questions.map(\.title).joined(separator: "\n\n")
        guard let text = ConversationAutomationText.agentMessage(
            source, harness: .codex, inHeartbeatTurn: inHeartbeatTurn, isStreaming: isStreaming
        ) else { return nil }
        switch projected.kind {
        case let .answer(_, isStreaming): projected.kind = .answer(text: text, isStreaming: isStreaming)
        case let .commentary(_, isStreaming): projected.kind = .commentary(text: text, isStreaming: isStreaming)
        default: break
        }
        return projected
    }

    static func pendingQuestions(in turn: CodexTurnState) -> [CodexAsyncQuestion] {
        guard turn.status == .inProgress else { return [] }
        var answered: Set<String> = []
        for item in turn.items {
            guard case let .userMessage(message) = item.content,
                  let replied = CodexAsyncQuestionReply.answers(in: message.sentContent.text) else { continue }
            answered.formUnion(replied.map(\.questionItemID))
        }
        return turn.items.flatMap { item -> [CodexAsyncQuestion] in
            guard case let .agentMessage(message) = item.content else { return [] }
            return message.questions.filter { !answered.contains($0.itemID) }
        }
    }

    static func questionsToAnswer(in turn: CodexTurnState) -> [CodexAsyncQuestion] {
        let asked = askedQuestions(in: turn)
        return asked.reply == nil ? asked.questions : []
    }

    static func askedQuestions(in turn: CodexTurnState)
        -> (questions: [CodexAsyncQuestion], reply: String?, replyItem: CodexItemState?) {
        var replyItem: CodexItemState?
        for item in turn.items.reversed() {
            switch item.content {
            case let .agentMessage(message):
                let reply: String? = if case let .userMessage(sent)? = replyItem?.content { sent.sentContent.text } else { nil }
                return (message.questions, reply, replyItem)
            case .userMessage:
                replyItem = item
            default:
                continue
            }
        }
        return ([], nil, nil)
    }

    static func isReadableQuestionReply(_ item: CodexItemState) -> Bool {
        guard case let .userMessage(message) = item.content, message.sentContent.images.isEmpty else { return false }
        return CodexAsyncQuestionReply.answers(in: message.sentContent.text) != nil
    }

    static func isQuestionReply(_ item: CodexItemState, readBy questions: [CodexAsyncQuestion]) -> Bool {
        guard !questions.isEmpty, case let .userMessage(message) = item.content, message.sentContent.images.isEmpty,
              let replied = CodexAsyncQuestionReply.answers(in: message.sentContent.text) else { return false }
        let asked = Set(questions.map(\.itemID))
        return replied.allSatisfy { asked.contains($0.questionItemID) }
    }

    static func firstUserItem(in turn: CodexTurnState) -> CodexItemState? {
        turn.items.first { if case .userMessage = $0.content { true } else { false } }
    }

    static func firstMessage(in turn: CodexTurnState) -> String? {
        for item in turn.items {
            if case let .userMessage(message) = item.content { return message.sentContent.text }
        }
        return nil
    }

    static func answers(to questions: [CodexAsyncQuestion], in reply: String) -> [String: ConversationQuestionAnswer]? {
        guard !questions.isEmpty else { return nil }
        func answer(_ value: String, to question: CodexAsyncQuestion) -> ConversationQuestionAnswer {
            question.options.contains(value) ? ConversationQuestionAnswer(options: [value])
                : ConversationQuestionAnswer(custom: value)
        }
        if let replied = CodexAsyncQuestionReply.answers(in: reply) {
            var answers: [String: ConversationQuestionAnswer] = [:]
            for entry in replied {
                guard let question = questions.first(where: { $0.itemID == entry.questionItemID }) else { continue }
                let value = entry.answer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { answers[question.itemID] = answer(value, to: question) }
            }
            return replied.contains { entry in questions.contains { $0.itemID == entry.questionItemID } } ? answers : nil
        }
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if questions.count == 1, questions[0].options.contains(text) {
            return [questions[0].itemID: ConversationQuestionAnswer(options: [text])]
        }
        for question in questions {
            if let option = question.options.first(where: { text == "\(question.title)\n\($0)" }) {
                return [question.itemID: ConversationQuestionAnswer(options: [option])]
            }
        }
        return nil
    }

    static func isHeartbeatTurn(_ turn: CodexTurnState) -> Bool {
        for item in turn.items {
            if case let .userMessage(message) = item.content {
                return ConversationScheduledTaskMessage.parse(message.sentContent.text) != nil
            }
        }
        return false
    }

    static func item(
        _ item: CodexItemState,
        turnID: String,
        isTurnFinished: Bool,
        workspaceURL: URL,
        changes: [CodexChangeHandoff],
        isHistoryMatch: Bool,
        copiesDetails: Bool = true
    ) -> ConversationItem {
        let isRunning = item.lifecycle == .inProgress
        var phase: ConversationItemPhase = isRunning ? (isTurnFinished ? .stopped : .running) : .completed
        let kind: ConversationItemKind
        var prompt: CodexUserPrompt?
        var taskMessage: TaskMessage?
        var isSystemNotice = false
        switch item.content {
        case let .userMessage(message):
            let sent = message.sentContent
            if let message = TaskMessage.parse(sent.text) {
                taskMessage = message
                kind = .userMessage(text: message.body, images: sent.images)
            } else if let scheduled = ConversationScheduledTaskMessage.parse(sent.text) {
                kind = .scheduledTaskMessage(scheduled)
            } else if let notice = YardletSystemNotice.parse(sent.text) {
                isSystemNotice = true
                kind = .userMessage(text: notice.label, images: sent.images)
            } else if let replied = CodexAsyncQuestionReply.answers(in: sent.text) {
                kind = .userMessage(text: CodexAsyncQuestionReply.readableText(replied), images: sent.images)
            } else if let request = CodexUserPrompt.parse(sent.text, harness: .codex) {
                prompt = request
                kind = .userMessage(text: request.request, images: sent.images)
            } else {
                kind = .userMessage(text: sent.text, images: sent.images)
            }
        case let .agentMessage(message):
            if message.isCommentary {
                kind = .commentary(text: message.text, isStreaming: isRunning)
            } else {
                kind = .answer(text: message.text, isStreaming: isRunning)
            }
        case let .plan(text):
            kind = .proposedPlan(text: text, isWriting: isRunning && !isTurnFinished)
        case let .reasoning(summary, content):
            kind = .reasoning(
                summary: CodexReasoningProjection.text(from: summary),
                detail: CodexReasoningProjection.text(from: content),
                isStreaming: isRunning
            )
        case let .commandExecution(command):
            kind = .command(ConversationCommand(
                command: command.command, workingDirectory: command.workspacePath, status: command.status,
                output: command.aggregatedOutput, exitCode: command.exitCode,
                durationMilliseconds: command.durationMilliseconds,
                liveOutputHeadByteCount: command.liveOutputHeadByteCount,
                actions: ConversationCommandAction.actions(from: command.actions)
            ))
            phase = commandPhase(command.status, isTurnFinished: isTurnFinished) ?? phase
        case let .fileChange(change):
            let rows = CodexFileChangeCardProjection.rows(
                for: change, isTurnFinished: isTurnFinished, workspaceURL: workspaceURL
            )
            kind = .fileChange(ConversationFileChange(rows: rows, handoffs: changes.filter { $0.itemID == item.id }))
            switch CodexFileChangeCardProjection.state(for: change.status, isTurnFinished: isTurnFinished) {
            case .inProgress: phase = .running
            case .stopped: phase = .stopped
            case .applied: phase = .completed
            case .rejected: phase = .failed
            }
        case let .mcpToolCall(tool):
            let failed = isFailure(tool.status) || tool.errorMessage != nil
            if !failed, tool.status == "completed", let suggestion = ConversationTaskSuggestionProjection.suggestion(from: tool) {
                kind = .taskSuggestion(suggestion)
            } else if !failed, tool.status == "completed", let creation = ConversationScheduleProjection.creation(from: tool) {
                kind = .scheduleCreated(creation)
            } else if !failed, tool.status == "completed", let change = ConversationSettingProjection.change(from: tool) {
                kind = .settingChanged(change)
            } else if let run = ConversationAgentRunProjection.subagent(from: tool) {
                kind = .subagent(run)
            } else {
                let connector = tool.server == AgentToolEnvironment.serverName
                    ? ConnectorToolLabels.shared.label(forTool: tool.tool) : nil
                kind = .tool(ConversationTool(
                    kind: .mcp, name: connector.map {
                        "\($0.connectorName(account: tool.arguments[ConnectorToolNaming.accountArgument]?.stringValue)) · \($0.tool)"
                    } ?? "\(tool.server) · \(tool.tool)",
                    status: tool.status, input: tool.arguments.readableText, errorMessage: tool.errorMessage,
                    mcpResult: CodexMCPResultProjection(result: tool.result, itemID: item.id),
                    connector: connector,
                    view: !failed && tool.status == "completed" ? connector.flatMap { label in
                        ConversationConnectorView.of(tool: tool.tool, label: label, arguments: ToolJSON(tool.arguments),
                                                     harnessResult: tool.result.map(ToolJSON.init)
                                                        ?? ConversationConnectorView.textResult(nil))
                    } : nil
                ))
            }
            if failed { phase = .failed }
        case let .dynamicToolCall(tool):
            kind = .tool(ConversationTool(
                kind: .dynamic, name: tool.tool, status: tool.status, input: tool.arguments.readableText,
                output: text(of: tool.contentItems)
            ))
            if isFailure(tool.status) || tool.succeeded == false { phase = .failed }
        case let .collaboration(collaboration):
            let isSpawn = SessionRailAgents.spawnTools.contains(collaboration.tool)
            kind = .subagent(ConversationSubagent(
                title: (isSpawn ? ConversationSubagent.name(asked: collaboration.prompt) : nil) ?? collaboration.tool,
                status: collaboration.status,
                detail: collaboration.receiverThreadIDs.joined(separator: ", "),
                routes: collaboration.receiverThreadIDs.map(ConversationSubagentRoute.codexThread),
                kind: isSpawn ? collaboration.tool : nil,
                input: collaboration.prompt, output: CodexWorkSurfaceProjection.childResults(collaboration),
                model: collaboration.model
            ))
        case let .subagentActivity(activity):
            kind = .subagent(ConversationSubagent(
                title: SessionRailAgents.agentName(activity.agentPath) ?? activity.kind, status: nil,
                detail: activity.agentPath, routes: [.codexThread(activity.agentThreadID)], kind: activity.kind
            ))
        case let .webSearch(query, _, _):
            kind = .tool(ConversationTool(kind: .webSearch, name: query))
        case let .imageView(path):
            kind = .tool(ConversationTool(kind: .imageView, name: path, images: Self.image(at: path).map { [$0] } ?? []))
        case let .imageGeneration(image):
            let generated = image.savedPath.flatMap(Self.image(at:))
                ?? (image.result.isEmpty ? nil : Self.image(at: image.result.hasPrefix("data:")
                    ? image.result : "data:image/png;base64," + image.result))
            kind = .tool(ConversationTool(
                kind: .imageGeneration, name: image.savedPath ?? image.revisedPrompt ?? "", status: image.status,
                output: image.savedPath == nil ? nil : image.revisedPrompt, images: generated.map { [$0] } ?? []
            ))
            if isFailure(image.status) { phase = .failed }
        case let .sleep(durationMilliseconds):
            kind = .tool(ConversationTool(kind: .sleep, name: L10n.format("Sleeping %lld ms", durationMilliseconds)))
        case let .enteredReviewMode(review), let .exitedReviewMode(review):
            kind = .tool(ConversationTool(kind: .review, name: review))
        case let .hookPrompt(fragments):
            kind = .tool(ConversationTool(
                kind: .hook, name: item.content.typeName, input: JSONValue.array(fragments).readableText
            ))
        case .contextCompaction:
            kind = .compaction(HarnessContextCompaction(phase: isRunning && !isTurnFinished ? .started : .completed))
        case let .notice(notice):
            kind = .notice(notice)
        case let .unknown(type, raw):
            kind = .tool(ConversationTool(kind: .unknown(type: type), name: type ?? "", input: raw.readableText))
        }
        var result = ConversationItem(
            id: item.id, kind: kind, phase: phase, isHistoryMatch: isHistoryMatch,
            source: .codex(item, turnID: turnID)
        )
        if let attachments = prompt?.attachments, !attachments.isEmpty { result.promptAttachments = attachments }
        result.taskMessage = taskMessage
        result.isSystemNotice = isSystemNotice
        switch item.content {
        case .userMessage:
            result.recordedAt = item.startedAt ?? item.completedAt
        case let .agentMessage(message):
            result.isSentWhileWorking = message.isDeliveredAsync
            result.isUnmarkedAnswer = message.isUnmarkedAnswer
            result.recordedAt = item.completedAt ?? item.startedAt
        case let .mcpToolCall(tool):
            result.wasRefusedForApproval = tool.wasRefusedForApproval
        default:
            break
        }
        switch kind {
        case .command, .fileChange, .tool, .subagent, .answer, .commentary, .reasoning:
            if copiesDetails {
                result.copyDetails = CodexWorkSurfaceProjection.itemHandoff(for: item, turnID: turnID)?.payload
            }
        default:
            break
        }
        return result
    }

    private static func text(of contentItems: [JSONValue]) -> String? {
        let texts = contentItems.compactMap { $0["text"]?.stringValue }.filter { !$0.isEmpty }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    private static let usageLimitNamespace = UUID(uuidString: "6E0C4D1A-6B0E-4F39-9C61-3D2B8B7A4C15")!

    static func outcome(_ turn: CodexTurnState) -> ConversationTurnOutcome? {
        guard let details = TranscriptRecoveryProjection.codexErrorDetails(turn.error) else { return nil }
        let presentation = CodexTurnErrorPresentation(turn.error)
        if presentation?.category == .usageLimit {
            let message = presentation?.message.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .usageLimit(
                HarnessRateLimit(status: .rejected, message: message.isEmpty ? presentation?.headline : message),
                entryID: NameBasedUUID.make(namespace: usageLimitNamespace, name: turn.id)
            )
        }
        return .error(ConversationTurnError(title: presentation?.headline, message: details, isRecoverable: true))
    }

    private static func status(_ status: CodexTurnStatus) -> ConversationTurnStatus {
        switch status {
        case .inProgress: .running
        case .completed: .completed
        case .interrupted: .interrupted
        case .failed: .failed
        case let .unknown(value): .unknown(value)
        }
    }

    static func steeredMessageIDs(in turn: CodexTurnState) -> Set<String> {
        guard let workStart = turn.items.firstIndex(where: { item in
            switch item.content {
            case .userMessage, .notice: false
            default: true
            }
        }) else { return [] }
        return Set(turn.items[workStart...].compactMap { item in
            if case .userMessage = item.content { return item.id }
            return nil
        })
    }

    static func placingAnsweredRequests(
        _ requests: [ConversationRequest], in work: [ConversationItem], turnID: String
    ) -> [ConversationItem] {
        guard !requests.isEmpty else { return work }
        var afterItem: [String: [ConversationItem]] = [:]
        var atEnd: [ConversationItem] = []
        let workIDs = Set(work.map(\.id))
        for request in requests {
            let phase: ConversationItemPhase = switch request.state {
            case .expired: .stopped
            case .rejected: .failed
            default: .completed
            }
            let placeholder = CodexItemState(
                id: request.id, lifecycle: .completed, content: .unknown(type: "serverRequest", raw: .null), raw: .null
            )
            let item = ConversationItem(
                id: request.id, kind: .request(request), phase: phase, source: .codex(placeholder, turnID: turnID)
            )
            if let itemID = request.toolCallID, workIDs.contains(itemID) {
                afterItem[itemID, default: []].append(item)
            } else {
                atEnd.append(item)
            }
        }
        return work.flatMap { [$0] + (afterItem.removeValue(forKey: $0.id) ?? []) } + atEnd
    }

    private static func commandPhase(_ status: String, isTurnFinished: Bool) -> ConversationItemPhase? {
        switch status.lowercased() {
        case "interrupted", "cancelled", "canceled": .stopped
        case "inprogress" where isTurnFinished: .stopped
        case "failed", "failure", "error", "declined": .failed
        default: nil
        }
    }

    private static func image(at reference: String) -> TranscriptImageAttachment? {
        if PathRules.current.isAbsolute(reference) { return TranscriptImageAttachment(url: URL(filePath: reference)) }
        guard let url = URL(string: reference), let scheme = url.scheme?.lowercased(),
              ["data", "file", "http", "https"].contains(scheme) else { return nil }
        return TranscriptImageAttachment(url: url)
    }

    private static func isFailure(_ status: String) -> Bool {
        ["failed", "failure", "error"].contains(status.lowercased())
    }

    private static func historyMatch(in thread: CodexThreadState, selection: CodexHistorySearchSelection?) -> HistoryMatch {
        guard let selection else { return .none }
        if let turnID = selection.turnID, let itemID = selection.itemID,
           thread.turns.contains(where: { turn in turn.id == turnID && turn.items.contains { $0.id == itemID } }) {
            return .item(turnID: turnID, itemID: itemID)
        }
        return .query(selection.query)
    }

    private static func historyItemIDs(in turn: CodexTurnState, match: HistoryMatch) -> Set<String> {
        switch match {
        case .none: []
        case let .item(turnID, itemID): turn.id == turnID ? [itemID] : []
        case let .query(query): Set(CodexHistorySearchProjection.hits(in: turn, query: query).map(\.itemID))
        }
    }
}

extension ConversationProjectionCache {
    func codex(
        _ state: CodexTaskState,
        workspaceURL: URL,
        historySelection: CodexHistorySearchSelection?
    ) -> ConversationPresentation {
        let connectorLabels = ConnectorToolLabels.shared.generation
        if let last = lastCodex, last.workspaceURL == workspaceURL, last.historySelection == historySelection,
           last.connectorLabels == connectorLabels,
           (last.state.thread?.turns ?? []).sharesStorage(with: state.thread?.turns ?? []), last.state == state {
            return keptWhole(last.presentation)
        }
        let items = codexItems
        let presentation = CodexConversationProjection.presentation(
            state, workspaceURL: workspaceURL, historySelection: historySelection
        ) { inputs in
            turns(of: inputs, project: { CodexConversationProjection.turn($0, items: items) }, forgotten: items.forget)
        }
        lastCodex = (state, workspaceURL, historySelection, connectorLabels, presentation)
        return presentation
    }
}

final class CodexItemMemo {
    typealias Turn = [String: (input: CodexConversationProjection.ItemInput, item: ConversationItem?)]

    private var turns: [String: Turn] = [:]
    var projected = 0
    private var connectorLabels = ConnectorToolLabels.shared.generation

    func item(_ input: CodexConversationProjection.ItemInput, in turnID: String) -> ConversationItem?? {
        let labels = ConnectorToolLabels.shared.generation
        if labels != connectorLabels {
            connectorLabels = labels
            turns = [:]
        }
        guard let kept = turns[turnID]?[input.item.id], kept.input == input else { return nil }
        return .some(kept.item)
    }

    func keep(_ items: Turn, for turnID: String) {
        turns[turnID] = items
    }

    func forget(_ turnIDs: [String]) {
        for id in turnIDs { turns[id] = nil }
    }
}
