import Foundation

enum TranscriptConversationProjection {
    struct TurnInput: Equatable, Sendable {
        let entries: [TranscriptEntry]
        let approvedToolCallIDs: Set<String>
        let harness: HarnessKind
        let isHead: Bool
        let isLast: Bool
        let isComplete: Bool
        let status: SessionStatus?
        let isLatestMessage: Bool
        var wasCutOff = false

        var id: String { entries[0].id.uuidString }
    }

    struct TurnInputs: ConversationTurnInputs {
        let turns: [TranscriptTurn]
        let harness: HarnessKind
        let status: SessionStatus
        let latestTurnIsComplete: Bool
        var latestTurnWasCutOff = false
        let latestMessageTurn: Int?
        let requests: TranscriptRequestIndex
        let changedApprovals: Set<String>

        var connectorLabels = ConnectorToolLabels.shared.generation

        struct Shared: Equatable {
            let harness: HarnessKind
            let connectorLabels: Int
        }

        var count: Int { turns.count }
        var shared: Shared { Shared(harness: harness, connectorLabels: connectorLabels) }

        func id(at index: Int) -> UUID { turns[index].id }

        func input(at index: Int) -> TurnInput {
            let turn = turns[index]
            let isLast = index == turns.index(before: turns.endIndex)
            return TurnInput(
                entries: turn.entries,
                approvedToolCallIDs: requests.approvedToolCallIDs(in: turn),
                harness: harness,
                isHead: isHead(index),
                isLast: isLast,
                isComplete: !isLast || latestTurnIsComplete,
                status: isLast ? status : nil,
                isLatestMessage: index == latestMessageTurn,
                wasCutOff: isLast && latestTurnWasCutOff
            )
        }

        func keeps(_ previous: TurnInput, at index: Int) -> Bool {
            let turn = turns[index]
            let isLast = index == turns.index(before: turns.endIndex)
            return previous.isLast == isLast
                && previous.isComplete == (!isLast || latestTurnIsComplete)
                && previous.status == (isLast ? status : nil)
                && previous.isLatestMessage == (index == latestMessageTurn)
                && previous.wasCutOff == (isLast && latestTurnWasCutOff)
                && previous.isHead == isHead(index)
                && previous.entries.sharesStorage(with: turn.entries)
                && (changedApprovals.isEmpty || turn.toolCallIDs.isDisjoint(with: changedApprovals))
        }

        private func isHead(_ index: Int) -> Bool {
            index == turns.startIndex && !isRequest(turns[index].entries[0])
        }
    }

    static func presentation(
        from entries: [TranscriptEntry],
        harness: HarnessKind,
        status: SessionStatus,
        latestTurnIsComplete: Bool,
        latestTurnWasCutOff: Bool = false
    ) -> ConversationPresentation {
        var requests = TranscriptRequestIndex()
        return presentation(from: TranscriptTurns(entries), harness: harness, status: status,
                            latestTurnIsComplete: latestTurnIsComplete, latestTurnWasCutOff: latestTurnWasCutOff,
                            requests: &requests) { inputs in
            (0..<inputs.count).map { turn(inputs.input(at: $0)) }
        }
    }

    static func presentation(
        from transcript: TranscriptTurns,
        harness: HarnessKind,
        status: SessionStatus,
        latestTurnIsComplete: Bool,
        latestTurnWasCutOff: Bool = false,
        requests: inout TranscriptRequestIndex,
        projectTurns: (TurnInputs) -> [ConversationTurn]
    ) -> ConversationPresentation {
        let inputs = turnInputs(transcript, harness: harness, status: status, latestTurnIsComplete: latestTurnIsComplete,
                                latestTurnWasCutOff: latestTurnWasCutOff, requests: &requests)
        return ConversationPresentation(
            harness: harness,
            turns: projectTurns(inputs),
            earlier: .none,
            pendingRequestIDs: requests.pendingRequestIDs,
            tokenUsage: nil
        )
    }

    static func turnInputs(
        _ transcript: TranscriptTurns,
        harness: HarnessKind,
        status: SessionStatus,
        latestTurnIsComplete: Bool,
        latestTurnWasCutOff: Bool = false,
        requests: inout TranscriptRequestIndex
    ) -> TurnInputs {
        let turns = transcript.turns
        let changedApprovals = requests.update(to: turns)
        return TurnInputs(
            turns: turns,
            harness: harness,
            status: status,
            latestTurnIsComplete: latestTurnIsComplete,
            latestTurnWasCutOff: latestTurnWasCutOff,
            latestMessageTurn: harness == .claudeCode ? turns.lastIndex { $0.entries.contains(where: isMessage) } : nil,
            requests: requests,
            changedApprovals: changedApprovals
        )
    }

    static func approvedToolCallIDs(in entries: [TranscriptEntry]) -> Set<String> {
        var activityIDs: Set<String> = []
        var approved: Set<String> = []
        for entry in entries {
            switch entry.content {
            case let .activity(activity, _):
                activityIDs.insert(activity.id)
            case let .permission(request, .allowed) where request.structured == nil:
                if let toolCallID = request.toolCallID { approved.insert(toolCallID) }
            default:
                break
            }
        }
        return approved.intersection(activityIDs)
    }

    static func turn(_ input: TurnInput, items: TranscriptItemMemo? = nil) -> ConversationTurn {
        let turnID = input.entries[0].id
        let approved = input.approvedToolCallIDs
        func isDrawn(_ entry: TranscriptEntry) -> Bool {
            if case let .activity(activity, _) = entry.content, activity.subtask?.isSubagentWork == true { return false }
            return approved.isEmpty || !isFolded(entry, approved: approved)
        }
        let shown = input.entries.allSatisfy(isDrawn) ? input.entries : input.entries.filter(isDrawn)
        let isBusy = input.status == .running || input.status == .waitingForApproval
        let isCutOff = input.isLast && !isBusy && input.wasCutOff
        let stoppedAt = isBusy ? nil : input.entries.lazy.compactMap(\.turnStoppedAt).max()
        let outcomeID = shown.last(where: isOutcome)?.id
        let inHeartbeatTurn: Bool = if !input.isHead, case let .user(text, _) = input.entries[0].content {
            ConversationScheduledTaskMessage.parse(text) != nil
        } else {
            false
        }

        var prompt: [ConversationItem] = []
        var notices: [ConversationItem] = []
        var plan: ConversationPlan?
        var work: [ConversationItem] = []
        var requests: [ConversationRequest] = []
        var outcome: ConversationTurnOutcome?
        var answeredQuestionRequests: [String: PermissionRequest] = [:]
        var recordedQuestionCalls: Set<String> = []
        for entry in shown {
            switch entry.content {
            case let .activity(activity, _) where activity.answeredQuestions != nil:
                recordedQuestionCalls.insert(activity.id)
            case let .permission(request, state) where state != .pending:
                if case .questions = request.structured, let call = request.toolCallID {
                    answeredQuestionRequests[call] = request
                }
            default:
                break
            }
        }

        let turnMemo = items?.turn(for: turnID)
        let priorMemoCount = turnMemo?.entries.count ?? 0
        var touchedPriorCount = 0
        var memoSlotCount = 0
        let openingID = input.entries[0].id

        func dropMemoEntry(_ id: UUID) {
            if turnMemo?.entries.removeValue(forKey: id) != nil { touchedPriorCount += 1 }
        }

        for entry in shown {
            switch entry.content {
            case let .permission(request, .pending):
                dropMemoEntry(entry.id)
                requests.append(conversationRequest(request, state: .pending, entry: entry))
                continue
            case let .permission(request, _) where request.toolCallID.map(recordedQuestionCalls.contains) == true
                && answeredQuestionRequests[request.toolCallID ?? ""]?.id == request.id:
                dropMemoEntry(entry.id)
                continue
            case let .plan(text):
                dropMemoEntry(entry.id)
                var parsed = ConversationPlan.parse(text, stepIDPrefix: entry.id.uuidString)
                parsed.source = .transcript(entry)
                plan = parsed
                continue
            case let .activity(activity, _) where activity.kind == CodexNoticeItem.itemType:
                dropMemoEntry(entry.id)
                notices.append(notice(activity, entry: entry, turnID: input.id))
                continue
            case let .error(message, recoverable, _) where entry.id == outcomeID:
                dropMemoEntry(entry.id)
                outcome = .error(ConversationTurnError(
                    title: nil, message: message, isRecoverable: recoverable, entryID: entry.id
                ))
                continue
            case let .usageLimit(limit) where entry.id == outcomeID:
                dropMemoEntry(entry.id)
                outcome = .usageLimit(limit, entryID: entry.id)
                continue
            default:
                break
            }

            let isApproved: Bool
            let askedRequest: PermissionRequest?
            if case let .activity(activity, _) = entry.content {
                isApproved = approved.contains(activity.id)
                askedRequest = activity.answeredQuestions != nil ? answeredQuestionRequests[activity.id] : nil
            } else {
                isApproved = false
                askedRequest = nil
            }
            let isPromptSlot = entry.id == openingID && !input.isHead
            let slot: TranscriptItemMemo.Slot
            if let turnMemo {
                memoSlotCount += 1
                if let existing = turnMemo.entries[entry.id] {
                    touchedPriorCount += 1
                    if existing.matches(entry: entry, harness: input.harness, isApproved: isApproved,
                                        isPromptSlot: isPromptSlot, inHeartbeatTurn: inHeartbeatTurn,
                                        askedRequest: askedRequest) {
                        slot = existing.slot
                    } else {
                        slot = projectEntry(entry, harness: input.harness, isApproved: isApproved,
                                            isPromptSlot: isPromptSlot, inHeartbeatTurn: inHeartbeatTurn,
                                            askedRequest: askedRequest)
                        items?.projected += 1
                        turnMemo.entries[entry.id] = TranscriptItemMemo.Entry(
                            entry: entry, harness: input.harness, isApproved: isApproved, isPromptSlot: isPromptSlot,
                            inHeartbeatTurn: inHeartbeatTurn, askedRequest: askedRequest, slot: slot
                        )
                    }
                } else {
                    slot = projectEntry(entry, harness: input.harness, isApproved: isApproved,
                                        isPromptSlot: isPromptSlot, inHeartbeatTurn: inHeartbeatTurn,
                                        askedRequest: askedRequest)
                    items?.projected += 1
                    turnMemo.entries[entry.id] = TranscriptItemMemo.Entry(
                        entry: entry, harness: input.harness, isApproved: isApproved, isPromptSlot: isPromptSlot,
                        inHeartbeatTurn: inHeartbeatTurn, askedRequest: askedRequest, slot: slot
                    )
                }
            } else {
                slot = projectEntry(entry, harness: input.harness, isApproved: isApproved, isPromptSlot: isPromptSlot,
                                    inHeartbeatTurn: inHeartbeatTurn, askedRequest: askedRequest)
            }
            switch slot {
            case .none: break
            case let .prompt(projected): prompt.append(projected)
            case let .work(projected): work.append(projected)
            }
        }
        if let turnMemo, touchedPriorCount < priorMemoCount || turnMemo.entries.count > memoSlotCount {
            let live = Set(shown.map(\.id))
            for id in turnMemo.entries.keys where !live.contains(id) { turnMemo.entries[id] = nil }
        }

        let status: ConversationTurnStatus = if input.isLast, isBusy {
            .running
        } else if outcome != nil {
            .failed
        } else if isCutOff || stoppedAt != nil {
            .interrupted
        } else if case let .compaction(compaction) = shown.last?.content, compaction.phase == .failed {
            .failed
        } else if input.isComplete {
            .completed
        } else {
            .unknown(nil)
        }

        let arranged = ConversationTurnLayout.arrange(work)
        var result = ConversationTurn(
            id: input.id,
            status: status,
            timing: timing(shown, status: status, stoppedAt: stoppedAt),
            prompt: prompt,
            plan: plan,
            work: arranged.work,
            answers: arranged.answers,
            requests: requests,
            outcome: outcome
        )
        result.notices = notices
        result.hasWorkDetails = plan != nil || !arranged.work.isEmpty
        if status == .running, requests.isEmpty, !work.contains(where: \.isVisibleAgentOutput) {
            result.progress = .thinking
        }
        result.actions = actions(input, outcome: outcome, isBusy: isBusy)
        let showsWorkTime = !prompt.isEmpty && status.isTerminal && result.timing.durationMilliseconds != nil
        let offersMenu = result.actions.editLatest != nil || result.actions.restoreFiles != nil || result.actions.canFork
        result.showsHeader = (result.opensFoldedWork && result.foldsWork) || showsWorkTime || offersMenu
        result.recordOrder = shown.map(\.id.uuidString)
        return result
    }

    private static func notice(_ activity: HarnessActivity, entry: TranscriptEntry, turnID: String) -> ConversationItem {
        let notice = CodexNoticeItem(kind: .configWarning, message: activity.title, details: activity.detail,
                                     fromModel: nil, reason: nil, path: nil)
        let id = entry.id.uuidString
        return ConversationItem(
            id: id, kind: .notice(notice), phase: .completed,
            source: .codex(CodexItemState(id: id, lifecycle: .completed, content: .notice(notice), raw: .null), turnID: turnID),
            recordedAt: entry.recordedAt)
    }

    private static func projectEntry(
        _ entry: TranscriptEntry,
        harness: HarnessKind,
        isApproved: Bool,
        isPromptSlot: Bool,
        inHeartbeatTurn: Bool,
        askedRequest: PermissionRequest?
    ) -> TranscriptItemMemo.Slot {
        switch entry.content {
        case .user where entry.origin == .provider:
            return .none
        case let .user(text, _) where entry.origin == .scheduled:
            let schedule = ClaudeScheduledPrompt.reading(text)
            let sent = item(entry, .scheduledTaskMessage(ConversationScheduledTaskMessage(
                instructions: schedule.instructions, automationID: nil,
                currentTimeISO: entry.recordedAt?.ISO8601Format() ?? "", claudeSchedule: schedule.kind
            )), .completed)
            return isPromptSlot ? .prompt(sent) : .work(sent)
        case let .user(text, _) where harness == .codex && CodexAsyncQuestionReply.isSkip(text):
            return .none
        case let .user(sent, images):
            let text = SentContext.words(in: sent)
            let fromTask = TaskMessage.parse(text)
            let notice = fromTask == nil && harness == .claudeCode ? ClaudeTaskNotification.parse(text) : nil
            let scheduled = fromTask == nil && notice == nil ? ConversationScheduledTaskMessage.parse(text) : nil
            let yardlet = fromTask == nil && notice == nil && scheduled == nil ? YardletSystemNotice.parse(text) : nil
            let request = scheduled == nil && fromTask == nil && notice == nil && yardlet == nil
                ? CodexUserPrompt.parse(text, harness: harness) : nil
            let message: ConversationItemKind = scheduled.map(ConversationItemKind.scheduledTaskMessage)
                ?? .userMessage(text: fromTask?.body ?? notice?.summary ?? yardlet?.label ?? request?.request ?? text,
                                images: images ?? [])
            var sent = item(entry, message, .completed)
            sent.taskMessage = fromTask
            sent.backgroundTaskNotice = notice
            sent.isSystemNotice = yardlet != nil
            if let attachments = request?.attachments, !attachments.isEmpty { sent.promptAttachments = attachments }
            if harness == .claudeCode, let command = ClaudeBashMessage.parse(text) {
                return .prompt(item(entry, .shellCommand(command, entryID: entry.id), .completed))
            }
            return isPromptSlot ? .prompt(sent) : .work(sent)
        case .assistant,
             .reasoning where entry.isProgressUpdate == true:
            guard let words = words(entry), let text = ConversationAutomationText.agentMessage(
                words.text, harness: harness, inHeartbeatTurn: inHeartbeatTurn, isStreaming: words.isStreaming
            ) else { return .none }
            var said = item(entry, .answer(text: text, isStreaming: words.isStreaming),
                            words.isStreaming ? .running : .completed)
            said.isSummary = entry.isProgressUpdate == true
            return .work(said)
        case let .reasoning(text, isStreaming):
            return .work(item(entry, .reasoning(summary: nil, detail: text, isStreaming: isStreaming),
                              isStreaming ? .running : .completed))
        case let .activity(activity, _) where activity.answeredQuestions != nil:
            let request = answeredQuestions(activity, asked: askedRequest, entry: entry)
            return .work(item(entry, .request(request), .completed))
        case let .activity(activity, state):
            let kind = ConversationActivityProjection.kind(
                activity, harness: harness, phase: phase(of: state), isApproved: isApproved
            )
            var activityItem = item(entry, kind, phase(of: state))
            activityItem.details = ConversationActivityProjection.hasCopyDetails(activity) ? .ofSource : nil
            return .work(activityItem)
        case let .permission(request, state):
            return .work(item(entry, .request(conversationRequest(request, state: state, entry: entry)),
                              state == .expired ? .stopped : .completed))
        case let .error(message, recoverable, _):
            let error = ConversationTurnOutcome.error(ConversationTurnError(
                title: nil, message: message, isRecoverable: recoverable, entryID: entry.id
            ))
            return .work(item(entry, .outcome(error), .failed))
        case let .usageLimit(limit):
            let stop = ConversationTurnOutcome.usageLimit(limit, entryID: entry.id)
            return .work(item(entry, .outcome(stop), .failed))
        case let .compaction(compaction):
            let phase: ConversationItemPhase = switch compaction.phase {
            case .started: .running
            case .completed: .completed
            case .failed: .failed
            }
            return .work(item(entry, .compaction(compaction), phase))
        case .plan:
            return .none
        }
    }

    private static func timing(_ entries: [TranscriptEntry], status: ConversationTurnStatus,
                               stoppedAt: Date?) -> ConversationTurnTiming {
        let startedAt = entries.first?.recordedAt
        let lastAt = entries.last?.recordedAt
        let endedAt = [lastAt, stoppedAt.flatMap { $0 > TranscriptEntry.unrecordedTime ? $0 : nil }].compactMap { $0 }.max()
        guard status == .completed || status == .failed || (status == .interrupted && stoppedAt != nil),
              let startedAt, let endedAt, endedAt.timeIntervalSince(startedAt) >= 1 else {
            return ConversationTurnTiming(startedAt: startedAt, isApproximate: true)
        }
        let milliseconds = max(0, endedAt.timeIntervalSince(startedAt) * 1_000)
        return ConversationTurnTiming(
            startedAt: startedAt, completedAt: endedAt,
            durationMilliseconds: Int64(saturating: milliseconds.rounded()), isApproximate: true
        )
    }

    private static func actions(_ input: TurnInput, outcome: ConversationTurnOutcome?, isBusy: Bool) -> ConversationTurnActions {
        var actions = ConversationTurnActions()
        func isHeartbeat(_ text: String) -> Bool {
            ConversationScheduledTaskMessage.parse(text) != nil || ClaudeTaskNotification.parse(text) != nil
                || YardletSystemNotice.parse(text) != nil
        }
        if !input.isHead, case let .user(text, _) = input.entries[0].content, input.harness == .claudeCode {
            let latest = input.entries.last(where: isMessage)
            let target = latest.flatMap { entry -> ConversationMessageTarget? in
                guard case let .user(text, _) = entry.content, entry.isUnsent != true else { return nil }
                return ConversationMessageTarget(entryID: entry.id, text: text)
            }
            if input.isLast, !isBusy, ClaudeBashMessage.parse(text) == nil, let target, !isHeartbeat(target.text) {
                actions.editLatest = target
            }
            if input.isLatestMessage, let target, !isHeartbeat(target.text) { actions.restoreFiles = target }
            if input.isLast, !isBusy { actions.canFork = true }
        }
        if input.isLast, !input.isHead, !isBusy, let last = input.entries.last,
           TranscriptRecoveryProjection.offersRetry(last.content, harness: input.harness) {
            actions.canRetry = true
        }
        if input.isLast, let status = input.status, case let .error(error)? = outcome, let entryID = error.entryID,
           let text = TranscriptRecoveryProjection.editableRequest(for: entryID, entries: input.entries, status: status),
           !isHeartbeat(text) {
            let words = SentContext.words(in: text)
            actions.editDraft = CodexComposerDraft(inputs: [.text(TaskMessage.parse(words)?.body ?? words)])
            actions.canEdit = true
        }
        return actions
    }

    private static func item(
        _ entry: TranscriptEntry,
        _ kind: ConversationItemKind,
        _ phase: ConversationItemPhase
    ) -> ConversationItem {
        ConversationItem(id: entry.id.uuidString, kind: kind, phase: phase, source: .transcript(entry),
                         recordedAt: entry.recordedAt)
    }

    private static func phase(of state: TranscriptActivityState) -> ConversationItemPhase {
        switch state {
        case .running: .running
        case .completed: .completed
        case .failed: .failed
        case .stopped: .stopped
        }
    }

    static func conversationRequest(
        _ request: PermissionRequest,
        state: TranscriptPermissionState,
        entry: TranscriptEntry
    ) -> ConversationRequest {
        var form: ConversationRequestForm? = switch request.structured {
        case let .questions(questions): .choices(questions)
        case let .plan(plan): .planReview(plan)
        case let .mcpForm(schema, order): (try? CodexMCPElicitationForm.parse(schema, order: order).get()).map { .mcpForm($0) }
        case nil: nil
        }
        let responses = state == .pending ? responses(for: request, form: form) : []
        if state != .pending, case .mcpForm = form { form = .mcpForm(CodexMCPElicitationForm(fields: [], recorded: [:])) }
        let requestState: ConversationRequestState = switch state {
        case .pending: .pending
        case .allowed: request.structured?.takesAnswer == true ? .answered : .allowed
        case .denied: .denied
        case .expired: .expired(message: nil)
        }
        return ConversationRequest(
            id: request.id,
            title: request.title,
            detail: request.detail,
            command: request.command,
            preview: request.preview,
            form: form,
            state: requestState,
            responses: responses,
            toolCallID: request.toolCallID,
            providerActions: request.actions,
            source: .transcript(entry)
        )
    }

    static func answeredQuestions(
        _ activity: HarnessActivity,
        asked request: PermissionRequest?,
        entry: TranscriptEntry
    ) -> ConversationRequest {
        let record = activity.answeredQuestions ?? HarnessAnsweredQuestions(questions: [], answers: [])
        var answers: [String: ConversationQuestionAnswer] = [:]
        for answer in record.answers {
            answers[answer.question] = ConversationQuestionAnswer(options: answer.selectedLabels, custom: answer.customAnswer)
        }
        return ConversationRequest(
            id: request?.id ?? activity.id,
            title: request?.title ?? L10n.string("Questions"),
            detail: request?.detail,
            form: .choices(record.questions),
            state: .answered,
            toolCallID: activity.id,
            recordedAnswers: answers,
            source: .transcript(entry)
        )
    }

    private static func responses(for request: PermissionRequest,
                                  form: ConversationRequestForm?) -> [ConversationRequestResponse] {
        switch request.structured {
        case .questions: ConversationRequestResponses.questions
        case .plan: ConversationRequestResponses.planReview
        case .mcpForm:
            if case let .mcpForm(parsed)? = form { ConversationRequestResponses.mcpForm(isEmpty: parsed.fields.isEmpty) } else {
                [.init(LocalizedText("Decline"), role: .destructive, route: .answer(.form(action: .decline)))]
            }
        case nil: ConversationRequestResponses.plain(providerActions: request.actions)
        }
    }

    private static func isRequest(_ entry: TranscriptEntry) -> Bool {
        entry.opensTurn
    }

    private static func isMessage(_ entry: TranscriptEntry) -> Bool {
        guard entry.origin == nil else { return false }
        if case let .user(text, _) = entry.content { return ClaudeBashMessage.parse(text) == nil }
        return false
    }

    private static func words(_ entry: TranscriptEntry) -> (text: String, isStreaming: Bool)? {
        switch entry.content {
        case let .assistant(text, isStreaming): (text, isStreaming)
        case let .reasoning(text, isStreaming) where entry.isProgressUpdate == true: (text, isStreaming)
        default: nil
        }
    }

    private static func isOutcome(_ entry: TranscriptEntry) -> Bool {
        switch entry.content {
        case .error, .usageLimit: true
        default: false
        }
    }

    private static func toolCallID(_ entry: TranscriptEntry) -> String? {
        switch entry.content {
        case let .activity(activity, _): activity.id
        case let .permission(request, _): request.toolCallID
        default: nil
        }
    }

    private static func isFolded(_ entry: TranscriptEntry, approved: Set<String>) -> Bool {
        guard case let .permission(request, .allowed) = entry.content, request.structured == nil,
              let toolCallID = request.toolCallID else { return false }
        return approved.contains(toolCallID)
    }
}

extension ConversationProjectionCache {
    func transcript(
        _ transcript: TranscriptTurns,
        harness: HarnessKind,
        status: SessionStatus,
        latestTurnIsComplete: Bool,
        latestTurnWasCutOff: Bool = false
    ) -> ConversationPresentation {
        let transcript = lastTranscript.map { transcript.keepingTurns(of: $0.transcript) } ?? transcript
        let connectorLabels = ConnectorToolLabels.shared.generation
        if let last = lastTranscript, last.harness == harness, last.status == status,
           last.latestTurnIsComplete == latestTurnIsComplete, last.latestTurnWasCutOff == latestTurnWasCutOff,
           last.connectorLabels == connectorLabels, last.transcript == transcript {
            return keptWhole(last.presentation)
        }
        let items = transcriptItems
        let presentation = TranscriptConversationProjection.presentation(
            from: transcript, harness: harness, status: status, latestTurnIsComplete: latestTurnIsComplete,
            latestTurnWasCutOff: latestTurnWasCutOff, requests: &transcriptRequests
        ) { inputs in
            turns(of: inputs, project: { TranscriptConversationProjection.turn($0, items: items) }, forgotten: items.forget)
        }
        lastTranscript = (transcript, harness, status, latestTurnIsComplete, latestTurnWasCutOff, connectorLabels,
                          presentation)
        return presentation
    }

    func transcript(
        _ entries: [TranscriptEntry],
        harness: HarnessKind,
        status: SessionStatus,
        latestTurnIsComplete: Bool,
        latestTurnWasCutOff: Bool = false
    ) -> ConversationPresentation {
        transcript(TranscriptTurns(entries), harness: harness, status: status,
                   latestTurnIsComplete: latestTurnIsComplete, latestTurnWasCutOff: latestTurnWasCutOff)
    }
}

final class TranscriptItemMemo {
    struct Entry {
        let entry: TranscriptEntry
        let harness: HarnessKind
        let isApproved: Bool
        let isPromptSlot: Bool
        let inHeartbeatTurn: Bool
        let askedRequest: PermissionRequest?
        let slot: Slot

        func matches(
            entry: TranscriptEntry,
            harness: HarnessKind,
            isApproved: Bool,
            isPromptSlot: Bool,
            inHeartbeatTurn: Bool,
            askedRequest: PermissionRequest?
        ) -> Bool {
            self.isApproved == isApproved && self.isPromptSlot == isPromptSlot
                && self.inHeartbeatTurn == inHeartbeatTurn && self.harness == harness
                && self.askedRequest == askedRequest && self.entry == entry
        }
    }

    enum Slot {
        case none
        case prompt(ConversationItem)
        case work(ConversationItem)
    }

    final class Turn {
        var entries: [UUID: Entry] = [:]
    }

    private var turns: [UUID: Turn] = [:]
    var projected = 0
    private var connectorLabels = ConnectorToolLabels.shared.generation

    func turn(for turnID: UUID) -> Turn {
        let labels = ConnectorToolLabels.shared.generation
        if labels != connectorLabels {
            connectorLabels = labels
            turns = [:]
        }
        if let existing = turns[turnID] { return existing }
        let created = Turn()
        turns[turnID] = created
        return created
    }

    func forget(_ turnIDs: [UUID]) {
        for id in turnIDs { turns[id] = nil }
    }
}

extension Array {
    func sharesStorage(with other: [Element]) -> Bool {
        count == other.count && withUnsafeBufferPointer { mine in
            other.withUnsafeBufferPointer { $0.baseAddress == mine.baseAddress }
        }
    }
}

extension TranscriptEntry {
    var opensTurn: Bool {
        if case .user = content { return joinsRunningTurn != true }
        return false
    }
}
