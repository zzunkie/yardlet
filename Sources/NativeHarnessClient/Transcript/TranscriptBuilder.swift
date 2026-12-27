import Foundation

struct TranscriptBuilder: Sendable {
    private var list = TranscriptEntryList()
    var entries: [TranscriptEntry] { list.elements }
    var pendingPermissionEntries: [TranscriptEntry] { list.pendingPermissionIndices.map { list[$0] } }
    var runningActivityEntries: [TranscriptEntry] { list.runningActivityIndices.map { list[$0] } }
    var hasUnpublishedChange: Bool { list.hasUntakenChange }
    private var currentAssistantEntryID: UUID?
    private var currentReasoningEntryID: UUID?
    private var streamedAssistantIDs: [UUID] = []
    private var streamedReasoningIDs: [UUID] = []
    private var entryLimit = 500

    static let maximumEntryLimit = 200_000

    init(entries: [TranscriptEntry] = [], limit: Int = 500) {
        entryLimit = min(max(1, limit), Self.maximumEntryLimit)
        list = TranscriptEntryList(Array(entries.suffix(entryLimit)).compactMap { entry in
            var restored = entry
            switch restored.content {
            case let .assistant(text, _):
                restored.content = .assistant(text: text, isStreaming: false)
            case let .reasoning(text, _):
                restored.content = .reasoning(text: text, isStreaming: false)
            case .activity(_, .running), .permission(_, .pending):
                return nil
            case let .compaction(compaction) where compaction.phase == .started:
                return nil
            default:
                break
            }
            return restored
        })
    }

    @discardableResult
    mutating func appendUser(
        _ text: String, images: [TranscriptImageAttachment] = [], joinsRunningTurn: Bool = false,
        origin: TranscriptRequestOrigin? = nil
    ) -> UUID {
        finishStreamingBlocks()
        let entry = TranscriptEntry(content: .user(text: text, images: images.isEmpty ? nil : images),
                                    joinsRunningTurn: joinsRunningTurn ? true : nil, origin: origin)
        list.append(entry)
        trimIfNeeded()
        return entry.id
    }

    mutating func replaceEntries(before id: UUID, with earlier: [TranscriptEntry]) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        replaceEntries(upTo: index, with: earlier)
    }

    mutating func replaceEntries(through id: UUID, with earlier: [TranscriptEntry]) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        replaceEntries(upTo: index + 1, with: earlier)
    }

    private mutating func replaceEntries(upTo index: Int, with earlier: [TranscriptEntry]) {
        let removedIDs = Set(entries[..<index].map(\.id))
        let room = max(0, entryLimit - (entries.count - index))
        let settled = TranscriptBuilder(entries: earlier, limit: entryLimit).entries
        list.replaceSubrange(0..<index, with: settled.suffix(room))
        if let currentAssistantEntryID, removedIDs.contains(currentAssistantEntryID) {
            self.currentAssistantEntryID = nil
        }
        if let currentReasoningEntryID, removedIDs.contains(currentReasoningEntryID) {
            self.currentReasoningEntryID = nil
        }
    }

    mutating func takeChange() -> TranscriptChange {
        list.takeChange()
    }

    mutating func raiseLimit(to limit: Int) {
        entryLimit = max(entryLimit, min(limit, Self.maximumEntryLimit))
    }

    mutating func removeUnstartedMessage(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }), case .user = entries[index].content else { return }
        list.remove(at: index)
    }

    mutating func markUnsent(_ id: UUID?) {
        guard let index = id == nil ? entries.indices.last : entries.lastIndex(where: { $0.id == id }) else { return }
        list[index].isUnsent = true
    }

    mutating func removeUnsentRequest(_ id: UUID) {
        guard let index = entries.lastIndex(where: { $0.id == id }), entries[index].isUnsent == true else { return }
        while entries.count > index + 1, let last = entries.last, case .error = last.content { list.remove(at: entries.count - 1) }
        removeUnstartedMessage(id)
    }

    mutating func removeReasonsForUnsentMessages() {
        while let last = entries.last, last.isUnsent == true, case .error = last.content { list.remove(at: entries.count - 1) }
    }

    mutating func replaceUserText(of id: UUID, with text: String) {
        guard let index = entries.lastIndex(where: { $0.id == id }),
              case let .user(_, images) = entries[index].content else { return }
        list[index].content = .user(text: text, images: images)
    }

    mutating func settleRequest(of id: UUID, as request: TranscriptEntry) {
        guard let index = entries.lastIndex(where: { $0.id == id }), case .user = entries[index].content,
              case .user = request.content else { return }
        list[index].content = request.content
        list[index].origin = request.origin
    }

    mutating func apply(_ payload: HarnessEventPayload) {
        switch payload {
        case let .assistantDelta(delta):
            appendAssistantDelta(delta)

        case let .assistantMessageCompleted(text):
            completeAssistant(with: text)

        case let .reasoningDelta(delta):
            appendReasoningDelta(delta)

        case let .reasoningCompleted(text):
            completeReasoning(with: text)

        case let .progressUpdateCompleted(text):
            completeReasoning(with: text, isProgressUpdate: true)

        case let .activityStarted(activity), let .activityUpdated(activity):
            if !showsActivity(activity.id), activity.subtask?.isSubagentWork != true { finishStreamingBlocks() }
            upsertActivity(activity, state: .running)

        case let .activityCompleted(activity):
            if !showsActivity(activity.id), activity.subtask?.isSubagentWork != true { finishStreamingBlocks() }
            let state: TranscriptActivityState = switch activity.outcome {
            case .failed: .failed
            case .stopped: .stopped
            case nil: .completed
            }
            upsertActivity(activity, state: state)

        case let .permissionRequested(request):
            finishStreamingBlocks()
            list.append(
                TranscriptEntry(content: .permission(request, state: .pending))
            )

        case let .permissionExpired(requestID):
            for index in list.pendingPermissionIndices {
                if let request = list[index].pendingPermission, request.id == requestID {
                    list[index].content = .permission(request, state: .expired)
                }
            }

        case let .planUpdated(plan):
            finishStreamingBlocks()
            upsertPlan(plan)

        case .turnStopped:
            markTurnStopped(at: Date())

        case .turnCompleted:
            endTurn()
            expirePendingPermissions()
            finishRunningCompaction(as: .completed)

        case let .error(message, recoverable, transient):
            endTurn()
            finishRunningCompaction(as: .failed)
            list.append(
                TranscriptEntry(content: .error(message: message, recoverable: recoverable, transient: transient))
            )

        case let .usageLimitReached(limit):
            endTurn()
            finishRunningCompaction(as: .failed)
            upsertUsageLimit(limit)

        case let .contextCompaction(compaction):
            finishStreamingBlocks()
            applyCompaction(compaction)

        case .sessionStarted, .sessionStatusChanged, .usageUpdated, .providerCapabilitiesChanged,
             .rateLimitUpdated, .providerRetrying, .followUpDelivery, .nextMessageSuggestion, .providerStartedTurn,
             .turnCutOff:
            break
        }
        trimIfNeeded()
    }

    mutating func markTurnStopped(at date: Date) {
        if let last = entries.indices.last { list[last].turnStoppedAt = date }
    }

    mutating func endRuntime() {
        finishStreamingBlocks()
        forgetStreamedEntries()
        completeRunningActivities(includingBackground: true)
        expirePendingPermissions()
        finishRunningCompaction(as: .failed)
    }

    private mutating func endTurn() {
        finishStreamingBlocks()
        forgetStreamedEntries()
        completeRunningActivities(includingBackground: false)
    }

    private mutating func upsertUsageLimit(_ limit: HarnessRateLimit) {
        guard let last = entries.indices.last,
              case let .usageLimit(existing) = entries[last].content else {
            list.append(TranscriptEntry(content: .usageLimit(limit)))
            return
        }
        var merged = limit
        merged.window = limit.window ?? existing.window
        merged.model = limit.model ?? existing.model
        merged.resetsAt = limit.resetsAt ?? existing.resetsAt
        merged.usedFraction = limit.usedFraction ?? existing.usedFraction
        merged.message = limit.message ?? existing.message
        if merged.windows.isEmpty { merged.windows = existing.windows }
        list[last].content = .usageLimit(merged)
    }

    private mutating func applyCompaction(_ update: HarnessContextCompaction) {
        if update.phase == .failed {
            var request = entries.count - 1
            if case let .compaction(previous) = entries.last?.content, previous.phase == .started { request -= 1 }
            if request >= 0, entries[request].opensTurn, entries[request].origin == nil,
               case .user(ClaudeLocalCommand.compactName, nil) = entries[request].content {
                var opener = entries[request]
                opener.content = .user(text: "", images: nil)
                opener.origin = .provider
                list[request] = opener
            }
        }
        let index = entries.lastIndex { entry in
            if case .compaction = entry.content { return true }
            return false
        }
        guard let index, case let .compaction(existing) = entries[index].content else {
            list.append(TranscriptEntry(content: .compaction(update)))
            return
        }
        let isSameTurn = !entries[(index + 1)...].contains { entry in
            if case .user = entry.content { return true }
            return false
        }
        switch update.phase {
        case .started:
            guard existing.phase != .started else { return }
            list.append(TranscriptEntry(content: .compaction(update)))
        case .completed, .failed:
            guard existing.phase == .started || (isSameTurn && existing.phase == update.phase) else {
                list.append(TranscriptEntry(content: .compaction(update)))
                return
            }
            var settled = existing
            settled.phase = update.phase
            settled.tokensBefore = update.tokensBefore ?? existing.tokensBefore
            settled.tokensAfter = update.tokensAfter ?? existing.tokensAfter
            settled.message = update.message ?? existing.message
            settled.whileIdle = update.whileIdle ?? existing.whileIdle
            settled.providerID = update.providerID ?? existing.providerID
            list[index].content = .compaction(settled)
        }
    }

    private mutating func finishRunningCompaction(as phase: HarnessContextCompaction.Phase) {
        for index in list.runningCompactionIndices {
            guard case var .compaction(compaction) = list[index].content else { continue }
            compaction.phase = phase
            list[index].content = .compaction(compaction)
        }
    }

    private mutating func expirePendingPermissions() {
        for index in list.pendingPermissionIndices {
            if let request = list[index].pendingPermission {
                list[index].content = .permission(request, state: .expired)
            }
        }
    }

    mutating func resolvePermission(id: String, decision: PermissionDecision) {
        guard let index = list.pendingPermissionIndices.reversed().first(where: { list[$0].pendingPermission?.id == id }),
              let request = list[index].pendingPermission else { return }
        list[index].content = .permission(
            request,
            state: decision == .allow ? .allowed : .denied
        )
    }

    private mutating func appendAssistantDelta(_ delta: String) {
        guard !delta.isEmpty else { return }
        finishReasoningIfNeeded()
        if let currentAssistantEntryID,
           let index = entries.lastIndex(where: { $0.id == currentAssistantEntryID }),
           case let .assistant(text, _) = entries[index].content {
            list[index].content = .assistant(text: text + delta, isStreaming: true)
        } else {
            let entry = TranscriptEntry(content: .assistant(text: delta, isStreaming: true))
            currentAssistantEntryID = entry.id
            streamedAssistantIDs.append(entry.id)
            list.append(entry)
        }
    }

    private mutating func completeAssistant(with text: String) {
        finishReasoningIfNeeded()
        if completeStreamed(streamedAssistantIDs, with: text, as: { .assistant(text: $0, isStreaming: false) }) != nil {
        } else if let currentAssistantEntryID,
           let index = entries.lastIndex(where: { $0.id == currentAssistantEntryID }) {
            list[index].content = .assistant(text: text, isStreaming: false)
        } else if !text.isEmpty {
            list.append(
                TranscriptEntry(content: .assistant(text: text, isStreaming: false))
            )
        }
        currentAssistantEntryID = nil
        streamedAssistantIDs.removeAll()
    }

    private mutating func completeStreamed(
        _ ids: [UUID], with text: String, as content: (String) -> TranscriptEntryContent
    ) -> UUID? {
        let streamed: [(id: UUID, text: String)] = ids.compactMap { id in
            guard let index = entries.lastIndex(where: { $0.id == id }) else { return nil }
            switch entries[index].content {
            case let .assistant(text, _), let .reasoning(text, _): return (id, text)
            default: return nil
            }
        }
        for start in streamed.indices {
            let part = streamed[start...].map(\.text).joined()
            guard !part.isEmpty, text.unicodeScalars.starts(with: part.unicodeScalars) else { continue }
            let first = streamed[start].id
            if let index = entries.lastIndex(where: { $0.id == first }) {
                list[index].content = content(text)
            }
            for (id, _) in streamed[(start + 1)...] {
                if let index = entries.lastIndex(where: { $0.id == id }) { list.remove(at: index) }
            }
            return first
        }
        return nil
    }

    private mutating func forgetStreamedEntries() {
        streamedAssistantIDs.removeAll()
        streamedReasoningIDs.removeAll()
    }

    private func showsActivity(_ id: String) -> Bool {
        list.lastActivityIndex(of: id) != nil
    }

    private mutating func finishStreamingBlocks() {
        finishAssistantIfNeeded()
        finishReasoningIfNeeded()
    }

    private mutating func appendReasoningDelta(_ delta: String) {
        guard !delta.isEmpty else { return }
        finishAssistantIfNeeded()
        if let currentReasoningEntryID,
           let index = entries.lastIndex(where: { $0.id == currentReasoningEntryID }),
           case let .reasoning(text, _) = entries[index].content {
            list[index].content = .reasoning(text: text + delta, isStreaming: true)
        } else {
            let entry = TranscriptEntry(content: .reasoning(text: delta, isStreaming: true))
            currentReasoningEntryID = entry.id
            streamedReasoningIDs.append(entry.id)
            list.append(entry)
        }
    }

    private mutating func completeReasoning(with text: String, isProgressUpdate: Bool = false) {
        finishAssistantIfNeeded()
        var completed = completeStreamed(streamedReasoningIDs, with: text, as: { .reasoning(text: $0, isStreaming: false) })
        if completed != nil {
        } else if let currentReasoningEntryID,
           let index = entries.lastIndex(where: { $0.id == currentReasoningEntryID }) {
            list[index].content = .reasoning(text: text, isStreaming: false)
            completed = currentReasoningEntryID
        } else if !text.isEmpty {
            let entry = TranscriptEntry(content: .reasoning(text: text, isStreaming: false))
            list.append(entry)
            completed = entry.id
        }
        if isProgressUpdate, let completed, let index = entries.lastIndex(where: { $0.id == completed }) {
            list[index].isProgressUpdate = true
        }
        currentReasoningEntryID = nil
        streamedReasoningIDs.removeAll()
    }

    private mutating func finishReasoningIfNeeded() {
        guard let currentReasoningEntryID,
              let index = entries.lastIndex(where: { $0.id == currentReasoningEntryID }),
              case let .reasoning(text, _) = entries[index].content else {
            self.currentReasoningEntryID = nil
            return
        }
        list[index].content = .reasoning(text: text, isStreaming: false)
        self.currentReasoningEntryID = nil
    }

    private mutating func finishAssistantIfNeeded() {
        guard let currentAssistantEntryID,
              let index = entries.lastIndex(where: { $0.id == currentAssistantEntryID }),
              case let .assistant(text, _) = entries[index].content else {
            self.currentAssistantEntryID = nil
            return
        }
        list[index].content = .assistant(text: text, isStreaming: false)
        self.currentAssistantEntryID = nil
    }

    private mutating func completeRunningActivities(includingBackground: Bool) {
        for index in list.runningActivityIndices {
            guard case let .activity(activity, _) = list[index].content else { continue }
            guard includingBackground || activity.isBackground != true else { continue }
            list[index].content = .activity(activity, state: .stopped)
        }
    }

    private mutating func upsertActivity(
        _ activity: HarnessActivity,
        state: TranscriptActivityState
    ) {
        if let index = list.lastActivityIndex(of: activity.id) {
            guard case let .activity(existing, _) = list[index].content else { return }
            list[index].content = .activity(
                Self.merging(existing, with: activity),
                state: state
            )
        } else {
            list.append(TranscriptEntry(content: .activity(activity, state: state)))
        }
    }

    static func merging(
        _ existing: HarnessActivity,
        with update: HarnessActivity
    ) -> HarnessActivity {
        HarnessActivity(
            id: update.id,
            kind: update.kind,
            title: update.title,
            detail: update.detail ?? existing.detail,
            outcome: update.outcome,
            input: update.input ?? existing.input,
            output: update.output ?? existing.output,
            diff: update.diff ?? existing.diff,
            additionalDiffs: update.diff == nil ? existing.additionalDiffs : update.additionalDiffs,
            isBackground: update.isBackground ?? existing.isBackground,
            subtask: update.subtask ?? existing.subtask,
            answeredQuestions: update.answeredQuestions ?? existing.answeredQuestions,
            images: update.images ?? existing.images
        )
    }

    private mutating func upsertPlan(_ plan: String) {
        let latest = entries.lastIndex { entry in
            switch entry.content {
            case .user, .plan: true
            default: false
            }
        }
        if let latest, case .plan = entries[latest].content {
            list[latest].content = .plan(plan)
        } else {
            list.append(TranscriptEntry(content: .plan(plan)))
        }
    }

    private mutating func trimIfNeeded() {
        let limit = entryLimit
        guard entries.count > limit else { return }
        let overflow = entries.count - limit
        let removedIDs = Set(entries.prefix(overflow).map(\.id))
        list.removeFirst(overflow)
        if let currentAssistantEntryID, removedIDs.contains(currentAssistantEntryID) {
            self.currentAssistantEntryID = nil
        }
        if let currentReasoningEntryID, removedIDs.contains(currentReasoningEntryID) {
            self.currentReasoningEntryID = nil
        }
    }
}
