import Foundation
import Observation

@MainActor
@Observable
final class TaskContinuationCoordinator {
    @ObservationIgnored weak var model: AppModel?

    private(set) var usageLimitAutoContinue: [UUID: UsageLimitAutoContinue] = [:]
    var usageLimitSwitchErrorBySessionID: [UUID: String] = [:]
    @ObservationIgnored private var usageLimitAutoContinueTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var usageLimitAutoContinuePreferenceObserver: (any NSObjectProtocol)?
    @ObservationIgnored var usageLimitAutoContinueHandedOver: [UUID: UsageLimitAutoContinue] = [:]
    @ObservationIgnored var usageLimitResumeGrace: Duration = .seconds(10)
    private(set) var restartResumeNoticeSessionIDs = Set<UUID>()
    @ObservationIgnored private var restartResumesWhenOpened: [UUID: Date] = [:]
    @ObservationIgnored private(set) var restartResumeLine = RestartResumeLine()
    @ObservationIgnored private(set) var restartResumesAwaitingWork = Set<UUID>()
    @ObservationIgnored private var restartResumeStartWaits: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var continuesRestartResumeLine = false
    @ObservationIgnored private var restartResumesToContinue: [UUID: RestartResumeRecord.Entry] = [:] {
        didSet { restartRecordMayHaveChanged() }
    }
    @ObservationIgnored private var keepsRestartRecordCurrent = false
    @ObservationIgnored private var hasReadRestartRecord = false
    @ObservationIgnored private var restartRecordWrite: Task<Void, Never>?
    @ObservationIgnored var restartRecordDelay: Duration = .seconds(1)
    @ObservationIgnored private(set) var sessionJobRelaunches = Set<UUID>()
    @ObservationIgnored var retryingSessionIDs = Set<UUID>()
    @ObservationIgnored var startLooks = TaskStartLooks()
    @ObservationIgnored private var sessionJobScan: Task<[UUID], Never>?
    private(set) var restartQuestions: [UUID: ConversationRequest] = [:]
    private(set) var isNetworkAvailable = true
    @ObservationIgnored var resolvesHost: (@Sendable (String) async -> Bool)?
    private(set) var connectionResumes: [UUID: ConnectionResume] = [:]
    @ObservationIgnored private var connectionResumeWaits: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var connectionResumeSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    @ObservationIgnored var restartResumeSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    @ObservationIgnored var unseenRestartResumes: [UUID: Int] = [:] {
        didSet { restartRecordMayHaveChanged() }
    }
    @ObservationIgnored var stoppedByPerson = Set<UUID>() {
        didSet { restartRecordMayHaveChanged() }
    }
    @ObservationIgnored var stoppedTurns = Set<UUID>()
    @ObservationIgnored var unstartedByStop = Set<UUID>()
    @ObservationIgnored var switchChecks: [UUID: Task<SwitchDeliveryVerdict?, Never>] = [:]
    @ObservationIgnored var startingShellOutput = Set<UUID>() {
        didSet { if startingShellOutput != oldValue { restartRecordMayHaveChanged() } }
    }
    var contextLimitRestarts: [UUID: String] = [:]
    private(set) var accountSwitchesAfterTurn: [UUID: ProviderConnection] = [:]
    @ObservationIgnored private var switchingAfterTurn = Set<UUID>()
    @ObservationIgnored private(set) var accountMoveLooks = 0
    @ObservationIgnored private(set) var automaticAccountMoves: [UUID: AutomaticAccountMove] = [:]
    @ObservationIgnored var declinedAccountMoves = Set<UUID>()
    private(set) var accountMoveHolds: [UUID: AccountMoveHold] = [:]
    @ObservationIgnored var accountMoveClock: () -> Date = { Date() }

    func removeSession(_ id: UUID) {
        personActed(on: id)
        cancelUsageLimitAutoContinue(for: id)
        usageLimitAutoContinueHandedOver.removeValue(forKey: id)
        usageLimitSwitchErrorBySessionID.removeValue(forKey: id)
        accountSwitchesAfterTurn.removeValue(forKey: id)
        stoppedTurns.remove(id)
        switchChecks.removeValue(forKey: id)
        automaticAccountMoves.removeValue(forKey: id)
        declinedAccountMoves.remove(id)
        forgetAccountMoveHold(id)
        model?.taskMayHaveSettled(id)
        contextLimitRestarts.removeValue(forKey: id)
    }

    func shutdown() {
        stopKeepingRestartRecord()
        restartResumeLine = RestartResumeLine()
        sessionJobScan?.cancel()
        sessionJobRelaunches.removeAll()
        restartResumeStartWaits.values.forEach { $0.cancel() }
        restartResumeStartWaits.removeAll()
        usageLimitAutoContinueTasks.values.forEach { $0.cancel() }
        usageLimitAutoContinueTasks.removeAll()
        connectionResumeWaits.values.forEach { $0.cancel() }
        connectionResumeWaits.removeAll()
    }

    func continuesCutOffTurn(_ id: UUID) -> Bool {
        restartResumesToContinue[id] != nil || restartResumesWhenOpened[id] != nil
            || restartResumeLine.waiting.contains(id) || restartResumeLine.starting.contains(id)
            || connectionResumes[id] != nil
    }

    func awaitsRestartContinuation(_ id: UUID) -> Bool {
        restartResumesToContinue[id] != nil
    }

    func chooseAccount(_ connection: ProviderConnection, for session: SessionRecord) async {
        guard let model, let current = model.store.sessions.first(where: { $0.id == session.id }) else { return }
        automaticAccountMoves.removeValue(forKey: current.id)
        model.forgetAccountRefusal(in: current.id)
        let working = AppModel.isWorking(current)
        guard working || !model.settlesForAccountMove(current) else {
            cancelAccountSwitchAfterTurn(for: current.id)
            if let refusal = await model.switchAccount(to: connection, for: current) {
                model.showAccountRefusal(refusal, in: current.id)
            }
            return
        }
        guard TaskAccountSwitch.binding(for: connection) != current.connection else {
            cancelAccountSwitchAfterTurn(for: current.id)
            return
        }
        guard TaskAccountSwitch.allows(connection, for: current, defaultHome: model.connections.codexDefaultHome,
                                       environment: model.connections.defaultLoginEnvironment) else { return }
        accountSwitchesAfterTurn[current.id] = connection
        if !working { switchAccountAfterTurn(current.id) }
    }

    func moveAutomatically(_ id: UUID, to connection: ProviderConnection, as move: AutomaticAccountMove) {
        guard let model, accountSwitchesAfterTurn[id] == nil,
              !(model.store.sessions.first { $0.id == id }.map { model.isHeld($0, by: TaskBlocker.holdingOffRuntimeUse) } ?? false) else { return }
        accountSwitchesAfterTurn[id] = connection
        automaticAccountMoves[id] = move
        switchAccountAfterTurn(id)
    }

    func cancelAccountSwitchAfterTurn(for sessionID: UUID, declined: Bool = true) {
        guard let model, accountSwitchesAfterTurn.removeValue(forKey: sessionID) != nil else { return }
        if automaticAccountMoves.removeValue(forKey: sessionID) != nil, declined {
            declinedAccountMoves.insert(sessionID)
        }
        forgetAccountMoveHold(sessionID)
        model.taskMayHaveSettled(sessionID)
        if !model.isRunning(sessionID) { model.scheduleFollowUpDrain(for: sessionID) }
        model.scheduleShellDelivery(for: sessionID)
    }

    func callOffAutomaticAccountMove(for id: UUID) -> Bool {
        guard automaticAccountMoves.removeValue(forKey: id) != nil else { return false }
        accountSwitchesAfterTurn.removeValue(forKey: id)
        forgetAccountMoveHold(id)
        model?.taskMayHaveSettled(id)
        return true
    }

    private func forgetAccountMoveHold(_ id: UUID) {
        if accountMoveHolds[id] != nil { accountMoveHolds.removeValue(forKey: id) }
    }

    func holdUntilAccountMoves(_ input: HarnessUserInput, for id: UUID) -> Bool {
        guard let model, accountSwitchesAfterTurn[id] != nil else { return false }
        model.followUps.append(QueuedFollowUp(draft: CodexComposerDraft(input)), to: id)
        return true
    }

    func switchAccountAfterTurn(_ id: UUID) {
        guard let model, accountSwitchesAfterTurn[id] != nil else { return }
        guard switchingAfterTurn.insert(id).inserted else {
            model.taskMayHaveSettled(id)
            return
        }
        Task {
            defer {
                switchingAfterTurn.remove(id)
                forgetAccountMoveHold(id)
            }
            while let target = accountSwitchesAfterTurn[id] {
                accountMoveLooks += 1
                let look = ContinuousClock.now
                guard let task = model.store.sessions.first(where: { $0.id == id }) else {
                    accountSwitchesAfterTurn.removeValue(forKey: id)
                    return
                }
                guard !AppModel.isWorking(task) else { return }
                if automaticAccountMoves[id].map({ !model.automaticAccountMoveHolds($0, for: task) }) ?? false {
                    cancelAccountSwitchAfterTurn(for: id, declined: false)
                    return
                }
                guard let blocker = model.accountMoveBlocker(of: task, heldMessagesGoAfter: true) else {
                    accountSwitchesAfterTurn.removeValue(forKey: id)
                    await completeAccountSwitch(task, to: target, automatic: automaticAccountMoves.removeValue(forKey: id))
                    return
                }
                let owner: AccountMoveHold.Owner = automaticAccountMoves[id] == nil ? .person : .yardlet
                let now = accountMoveClock()
                let since = accountMoveHolds[id].flatMap { $0.owner == owner ? $0.since : nil } ?? now
                let hold = AccountMoveHold(owner: owner, waitsFor: blocker, since: since)
                if let deadline = hold.deadline, now >= deadline {
                    cancelAccountSwitchAfterTurn(for: id)
                    return
                }
                if accountMoveHolds[id] != hold { accountMoveHolds[id] = hold }
                await model.taskWaits.wait(for: [id], since: look, spacing: model.taskWaitTiming.moveSpacing,
                                           fallback: model.taskWaitTiming.moveFallback)
            }
        }
    }

    private func completeAccountSwitch(_ task: SessionRecord, to target: ProviderConnection,
                                       automatic: AutomaticAccountMove? = nil) async {
        guard let model else { return }
        let target = model.connections.connections.first { $0.id == target.id } ?? target
        var refusal: String?
        if TaskAccountSwitch.allows(target, for: task, defaultHome: model.connections.codexDefaultHome,
                                    environment: model.connections.defaultLoginEnvironment) {
            refusal = await model.switchAccount(to: target, for: task)
        } else {
            let reason = task.harness == .codex ? ProviderConnectionError.invalidBinding.localizedDescription : L10n.format(
                "%@ no longer shares this task's conversation history, so the task stays on its account.",
                model.accountChoice(harness: task.harness, connection: TaskAccountSwitch.binding(for: target)).title)
            model.errorBySessionID[task.id] = reason
            refusal = reason
        }
        let moved = model.store.sessions.contains { $0.id == task.id && $0.connection == TaskAccountSwitch.binding(for: target) }
        if let automatic, moved {
            await model.finishAutomaticAccountMove(automatic, of: task.id)
        } else if !moved, automatic == nil {
            model.followUps.pause(task.id)
            if let refusal { model.showAccountRefusal(refusal, in: task.id) }
        } else if !moved, let limit = model.planLimit(for: task) {
            declinedAccountMoves.insert(task.id)
            model.reportTaskError(limit.message, in: task.id)
        }
        model.scheduleFollowUpDrain(for: task.id)
        model.scheduleShellDelivery(for: task.id)
    }

    func chooseContextLimit(_ value: String, for session: SessionRecord) async {
        guard let model, let current = model.store.sessions.first(where: { $0.id == session.id }),
              current.harness == .claudeCode, !model.store.isTemporary(current.id) else { return }
        let isDefault = value == ClaudeLaunchOption.defaultContextLimit
        guard isDefault || ClaudeLaunchOption.contextLimitTokens(value) != nil else { return }
        let saved = current.providerOptions[ClaudeLaunchOption.contextLimit] ?? ClaudeLaunchOption.defaultContextLimit
        guard value != saved else { return }
        do {
            if isDefault {
                try await model.store.removeProviderOption(id: current.id, optionID: ClaudeLaunchOption.contextLimit)
            } else {
                try await model.store.updateProviderOption(id: current.id, optionID: ClaudeLaunchOption.contextLimit, value: value)
            }
        } catch {
            model.updateProviderActionError(error, for: current.id)
            return
        }
        guard model.handlesBySessionID[current.id] != nil else { return }
        let running = contextLimitRestarts[current.id] ?? saved
        contextLimitRestarts[current.id] = value == running ? nil : running
        await restartForContextLimit(current.id)
    }

    func restartForContextLimit(_ id: UUID) async {
        guard let model, contextLimitRestarts[id] != nil else { return }
        guard model.handlesBySessionID[id] != nil else {
            contextLimitRestarts[id] = nil
            return
        }
        guard let task = model.store.sessions.first(where: { $0.id == id }),
              model.settlesForAccountMove(task), model.beginAccountSwitch(of: id) else { return }
        defer { model.endAccountSwitch(of: id) }
        contextLimitRestarts[id] = nil
        await model.detachRuntime(of: id, reason: .contextLimit)?.value
        guard let current = model.store.sessions.first(where: { $0.id == id }) else { return }
        do { try await model.attach(current, resumesExistingSession: current.providerSessionID != nil) }
        catch { model.errorBySessionID[id] = error.localizedDescription }
    }

    func continueWithAccount(_ connection: ProviderConnection, for session: SessionRecord, afterPaymentRefusal: Bool = false) async {
        guard let model else { return }
        if afterPaymentRefusal {
            guard model.connections.snapshot(for: session.harness,
                  connection: TaskAccountSwitch.binding(for: connection))?.state == .signedIn,
                  !model.connections.isMovingAway(connection) else { return }
        }
        usageLimitSwitchErrorBySessionID.removeValue(forKey: session.id)
        model.errorBySessionID.removeValue(forKey: session.id)
        await model.switchAccount(to: connection, for: session)
        guard let updated = model.store.sessions.first(where: { $0.id == session.id }),
              updated.connection == TaskAccountSwitch.binding(for: connection), model.handlesBySessionID[updated.id] != nil,
              model.errorBySessionID[updated.id] == nil else {
            if let message = model.errorBySessionID[session.id] { usageLimitSwitchErrorBySessionID[session.id] = message }
            return
        }
        let notice: YardletSystemNotice = afterPaymentRefusal ? .switchedAccount : .usageLimitSwitchedAccount
        await model.send(HarnessUserInput(notice), to: updated)
    }

    func setUsageLimitAutoContinue(_ enabled: Bool, resetsAt: Date, armedBy: UsageLimitAutoContinue.ArmedBy? = nil,
                                   for session: SessionRecord) {
        guard let model else { return }
        cancelUsageLimitAutoContinue(for: session.id)
        guard enabled, let current = model.store.sessions.first(where: { $0.id == session.id }),
              current.harness == .claudeCode else {
            model.scheduleFollowUpDrain(for: session.id)
            return
        }
        arm(UsageLimitAutoContinue(resetsAt: resetsAt, providerSessionID: current.providerSessionID,
            connection: current.connection, armedBy: armedBy), for: current.id)
    }

    func armAtUsageLimit(_ limit: HarnessRateLimit, for id: UUID) {
        guard let model, let resetsAt = limit.resetsAt, resetsAt > Date(), !stoppedByPerson.contains(id),
              usageLimitAutoContinue[id]?.waits(for: resetsAt) != true,
              let session = model.store.sessions.first(where: { $0.id == id }),
              session.harness == .claudeCode else { return }
        let settingArms = UsageLimitAutoContinuePreference.isOn(in: model.preferences)
        if let previous = usageLimitAutoContinueHandedOver.removeValue(forKey: id),
           settingArms || previous.armedBy != .setting {
            setUsageLimitAutoContinue(true, resetsAt: resetsAt, armedBy: previous.armedBy, for: session)
        } else if settingArms, resetsAt.timeIntervalSinceNow <= UsageLimitAutoContinuePreference.horizon {
            setUsageLimitAutoContinue(true, resetsAt: resetsAt, armedBy: .setting, for: session)
        }
    }

    func handOverUsageLimitAutoContinue(for sessionID: UUID) {
        if let armed = usageLimitAutoContinue[sessionID] { usageLimitAutoContinueHandedOver[sessionID] = armed }
        cancelUsageLimitAutoContinue(for: sessionID)
    }

    func takeBackUsageLimitAutoContinue(for id: UUID) {
        guard let model, let armed = usageLimitAutoContinueHandedOver[id], armed.resetsAt > Date(),
              let session = model.store.sessions.first(where: { $0.id == id }),
              session.providerSessionID == armed.providerSessionID, session.connection == armed.connection,
              case let .usageLimit(limit)? = UsageLimitContinuation.card(in: model.heldTranscript(of: id) ?? [])?.content,
              armed.waits(for: limit.resetsAt) else { return }
        usageLimitAutoContinueHandedOver.removeValue(forKey: id)
        setUsageLimitAutoContinue(true, resetsAt: armed.resetsAt, armedBy: armed.armedBy, for: session)
    }

    func usageLimitHold(of id: UUID) -> Date? {
        guard let resetsAt = usageLimitAutoContinue[id]?.resetsAt, resetsAt > Date(),
              case .claudeCode? = model?.store.session(id)?.harness else { return nil }
        return resetsAt
    }

    func holdUntilUsageLimitResets(_ input: HarnessUserInput, for id: UUID) -> Date? {
        guard let model, let resetsAt = usageLimitHold(of: id) else { return nil }
        model.followUps.append(QueuedFollowUp(draft: CodexComposerDraft(input)), to: id)
        return resetsAt
    }

    private func followUsageLimitAutoContinuePreference() {
        guard let model, usageLimitAutoContinuePreferenceObserver == nil else { return }
        nonisolated(unsafe) let watched = model.preferences
        usageLimitAutoContinuePreferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: model.preferences, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !UsageLimitAutoContinuePreference.isOn(in: watched) else { return }
                for (id, armed) in self.usageLimitAutoContinue where armed.armedBy == .setting {
                    self.cancelUsageLimitAutoContinue(for: id)
                    self.model?.scheduleFollowUpDrain(for: id)
                }
            }
        }
    }

    private func arm(_ armed: UsageLimitAutoContinue, for sessionID: UUID) {
        usageLimitAutoContinue[sessionID] = armed
        saveUsageLimitAutoContinues()
        if armed.armedBy == .setting { followUsageLimitAutoContinuePreference() }
        let due = max(Date(), armed.resetsAt).addingTimeInterval(usageLimitResumeGrace / .seconds(1))
        usageLimitAutoContinueTasks[sessionID] = Task { [weak self] in
            await UsageLimitAutoContinue.wait(until: due)
            guard !Task.isCancelled else { return }
            await self?.continueAfterUsageLimitReset(sessionID, armed: armed)
        }
    }

    func cancelUsageLimitAutoContinue(for sessionID: UUID) {
        usageLimitAutoContinueTasks.removeValue(forKey: sessionID)?.cancel()
        if usageLimitAutoContinue[sessionID] != nil {
            usageLimitAutoContinue.removeValue(forKey: sessionID)
            saveUsageLimitAutoContinues()
        }
    }

    private func continueAfterUsageLimitReset(_ sessionID: UUID, armed: UsageLimitAutoContinue) async {
        guard let model, usageLimitAutoContinue[sessionID] == armed else { return }
        usageLimitAutoContinue.removeValue(forKey: sessionID)
        usageLimitAutoContinueTasks.removeValue(forKey: sessionID)
        saveUsageLimitAutoContinues()
        await sendContinueAfterReset(to: sessionID, leftAs: armed)
        model.scheduleFollowUpDrain(for: sessionID)
    }

    private func saveUsageLimitAutoContinues() {
        guard let model, !model.isVisualFixture else { return }
        UsageLimitAutoContinue.save(usageLimitAutoContinue, to: model.preferences)
    }

    private func restoreUsageLimitAutoContinues(now: Date) {
        guard let model else { return }
        let settingArms = UsageLimitAutoContinuePreference.isOn(in: model.preferences)
        let movesArm = AccountMovePreference.isOn(in: model.preferences)
        for (id, armed) in UsageLimitAutoContinue.load(from: model.preferences)
        where now < armed.resetsAt.addingTimeInterval(RestartResumePolicy.maxAge)
            && (settingArms || armed.armedBy != .setting) && (movesArm || armed.armedBy != .accountMove) {
            guard let session = model.store.sessions.first(where: { $0.id == id }), session.harness == .claudeCode,
                  session.providerSessionID == armed.providerSessionID, session.connection == armed.connection,
                  usageLimitAutoContinue[id] == nil else { continue }
            arm(armed, for: id)
        }
        saveUsageLimitAutoContinues()
    }

    func continueAfterUsageLimitReset(entryID: UUID, for session: SessionRecord) async {
        guard let model else { return }
        model.flushTranscriptDeltas(for: session.id)
        guard let current = model.store.sessions.first(where: { $0.id == session.id }), current.harness == .claudeCode,
              let card = UsageLimitContinuation.card(in: model.heldTranscript(of: current.id) ?? []), card.id == entryID,
              case let .usageLimit(limit) = card.content, let resetsAt = limit.resetsAt, resetsAt <= Date() else { return }
        await sendContinueAfterReset(to: current.id, leftAs: UsageLimitAutoContinue(
            resetsAt: resetsAt, providerSessionID: current.providerSessionID, connection: current.connection))
    }

    private func sendContinueAfterReset(to sessionID: UUID, leftAs left: UsageLimitAutoContinue) async {
        guard let model else { return }
        model.flushTranscriptDeltas(for: sessionID)
        guard let session = model.store.sessions.first(where: { $0.id == sessionID }),
              session.providerSessionID == left.providerSessionID, session.connection == left.connection,
              model.firstBlocker(of: session, among: TaskBlocker.holdingOffContinuations) == nil,
              let card = UsageLimitContinuation.card(in: model.heldTranscript(of: sessionID) ?? []),
              case let .usageLimit(limit) = card.content, left.waits(for: limit.resetsAt) else { return }
        if model.planLimit(for: session) != nil, model.moveExhaustedTaskIfPossible(session, continuing: card.id) { return }
        await model.send(HarnessUserInput(.usageLimitReset), to: session)
    }

    func recordWorkForRestart(trigger: RestartTrigger, now: Date = Date()) {
        guard let model, !model.isVisualFixture else { return }
        stopKeepingRestartRecord()
        if !hasReadRestartRecord, RestartResumeRecord.load(from: model.preferences) != nil,
           !model.store.sessions.contains(where: { $0.status == .running || $0.status == .waitingForApproval }) { return }
        let entries = restartResumeEntries(now: now)
        hasReadRestartRecord = true
        RestartResumeRecord(trigger: trigger, recordedAt: now, entries: entries).save(to: model.preferences)
    }

    func restartRecordMayHaveChanged() {
        guard keepsRestartRecordCurrent, restartRecordWrite == nil else { return }
        let delay = restartRecordDelay
        restartRecordWrite = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            restartRecordWrite = nil
            writeRestartRecord()
        }
    }

    private func writeRestartRecord(now: Date = Date()) {
        guard keepsRestartRecordCurrent, let model else { return }
        let entries = restartResumeEntries(now: now, leavingOut: restartResumeLine.starting)
        RestartResumeRecord(trigger: .quit, recordedAt: now, entries: entries).save(to: model.preferences)
    }

    private func stopKeepingRestartRecord() {
        keepsRestartRecordCurrent = false
        restartRecordWrite?.cancel()
        restartRecordWrite = nil
    }

    func tasksContinuingAfterRestart() -> Set<UUID> {
        guard let model, !model.isVisualFixture, RestartResumePreference.isOn(in: model.preferences) else { return [] }
        return Set(restartResumeEntries(now: Date()).map(\.sessionID))
    }

    private func restartResumeEntries(now: Date, leavingOut: Set<UUID> = []) -> [RestartResumeRecord.Entry] {
        guard let model else { return [] }
        let candidates = model.store.sessions.filter {
            !leavingOut.contains($0.id) && !startingShellOutput.contains($0.id) && !startLooks.contains($0.id)
        }.map { session in
            let holdsTurn = session.status == .running || session.status == .waitingForApproval
            return RestartResumePolicy.Candidate(
                session: session,
                hasQueuedMessages: !model.followUps.queue(for: session.id).isEmpty,
                stoppedByPerson: stoppedByPerson.contains(session.id),
                unseenContinuations: model.isSessionVisible(session.id) ? 0 : unseenRestartResumes[session.id] ?? 0,
                isSubagentThread: model.codexPresentationBySessionID[session.id]?.thread?.parentThreadID != nil,
                waitingQuestion: holdsTurn ? Self.waitingQuestion(in: model.transcriptBySessionID[session.id] ?? [],
                                                                  codex: model.codexPresentationBySessionID[session.id]) : nil
            )
        }
        let stillToContinue = (Array(restartResumesToContinue.values) + unreadRestartEntries).filter { !leavingOut.contains($0.sessionID) }
            .sorted { $0.sessionID.uuidString < $1.sessionID.uuidString }
        return RestartResumePolicy.entries(for: candidates, stillToContinue: stillToContinue, now: now, isOn: true)
    }

    private var unreadRestartEntries: [RestartResumeRecord.Entry] {
        guard !hasReadRestartRecord, let model, let record = RestartResumeRecord.load(from: model.preferences) else { return [] }
        return record.entries.map { entry in
            var entry = entry
            entry.interruptedAt = entry.interruptedAt ?? record.recordedAt
            return entry
        }
    }

    nonisolated static func waitingQuestion(in transcript: [TranscriptEntry], codex: CodexTaskState?) -> RestartQuestion? {
        var open: [String: RestartQuestion] = [:]
        var others = Set<String>()
        for entry in transcript.reversed() {
            if case .user = entry.content, entry.joinsRunningTurn != true { break }
            guard case let .permission(request, .pending) = entry.content else { continue }
            if case .questions = request.structured { open[request.id] = .request(request) } else { others.insert(request.id) }
        }
        if let codex {
            func isOpen(_ turnID: String?) -> Bool { turnID == nil || turnID == codex.activeTurnID }
            for approval in codex.approvalsByID.values where approval.resolution == .pending && isOpen(approval.turnID) {
                others.insert(approval.id)
            }
            for request in codex.serverRequestsByID.values where request.resolution == .pending && isOpen(request.turnID) {
                if request.kind == .toolUserInput,
                   !CodexRequestResponseProjection.questions(request.params).contains(where: \.isSecret) {
                    open[request.id] = .codex(CodexPendingServerRequest(request))
                } else {
                    others.insert(request.id)
                }
            }
        }
        guard open.count == 1, others.subtracting(open.keys).isEmpty else { return nil }
        return open.values.first
    }

    func continueWorkInterruptedByRestart(now: Date = Date()) async {
        guard let model, !model.isVisualFixture else { return }
        model.continueAccountTaskMoves()
        restoreUsageLimitAutoContinues(now: now)
        let waitedFor = model.restoreAgentRunsCutOffByQuit()
        await continueTurnsCutOffByRestart(now: now)
        model.restorePendingTurnReports(now: now)
        await tellCallersOfAgentRunsCutOffByQuit(waitedFor, now: now)
        await model.deliverShellOutputLeftByLastRun(now: now)
        await relaunchForSessionJobs()
    }

    private func continueTurnsCutOffByRestart(now: Date) async {
        guard let model else { return }
        let messages = await model.settleMessagesCutOffByRestart()
        guard !model.followUps.isStopping else { return }
        let unsent = model.followUps.unsentSessionIDs
        let record = messages.applied(to: RestartResumeRecord.load(from: model.preferences), unsent: unsent,
                                      sessions: model.store.sessions, now: now)
        hasReadRestartRecord = true
        keepsRestartRecordCurrent = true
        let sendingQueue = Set(model.store.sessions.map(\.id).filter(model.sendsQueueNext)).union(unsent)
        guard record != nil || !sendingQueue.isEmpty else {
            writeRestartRecord(now: now)
            model.followUps.settledMessagesTakenBack()
            return
        }
        let plan = RestartResumePolicy.plan(for: record, sessions: model.store.sessions, sendingQueue: sendingQueue,
            now: now, isOn: RestartResumePreference.isOn(in: model.preferences))
        restartResumesToContinue.merge(plan.entries) { _, new in new }
        restartResumesWhenOpened.merge(plan.whenOpened) { _, new in new }
        for (id, question) in plan.questions {
            restartQuestions[id] = switch question {
            case let .request(request):
                TranscriptConversationProjection.conversationRequest(
                    request, state: .pending, entry: TranscriptEntry(content: .permission(request, state: .pending)))
            case let .codex(request):
                CodexRequestResponseProjection.request(request.state)
            }
            model.refreshAttentionDetail(for: id)
        }
        restartResumeLine.append(plan.atLaunch)
        writeRestartRecord(now: now)
        model.followUps.settledMessagesTakenBack()
        await continueRestartResumeLine()
        taskOpened(model.store.selectedSessionID, now: now)
    }

    private func tellCallersOfAgentRunsCutOffByQuit(_ interrupted: [SessionToolCenter.InterruptedRun], now: Date) async {
        guard let model, !interrupted.isEmpty, !model.followUps.isStopping else { return }
        await model.followUps.settle()
        for run in interrupted {
            if RestartResumePreference.isOn(in: model.preferences),
               now < run.interruptedAt.addingTimeInterval(RestartResumePolicy.maxAge),
               model.store.sessions.contains(where: { $0.id == run.hostTaskID }),
               let notice = model.agentNotice(of: run.id, hostTaskID: run.hostTaskID) {
                model.sessionTools.hold(notice)
            }
            model.sessionTools.forgetInterrupted(run.id)
        }
        guard !model.followUps.isStopping else { return }
        for hostTaskID in Set(interrupted.map(\.hostTaskID)) { model.sendHeldReplies(to: hostTaskID) }
    }

    func continuesWhenOpened(_ id: UUID) -> Bool {
        restartResumesWhenOpened[id] != nil
    }

    private func relaunchForSessionJobs() async {
        guard let model, RestartResumePreference.isOn(in: model.preferences) else { return }
        let now = Date()
        let candidates = model.store.sessions.filter { relaunchesForSessionJobs($0, now: now, askingRefusal: false) }
            .sorted { $0.updatedAt > $1.updatedAt }
            .compactMap { session in session.providerSessionID.map { (session.id, model.claudeSessionReader(for: session), $0) } }
        guard !candidates.isEmpty else { return }
        let scan = Task.detached(priority: .utility) { () -> [UUID] in
            candidates.filter { _, reader, conversation in
                guard !Task.isCancelled else { return false }
                let records = (try? reader.recordsNamingSessionJobs(sessionID: conversation)) ?? []
                return !ClaudeSessionJobs.broughtBack(from: records, now: Date()).isEmpty
            }.map(\.0)
        }
        sessionJobScan = scan
        let found = await scan.value
        guard !scan.isCancelled else { return }
        sessionJobScan = nil
        let relaunching = found.filter { id in
            model.store.sessions.first { $0.id == id }.map { relaunchesForSessionJobs($0, now: Date()) } ?? false
        }
        sessionJobRelaunches.formUnion(relaunching)
        restartResumeLine.append(relaunching)
        await continueRestartResumeLine()
    }

    private func relaunchesForSessionJobs(_ session: SessionRecord, now: Date, askingRefusal: Bool = true) -> Bool {
        guard let model else { return false }
        return session.harness == .claudeCode && session.providerSessionID != nil
            && now.timeIntervalSince(session.updatedAt) < ClaudeSessionJobs.recurringMaxAge
            && model.handlesBySessionID[session.id] == nil
            && restartResumesToContinue[session.id] == nil && connectionResumes[session.id] == nil
            && model.firstBlocker(of: session, among: TaskBlocker.holdingOffSessionJobRelaunches) == nil
            && (!askingRefusal || model.sendRefusal(for: session) == nil)
    }

    private func continueRestartResumeLine() async {
        guard !continuesRestartResumeLine else { return }
        continuesRestartResumeLine = true
        defer { continuesRestartResumeLine = false }
        while let id = restartResumeLine.next() {
            if restartResumesToContinue[id] != nil { writeRestartRecord() }
            let asked = await continueAfterRestart(id)
            guard restartResumeLine.starting.contains(id) else { continue }
            guard asked else {
                restartResumeStarted(id)
                continue
            }
            let sleep = restartResumeSleep
            restartResumeStartWaits[id] = Task { [weak self] in
                do { try await sleep(RestartResumePolicy.startWindow) } catch { return }
                guard !Task.isCancelled else { return }
                self?.restartResumeStarted(id)
            }
        }
    }

    func restartResumeStarted(_ id: UUID) {
        restartResumesAwaitingWork.remove(id)
        restartResumeStartWaits.removeValue(forKey: id)?.cancel()
        restartRecordMayHaveChanged()
        guard restartResumeLine.finishStarting(id), !continuesRestartResumeLine else { return }
        Task { await continueRestartResumeLine() }
    }

    func taskOpened(_ id: UUID?, now: Date = Date()) {
        guard let id, let model else { return }
        model.readSavedConversation(of: id)
        unseenRestartResumes.removeValue(forKey: id)
        if restartResumeLine.removeWaiting(id) {
            Task { await continueAfterRestart(id) }
            return
        }
        guard let deadline = restartResumesWhenOpened.removeValue(forKey: id) else { return }
        guard now < deadline else {
            restartResumesToContinue.removeValue(forKey: id)
            return
        }
        Task { await continueAfterRestart(id) }
    }

    func personActed(on id: UUID) {
        restartResumesWhenOpened.removeValue(forKey: id)
        restartResumeLine.removeWaiting(id)
        sessionJobRelaunches.remove(id)
        restartResumesToContinue.removeValue(forKey: id)
        if restartResumeNoticeSessionIDs.contains(id) { restartResumeNoticeSessionIDs.remove(id) }
        stopAskingRestartQuestion(id)
        forgetConnectionResume(id)
    }

    func otherWorkStarted(in id: UUID) {
        personActed(on: id)
    }

    func canReach(_ harness: HarnessKind) async -> Bool {
        guard isNetworkAvailable else { return false }
        guard let resolvesHost, let host = HarnessCatalog.descriptor(for: harness)?.websiteURL.host(percentEncoded: false)
        else { return true }
        return await resolvesHost(host)
    }

    func networkPathChanged(isSatisfied: Bool) {
        guard isNetworkAvailable != isSatisfied else { return }
        isNetworkAvailable = isSatisfied
        if isSatisfied { continueDueConnectionResumes() }
    }

    func acceptTurnCut(_ cut: TurnCut, for id: UUID, at date: Date) {
        guard let model, cut != .quit, RestartResumePreference.isOn(in: model.preferences), !stoppedByPerson.contains(id),
              model.store.sessions.contains(where: { $0.id == id }) else { return }
        let continued = connectionResumes[id]?.continuations ?? 0
        guard continued < ConnectionResumePolicy.limit else {
            forgetConnectionResume(id)
            return
        }
        connectionResumes[id] = ConnectionResume(cut: cut, cutAt: date, continuations: continued, isWaiting: true)
        model.refreshAttentionDetail(for: id)
        connectionResumeWaits.removeValue(forKey: id)?.cancel()
        let delay = max(0, connectionResumes[id]?.dueAt.timeIntervalSinceNow ?? 0)
        let sleep = connectionResumeSleep
        connectionResumeWaits[id] = Task { [weak self] in
            do { try await sleep(.milliseconds(Int64(delay * 1_000))) } catch { return }
            guard !Task.isCancelled else { return }
            self?.connectionResumeIsDue(id)
        }
    }

    private func connectionResumeIsDue(_ id: UUID) {
        connectionResumeWaits.removeValue(forKey: id)
        guard connectionResumes[id]?.isWaiting == true else { return }
        connectionResumes[id]?.isDue = true
        if isNetworkAvailable { continueDueConnectionResumes() }
    }

    func continueDueConnectionResumes() {
        let due = connectionResumes.filter { $0.value.isWaiting && $0.value.isDue }
            .sorted { $0.value.cutAt < $1.value.cutAt }.map(\.key)
        guard isNetworkAvailable, !due.isEmpty else { return }
        restartResumeLine.append(due)
        Task { await continueRestartResumeLine() }
    }

    func forgetConnectionResume(_ id: UUID) {
        connectionResumeWaits.removeValue(forKey: id)?.cancel()
        guard connectionResumes.removeValue(forKey: id) != nil else { return }
        restartResumeLine.removeWaiting(id)
        model?.refreshAttentionDetail(for: id)
        model?.taskMayHaveSettled(id)
    }

    private func continueAfterConnectionCut(_ id: UUID) async -> Bool {
        guard let model, var record = connectionResumes[id], record.isWaiting, isNetworkAvailable,
              RestartResumePreference.isOn(in: model.preferences),
              let session = model.store.sessions.first(where: { $0.id == id }),
              model.firstBlocker(of: session, among: TaskBlocker.holdingOffContinuations) == nil else { return false }
        let inLine = restartResumeLine.starting.contains(id)
        if model.sendsQueueNext(id) {
            forgetConnectionResume(id)
            if inLine { restartResumesAwaitingWork.insert(id) }
            model.scheduleFollowUpDrain(for: id)
            return true
        }
        if model.handlesBySessionID[id] == nil { await model.resume(session) }
        guard connectionResumes[id]?.isWaiting == true, let current = model.matchingSession(session),
              current.status != .running, current.status != .waitingForApproval,
              let adapter = model.adaptersBySessionID[id] as? any HarnessInterruptedTurnContinuing,
              let handle = model.handlesBySessionID[id] else {
            forgetConnectionResume(id)
            return false
        }
        record.isWaiting = false
        record.isDue = false
        record.continuations += 1
        connectionResumes[id] = record
        model.refreshAttentionDetail(for: id)
        if !HarnessPresentationPolicy(harness: current.harness).usesCodexTimeline {
            model.mutateTranscript(for: id, publishImmediately: true) { builder in
                builder.appendUser("", origin: .provider)
            }
        }
        await model.markSubmissionStarted(for: id)
        if inLine { restartResumesAwaitingWork.insert(id) }
        do {
            try model.checkPlanLimit(current)
            let started = try await adapter.continueInterruptedTurn(in: handle, after: record.cut)
            guard model.store.sessions.contains(where: { $0.id == id }) else { return false }
            if !started {
                forgetConnectionResume(id)
                if model.store.sessions.first(where: { $0.id == id })?.status == .running {
                    await model.turnEnded(id, as: .ready, cause: .continuationEnded)
                }
            }
            return started
        } catch {
            guard model.store.sessions.contains(where: { $0.id == id }) else { return false }
            forgetConnectionResume(id)
            await model.turnEnded(id, as: .failed, cause: .continuationEnded,
                                  notificationDetail: error.localizedDescription)
            model.errorBySessionID[id] = error.localizedDescription
            return false
        }
    }

    func restartQuestion(in id: UUID) -> ConversationRequest? {
        guard let card = restartQuestions[id], let model else { return nil }
        if case let .codexServerRequest(request) = card.source, let turns = model.codexPresentationBySessionID[id]?.thread?.turns,
           let asked = turns.firstIndex(where: { $0.id == request.turnID }), asked < turns.count - 1 {
            return nil
        }
        guard let callID = card.toolCallID, let transcript = model.transcriptBySessionID[id],
              let call = transcript.lastIndex(where: { entry in
                  if case let .activity(activity, _) = entry.content { activity.id == callID } else { false }
              }) else { return card }
        return transcript[(call + 1)...].contains(where: \.opensTurn) ? nil : card
    }

    func asksRestartQuestion(in id: UUID) -> Bool {
        guard restartQuestions[id] != nil else { return false }
        if restartQuestion(in: id) != nil { return true }
        restartQuestions.removeValue(forKey: id)
        restartResumesToContinue.removeValue(forKey: id)
        return false
    }

    func stopAskingRestartQuestion(_ id: UUID) {
        guard restartQuestions.removeValue(forKey: id) != nil else { return }
        restartResumesToContinue.removeValue(forKey: id)
        model?.refreshAttentionDetail(for: id)
        model?.taskMayHaveSettled(id)
    }

    func answerRestartQuestion(_ requestID: String, answer: PermissionStructuredAnswer? = nil,
                               codexResponse: CodexServerRequestResponse? = nil,
                               in session: SessionRecord) async -> Bool {
        guard let card = restartQuestions[session.id], card.id == requestID else { return false }
        stopAskingRestartQuestion(session.id)
        let text: String
        switch (card.form, answer, codexResponse) {
        case let (.choices(questions)?, .questions(answers)?, _):
            text = RestartQuestionAnswer.message(questions: questions, answers: answers)
        case let (.freeText(questions)?, _, .toolUserInput(answers)?):
            var params: JSONValue?
            if case let .codexServerRequest(request) = card.source { params = request.params }
            let asked = params?["questions"]?.arrayValue ?? []
            text = RestartQuestionAnswer.message(questions.map { question in
                let sent = asked.first { $0["id"]?.stringValue == question.id }
                return (sent?["text"]?.stringValue ?? sent?["question"]?.stringValue, answers[question.id] ?? [])
            })
        default:
            return true
        }
        guard !text.isEmpty, let model, let current = model.store.sessions.first(where: { $0.id == session.id }) else { return true }
        await model.send(HarnessUserInput(text: text), to: current, returning: .queue)
        return true
    }

    @discardableResult
    private func continueAfterRestart(_ id: UUID) async -> Bool {
        guard let model else { return false }
        if connectionResumes[id]?.isWaiting == true { return await continueAfterConnectionCut(id) }
        if sessionJobRelaunches.remove(id) != nil {
            if let session = model.store.sessions.first(where: { $0.id == id }), relaunchesForSessionJobs(session, now: Date()) {
                await model.resume(session)
            }
            return false
        }
        let unseenBefore = restartResumesToContinue[id]?.unseenContinuations ?? 0
        defer {
            restartResumesToContinue.removeValue(forKey: id)
            model.taskMayHaveSettled(id)
            model.scheduleShellDelivery(for: id)
        }
        guard let session = model.store.sessions.first(where: { $0.id == id }), !model.waitsForPlannedSwitch(id),
              model.firstBlocker(of: session, among: TaskBlocker.holdingOffContinuations) == nil else { return false }
        if let unsent = model.followUps.takeUnsent(id) { return await sendUnsent(unsent, to: session) }
        if model.handlesBySessionID[id] == nil { await model.resume(session) }
        let inLine = restartResumeLine.starting.contains(id)
        if model.sendsQueueNext(id) {
            if inLine { restartResumesAwaitingWork.insert(id) }
            model.scheduleFollowUpDrain(for: id)
            return true
        }
        guard restartResumesToContinue[id] != nil, let current = model.matchingSession(session), current.status != .running,
              current.status != .waitingForApproval, current.status != .failed,
              let adapter = model.adaptersBySessionID[id] as? any HarnessInterruptedTurnContinuing,
              let handle = model.handlesBySessionID[id] else { return false }
        await model.markSubmissionStarted(for: id)
        if inLine { restartResumesAwaitingWork.insert(id) }
        do {
            try model.checkPlanLimit(current)
            let started = try await adapter.continueInterruptedTurn(in: handle, after: .quit)
            guard model.store.sessions.contains(where: { $0.id == id }) else { return false }
            if started {
                restartResumeNoticeSessionIDs.insert(id)
                if !model.isSessionVisible(id) { unseenRestartResumes[id] = unseenBefore + 1 }
                return true
            } else if model.store.sessions.first(where: { $0.id == id })?.status == .running {
                await model.turnEnded(id, as: .ready, cause: .continuationEnded)
            }
        } catch {
            guard model.store.sessions.contains(where: { $0.id == id }) else { return false }
            await model.turnEnded(id, as: .failed, cause: .continuationEnded,
                                  notificationDetail: error.localizedDescription)
            model.errorBySessionID[id] = error.localizedDescription
        }
        return false
    }

    private func sendUnsent(_ itemID: UUID, to session: SessionRecord) async -> Bool {
        guard let model else { return false }
        guard model.followUps.item(itemID, in: session.id)?.state == .pending, model.sendRefusal(for: session) == nil else {
            model.scheduleFollowUpDrain(for: session.id)
            return false
        }
        if restartResumeLine.starting.contains(session.id) { restartResumesAwaitingWork.insert(session.id) }
        await model.sendQueuedNow(itemID, for: session)
        return model.isRunning(session.id)
    }

    func noteSignInRefused(_ message: String, for sessionID: UUID) {
        guard let model, let session = model.store.sessions.first(where: { $0.id == sessionID }) else { return }
        AccountCheckLog.record(AccountCheckLog.Entry(event: "turn-refused", harness: session.harness.rawValue,
            account: session.connection?.id ?? "default", runtime: session.runtimeExecutableURL.path(percentEncoded: false),
            configHome: session.connection?.homePath ?? "default", failure: message))
        let account = model.connections.choice(for: session.harness, connection: session.connection)
        Task { await model.connections.check(account, policy: .refresh, runtimeSelections: model.runtimeSelections) }
    }

    func clearPaymentErrors(of harness: HarnessKind, connection: ProviderConnection?) async {
        guard let model else { return }
        for session in model.store.sessions where session.harness == harness && session.connection == connection {
            guard session.status != .running, session.status != .waitingForApproval,
                  let error = model.errorBySessionID[session.id],
                  ProviderSignIn.needsSubscriptionPayment(error, harness: harness) else { continue }
            await takeErrorAway(of: session)
        }
    }

    func continueTasks(afterSignInOf harness: HarnessKind, connection: ProviderConnection?,
                       isFirstReading: Bool = false) async {
        guard let model else { return }
        defer {
            for session in model.store.sessions where session.harness == harness && session.connection == connection {
                model.retryUndeliveredReplies(to: session.id)
            }
        }
        for session in model.store.sessions where session.harness == harness && session.connection == connection {
            guard session.status != .running, session.status != .waitingForApproval else { continue }
            let failedForSignIn = model.errorBySessionID[session.id].map(ProviderSignIn.asksToSignIn) == true
            guard failedForSignIn || !isFirstReading else { continue }
            if model.handlesBySessionID[session.id] != nil {
                await model.endRuntimeToSaveMemory(session.id, evenOnScreen: true, reason: .signIn)
            }
            if failedForSignIn { await takeErrorAway(of: session) }
        }
    }

    private func takeErrorAway(of session: SessionRecord) async {
        model?.errorBySessionID.removeValue(forKey: session.id)
        try? await model?.store.updateSession(
            id: session.id, status: .ready,
            completionState: session.completionState == .failed ? SessionCompletionState.none : nil)
    }
}
