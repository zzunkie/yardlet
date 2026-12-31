import Foundation
import YardletRemote

extension AppModel {
    var usageLimitAutoContinue: [UUID: UsageLimitAutoContinue] { continuations.usageLimitAutoContinue }
    var usageLimitSwitchErrorBySessionID: [UUID: String] { continuations.usageLimitSwitchErrorBySessionID }
    var restartResumeNoticeSessionIDs: Set<UUID> { continuations.restartResumeNoticeSessionIDs }
    var restartResumeLine: RestartResumeLine { continuations.restartResumeLine }
    var connectionResumes: [UUID: ConnectionResume] { continuations.connectionResumes }
    var accountSwitchesAfterTurn: [UUID: ProviderConnection] { continuations.accountSwitchesAfterTurn }
    var accountMoveHolds: [UUID: AccountMoveHold] { continuations.accountMoveHolds }

    var usageLimitResumeGrace: Duration {
        get { continuations.usageLimitResumeGrace }
        set { continuations.usageLimitResumeGrace = newValue }
    }
    var connectionResumeSleep: @Sendable (Duration) async throws -> Void {
        get { continuations.connectionResumeSleep }
        set { continuations.connectionResumeSleep = newValue }
    }
    var restartResumeSleep: @Sendable (Duration) async throws -> Void {
        get { continuations.restartResumeSleep }
        set { continuations.restartResumeSleep = newValue }
    }
    var accountMoveClock: () -> Date {
        get { continuations.accountMoveClock }
        set { continuations.accountMoveClock = newValue }
    }

    func chooseAccount(_ connection: ProviderConnection, for session: SessionRecord) async {
        await continuations.chooseAccount(connection, for: session)
    }

    func cancelAccountSwitchAfterTurn(for sessionID: UUID, declined: Bool = true) {
        continuations.cancelAccountSwitchAfterTurn(for: sessionID, declined: declined)
    }

    func restartForContextLimit(_ id: UUID) async {
        await continuations.restartForContextLimit(id)
    }

    func continueAfterUsageLimit(using connection: ProviderConnection, for session: SessionRecord) async {
        await continuations.continueWithAccount(connection, for: session)
    }

    func setUsageLimitAutoContinue(_ enabled: Bool, resetsAt: Date, armedBy: UsageLimitAutoContinue.ArmedBy? = nil,
                                   for session: SessionRecord) {
        continuations.setUsageLimitAutoContinue(enabled, resetsAt: resetsAt, armedBy: armedBy, for: session)
    }

    func continueAfterUsageLimitReset(entryID: UUID, for session: SessionRecord) async {
        await continuations.continueAfterUsageLimitReset(entryID: entryID, for: session)
    }

    func recordWorkForRestart(trigger: RestartTrigger, now: Date = Date()) {
        continuations.recordWorkForRestart(trigger: trigger, now: now)
    }

    func settleMessagesCutOffByRestart() async -> CutOffMessages {
        var found = CutOffMessages()
        for (id, messages) in followUps.takeUnsure() {
            let since = messages.compactMap(\.handedAt).min() ?? .distantFuture
            let texts = await requestTextsClaudeSaved(since: since, in: id)
            for message in messages {
                let itemID = message.item.id
                let text = HarnessUserInput.projecting(message.item.draft).input.text
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let arrived = texts.contains { text.isEmpty || $0.contains(text) }
                if arrived, !followUps.isClaimed(itemID), followUps.item(itemID, in: id)?.state == .failed {
                    followUps.remove(itemID, from: id)
                }
                guard !message.joinsRunningTurn else { continue }
                if arrived { found.arrived.insert(id) } else { found.unsure.insert(id) }
            }
        }
        found.unsure.subtract(found.arrived)
        return found
    }

    private func requestTextsClaudeSaved(since date: Date, in id: UUID) async -> [String] {
        guard let session = store.sessions.first(where: { $0.id == id }), session.harness == .claudeCode,
              let conversation = session.providerSessionID else { return [] }
        let reader = claudeSessionReader(for: session)
        return await Task.detached(priority: .userInitiated) {
            (try? reader.requestTexts(since: date, sessionID: conversation)) ?? []
        }.value
    }

    func tasksContinuingAfterRestart() -> Set<UUID> {
        continuations.tasksContinuingAfterRestart()
    }

    var backgroundWorkQuitEnds: [QuitBackgroundWork] {
        idleTasksWithRuntime.compactMap { session in
            quitWork(of: session, names: backgroundTasks(of: session.id).map(\.title)
                + resourceMonitor.servers(of: session.id).map(\.address))
        }
    }

    var mayHaveCodexTerminals: Bool { idleTasksWithRuntime.contains { $0.harness == .codex } }

    func codexTerminalsQuitEnds() async -> [QuitBackgroundWork] {
        let reads = idleTasksWithRuntime.filter { $0.harness == .codex }.map { session in
            (session, Task { await codexBackgroundTerminals(of: session) ?? [] })
        }
        var work: [QuitBackgroundWork] = []
        for (session, read) in reads {
            if let found = quitWork(of: session, names: await read.value.map(\.command)) { work.append(found) }
        }
        return work
    }

    private var idleTasksWithRuntime: [SessionRecord] {
        let active = Set(activeLocalSessions.map(\.id))
        return store.sessions.filter { isAttached($0.id) && !active.contains($0.id) }.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func quitWork(of session: SessionRecord, names: [String]) -> QuitBackgroundWork? {
        var seen = Set<String>()
        let lines = names.compactMap { RemoteSummary.line([$0], limit: 80) }.filter { seen.insert($0).inserted }
        guard !lines.isEmpty else { return nil }
        return QuitBackgroundWork(taskID: session.id, title: session.title, names: lines)
    }

    func continueWorkInterruptedByRestart(now: Date = Date()) async {
        await continuations.continueWorkInterruptedByRestart(now: now)
    }

    func continuesWhenOpened(_ id: UUID) -> Bool {
        continuations.continuesWhenOpened(id)
    }

    func networkPathChanged(isSatisfied: Bool) {
        continuations.networkPathChanged(isSatisfied: isSatisfied)
        scheduledTasks.networkChanged()
        if isSatisfied { Task { await mailbox.networkReturned() } }
    }

    func continueTasks(afterSignInOf harness: HarnessKind, connection: ProviderConnection?,
                       isFirstReading: Bool = false) async {
        await continuations.continueTasks(afterSignInOf: harness, connection: connection, isFirstReading: isFirstReading)
    }
}
