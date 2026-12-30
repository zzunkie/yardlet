import Foundation
import YardletRemote

extension RemoteHostModel {
    func offersRetry(in conversation: RemoteConversationModel, isEditing: Bool) -> Bool {
        looksConnected && showsRetry(in: conversation, isEditing: isEditing)
    }

    func showsRetry(in conversation: RemoteConversationModel, isEditing: Bool) -> Bool {
        showsNextSteps && task(conversation.taskID)?.running != true && conversation.queued.isEmpty && !isEditing
    }

    var showsNextSteps: Bool { nextSteps && connection != .removed && connection != .stopped }

    var nextStepsWait: String? { looksConnected && !isBehind ? nil : L10n.string("Available when reconnected") }

    func limitNotices(for conversation: RemoteConversationModel) -> TaskProviderNotices? {
        guard let limit = conversation.usageLimit else { return nil }
        let options = limit.options ?? []
        guard !options.isEmpty || bankedResets else { return nil }
        let taskID = conversation.taskID
        var notices = TaskProviderNotices()
        notices.canContinue = looksConnected && task(taskID)?.running != true
        if nextSteps, options.contains("resumeAfterReset") {
            notices.continueAfterReset = { [weak self] _ in
                self?.startTurn(taskID, .nextStep(taskID: taskID, turnID: limit.turnId, action: .resumeAfterReset))
            }
        }
        if bankedResets {
            notices.hostUsageReset = { [weak self] in await self?.response(to: .usageReset(taskID: taskID)).usageReset }
            notices.useHostUsageReset = { [weak self] token in
                await self?.response(to: .useUsageReset(taskID: taskID, token: token, confirmed: true)).usageReset
            }
        }
        if limit.autoContinue == true, let resetsAt = limit.resetsAt {
            notices.autoContinueResetsAt = Date(timeIntervalSince1970: TimeInterval(resetsAt) / 1000)
        }
        if options.contains("autoContinue") {
            notices.autoContinueRefusals = conversation.autoContinueRefusals
            notices.setAutoContinue = { [weak self, weak conversation] enabled, _ in
                self?.send(.setAutoContinue(taskID: taskID, enabled: enabled)) { conversation?.autoContinueRefusals += 1 }
            }
        }
        if options.contains("continueWithAccount") {
            notices.hostAccounts = { [weak self] in
                guard let self else { return [] }
                let response = await self.response(to: .limitAccounts(taskID: taskID))
                return (response.accounts ?? []).filter { $0.available == true }
                    .map { UsageLimitHostAccount(id: $0.id, name: $0.name, detail: $0.detail) }
            }
            notices.continueWithHostAccount = { [weak self] id in
                self?.startTurn(taskID, .continueWithAccount(taskID: taskID, accountID: id))
            }
        }
        return notices
    }

    @discardableResult
    func answerQuestion(_ reply: String, turnID: String, in taskID: String, whileWorking: Bool) -> Task<Bool, Never> {
        CodexUnsentReplies.shared.remove(reply)
        return Task {
            let isTaken = await perform(.nextStep(taskID: taskID, turnID: turnID,
                                                  action: whileWorking ? .answerWhileWorking : .answer, text: reply))
            if !isTaken { CodexUnsentReplies.shared.add(reply) }
            return isTaken
        }
    }

    func startTurn(_ taskID: String, _ request: RemoteRequest) {
        asks.ask("turn \(taskID)", mark: turnMark(taskID)) { [weak self] in await self?.perform(request) == true }
    }

    func isStartingTurn(_ taskID: String) -> Bool { asks.waits("turn \(taskID)", mark: turnMark(taskID)) }

    private func turnMark(_ taskID: String) -> String {
        task(taskID).map { "\($0.running) \($0.lastActivityAt)" } ?? ""
    }

    func askQueue(_ taskID: String, itemID: String?, _ work: @escaping @MainActor () async -> Bool) {
        asks.ask(Self.queueKey(taskID, itemID), mark: queueMark(taskID), work)
    }

    func isAskingQueue(_ taskID: String, itemID: String?) -> Bool {
        asks.waits(Self.queueKey(taskID, itemID), mark: queueMark(taskID))
    }

    private static func queueKey(_ taskID: String, _ itemID: String?) -> String { "queue \(taskID) \(itemID ?? "")" }

    private func queueMark(_ taskID: String) -> String {
        let rows = (conversations[taskID]?.queued ?? []).map { "\($0.id) \($0.queueFailed == true)" }
        return "\(composerStates[taskID]?.queuePaused == true) " + rows.joined(separator: ",")
    }

    func followUpPolicy(_ taskID: String) -> FollowUpPolicy {
        guard let task = task(taskID), task.steers == true,
              let policy = FollowUpPolicy(harness: HarnessKind(rawValue: task.harness), antigravitySteers: true)
        else { return .afterTurn }
        return policy
    }

    var preferredFollowUp: FollowUpMode { followUp == .queue ? .queue : .steer }
}

struct RemoteQueuedRow: Equatable {
    let chip: ComposerQueueChip
    let failed: Bool
    let retries: Bool
    let sendsNow: Bool
    let stopsAndSends: Bool
    let edits: Bool
    let removes: Bool

    init(_ item: RemoteItem, at index: Int, of count: Int, policy: FollowUpPolicy, extended: Bool) {
        failed = item.queueFailed == true
        let offered = item.options ?? []
        sendsNow = offered.contains("sendNow")
        stopsAndSends = offered.contains("stopAndSend")
        edits = extended && offered.contains("edit")
        removes = offered.contains("remove")
        retries = extended
        let send = sendsNow ? policy.sendLabel.map {
            ComposerQueueChip.Send(label: $0, icon: "arrow.turn.up.right", help: policy.sendHelp ?? $0)
        } : nil
        let stopAndSendLabel = stopsAndSends ? policy.stopAndSendLabel : nil
        chip = ComposerQueueChip(icon: failed ? "exclamationmark.circle" : "clock",
            status: failed ? L10n.string("Failed") : policy.pendingHelp, help: policy.pendingHelp,
            send: send, stopAndSend: stopAndSendLabel,
            showsStopAndSendInline: !failed && !policy.steers && stopAndSendLabel != nil,
            removeLabel: policy.removeLabel, canMoveUp: extended && offered.contains("moveUp") && index > 0,
            canMoveDown: extended && offered.contains("moveDown") && index + 1 < count)
    }
}
